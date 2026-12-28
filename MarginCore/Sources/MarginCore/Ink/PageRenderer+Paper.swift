import CoreGraphics
import Foundation

extension PageRenderer {
    static let ruleWidth: CGFloat = 0.75
    public static let dotRadius: CGFloat = 1

    static func drawPaper(_ paper: PaperStyle, pageSize: CGSize, in ctx: CGContext, rect: CGRect, dotRadius: CGFloat = PageRenderer.dotRadius) {
        ctx.setFillColor(paper.backgroundColor.cgColor)
        ctx.fill(rect)
        let pattern = patternPath(paper, pageSize: pageSize, rect: rect, dotRadius: dotRadius)
        if !pattern.isEmpty {
            ctx.addPath(pattern)
            if paper.pattern == .dotted {
                ctx.setFillColor(paper.lineColor.cgColor)
                ctx.fillPath()
            } else {
                ctx.setStrokeColor(paper.lineColor.cgColor)
                ctx.setLineWidth(ruleWidth)
                ctx.strokePath()
            }
        }
        if paper.pattern == .lined, let margin = marginX(paper), rect.minX <= margin, margin <= rect.maxX {
            ctx.setStrokeColor(ColorRGBA.marginRed.cgColor)
            ctx.setLineWidth(ruleWidth)
            ctx.strokeLineSegments(between: [CGPoint(x: margin, y: rect.minY), CGPoint(x: margin, y: rect.maxY)])
        }
    }

    /// Lined paper leaves a header of 3 rows and has a margin rule 3 rows in from the left.
    static func marginX(_ paper: PaperStyle) -> CGFloat? {
        paper.spacing.isFinite && paper.spacing > 0 ? CGFloat(paper.spacing) * 3 : nil
    }

    /// Rules (or dots) that fall inside `rect`. Each line or dot is one subpath.
    static func patternPath(_ paper: PaperStyle, pageSize: CGSize, rect: CGRect, dotRadius: CGFloat = PageRenderer.dotRadius) -> CGPath {
        let path = CGMutablePath()
        let sp = CGFloat(paper.spacing)
        // Below ~2pt the pattern is visual noise and the loops get huge.
        guard paper.pattern != .blank, sp.isFinite, sp >= 2 else { return path }

        /// Multiples of `step` (from `first`) inside `lo...hi`, clipped to `0..<limit`.
        func stops(from first: CGFloat, step: CGFloat? = nil, _ lo: CGFloat, _ hi: CGFloat, limit: CGFloat) -> [CGFloat] {
            let step = step ?? sp
            let start = max(first, first + ((lo - first) / step).rounded(.up) * step)
            var out: [CGFloat] = []
            var v = start
            // Cap the count: a damaged or hostile page size (say 1e300 pt) must not allocate without bound.
            while v <= min(hi, limit - 0.001), out.count < 10_000 { out.append(v); v += step }
            return out
        }
        func rule(_ y: CGFloat, _ x0: CGFloat, _ x1: CGFloat) {
            guard x0 < x1 else { return }
            path.move(to: CGPoint(x: x0, y: y)); path.addLine(to: CGPoint(x: x1, y: y))
        }
        func hLine(_ y: CGFloat) { rule(y, rect.minX, rect.maxX) }
        // Pad by the dot radius so a dot or rule straddling a tile edge is drawn in both tiles.
        let pad = max(dotRadius, ruleWidth)
        let ruled: Set<PaperStyle.Pattern> = [.lined, .cornell, .checklist]
        let ys = stops(from: ruled.contains(paper.pattern) ? sp * 3 : sp, rect.minY - pad, rect.maxY + pad, limit: pageSize.height)
        let xs = stops(from: sp, rect.minX - pad, rect.maxX + pad, limit: pageSize.width)
        let visible = rect.insetBy(dx: -pad, dy: -pad)

        switch paper.pattern {
        case .blank: break
        case .lined:
            for y in ys { hLine(y) }
        case .grid:
            for y in ys { hLine(y) }
            for x in xs { path.move(to: CGPoint(x: x, y: rect.minY)); path.addLine(to: CGPoint(x: x, y: rect.maxY)) }
        case .dotted:
            guard xs.count * ys.count <= 250_000 else { break } // an A4 page has under 1,000 dots
            for y in ys {
                for x in xs { path.addEllipse(in: CGRect(x: x - dotRadius, y: y - dotRadius, width: 2 * dotRadius, height: 2 * dotRadius)) }
            }
        case .cornell:
            for y in ys { hLine(y) }
            let cueX = pageSize.width * cornellCueFraction, summaryY = pageSize.height * (1 - cornellSummaryFraction)
            if visible.minX <= cueX, cueX <= visible.maxX, sp * 3 < summaryY {
                let top = max(rect.minY, sp * 3), bottom = min(rect.maxY, summaryY)
                if top < bottom { path.move(to: CGPoint(x: cueX, y: top)); path.addLine(to: CGPoint(x: cueX, y: bottom)) }
            }
            if visible.minY <= summaryY, summaryY <= visible.maxY { hLine(summaryY) }
        case .checklist:
            for y in ys { hLine(y) }
            // One box in each writing row, sitting on the row's rule. The first rule closes the header: no box above it.
            let box = sp * checkBoxFraction
            for y in stops(from: sp * 4, rect.minY - pad, rect.maxY + pad + sp, limit: pageSize.height) {
                let r = CGRect(x: sp, y: y - (sp + box) / 2, width: box, height: box)
                if r.intersects(visible) { path.addRect(r) }
            }
        case .music:
            let gap = sp / 3, staffHeight = gap * 4
            // Staff tops, widened by one staff height so a staff that starts above the tile still draws its lower lines.
            let tops = stops(from: sp * 3, step: sp * 3, rect.minY - pad - staffHeight, rect.maxY + pad, limit: pageSize.height - staffHeight)
            let x0 = max(rect.minX, sp), x1 = min(rect.maxX, pageSize.width - sp)
            for top in tops {
                for i in 0..<5 {
                    let y = top + CGFloat(i) * gap
                    if visible.minY <= y, y <= visible.maxY { rule(y, x0, x1) }
                }
            }
        }
        return path
    }

    /// Cornell: the cue column is this share of the page width, the summary band this share of its height.
    static let cornellCueFraction: CGFloat = 0.3
    static let cornellSummaryFraction: CGFloat = 0.2
    /// Checklist: tick box side as a share of the row height.
    static let checkBoxFraction: CGFloat = 0.6
}
