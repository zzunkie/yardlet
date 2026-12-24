import Foundation

enum TranscriptTableCopy {
    static func markdown(headers: [TranscriptInlineContent], rows: [[TranscriptInlineContent]],
                         alignments: [TranscriptTableAlignment]) -> String {
        func cell(_ text: TranscriptInlineContent) -> String {
            text.plainText.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
        }
        func line(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        let rule = headers.indices.map { column -> String in
            switch alignments.indices.contains(column) ? alignments[column] : .leading {
            case .leading: "---"
            case .center: ":---:"
            case .trailing: "---:"
            }
        }
        let body = rows.map { row in line(headers.indices.map { row.indices.contains($0) ? cell(row[$0]) : "" }) }
        return ([line(headers.map(cell)), line(rule)] + body).joined(separator: "\n")
    }

    static func html(headers: [TranscriptInlineContent], rows: [[TranscriptInlineContent]]) -> String {
        func escaped(_ text: TranscriptInlineContent) -> String {
            text.plainText.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let head = headers.map { "<th>\(escaped($0))</th>" }.joined()
        let body = rows.map { row in
            "<tr>" + headers.indices.map { "<td>\(row.indices.contains($0) ? escaped(row[$0]) : "")</td>" }.joined() + "</tr>"
        }.joined()
        return "<table><thead><tr>\(head)</tr></thead><tbody>\(body)</tbody></table>"
    }
}
