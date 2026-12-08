/// The mini player window's height, the one source of truth. It is the WINDOW FRAME's height: the
/// strip's title bar is hidden and its content fills the whole frame, so no title bar is added.
public enum MiniPlayerLayout {
    /// The strip, unflipped (also the flip side's top row, so the cover stays put).
    public static let stripHeight: Double = 64
    public static let rowHeight: Double = 34
    public static let hairline: Double = 1
    public static let bottomPadding: Double = 8
    /// The flip side's most lines: "the next 5 songs".
    public static let maxLines = 5

    /// The frame height for the strip (`flipped` false) or for the flip side showing `lines`
    /// lines (songs, queued items or a message); at least one line, at most `maxLines`.
    public static func windowHeight(flipped: Bool, lines: Int) -> Double {
        guard flipped else { return stripHeight }
        let shown = min(max(lines, 1), maxLines)
        return stripHeight + hairline + Double(shown) * rowHeight + bottomPadding
    }
}
