import Foundation

/// Soldering stages. The raw values are part of the group keys saved with a hand-arranged order.
enum Stage: Int, CaseIterable {
    case topSMD, bottomSMD, topTHT, bottomTHT

    var title: String {
        switch self {
        case .topSMD: return "Top · SMD"
        case .bottomSMD: return "Bottom · SMD"
        case .topTHT: return "Top · Through-hole"
        case .bottomTHT: return "Bottom · Through-hole"
        }
    }

    var isBottom: Bool { self == .bottomSMD || self == .bottomTHT }

    /// Place in the plan: the whole top side, then the whole bottom side, surface-mount before through-hole.
    /// The guide works on one side at a time, the one the user has turned the board to.
    fileprivate var rank: Int {
        switch self {
        case .topSMD: return 0
        case .topTHT: return 1
        case .bottomSMD: return 2
        case .bottomTHT: return 3
        }
    }
}

/// Ready-made ways of ordering the parts of one side.
enum OrderPreset: String, CaseIterable, Codable, Identifiable {
    case smdThenTHT, smallestFirst

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smdThenTHT: return "ICs first, then smallest to largest"
        case .smallestFirst: return "Strictly smallest first (ICs not moved up)"
        }
    }

    /// Earlier versions also had "top side first" and "bottom side first". The side is now chosen while
    /// assembling, so state saved with either of those loads as the default.
    init(from decoder: Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        self = OrderPreset(rawValue: name) ?? .smdThenTHT
    }
}

/// Identical parts (same value and footprint) that are placed back to back.
struct PartGroup: Identifiable {
    let id: Int
    /// Stable identity used to remember a hand-arranged order.
    let key: String
    let stage: Stage
    let value: String
    let footprint: String
    /// Package size shared by the group, e.g. "0402".
    let sizeLabel: String?
    let refs: [String]
    /// Index of this group's first part in `AssemblyPlan.steps`.
    let firstStep: Int
}

/// The order in which parts are placed, one per step, tuned for hand soldering with an iron:
/// ICs first while the pads are easy to reach, then smallest body to largest, identical parts together.
/// Every top-side step comes before every bottom-side step.
struct AssemblyPlan {
    var groups: [PartGroup] = []
    var steps: [String] = []
    var groupOfStep: [Int] = []

    init() {}

    /// The steps on one side of the board, as indices into `steps`, in order.
    func steps(bottom: Bool) -> [Int] {
        steps.indices.filter { groups[groupOfStep[$0]].stage.isBottom == bottom }
    }

    /// `customOrder` lists group keys in the order the user dragged them into; it overrides the preset.
    init(components: [Component], preset: OrderPreset = .smdThenTHT, customOrder: [String]? = nil) {
        struct Key: Hashable {
            let stage: Stage
            let value: String
            let footprint: String
            var text: String { "\(stage.rawValue)|\(value)|\(footprint)" }
        }
        func stage(_ c: Component) -> Stage {
            if c.isTHT { return c.isBottom ? .bottomTHT : .topTHT }
            return c.isBottom ? .bottomSMD : .topSMD
        }

        let buckets = Dictionary(grouping: components) { Key(stage: stage($0), value: $0.value, footprint: $0.footprint) }
        var ordered = buckets.sorted { a, b in
            let ca = a.value[0], cb = b.value[0]
            if a.key.stage != b.key.stage { return a.key.stage.rank < b.key.stage.rank }
            if preset != .smallestFirst, ca.isIC != cb.isIC { return ca.isIC }
            if abs(ca.area - cb.area) > 0.01 { return ca.area < cb.area }
            if a.key.value != b.key.value {
                return a.key.value.compare(b.key.value, options: .numeric) == .orderedAscending
            }
            return a.key.footprint < b.key.footprint
        }
        if let customOrder {
            let position = Dictionary(customOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            let indexed = ordered.enumerated().map { (offset: $0, element: $1) }
            // A hand-arranged order moves groups within their side only. Groups the saved order does not know
            // about (new parts) keep their place at the end of their side.
            ordered = indexed.sorted {
                let sideA = $0.element.key.stage.isBottom, sideB = $1.element.key.stage.isBottom
                if sideA != sideB { return !sideA }
                let a = position[$0.element.key.text] ?? Int.max, b = position[$1.element.key.text] ?? Int.max
                return a != b ? a < b : $0.offset < $1.offset
            }.map(\.element)
        }

        for (key, members) in ordered {
            let refs = Self.walkOrder(members)
            groups.append(PartGroup(id: groups.count, key: key.text, stage: key.stage, value: key.value,
                                    footprint: key.footprint, sizeLabel: members[0].sizeLabel,
                                    refs: refs, firstStep: steps.count))
            steps.append(contentsOf: refs)
            groupOfStep.append(contentsOf: Array(repeating: groups.count - 1, count: refs.count))
        }
    }

    /// Orders identical parts so each one is next to the previous, starting top-left.
    private static func walkOrder(_ members: [Component]) -> [String] {
        var remaining = members
        guard let startIndex = remaining.indices.min(by: {
            remaining[$0].x + remaining[$0].y < remaining[$1].x + remaining[$1].y
        }) else { return [] }
        var current = remaining.remove(at: startIndex)
        var out = [current.ref]
        while !remaining.isEmpty {
            let next = remaining.indices.min {
                hypot(remaining[$0].x - current.x, remaining[$0].y - current.y)
                    < hypot(remaining[$1].x - current.x, remaining[$1].y - current.y)
            }!
            current = remaining.remove(at: next)
            out.append(current.ref)
        }
        return out
    }
}
