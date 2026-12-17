import Foundation

extension UpdateCheck {
    /// The release notes as shown in the update window: only the list of changes, as plain text.
    ///
    /// GitHub release bodies also carry instructions for people who download the ZIP by hand
    /// (quarantine flag, requirements) and a "Full Changelog" link. The updater handles all of
    /// that, so the window shows only the items under "What's Changed", each like
    /// `• Fix something (#12)`. Notes without that section are shown as plain text instead.
    public static func changes(fromNotes notes: String) -> String {
        let lines = notes.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: isChangesHeading) else {
            return plainText(lines)
        }
        var items: [String] = []
        for line in lines[(start + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") || trimmed.hasPrefix("**Full Changelog**") { break }
            guard trimmed.hasPrefix("* ") || trimmed.hasPrefix("- ") else { continue }
            let item = cleaned(String(trimmed.dropFirst(2)))
            if !item.isEmpty { items.append("• " + item) }
        }
        return items.joined(separator: "\n")
    }

    private static func isChangesHeading(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#") else { return false }
        let title = trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).lowercased()
        return title == "what's changed" || title == "what’s changed"
    }

    /// One change: `Title by @user in https://github.com/o/r/pull/16` becomes `Title (#16)`,
    /// and Markdown emphasis, code and links become plain text.
    private static func cleaned(_ item: String) -> String {
        var text = replacing(#" by @[A-Za-z0-9-]+(\[bot\])? in https://\S+/pull/(\d+)\s*$"#, in: item, with: " (#$2)")
        text = replacing(#"\[([^\]]*)\]\([^)]*\)"#, in: text, with: "$1")
        text = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Fallback: headings without `#`, no code blocks, no "Full Changelog", no blank runs.
    private static func plainText(_ lines: [String]) -> String {
        var output: [String] = []
        var inCode = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCode.toggle()
                continue
            }
            if inCode || trimmed.hasPrefix("**Full Changelog**") { continue }
            var text = trimmed.hasPrefix("#") ? trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) : line
            text = replacing(#"\[([^\]]*)\]\([^)]*\)"#, in: text, with: "$1")
            text = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if text.trimmingCharacters(in: .whitespaces).isEmpty, output.last?.isEmpty ?? true { continue }
            output.append(text)
        }
        while output.last?.isEmpty == true { output.removeLast() }
        return output.joined(separator: "\n")
    }

    private static func replacing(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
