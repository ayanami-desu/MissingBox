//
//  YAMLEditor.swift
//  MissingBox
//

import SwiftUI
import Yams

/// 专用于 mihomo YAML 配置与覆写的编辑器，内置不破坏注释与锚点的轻量清理
struct YAMLEditor: View {
    @Binding var text: String
    var hint: LocalizedStringKey
    var hasChanges = false
    var onRevert: (() -> Void)?
    var save: (() async throws -> Void)?

    var body: some View {
        CodeEditorView(
            text: $text,
            hint: hint,
            hasChanges: hasChanges,
            format: save == nil ? nil : { try YAMLFormatter.format($0) },
            onRevert: onRevert,
            save: save
        )
    }
}

/// YAML 轻量清理：统一换行符、行首缩进 Tab 转空格、去掉行尾空白与多余空行，保留注释与锚点；清理后再校验语法
private nonisolated enum YAMLFormatter {
    static func format(_ text: String) throws -> String {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ""
        }

        let normalizedNewlines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let rawLines = normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false)
        var cleaned: [String] = []
        cleaned.reserveCapacity(rawLines.count)
        var previousBlank = false

        for rawLine in rawLines {
            let line = cleanLine(rawLine)
            if line.isEmpty {
                // 跳过开头空行，并把连续空行压缩为一行
                if cleaned.isEmpty || previousBlank {
                    continue
                }
                cleaned.append("")
                previousBlank = true
            } else {
                cleaned.append(line)
                previousBlank = false
            }
        }

        while cleaned.last?.isEmpty == true {
            cleaned.removeLast()
        }

        let result = cleaned.isEmpty ? "" : cleaned.joined(separator: "\n") + "\n"
        do {
            _ = try Yams.compose(yaml: result)
        } catch {
            throw ConfigOverrideError.invalidYAML(String(describing: error))
        }
        return result
    }

    /// 去掉行尾空白，并将行首缩进中的 Tab 转为两个空格，不改动正文与注释中的内容
    private static func cleanLine(_ rawLine: Substring) -> String {
        var end = rawLine.endIndex
        while end > rawLine.startIndex {
            let prev = rawLine.index(before: end)
            let ch = rawLine[prev]
            if ch == " " || ch == "\t" {
                end = prev
            } else {
                break
            }
        }
        let trimmedEnd = rawLine[..<end]
        guard !trimmedEnd.isEmpty else { return "" }

        var prefixEnd = trimmedEnd.startIndex
        var indent = ""
        while prefixEnd < trimmedEnd.endIndex {
            let ch = trimmedEnd[prefixEnd]
            if ch == " " {
                indent.append(" ")
            } else if ch == "\t" {
                indent.append("  ")
            } else {
                break
            }
            prefixEnd = trimmedEnd.index(after: prefixEnd)
        }
        return indent + trimmedEnd[prefixEnd...]
    }
}
