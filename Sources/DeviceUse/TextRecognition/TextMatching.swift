import Foundation

extension Collection<RecognizedText> {
    /// The lines that read `text`: those equal to it if there are any, otherwise those containing it.
    ///
    /// Whitespace is ignored, and so are letter case and character width, so `"appstore"` and `"ＡＰＰ ＳＴＯＲＥ"`
    /// both read “App Store”. Looking for “照片” finds a line that is just “照片” and not, alongside it, the
    /// line “处理完成后，照片将”. Text that is empty or only whitespace matches nothing.
    public func matching(_ text: String) -> [RecognizedText] {
        let wanted = Self.comparableForm(of: text)
        guard !wanted.isEmpty else { return [] }
        let lines = map { (line: $0, comparable: Self.comparableForm(of: $0.string)) }
        let equalLines = lines.filter { $0.comparable == wanted }.map(\.line)
        if !equalLines.isEmpty {
            return equalLines
        }
        return lines.filter { $0.comparable.contains(wanted) }.map(\.line)
    }

    /// `string` without whitespace, folded to one letter case and character width.
    private static func comparableForm(of string: String) -> String {
        string
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .filter { !$0.isWhitespace }
    }
}
