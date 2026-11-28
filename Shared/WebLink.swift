import Foundation

// In both the app and the share extension, which take links in the same forms.
extension URL {
    /// The first web link in some text: a link on its own, or with text around it, as some apps'
    /// share sheets add ("Check this out! https://…"). A link without its scheme counts too.
    static func webLink(in text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text), url.isWebLink {
            return url
        }
        guard let detector = linkDetector else { return nil }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.lazy.compactMap { $0.url }.first { $0.isWebLink }
    }

    /// Made once: the composer looks for a link each time the text in its field changes.
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// An http or https URL, with a host.
    var isWebLink: Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && host() != nil
    }
}
