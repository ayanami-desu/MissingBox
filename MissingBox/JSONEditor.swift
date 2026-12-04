//
//  JSONEditor.swift
//  MissingBox
//

import SwiftUI

/// 专用于 sing-box JSON 配置与覆写的编辑器，内置保键序的 2 空格格式化器
struct JSONEditor: View {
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
            format: save == nil ? nil : { try JSONFormatter.format($0) },
            onRevert: onRevert,
            save: save
        )
    }
}

/// 标准 JSON 格式化：校验对象合法性后按 2 空格重排缩进，保留原有键顺序与数字字面量
private nonisolated enum JSONFormatter {
    static func format(_ text: String) throws -> String {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ""
        }
        _ = try SingBoxJSON.parseObject(text, allowEmpty: true)
        return prettyPrint(text)
    }

    private static func prettyPrint(_ text: String) -> String {
        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        let end = scalars.endIndex
        var output = ""
        output.reserveCapacity(text.utf8.count + text.utf8.count / 4)
        var indent = 0

        func appendIndent() {
            guard indent > 0 else { return }
            output.append(String(repeating: "  ", count: indent))
        }

        func nextNonWhitespace(from start: String.UnicodeScalarView.Index) -> String.UnicodeScalarView.Index {
            var cursor = start
            while cursor < end, isWhitespace(scalars[cursor]) {
                cursor = scalars.index(after: cursor)
            }
            return cursor
        }

        while index < end {
            let scalar = scalars[index]
            if isWhitespace(scalar) {
                index = scalars.index(after: index)
                continue
            }

            switch scalar {
            case "\"":
                output.unicodeScalars.append(scalar)
                index = scalars.index(after: index)
                var escaped = false
                while index < end {
                    let current = scalars[index]
                    output.unicodeScalars.append(current)
                    index = scalars.index(after: index)
                    if escaped {
                        escaped = false
                    } else if current == "\\" {
                        escaped = true
                    } else if current == "\"" {
                        break
                    }
                }

            case "{", "[":
                let closing: UnicodeScalar = scalar == "{" ? "}" : "]"
                let nextIndex = nextNonWhitespace(from: scalars.index(after: index))
                if nextIndex < end, scalars[nextIndex] == closing {
                    output.unicodeScalars.append(scalar)
                    output.unicodeScalars.append(closing)
                    index = scalars.index(after: nextIndex)
                } else {
                    output.unicodeScalars.append(scalar)
                    indent += 1
                    output.append("\n")
                    appendIndent()
                    index = scalars.index(after: index)
                }

            case "}", "]":
                indent = max(0, indent - 1)
                output.append("\n")
                appendIndent()
                output.unicodeScalars.append(scalar)
                index = scalars.index(after: index)

            case ",":
                output.append(",\n")
                appendIndent()
                index = scalars.index(after: index)

            case ":":
                output.append(": ")
                index = scalars.index(after: index)

            default:
                output.unicodeScalars.append(scalar)
                index = scalars.index(after: index)
            }
        }

        return output.isEmpty ? "" : output + "\n"
    }

    private static func isWhitespace(_ scalar: UnicodeScalar) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
    }
}
