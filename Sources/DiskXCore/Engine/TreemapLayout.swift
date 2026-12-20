import Foundation
import CoreGraphics

/// Squarified treemap layout (Bruls, Huizing, van Wijk 2000).
/// Pure geometry: maps weighted items into sub-rects of a container, keeping
/// aspect ratios close to 1 so tiles stay readable and clickable.
public enum TreemapLayout {
    public struct Item {
        public let id: UInt64
        public let weight: Double
        public init(id: UInt64, weight: Double) {
            self.id = id
            self.weight = weight
        }
    }

    public struct Placement {
        public let id: UInt64
        public let rect: CGRect
    }

    /// Items must be sorted by weight descending for good squarification.
    /// Zero/negative weights are skipped. Rects tile `rect` exactly.
    public static func layout(items: [Item], in rect: CGRect) -> [Placement] {
        let positive = items.filter { $0.weight > 0 }
        let total = positive.reduce(0.0) { $0 + $1.weight }
        guard total > 0, rect.width > 0, rect.height > 0 else { return [] }

        // Normalize weights to the rect's area.
        let area = Double(rect.width * rect.height)
        let scaled = positive.map { Item(id: $0.id, weight: $0.weight / total * area) }

        var placements: [Placement] = []
        placements.reserveCapacity(scaled.count)
        var remaining = rect
        var row: [Item] = []
        var index = 0

        func shortestSide() -> Double { Double(min(remaining.width, remaining.height)) }

        func worstAspect(_ row: [Item], side: Double) -> Double {
            guard !row.isEmpty, side > 0 else { return .infinity }
            let sum = row.reduce(0.0) { $0 + $1.weight }
            guard sum > 0 else { return .infinity }
            let maxW = row.map(\.weight).max()!
            let minW = row.map(\.weight).min()!
            let s2 = side * side
            guard s2 * minW > 0 else { return .infinity }
            return max(s2 * maxW / (sum * sum), sum * sum / (s2 * minW))
        }

        func layoutRow(_ row: [Item]) {
            let sum = row.reduce(0.0) { $0 + $1.weight }
            guard sum > 0 else { return }
            let horizontal = remaining.width >= remaining.height
            if horizontal {
                // Row is a vertical strip on the left.
                let stripWidth = CGFloat(sum / Double(remaining.height))
                var y = remaining.minY
                for item in row {
                    let h = CGFloat(item.weight / sum) * remaining.height
                    placements.append(Placement(id: item.id,
                                                rect: CGRect(x: remaining.minX, y: y, width: stripWidth, height: h)))
                    y += h
                }
                remaining = CGRect(x: remaining.minX + stripWidth, y: remaining.minY,
                                   width: remaining.width - stripWidth, height: remaining.height)
            } else {
                // Row is a horizontal strip on the top.
                let stripHeight = CGFloat(sum / Double(remaining.width))
                var x = remaining.minX
                for item in row {
                    let w = CGFloat(item.weight / sum) * remaining.width
                    placements.append(Placement(id: item.id,
                                                rect: CGRect(x: x, y: remaining.minY, width: w, height: stripHeight)))
                    x += w
                }
                remaining = CGRect(x: remaining.minX, y: remaining.minY + stripHeight,
                                   width: remaining.width, height: remaining.height - stripHeight)
            }
        }

        while index < scaled.count {
            let item = scaled[index]
            let side = shortestSide()
            if row.isEmpty || worstAspect(row + [item], side: side) <= worstAspect(row, side: side) {
                row.append(item)
                index += 1
            } else {
                layoutRow(row)
                row = []
            }
        }
        if !row.isEmpty { layoutRow(row) }
        return placements
    }

    // MARK: - Pane edge & selection corner geometry

    /// Which outer boundaries of the treemap container a tile touches.
    public struct EdgeSet: OptionSet, Sendable, Equatable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let left   = EdgeSet(rawValue: 1 << 0)
        public static let right  = EdgeSet(rawValue: 1 << 1)
        public static let top    = EdgeSet(rawValue: 1 << 2)
        public static let bottom = EdgeSet(rawValue: 1 << 3)
        public static let all: EdgeSet = [.left, .right, .top, .bottom]
    }

    /// Physical per-corner radii (in points) for a rectangle in CoreGraphics coordinates.
    public struct CornerRadii: Sendable, Equatable {
        public let topLeft: CGFloat
        public let topRight: CGFloat
        public let bottomLeft: CGFloat
        public let bottomRight: CGFloat

        public static let zero = CornerRadii(topLeft: 0, topRight: 0, bottomLeft: 0, bottomRight: 0)

        public init(topLeft: CGFloat = 0,
                    topRight: CGFloat = 0,
                    bottomLeft: CGFloat = 0,
                    bottomRight: CGFloat = 0) {
            self.topLeft = topLeft
            self.topRight = topRight
            self.bottomLeft = bottomLeft
            self.bottomRight = bottomRight
        }
    }

    /// Geometry for drawing a selection or cursor highlight on a tile without
    /// clipping sharp strokes unevenly against rounded outer pane corners.
    public enum SelectionGeometry: Sendable, Equatable {
        case stroke(rect: CGRect, lineWidth: CGFloat, cornerRadii: CornerRadii)
        case fill(rect: CGRect, cornerRadii: CornerRadii)
    }

    /// Inset drawing rect inside a rounded pane card; returns `.zero` when the
    /// pane is too small to fit the requested inset.
    public static func mapRect(for containerSize: CGSize, inset: CGFloat) -> CGRect {
        let clampedInset = max(0, inset)
        let width = containerSize.width - clampedInset * 2
        let height = containerSize.height - clampedInset * 2
        guard width > 0, height > 0 else { return .zero }
        return CGRect(x: clampedInset, y: clampedInset, width: width, height: height)
    }

    /// Concentric inner corner radius (`outerRadius - inset`), clamped to half
    /// the shortest side of `rect`.
    public static func concentricCornerRadius(outerRadius: CGFloat,
                                              inset: CGFloat,
                                              in rect: CGRect) -> CGFloat {
        let maxValid = max(0, min(rect.width, rect.height) / 2)
        return min(max(0, outerRadius - max(0, inset)), maxValid)
    }

    /// Reports which outer edges of `containerRect` coincide with `tileRect`
    /// within `tolerance`.
    public static func outerEdges(of tileRect: CGRect,
                                  in containerRect: CGRect,
                                  tolerance: CGFloat = 0.5) -> EdgeSet {
        var edges: EdgeSet = []
        if abs(tileRect.minX - containerRect.minX) <= tolerance { edges.insert(.left) }
        if abs(tileRect.maxX - containerRect.maxX) <= tolerance { edges.insert(.right) }
        if abs(tileRect.minY - containerRect.minY) <= tolerance { edges.insert(.top) }
        if abs(tileRect.maxY - containerRect.maxY) <= tolerance { edges.insert(.bottom) }
        return edges
    }

    /// Proportionally scales corner radii down when any pair of adjacent corners
    /// would exceed their shared edge length in `rect`.
    public static func clampedCornerRadii(_ radii: CornerRadii, in rect: CGRect) -> CornerRadii {
        guard rect.width > 0, rect.height > 0 else { return .zero }
        let tl = max(0, radii.topLeft)
        let tr = max(0, radii.topRight)
        let bl = max(0, radii.bottomLeft)
        let br = max(0, radii.bottomRight)

        var scale: CGFloat = 1
        if tl + tr > 0 { scale = min(scale, rect.width / (tl + tr)) }
        if bl + br > 0 { scale = min(scale, rect.width / (bl + br)) }
        if tl + bl > 0 { scale = min(scale, rect.height / (tl + bl)) }
        if tr + br > 0 { scale = min(scale, rect.height / (tr + br)) }
        guard scale < 1 else {
            return CornerRadii(topLeft: tl, topRight: tr, bottomLeft: bl, bottomRight: br)
        }
        return CornerRadii(topLeft: tl * scale,
                           topRight: tr * scale,
                           bottomLeft: bl * scale,
                           bottomRight: br * scale)
    }

    /// Computes a concentric selection/cursor highlight path for `tileRect` inside
    /// a rounded `containerRect`.
    ///
    /// Outer corners receive a centerline radius of `containerCornerRadius - inset`,
    /// so both the outer and inner edges of the stroke remain concentric with the
    /// rounded pane boundary while interior corners stay sharp to match the grid.
    public static func selectionGeometry(for tileRect: CGRect,
                                         in containerRect: CGRect,
                                         containerCornerRadius: CGFloat,
                                         lineWidth: CGFloat = 2.5,
                                         edgeMargin: CGFloat = 0.5,
                                         tolerance: CGFloat = 0.5) -> SelectionGeometry? {
        let minSide = min(tileRect.width, tileRect.height)
        guard minSide > 0, lineWidth > 0 else { return nil }

        let edges = outerEdges(of: tileRect, in: containerRect, tolerance: tolerance)

        func radii(forInset inset: CGFloat, in rect: CGRect) -> CornerRadii {
            let r = max(0, containerCornerRadius - inset)
            let raw = CornerRadii(
                topLeft: (edges.contains(.top) && edges.contains(.left)) ? r : 0,
                topRight: (edges.contains(.top) && edges.contains(.right)) ? r : 0,
                bottomLeft: (edges.contains(.bottom) && edges.contains(.left)) ? r : 0,
                bottomRight: (edges.contains(.bottom) && edges.contains(.right)) ? r : 0
            )
            return clampedCornerRadii(raw, in: rect)
        }

        // Ultra-small tiles cannot fit a hollow stroke of `lineWidth` inside `edgeMargin`:
        // fill the tile (keeping any available margin) so tiny selections stay visible.
        if minSide <= lineWidth + 2 * edgeMargin {
            let fillMargin = min(edgeMargin, max(0, (minSide - 1) / 2))
            let fillRect = tileRect.insetBy(dx: fillMargin, dy: fillMargin)
            guard fillRect.width > 0, fillRect.height > 0 else { return nil }
            return .fill(rect: fillRect, cornerRadii: radii(forInset: fillMargin, in: fillRect))
        }

        let strokeInset = edgeMargin + lineWidth / 2
        let strokeRect = tileRect.insetBy(dx: strokeInset, dy: strokeInset)
        guard strokeRect.width > 0, strokeRect.height > 0 else { return nil }
        return .stroke(rect: strokeRect,
                       lineWidth: lineWidth,
                       cornerRadii: radii(forInset: strokeInset, in: strokeRect))
    }
}
