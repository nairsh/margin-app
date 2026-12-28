import CoreGraphics

/// Zoom limits and steps for every zoom control: the status bar buttons, the More menu, pinch, the keyboard and the
/// Mac View menu. 1 = fit width. Tiles are re-rendered at the zoomed scale (`CanvasLayers`), so 800 % stays sharp.
public enum EditorZoom {
    public static let minimum: CGFloat = 0.5
    public static let maximum: CGFloat = 8
    /// The More menu's zoom levels (1 = fit width).
    public static let presets: [CGFloat] = [1, 2, 4, 8]

    public static func clamped(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 1 }
        return min(maximum, max(minimum, value))
    }

    /// The zoom a pinch comes to rest at. Near fit width it is fit width, or every pinch back to reading size would stop a few
    /// percent beside it. Near a limit it is the limit.
    public static func released(_ value: CGFloat) -> CGFloat {
        let value = clamped(value)
        if abs(value - 1) < 0.0601 { return 1 }
        if value >= maximum * 0.9 { return maximum }
        if value <= minimum * 1.1 { return minimum }
        return value
    }
    /// What 100 % is called: the Mac fits the whole page into the window, the iPad and iPhone its width.
    #if os(macOS)
    public static let wholeTitle = "Fit Page", wholeSymbol = "arrow.up.and.down"
    #else
    public static let wholeTitle = "Fit Width", wholeSymbol = "arrow.left.and.right"
    #endif
    /// At 100 %, whatever that fits (`wholeTitle`).
    public static func isFitWidth(_ zoom: CGFloat) -> Bool { abs(zoom - 1) < 0.005 }

    /// The zoom a pinch shows: past the limits it gives way less and less (half as far again at most), and eases back when
    /// the fingers lift (THE-141).
    public static func stretched(_ value: CGFloat) -> CGFloat {
        guard value.isFinite, value > 0 else { return 1 }
        func give(_ over: CGFloat) -> CGFloat { 1 + 0.5 * (1 - 1 / (1 + 0.6 * (over - 1))) }
        if value > maximum { return maximum * give(value / maximum) }
        if value < minimum { return minimum / give(minimum / value) }
        return value
    }
    /// The zoom that `stretched` shows as `shown`: fingers that catch the page while it eases back go on from there.
    public static func unstretched(_ shown: CGFloat) -> CGFloat {
        func over(_ give: CGFloat) -> CGFloat { 1 + (1 / max(0.001, 3 - 2 * give) - 1) / 0.6 }
        if shown > maximum { return maximum * over(shown / maximum) }
        if shown < minimum { return minimum / over(minimum / shown) }
        return shown
    }

    /// One step in: 25 % up to 200 %, then 50 % up to 400 %, then 100 %. Fit width to 800 % is 12 steps, and
    /// 100 % ↔ 125 % stays one step as before.
    public static func zoomIn(_ zoom: CGFloat) -> CGFloat {
        let step: CGFloat = zoom < 2 ? 0.25 : (zoom < 4 ? 0.5 : 1)
        return clamped(zoom + step)
    }

    /// The same steps going down, so zooming in and out retrace each other.
    public static func zoomOut(_ zoom: CGFloat) -> CGFloat {
        let step: CGFloat = zoom <= 2 ? 0.25 : (zoom <= 4 ? 0.5 : 1)
        return clamped(zoom - step)
    }

    /// "800%". Rounded, so a pinch that lands on 1.2499 reads 125 %.
    public static func label(_ zoom: CGFloat) -> String {
        let percent: Int = Int((zoom * 100).rounded())
        return "\(percent)%"
    }
}
