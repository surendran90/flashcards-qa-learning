import Foundation

/// Pictures in answers. The workbook cell holds a marker such as `[[image:3f9c2a1b.png]]`;
/// the picture itself is a file in the "FlashCardsQA images" folder next to the workbook.
public enum AnswerImages {
    public static let folderName = "FlashCardsQA images"
    static let open = "[[image:"
    static let close = "]]"

    public enum Segment: Equatable, Sendable {
        case text(String)
        case image(String)
    }

    public static func marker(for name: String) -> String { open + name + close }

    public static func hasImages(_ s: String) -> Bool { s.contains(open) }

    /// Image file names referenced in an answer, in order.
    public static func names(in s: String) -> [String] {
        segments(s).compactMap { if case .image(let n) = $0 { n } else { nil } }
    }

    /// Splits an answer into text and image parts. Newlines right around an image are dropped
    /// (the image is shown as its own block); bold markers inside text parts are kept.
    public static func segments(_ s: String) -> [Segment] {
        guard hasImages(s) else { return s.isEmpty ? [] : [.text(s)] }
        var out: [Segment] = []
        var rest = Substring(s)
        while let start = rest.range(of: open) {
            guard let end = rest[start.upperBound...].range(of: close) else { break }
            let name = rest[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespaces)
            appendText(String(rest[..<start.lowerBound]), to: &out)
            if isSafeName(name) { out.append(.image(name)) } else { appendText(String(rest[start.lowerBound..<end.upperBound]), to: &out) }
            rest = rest[end.upperBound...]
        }
        appendText(String(rest), to: &out)
        return out
    }

    private static func appendText(_ raw: String, to out: inout [Segment]) {
        let t = raw.trimmingCharacters(in: .newlines)
        guard !t.isEmpty else { return }
        out.append(.text(t))
    }

    /// Only plain file names (no folders), so a marker can't point outside the images folder.
    public static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\") && !name.hasPrefix(".") && name.count <= 120
    }

    /// A new unique file name with the given extension.
    public static func newName(ext: String) -> String {
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        let e = ext.lowercased().isEmpty ? "png" : ext.lowercased()
        return "\(id).\(e)"
    }
}
