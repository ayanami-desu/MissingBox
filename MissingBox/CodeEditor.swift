//
//  CodeEditor.swift
//  MissingBox
//

import SwiftUI

/// 内嵌于配置管理窗口的编辑器骨架：顶部等宽文本框，底部状态/错误提示与操作按钮；不提供 save 时为只读查看
struct CodeEditorView: View {
    @Binding var text: String
    var hint: LocalizedStringKey
    var hasChanges = false
    var format: ((String) throws -> String)?
    var onRevert: (() -> Void)?
    var save: (() async throws -> Void)?

    @State private var isSaving = false
    @State private var isSavedIndicatorVisible = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CodeTextView(text: $text, isEditable: save != nil && !isSaving)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack(alignment: .firstTextBaseline) {
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                    Text("Validating…")
                        .foregroundStyle(.secondary)
                } else if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .lineLimit(3)
                        .textSelection(.enabled)
                } else if isSavedIndicatorVisible {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("Saved")
                        .foregroundStyle(.secondary)
                } else {
                    Text(hint)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let save {
                    if let format {
                        Button("Format") {
                            performFormat(format)
                        }
                        .keyboardShortcut("f", modifiers: [.shift, .option])
                        .disabled(isSaving)
                    }

                    if let onRevert {
                        Button("Revert") {
                            errorMessage = nil
                            isSavedIndicatorVisible = false
                            onRevert()
                        }
                        .disabled(!hasChanges || isSaving)
                    }

                    Button("Save") {
                        Task { await performSave(save) }
                    }
                    .keyboardShortcut("s")
                    .disabled(!hasChanges || isSaving)
                }
            }
            .padding()
        }
        .onChange(of: text) {
            errorMessage = nil
            if hasChanges {
                isSavedIndicatorVisible = false
            }
        }
    }

    private func performFormat(_ format: (String) throws -> String) {
        errorMessage = nil
        do {
            let formatted = try format(text)
            if formatted != text {
                text = formatted
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func performSave(_ save: () async throws -> Void) async {
        errorMessage = nil
        isSavedIndicatorVisible = false
        isSaving = true
        defer { isSaving = false }
        do {
            try await save()
            isSavedIndicatorVisible = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 根据内核类型选择 YAML 或 JSON 编辑器
struct CoreCodeEditor: View {
    let coreType: CoreType
    @Binding var text: String
    var hint: LocalizedStringKey
    var hasChanges = false
    var onRevert: (() -> Void)?
    var save: (() async throws -> Void)?

    var body: some View {
        switch coreType {
        case .mihomo:
            YAMLEditor(text: $text, hint: hint, hasChanges: hasChanges, onRevert: onRevert, save: save)
        case .singBox:
            JSONEditor(text: $text, hint: hint, hasChanges: hasChanges, onRevert: onRevert, save: save)
        }
    }
}

/// 基于 NSTextView 的等宽文本编辑器，关闭智能引号等替换，避免破坏配置语法
private struct CodeTextView: NSViewRepresentable {
    @Binding var text: String
    var isEditable: Bool

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        let textView = scrollView.documentView as! NSTextView
        textView.delegate = context.coordinator
        textView.string = text
        textView.isEditable = isEditable
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        let textView = scrollView.documentView as! NSTextView
        if textView.string != text {
            if isEditable, textView.isEditable {
                // 外部更新（如格式化）走 NSTextView 编辑管线，保留 ⌘Z 撤销能力
                let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
                let previousSelection = textView.selectedRange()
                if textView.shouldChangeText(in: fullRange, replacementString: text) {
                    context.coordinator.isApplyingExternalChange = true
                    textView.replaceCharacters(in: fullRange, with: text)
                    textView.didChangeText()
                    context.coordinator.isApplyingExternalChange = false
                    let clampedLocation = min(previousSelection.location, (text as NSString).length)
                    textView.setSelectedRange(NSRange(location: clampedLocation, length: 0))
                } else {
                    textView.string = text
                }
            } else {
                textView.string = text
            }
        }
        textView.isEditable = isEditable
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var isApplyingExternalChange = false

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingExternalChange,
                  let textView = notification.object as? NSTextView,
                  text.wrappedValue != textView.string
            else { return }
            text.wrappedValue = textView.string
        }
    }
}
