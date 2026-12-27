import SwiftUI

extension View {
    /// A tap area of at least 44 × 44 pt (Apple's minimum) around a small icon, without changing how it looks.
    func tapTarget(_ side: CGFloat = 44) -> some View {
        frame(minWidth: side, minHeight: side).contentShape(Rectangle())
    }

    /// A sheet's minimum size, on the Mac only. On iOS the system sizes sheets; a fixed minimum would overflow a
    /// 320 pt window (Slide Over, one-third Split View) or an iPhone in landscape and cut off the Done bar.
    @ViewBuilder func macSheetFrame(minWidth: CGFloat? = nil, idealWidth: CGFloat? = nil, minHeight: CGFloat? = nil, idealHeight: CGFloat? = nil) -> some View {
        #if os(macOS)
        frame(minWidth: minWidth, idealWidth: idealWidth, minHeight: minHeight, idealHeight: idealHeight)
        #else
        self
        #endif
    }
}
