import MarginCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

// Library, creation-flow and settings additions to the design system (ref 001–029, 101–113, 010).
// Values are window-local points from the Mac reference; names are semantic so a re-skin only edits values here.

extension DS.metric {
    static let titlebarSafe: CGFloat = 31
    static let contentInset: CGFloat = 16
    static let backButton: CGFloat = 33
    static let folderColourCell: CGFloat = 29
    static let folderDot: CGFloat = 15              // palette dot inside its 29 pt cell (ref 101)
    static let folderScreenArt = CGSize(width: 138, height: 115)
    static let folderScreenArtTop: CGFloat = 220    // header bottom to art top (art top y≈284)
    static let folderScreenRest: CGFloat = 385      // the header, art, name, tabs and palette without that gap
    static let folderScreenFieldGap: CGFloat = 33   // art bottom to name field
    static let folderScreenSegmentGap: CGFloat = 14 // field to segmented control
    static let folderScreenGridGap: CGFloat = 6     // segmented control to first palette row
    static let folderScreenField = CGSize(width: 855, height: 22)
    static let folderScreenSegment = CGSize(width: 275, height: 24)
    static let folderScreenMaxWidth: CGFloat = 855
}

extension DS.content {
    /// Dark marks on pastel swatches (checkmarks, warning glyphs); white is faint on these.
    static let onPastel = Color.black.opacity(0.65)
    /// New-folder palette: 9 hues × 3 tones as (saturation, brightness) (ref 101).
    static let folderHues: [Double] = [0.0, 0.06, 0.12, 0.33, 0.60, 0.74, 0.90]
    static let folderTones: [(saturation: Double, brightness: Double)] = [(0.80, 0.55), (0.65, 1.0), (0.30, 1.0)]  // dark, bright, pastel (ref 101)
    static let folderGreys: [Double] = [0.35, 0.72, 0.88]
    static let rainbow: [Color] = [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .red]
}

extension DS.accent {
    /// The confirm circle of the folder screen (ref 101).
    static let confirmFolder = DS.adaptive(0x48A9E7, 0x48A9E7)
}


// MARK: Window chrome

#if os(macOS)
/// Native sidebar material behind the sidebar (spec: not a flat rectangle).
struct DSSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Live sidebar material; screenshot captures use the flat sample colour because a behind-window
/// material samples whatever desktop is behind the window and is not repeatable.
struct DSSidebarBackground: View {
    var body: some View {
        if TestHooks.current.screenshotState != nil { DS.token.surfaceSidebar } else { DSSidebarMaterial() }
    }
}

/// The library draws under a transparent title bar so the traffic lights sit on the sidebar (ref 001).
struct DSTransparentTitleBar: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
        }
        // No restore on removal: the library and the editor both draw under a transparent title bar, and the
        // library now stays mounted for the 667 ms crossfade, so a late restore would undo the editor's chrome.
    }
}
#endif

// MARK: Buttons

/// Circular chrome button: back chevron, sheet cancel/confirm. `filled` is the accent confirm look.
struct DSCircleButton: View {
    let symbol: String
    let label: String
    var filled = false
    var size: CGFloat = DS.metric.backButton
    /// Confirm colour and neutral fill for sheets; the defaults suit the library header.
    var tint: Color? = nil
    var neutral: Color? = nil
    var action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: DS.metric.smallGlyph, weight: .medium))
                .foregroundStyle(filled ? DS.token.textOnAccent : DS.token.textPrimary)
                .frame(width: size, height: size)
                .background(Circle().fill(filled ? (tint ?? (hovered ? DS.accent.hover : DS.token.accentFill))
                                          : hovered ? DS.token.controlHover : (neutral ?? DS.token.surfaceRaised)))
                .overlay(Circle().strokeBorder(DS.token.borderSeparator, lineWidth: filled || neutral != nil ? 0 : DS.line.hairline))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).dsTooltip(label).accessibilityLabel(label)
        .mHitOutset()   // 33 pt circle: 44 pt hit region on iPad
        .animation(DS.motion.quick, value: hovered)
        #if os(macOS)
        .onHover { hovered = $0 }
        #endif
    }
}

// MARK: Library art

struct DSFolderShape: Shape {
    /// Back plate silhouette: a tab on the left that slopes down to the body's top edge (ref 113).
    static let bodyTop: CGFloat = 0.08, frontTop: CGFloat = 0.17
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width, h = rect.height
        let r = h * 0.085, top = h * Self.bodyTop
        let tabEnd = w * 0.36, slope = w * 0.11
        path.move(to: CGPoint(x: 0, y: r))
        path.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
        path.addLine(to: CGPoint(x: tabEnd, y: 0))
        path.addCurve(to: CGPoint(x: tabEnd + slope, y: top), control1: CGPoint(x: tabEnd + slope * 0.5, y: 0), control2: CGPoint(x: tabEnd + slope * 0.5, y: top))
        path.addLine(to: CGPoint(x: w - r, y: top))
        path.addQuadCurve(to: CGPoint(x: w, y: top + r), control: CGPoint(x: w, y: top))
        path.addLine(to: CGPoint(x: w, y: h - r))
        path.addQuadCurve(to: CGPoint(x: w - r, y: h), control: CGPoint(x: w, y: h))
        path.addLine(to: CGPoint(x: r, y: h))
        path.addQuadCurve(to: CGPoint(x: 0, y: h - r), control: CGPoint(x: 0, y: h))
        path.closeSubpath()
        return path
    }
}

/// Folder artwork: back plate darker than the front, optional centred glyph (ref 001/021).
struct DSFolderArt: View {
    let color: Color
    var symbol: String? = nil
    var size = DS.metric.folderArt
    var body: some View {
        ZStack {
            DSFolderShape().fill(color).saturation(1.3).brightness(-0.12)
            RoundedRectangle(cornerRadius: size.height * 0.085).fill(color)
                .overlay(RoundedRectangle(cornerRadius: size.height * 0.085).fill(
                    LinearGradient(colors: [.clear, .black.opacity(0.04)], startPoint: .center, endPoint: .bottom)))
                .overlay(RoundedRectangle(cornerRadius: size.height * 0.085).strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0)], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.25)), lineWidth: 1.5))
                .padding(.top, size.height * DSFolderShape.frontTop)
            if let symbol {
                Image(systemName: symbol).font(.system(size: size.height * 0.36, weight: .light))
                    .foregroundStyle(.black.opacity(0.42)).offset(y: size.height * 0.1)
            }
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: .black.opacity(0.08), radius: 2, y: 2)
        .accessibilityHidden(true)
    }
}

// MARK: Popover / sheet surfaces

/// Dimmed backdrop. Catches the click that dismisses, so it never reaches the control underneath.
struct DSScrim: View {
    var dim = true
    var onDismiss: () -> Void
    var body: some View {
        Rectangle().fill(dim ? DS.token.overlayDim : Color.clear).contentShape(Rectangle())
            .onTapGesture(perform: onDismiss).accessibilityHidden(true)
    }
}
