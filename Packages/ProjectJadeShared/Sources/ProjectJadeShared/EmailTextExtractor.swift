import Foundation

/// Turns email bodies into compact plain text for AI prompts.
/// Pure string processing (no WebKit / NSAttributedString), safe to call from any actor.
public enum EmailTextExtractor {
    /// Default cap for a single email in a prompt (~2.5k tokens). Long newsletters keep their opening sections.
    public static let defaultMaxCharacters = 10_000

    public static func promptText(for detail: EmailDetail, maxCharacters: Int = defaultMaxCharacters) -> String {
        let plain = detail.body_text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fromHTML = detail.body_html.map { plainText(fromHTML: $0) } ?? ""
        // Prefer whichever carries more content: many newsletters ship a stub text/plain part.
        let best = fromHTML.count > plain.count * 2 ? fromHTML : (plain.isEmpty ? fromHTML : plain)
        let cleaned = collapseWhitespace(removeTrackingNoise(best))
        if cleaned.isEmpty {
            return detail.snippet
        }
        return truncate(cleaned, maxCharacters: maxCharacters)
    }

    public static func plainText(fromHTML html: String) -> String {
        var text = html
        // Drop non-content blocks entirely.
        for tag in ["style", "script", "head", "title", "noscript"] {
            text = replace(pattern: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", in: text, with: " ")
        }
        text = replace(pattern: "<!--[\\s\\S]*?-->", in: text, with: " ")
        // Keep link targets that carry meaning only as text; block-level tags become line breaks.
        text = replace(pattern: "<(br|/p|/div|/li|/tr|/h[1-6]|/table|/blockquote)[^>]*>", in: text, with: "\n")
        text = replace(pattern: "<li[^>]*>", in: text, with: "\n• ")
        text = replace(pattern: "<[^>]+>", in: text, with: " ")
        return decodeEntities(text)
    }

    public static func truncate(_ text: String, maxCharacters: Int) -> String {
        guard text.count > maxCharacters else { return text }
        let end = text.index(text.startIndex, offsetBy: maxCharacters)
        return String(text[..<end]) + "\n…[truncated]"
    }

    static func collapseWhitespace(_ text: String) -> String {
        var out = replace(pattern: "[ \\t\\u{00A0}\\u{200B}\\u{200C}\\u{034F}]+", in: text, with: " ")
        out = replace(pattern: " *\\n *", in: out, with: "\n")
        out = replace(pattern: "\\n{3,}", in: out, with: "\n\n")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes long tracking URLs and footer boilerplate that waste tokens.
    static func removeTrackingNoise(_ text: String) -> String {
        var out = replace(pattern: "https?://\\S{80,}", in: text, with: "[link]")
        out = replace(pattern: "(?i)(view (this email )?in (your )?browser|unsubscribe from this list|update your preferences)[^\\n]*", in: out, with: "")
        return out
    }

    static func decodeEntities(_ text: String) -> String {
        var out = text
        let named: [String: String] = [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
            "&#39;": "'", "&apos;": "'", "&rsquo;": "’", "&lsquo;": "‘", "&rdquo;": "”",
            "&ldquo;": "“", "&mdash;": "—", "&ndash;": "–", "&hellip;": "…", "&zwnj;": "", "&#8203;": ""
        ]
        for (entity, value) in named {
            out = out.replacingOccurrences(of: entity, with: value)
        }
        // Numeric entities (&#8217; / &#x2019;).
        guard let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") else { return out }
        let ns = out as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let isHex = ns.substring(with: match.range(at: 1)) == "x"
            let digits = ns.substring(with: match.range(at: 2))
            if let code = UInt32(digits, radix: isHex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                result.unicodeScalars.append(scalar)
            }
            last = match.range.location + match.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    private static func replace(pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        return regex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: template
        )
    }
}
