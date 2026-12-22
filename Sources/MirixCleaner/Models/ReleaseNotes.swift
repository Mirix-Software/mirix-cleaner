import Foundation

/// Text of a GitHub release for the update window. `Text` understands only bold, code and links of Markdown, so headings,
/// lists and blocks of code are found here.
struct ReleaseNotes: Equatable {
    struct Block: Equatable, Identifiable {
        enum Kind: Equatable {
            case heading, paragraph, code
            /// With its mark, a bullet or a number.
            case item(String)
        }

        let id: Int
        let kind: Kind
        let text: AttributedString
    }

    let blocks: [Block]

    init(markdown: String) {
        var found: [(kind: Block.Kind, lines: [String])] = []
        // A line without a mark of its own goes on with the block before it.
        var isCode = false, goesOn = false
        for line in Self.changes(in: markdown).components(separatedBy: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("```") {
                isCode.toggle()
                goesOn = false
                if isCode { found.append((.code, [])) }
            } else if isCode {
                found[found.count - 1].lines.append(text)
            } else if text.isEmpty || text.hasPrefix("<!--") || text.wholeMatch(of: #/[-*_]{3,}/#) != nil {
                goesOn = false
            } else if let heading = text.wholeMatch(of: #/[#]{1,6}\s+(.+)/#) {
                found.append((.heading, [String(heading.1)]))
                goesOn = false
            } else if let item = text.wholeMatch(of: #/([-*+]|\d+[.)])\s+(.+)/#) {
                found.append((.item(item.1.first?.isNumber == true ? String(item.1) : "•"), [String(item.2)]))
                goesOn = true
            } else if goesOn {
                found[found.count - 1].lines.append(text)
            } else {
                found.append((.paragraph, [text]))
                goesOn = true
            }
        }
        blocks = found.enumerated().map { id, block in
            let text = block.lines.joined(separator: "\n")
            return Block(id: id, kind: block.kind, text: block.kind == .code ? AttributedString(text) : Self.inline(text))
        }
    }

    /// What our releases say before the changes is for people who install the app for the first time.
    private static func changes(in markdown: String) -> String {
        let text = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let start = text.range(of: #"(?m)^#+ What['’]s (Changed|New)"#, options: [.regularExpression, .caseInsensitive])?.lowerBound
        return String(text[(start ?? text.startIndex)...])
    }

    /// GitHub shortens its own addresses: `#18` for a pull request and `v1.2.1...v1.3.0` for a comparison.
    private static func inline(_ text: String) -> AttributedString {
        let repository = #"(?<![(<])https://github\.com/[\w.-]+/[\w.-]+"#
        let short = text
            .replacingOccurrences(of: repository + #"/(?:pull|issues)/(\d+)"#, with: "[#$1]($0)", options: .regularExpression)
            .replacingOccurrences(of: repository + #"/compare/([\w.-]+)"#, with: "[$1]($0)", options: .regularExpression)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var shown = (try? AttributedString(markdown: short, options: options)) ?? AttributedString(text)
        // The text comes from the network, so a link can only lead to a web page and not to a file or another app.
        for run in shown.runs where run.link != nil && run.link?.scheme?.lowercased() != "https" {
            shown[run.range].link = nil
        }
        return shown
    }
}
