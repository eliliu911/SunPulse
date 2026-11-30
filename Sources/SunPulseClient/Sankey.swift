import Foundation

/// Layout of a column Sankey diagram: nodes stacked in columns, each node as tall as the larger of
/// its in- and outflow, links as ribbons whose width is their value. One scale for the whole
/// diagram, so equal energy is equally wide everywhere. Pure geometry (points, y down).
public enum Sankey {
    public struct Node: Sendable, Equatable {
        public var id: String
        public var column: Int
        public init(_ id: String, column: Int) { self.id = id; self.column = column }
    }

    public struct Link: Sendable, Equatable {
        public var from: String
        public var to: String
        public var value: Double
        public init(_ from: String, _ to: String, _ value: Double) { self.from = from; self.to = to; self.value = value }
    }

    public struct PlacedNode: Sendable, Equatable {
        public var id: String
        public var column: Int
        public var value: Double
        public var x: Double, y: Double, width: Double, height: Double
        public var midY: Double { y + height / 2 }
    }

    public struct PlacedLink: Sendable, Equatable {
        public var from: String
        public var to: String
        public var value: Double
        /// Right edge of the source and left edge of the target.
        public var x0: Double, x1: Double
        /// Top of the ribbon at the source and at the target; the ribbon is `width` tall at both ends.
        public var y0: Double, y1: Double
        public var width: Double
    }

    public struct Result: Sendable, Equatable {
        public var nodes: [PlacedNode]
        public var links: [PlacedLink]
        /// Points per unit of value.
        public var scale: Double
        public func node(_ id: String) -> PlacedNode? { nodes.first { $0.id == id } }
    }

    /// `nodes` in drawing order (top to bottom within a column). Links with a value ≤ 0 or an
    /// unknown end are dropped, and nodes left without any flow are dropped too. Each column is
    /// centred vertically; `gap` (or its `columnGaps` entry) separates nodes of a column.
    public static func layout(nodes: [Node], links: [Link], width: Double, height: Double,
                              nodeWidth: Double = 10, gap: Double = 8, columnGaps: [Int: Double] = [:]) -> Result {
        func gapOf(_ c: Int) -> Double { columnGaps[c] ?? gap }
        let known = Set(nodes.map(\.id))
        let links = links.filter { $0.value > 0 && $0.value.isFinite && known.contains($0.from) && known.contains($0.to) }
        var inflow: [String: Double] = [:], outflow: [String: Double] = [:]
        for l in links { outflow[l.from, default: 0] += l.value; inflow[l.to, default: 0] += l.value }
        func value(_ id: String) -> Double { max(inflow[id] ?? 0, outflow[id] ?? 0) }
        let used = nodes.filter { value($0.id) > 0 }
        guard !used.isEmpty else { return Result(nodes: [], links: [], scale: 0) }
        let columns = Dictionary(grouping: used, by: \.column)
        let colIndex = columns.keys.sorted()
        // One scale: the fullest column (values plus its gaps) fills the height.
        let scale = colIndex.compactMap { c -> Double? in
            let ns = columns[c]!
            let total = ns.reduce(0) { $0 + value($1.id) }
            let room = height - gapOf(c) * Double(ns.count - 1)
            return total > 0 && room > 0 ? room / total : nil
        }.min() ?? 0
        let step = colIndex.count > 1 ? (width - nodeWidth) / Double(colIndex.count - 1) : 0
        var placed: [String: PlacedNode] = [:]
        for (i, c) in colIndex.enumerated() {
            let ns = columns[c]!
            let h = ns.map { value($0.id) * scale }
            let total = h.reduce(0, +) + gapOf(c) * Double(ns.count - 1)
            var y = (height - total) / 2
            for (n, nh) in zip(ns, h) {
                placed[n.id] = PlacedNode(id: n.id, column: c, value: value(n.id), x: Double(i) * step, y: y,
                                          width: nodeWidth, height: nh)
                y += nh + gapOf(c)
            }
        }
        // Ribbons leave a node ordered by their target's height and arrive ordered by their source's,
        // so they don't cross at the nodes. Each node's ribbons are centred on it (in < out: the
        // smaller side sits in the middle).
        var outY: [String: Double] = [:], inY: [String: Double] = [:]
        for (id, n) in placed {
            outY[id] = n.y + (n.height - (outflow[id] ?? 0) * scale) / 2
            inY[id] = n.y + (n.height - (inflow[id] ?? 0) * scale) / 2
        }
        var y0: [Int: Double] = [:], y1: [Int: Double] = [:]
        let indexed = Array(links.enumerated())
        for (id, _) in placed {
            for (i, l) in indexed.filter({ $0.element.from == id }).sorted(by: { placed[$0.element.to]!.midY < placed[$1.element.to]!.midY }) {
                y0[i] = outY[id]; outY[id]! += l.value * scale
            }
            for (i, l) in indexed.filter({ $0.element.to == id }).sorted(by: { placed[$0.element.from]!.midY < placed[$1.element.from]!.midY }) {
                y1[i] = inY[id]; inY[id]! += l.value * scale
            }
        }
        let placedLinks = indexed.map { i, l in
            PlacedLink(from: l.from, to: l.to, value: l.value, x0: placed[l.from]!.x + nodeWidth, x1: placed[l.to]!.x,
                       y0: y0[i]!, y1: y1[i]!, width: l.value * scale)
        }
        return Result(nodes: used.map { placed[$0.id]! }, links: placedLinks, scale: scale)
    }

    /// Splits `total` over `parts` in proportion to their weights (e.g. panel counters scaled to the
    /// production meter). All weights zero: nothing.
    public static func apportion(_ total: Double, _ parts: [(String, Double)]) -> [(String, Double)] {
        let sum = parts.reduce(0) { $0 + max(0, $1.1) }
        guard sum > 0, total > 0 else { return [] }
        return parts.map { ($0.0, max(0, $0.1) / sum * total) }
    }
}
