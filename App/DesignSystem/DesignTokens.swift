import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Visible Mac measurements. Estimates are called out here rather than hidden in components.
/// Keep role names stable: a re-skin changes values in this file.
enum DS {
    enum accent {
        static let hover = adaptive(0x3896E1, 0x3896E1)
    }
    enum chrome {}
    enum line {
        static let hairline: CGFloat = 0.5
        static let ring: CGFloat = 2
    }
    enum content {}
    /// V3.5 spacing: gaps and paddings on the 4 pt grid. Figma has no spacing or radius variables, so these and
    /// `radius` are written by hand; `scripts/check.sh` counts corner radii that bypass them.
    enum space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let panelWrapper: CGFloat = 13
    }
    /// V3.5 corner radii, by what they round.
    enum radius {
        /// Small insets: a selected row or segment, a thumbnail, the tab overflow button.
        static let row: CGFloat = 8
        /// Tool buttons, tabs and the title button (iPad).
        static let tool: CGFloat = 9
        /// Buttons, fields and pane headers.
        static let button: CGFloat = 10
        /// Dropdown menus on iPad and iPhone (THE-146). The Mac's popovers keep the system's.
        static let menu: CGFloat = 10
        /// Cards, groups of rows and the edit menu.
        static let card: CGFloat = 12
        /// Toasts, the command palette and the Mac tool tray.
        static let capsule: CGFloat = 14
        /// Popovers and floating bars.
        static let popover: CGFloat = 16
        static let sheet: CGFloat = 20
    }
    struct Shadow {
        let opacity: Double
        let blur: CGFloat
        let y: CGFloat
    }
    enum shadow { // estimates; not recovered material/blur constants
        static let popover = Shadow(opacity: 0.25, blur: 16, y: 6)
        static let paper = Shadow(opacity: 0.12, blur: 3, y: 1)
    }
    enum metric {
        static let window = CGSize(width: 1222, height: 816)
        static let toolbar = CGSize(width: 35, height: 33)
        static let smallToolbar = CGSize(width: 27, height: 27)
        static let popoverRow: CGFloat = 41
        static let panelInset: CGFloat = 12
        static let header: CGFloat = 41
        static let sheet = CGSize(width: 548, height: 574)
        static let navigator: CGFloat = 288
        static let swatch: CGFloat = 24
        static let swatchInset: CGFloat = 3
        static let glyph: CGFloat = 17
        static let smallGlyph: CGFloat = 13
        static let sidebarGlyph: CGFloat = 18
        static let folderArt = CGSize(width: 110, height: 96)
        static let touchTarget: CGFloat = 44
        /// The editor shows a page sidebar or strip beside the page from this window width.
        static let editorPanesMinimum: CGFloat = 700
        static let disabledOpacity: Double = 0.35
    }
    /// The curves are in Motion.swift.
    enum motion {}

    /// Internal so `DS+<Area>.swift` token files can define their own light/dark colours.
    static func adaptive(_ light: UInt32, _ dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                           blue: Double(hex & 255) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        })
        #else
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let hex = isDark ? dark : light
            return UIColor(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                           blue: Double(hex & 255) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        })
        #endif
    }
}

extension View {
    func dsShadow(_ value: DS.Shadow) -> some View {
        shadow(color: .black.opacity(value.opacity), radius: value.blur, y: value.y)
    }
}
