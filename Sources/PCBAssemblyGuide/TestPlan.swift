import Foundation

/// A pad to touch with a meter probe.
struct ProbePoint: Equatable {
    let ref: String
    let pad: String
    /// How to name the spot to a person: "TP3", "C96 pad 1", "U3 pin 5 (OUT)".
    let label: String
    /// Board coordinates in millimetres.
    let x: Double
    let y: Double
    /// Largest half-extent of the pad.
    let radius: Double
    let isBottom: Bool
    /// A plated hole, reachable from either side.
    let isThrough: Bool
    /// Copper with nothing soldered to it: a test point, mounting hole or solder jumper.
    let isBare: Bool

    var sideNote: String {
        isThrough ? "Through-hole: reachable from either side" : isBottom ? "Bottom side" : "Top side"
    }
}

/// One measurement that shows whether a block of the board works.
struct TestCheck: Identifiable, Equatable {
    enum Kind { case short, voltage }

    /// A net this check's voltage is worked out from, and the share of that net's voltage it takes.
    struct Term: Equatable {
        let net: String
        let weight: Double
    }

    /// Pass limits other than the usual ±5 %: how far below and above the expected voltage still passes.
    struct Spread: Equatable {
        let below: Double
        let above: Double
        /// True when the two are fractions of the expected voltage, not volts.
        var isFraction = false
    }

    /// The least a reading must show when there is no expected voltage to compare it with.
    enum Life: Equatable {
        /// Anything but zero.
        case anySign
        /// More than zero.
        case positive
    }

    /// Stable between launches, so results can be saved against it.
    let id: String
    let kind: Kind
    /// The KiCad net measured.
    let net: String
    /// The net's name without its sheet path. For a short check, every rail the check covers.
    let name: String
    /// The part of the circuit this check verifies, used as the section heading.
    let block: String
    let probe: ProbePoint
    let ground: ProbePoint
    /// The voltage to expect, where the design says. Nil when only the user can know.
    var nominal: Double?
    /// Where `nominal` came from, as a sentence.
    var nominalSource: String?
    /// A rail this one is joined to through series parts, whose expected voltage it shares.
    var follows: String?
    /// The series parts between `follows` and this rail.
    var via: [String] = []
    /// The regulator that makes this rail, e.g. "U9 (LM27762DSST)".
    var source: String?
    /// The rails that regulator is fed from.
    var inputs: [String] = []
    /// The connector the rail enters the board on, when nothing on the board makes it.
    var entry: String?
    /// ICs powered from this rail.
    var consumers: [String] = []
    /// Every net this check speaks for: the one it measures, and for a short check the rails joined to it.
    var covers: [String] = []
    /// Where the expected voltage is worked out from other nets: `offset` plus each net's voltage times its weight.
    /// Kept so the figure follows when the user types a different voltage for one of those nets.
    var terms: [Term] = []
    var offset = 0.0
    var spread: Spread?
    var life: Life?
    /// What the point is, as sentences.
    var notes: [String] = []
    /// What to look at when the check fails, as sentences.
    var hints: [String] = []
    /// What to tell the user when nothing on the board fixes the expected voltage.
    var unknownNote: String?
    /// Web address of the datasheet of the chip this point belongs to.
    var datasheet: String?
    /// Names the pin and part number of a point only a datasheet can give a voltage for, such as "nRF52833-QDXX DEC1".
    /// What the user types for one such point also goes for the same pin on the board's other chips of that type.
    var alike: String?

    /// The limits a measurement must fall inside to pass this check, for a given expected voltage.
    func limits(around expected: Double) -> ClosedRange<Double> {
        guard let spread else { return Self.limits(for: expected) }
        let scale = spread.isFraction ? abs(expected) : 1
        return (expected - spread.below * scale)...(expected + spread.above * scale)
    }

    /// The usual limits: within 5 % of the expected voltage, and never tighter than 0.1 V.
    static func limits(for expected: Double) -> ClosedRange<Double> {
        let tolerance = max(abs(expected) * 0.05, 0.1)
        return (expected - tolerance)...(expected + tolerance)
    }

    static func format(_ volts: Double) -> String {
        String(format: "%.2f V", volts)
    }

    /// Reads what a person types for a voltage: "3.31", "3,31 V", "-2.5", "850mV".
    static func parseVolts(_ text: String) -> Double? {
        var t = text.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: " ", with: "")
        var scale = 1.0
        if t.hasSuffix("mv") { scale = 0.001; t.removeLast(2) }
        else if t.hasSuffix("m") { scale = 0.001; t.removeLast() }
        else if t.hasSuffix("v") { t.removeLast() }
        guard let value = Double(t), value.isFinite else { return nil }
        return value * scale
    }
}

/// The measurements for one board, in the order to make them.
struct TestPlan {
    var checks: [TestCheck] = []
    /// The net every voltage is measured against.
    var ground = ""
    /// Why there are no checks, when there are none.
    var note: String?
}

/// Works out a power-up test plan from the board's nets.
///
/// The plan follows the power through the board: where it comes in, each regulator's output, then the
/// rails filtered from those. Before any of that it asks for a short check on every rail with the power off.
/// After the rails come the other points that sit at a steady voltage while their block works: a chip's
/// input behind a series part, enable and reset pins, feedback dividers, reference pins, a clock.
/// Everything here is inferred from net names, schematic pin names and which parts join which nets.
/// It knows nothing about what signals should look like, so it stops at what a multimeter can show.
enum TestPlanner {
    private struct Site {
        let part: Component
        let pad: Pad
        let bare: Bool
    }

    /// A point that is not a supply rail but still sits at a steady voltage while its block works.
    private struct Node {
        let net: String
        /// The chip whose block the point belongs to.
        let owner: Component
        let title: String
        /// Where it comes among its block's checks: 0 inputs, 1 enables, (2 the rails), 3 feedback, 4 references, 5 clocks.
        let phase: Int
        var nominal: Double?
        var nominalSource: String?
        var terms: [TestCheck.Term] = []
        var offset = 0.0
        var spread: TestCheck.Spread?
        var life: TestCheck.Life?
        var follows: String?
        var via: [String] = []
        var notes: [String] = []
        var hints: [String] = []
        var unknownNote: String?
        var alike: String?
    }

    /// What hangs on a net, as far as DC is concerned.
    private struct Load {
        /// Pins of chips, modules and transistors.
        var pins: [Site] = []
        var capacitors: [Site] = []
        var diodes: [Site] = []
        /// Connectors, which something outside the board may drive.
        var external: [String] = []
        /// A part whose effect at DC cannot be told.
        var unknown = false
    }

    /// A resistor, or a link standing in as a very small one, between two nets.
    private struct Edge {
        let other: String
        let ohms: Double
        let ref: String
    }

    /// The voltage a net settles at through the resistors on it, as shares of the rails they lead to.
    private struct Settled {
        /// Supply rails and the share of each. What is left over is ground's share.
        var weights: [(rail: String, weight: Double)] = []
        /// Resistors that lead straight to a rail or to ground ("").
        var pulls: [(ref: String, to: String)] = []
        /// Resistors on the way to other nets that settle with this one.
        var series: [String] = []
        /// Parts that could drive one of those nets and so override the resistors.
        var drivers: [String] = []
        /// Whether one of them is a true output, which makes the resistors meaningless.
        var hard = false
    }

    static func plan(components: [Component], bare: [Component] = []) -> TestPlan {
        var sites: [String: [Site]] = [:]
        for (parts, isBare) in [(components, false), (bare, true)] {
            for part in parts {
                for pad in part.pads where !pad.net.isEmpty {
                    sites[pad.net, default: []].append(Site(part: part, pad: pad, bare: isBare))
                }
            }
        }
        let nets = Set(components.flatMap { $0.pads.map(\.net) }).subtracting([""])
        func size(_ net: String) -> Int { sites[net]?.count ?? 0 }

        // Ground: the biggest net with a ground name. Other ground nets are never treated as supplies.
        var grounds = nets.filter { isGroundName(shortName($0)) }
        if grounds.isEmpty { grounds = nets.filter { shortName($0).uppercased().hasPrefix("VSS") } }
        guard let ground = grounds.max(by: { (size($0), $1) < (size($1), $0) }) else {
            return TestPlan(note: "No ground net (such as GND) was found on this board, so there is nothing to measure against.")
        }

        // Parts that pass a supply straight through: ferrites, inductors, fuses, links and small resistors.
        var links: [(a: String, b: String, ref: String)] = []
        for part in components {
            var pair: (String, String)?
            if let jumper = part.jumper {
                if (Marking.ohms(part.value) ?? 0) <= 10 { pair = (jumper.a.net, jumper.b.net) }
            } else {
                var names: [String] = []
                for pad in part.pads where !names.contains(pad.name) { names.append(pad.name) }
                let passes: Bool
                switch part.prefix {
                case "FB", "L", "F", "JP", "SB", "NT": passes = true
                case "R": passes = (Marking.ohms(part.value) ?? .infinity) <= 10
                default: passes = false
                }
                if passes, names.count == 2,
                   let a = part.pads.first(where: { $0.name == names[0] }), let b = part.pads.first(where: { $0.name == names[1] }) {
                    pair = (a.net, b.net)
                }
            }
            if let pair, !pair.0.isEmpty, !pair.1.isEmpty, pair.0 != pair.1,
               !grounds.contains(pair.0), !grounds.contains(pair.1) {
                links.append((pair.0, pair.1, part.ref))
            }
        }
        // Solder jumpers that leave the factory already bridged pass the supply through as well.
        for part in bare where ["JP", "SB"].contains(part.prefix) {
            let footprint = part.footprint.lowercased()
            guard let marker = footprint.range(of: "bridged") else { continue }
            var names: [String] = []
            for pad in part.pads where !names.contains(pad.name) { names.append(pad.name) }
            // "Bridged12" names the joined pads; a two-pad jumper has only the one pair.
            let tail = footprint[marker.upperBound...].replacingOccurrences(of: "2bar", with: "")
            let digits = tail.prefix { $0.isNumber }.map(String.init)
            let joinedPads = digits.count >= 2 ? digits : names.count == 2 ? names : []
            for (first, second) in zip(joinedPads, joinedPads.dropFirst()) {
                guard let a = part.pads.first(where: { $0.name == first })?.net, let b = part.pads.first(where: { $0.name == second })?.net,
                      !a.isEmpty, !b.isEmpty, a != b, !grounds.contains(a), !grounds.contains(b) else { continue }
                links.append((a, b, part.ref))
            }
        }
        links.sort { $0.ref.compare($1.ref, options: .numeric) == .orderedAscending }
        let ordered = components.sorted { $0.ref.compare($1.ref, options: .numeric) == .orderedAscending }
        var byRef: [String: Component] = [:]
        for part in components { byRef[part.ref] = part }

        // Supply rails: named nets that look like a supply or feed power pins.
        var rails = nets.filter { net in
            guard !grounds.contains(net), !isAutoName(net) else { return false }
            return isSupplyName(shortName(net))
                || sites[net]!.contains { !$0.bare && ($0.pad.pinType == "power_in" || $0.pad.pinType == "power_out") }
        }

        // Rails nobody named get a name here: "Battery", "U5 OUT".
        var alias: [String: String] = [:]
        var entries: [String: String] = [:]

        // Batteries. A chip's BAT pin says there is one; the connector it plugs into is the place to measure it.
        var batteries: [String: Component] = [:]
        for part in ordered where part.pads.count >= 3 && !isConnector(part) {
            for pad in part.pads where isBatteryPin(pad.function) && !pad.net.isEmpty && !grounds.contains(pad.net) {
                var seen: Set<String> = [pad.net]
                var queue = [pad.net]
                var chosen: String?
                var connector: String?
                while chosen == nil, !queue.isEmpty {
                    let here = queue.removeFirst()
                    if rails.contains(here) {
                        chosen = here
                    } else if let site = (sites[here] ?? []).first(where: { !$0.bare && isConnector($0.part) && $0.part.prefix != "TP" }) {
                        chosen = here
                        connector = site.part.ref
                    } else {
                        for link in links where link.a == here || link.b == here {
                            let other = link.a == here ? link.b : link.a
                            if seen.count < 5, seen.insert(other).inserted { queue.append(other) }
                        }
                    }
                }
                let rail = chosen ?? pad.net
                if !rails.contains(rail) {
                    rails.insert(rail)
                    alias[rail] = alias.values.contains("Battery") ? "Battery (\(connector ?? part.ref))" : "Battery"
                    if let connector { entries[rail] = connector }
                }
                if batteries[rail] == nil { batteries[rail] = part }
            }
        }

        /// Rails that `net` reaches through series parts without crossing another rail, and the parts on the way.
        func reach(from net: String) -> [(rail: String, via: [String])] {
            var found: [(String, [String])] = []
            var visited: Set<String> = [net]
            var queue: [(net: String, via: [String])] = [(net, [])]
            while !queue.isEmpty {
                let here = queue.removeFirst()
                for link in links where link.a == here.net || link.b == here.net {
                    let other = link.a == here.net ? link.b : link.a
                    guard visited.insert(other).inserted else { continue }
                    let via = here.via + [link.ref]
                    if rails.contains(other) {
                        found.append((other, via))
                    } else if via.count < 4 {
                        queue.append((other, via))
                    }
                }
            }
            return found
        }

        // Regulators: a part with a pin named like an output, fed from a rail on a pin named like an input.
        var makers: [String: (part: Component, inputs: [String])] = [:]
        for _ in 0..<3 {
            let before = (rails.count, makers.count)
            for part in ordered where part.pads.count >= 3 {
                let outputs = part.pads.filter { isOutputPin($0.function) && !$0.net.isEmpty && !grounds.contains($0.net) }
                guard !outputs.isEmpty else { continue }
                var inputs: [String] = []
                for pad in part.pads where (isInputPin(pad.function) || isBatteryPin(pad.function))
                    && !pad.net.isEmpty && !grounds.contains(pad.net) {
                    let found = rails.contains(pad.net) ? [pad.net] : reach(from: pad.net).map(\.rail)
                    for rail in found where !inputs.contains(rail) { inputs.append(rail) }
                }
                guard !inputs.isEmpty else { continue }
                for pad in outputs {
                    var rail: String? = rails.contains(pad.net) ? pad.net : nil
                    if rail == nil, !isAutoName(pad.net) {
                        rails.insert(pad.net)
                        rail = pad.net
                    }
                    if rail == nil { rail = reach(from: pad.net).first?.rail }
                    // An output nobody named is still a rail, as long as it goes somewhere.
                    if rail == nil, Set((sites[pad.net] ?? []).map(\.part.ref)).count > 1 {
                        rails.insert(pad.net)
                        alias[pad.net] = "\(part.ref) \(pretty(pad.function))"
                        rail = pad.net
                    }
                    guard let rail, !inputs.contains(rail), makers[rail] == nil else { continue }
                    makers[rail] = (part, inputs)
                }
            }
            if (rails.count, makers.count) == before { break }
        }
        guard !rails.isEmpty else {
            return TestPlan(ground: ground, note: "No supply rails were recognised on this board. Rails are found by net name "
                            + "(such as +3V3, VCC or VBUS) and by power pins in the schematic.")
        }

        // Two rails with the same short name in different sheets keep their full names.
        var shortCount: [String: Int] = [:]
        for rail in rails { shortCount[shortName(rail), default: 0] += 1 }
        func display(_ rail: String) -> String {
            if let name = alias[rail] { return name }
            return shortCount[shortName(rail)] == 1 ? shortName(rail) : String(rail.drop { $0 == "/" })
        }
        func byName(_ a: String, _ b: String) -> Bool {
            let order = display(a).compare(display(b), options: [.numeric, .caseInsensitive])
            return order != .orderedSame ? order == .orderedAscending : a < b
        }
        let sortedRails = rails.sorted(by: byName)

        // Connectors a rail comes in on, when nothing on the board makes it. A plain header could just as well
        // be an output, so the rail or the connector has to say it is a supply input.
        for rail in sortedRails where makers[rail] == nil && entries[rail] == nil {
            let railIsInput = matches(shortName(rail).uppercased(), "VBUS|BAT|VIN|DC_?IN|PWR_?IN")
            entries[rail] = sites[rail]!.filter { site in
                guard !site.bare, isConnector(site.part) else { return false }
                let text = (site.part.value + " " + site.part.footprint).uppercased()
                return railIsInput || site.part.prefix.hasPrefix("B") || matches(site.pad.function, "^(VBUS|VIN|VBAT)")
                    || matches(text, "USB|BARREL|JACK|BATT")
            }.map(\.part.ref).min { $0.compare($1, options: .numeric) == .orderedAscending }
        }

        // What the names say about voltage.
        var nominal: [String: (volts: Double, source: String)] = [:]
        for rail in sortedRails {
            if let volts = voltage(inName: shortName(rail)) {
                nominal[rail] = (volts, "From the net name.")
            } else if shortName(rail).uppercased().contains("VBUS") {
                nominal[rail] = (5, "VBUS is the 5 V supply from USB.")
            }
        }
        for (rail, maker) in makers where nominal[rail] == nil {
            let outputs = makers.filter { $0.value.part.ref == maker.part.ref }.count
            if outputs == 1, let volts = voltage(inPartNumber: maker.part.value) {
                nominal[rail] = (volts, "From the regulator's part number, \(maker.part.value).")
            } else if outputs == 1, let volts = fixedOutput(maker.part.value) {
                nominal[rail] = (volts, "\(maker.part.value) has a fixed \(String(format: "%g", volts)) V output.")
            }
        }
        var spreads: [String: TestCheck.Spread] = [:]
        for rail in sortedRails where nominal[rail] == nil {
            if let chip = batteries[rail], isLithiumChip(chip.value) {
                nominal[rail] = (3.7, "A single lithium cell reads 3.0 V when empty and 4.2 V when full.")
                spreads[rail] = TestCheck.Spread(below: 0.7, above: 0.6)
            }
        }

        // Rails joined through series parts sit at the same DC voltage. One of each set is its base.
        var joined: [String: [(rail: String, via: [String])]] = [:]
        for rail in sortedRails { joined[rail] = reach(from: rail) }
        var baseOf: [String: String] = [:]
        var members: [String: [String]] = [:]
        for rail in sortedRails where baseOf[rail] == nil {
            var set: [String] = [rail]
            var index = 0
            while index < set.count {
                for next in joined[set[index]] ?? [] where !set.contains(next.rail) { set.append(next.rail) }
                index += 1
            }
            func rank(_ r: String) -> Int {
                makers[r] != nil ? 0 : entries[r] != nil ? 1 : nominal[r] != nil ? 2 : 3
            }
            let base = set.min { (rank($0), display($0), $0) < (rank($1), display($1), $1) }!
            for member in set { baseOf[member] = base }
            members[base] = set.sorted(by: byName)
        }
        func via(_ rail: String) -> [String] {
            guard let base = baseOf[rail], base != rail else { return [] }
            return joined[base]?.first { $0.rail == rail }?.via ?? joined[rail]?.first { $0.rail == base }?.via.reversed() ?? []
        }
        var borrowed: [String: String] = [:]
        for rail in sortedRails where nominal[rail] == nil {
            guard let base = baseOf[rail], let set = members[base] else { continue }
            if let known = ([base] + set).first(where: { nominal[$0] != nil && $0 != rail }), let value = nominal[known] {
                let through = via(rail)
                nominal[rail] = (value.volts, "Same as \(display(known))"
                                 + (known == base && !through.isEmpty ? ", through \(through.joined(separator: " and "))." : "."))
                borrowed[rail] = known
            }
        }

        // Order: follow the power from where it comes in.
        var depths: [String: Double] = [:]
        func depth(_ rail: String, _ stack: Set<String> = []) -> Double {
            if let known = depths[rail] { return known }
            guard !stack.contains(rail) else { return 0 }
            var value = 0.0
            if let maker = makers[rail] {
                value = (maker.inputs.map { depth($0, stack.union([rail])) }.max() ?? -1) + 1
            } else if let base = baseOf[rail], base != rail {
                value = depth(base, stack.union([rail])) + 0.5
            }
            depths[rail] = value
            return value
        }
        func block(_ rail: String) -> String {
            let base = baseOf[rail] ?? rail
            if let maker = makers[base] ?? makers[rail] { return "\(maker.part.ref) · \(maker.part.value)" }
            if let entry = entries[base] ?? entries[rail] { return "Power input · \(entry)" }
            return "Other supply rails"
        }
        var blockDepth: [String: Double] = [:]
        for rail in sortedRails {
            let name = block(rail)
            blockDepth[name] = min(blockDepth[name] ?? .infinity, name == "Other supply rails" ? 1000 : depth(rail))
        }
        let railBlocks = Set(blockDepth.keys)

        // The other points that hold a steady voltage. First, what each net carries at DC.
        var loads: [String: Load] = [:]
        var edges: [String: [Edge]] = [:]
        var groundTies: [String: String] = [:]
        func join(_ a: String, _ b: String, _ ohms: Double, _ ref: String) {
            edges[a, default: []].append(Edge(other: b, ohms: ohms, ref: ref))
            edges[b, default: []].append(Edge(other: a, ohms: ohms, ref: ref))
        }
        for link in links { join(link.a, link.b, 0.01, link.ref) }
        for part in ordered {
            var unique: [Pad] = []
            for pad in part.pads where !pad.net.isEmpty && !unique.contains(where: { $0.name == pad.name }) { unique.append(pad) }
            let padNames = Set(part.pads.map(\.name)).count
            switch part.prefix {
            case "C":
                for pad in unique { loads[pad.net, default: Load()].capacitors.append(Site(part: part, pad: pad, bare: false)) }
            case "R", "RN":
                let pairs = resistorPairs(part)
                let ohms = Marking.ohms(part.value)
                if (pairs.isEmpty && part.jumper == nil) || ohms == nil {
                    for pad in unique { loads[pad.net, default: Load()].unknown = true }
                }
                guard let ohms else { continue }
                for (a, b) in pairs where !a.net.isEmpty && !b.net.isEmpty && a.net != b.net {
                    let aGround = grounds.contains(a.net), bGround = grounds.contains(b.net)
                    if ohms > 10 {
                        if !(aGround && bGround) { join(a.net, b.net, ohms, part.ref) }
                    } else if aGround != bGround {
                        groundTies[aGround ? b.net : a.net] = part.ref
                    }
                }
            case "JP", "SB", "NT":
                if unique.count == 2, grounds.contains(unique[0].net) != grounds.contains(unique[1].net) {
                    groundTies[grounds.contains(unique[0].net) ? unique[1].net : unique[0].net] = part.ref
                }
            case "FB", "L", "F", "SW", "S", "BTN", "KEY", "TP", "H", "MH", "FID":
                break
            case "D", "LED":
                if !isClamp(part) {
                    for pad in unique { loads[pad.net, default: Load()].diodes.append(Site(part: part, pad: pad, bare: false)) }
                }
            default:
                if isConnector(part) {
                    for pad in unique { loads[pad.net, default: Load()].external.append(part.ref) }
                } else if padNames > 2 {
                    for pad in unique { loads[pad.net, default: Load()].pins.append(Site(part: part, pad: pad, bare: false)) }
                } else {
                    for pad in unique { loads[pad.net, default: Load()].unknown = true }
                }
            }
        }

        /// Pins that only listen, whatever their symbol says.
        func listens(_ site: Site) -> Bool {
            gate(site.pad.function) != nil || isSensePin(site.pad.function)
        }
        func drives(_ site: Site) -> Bool {
            !listens(site) && !["input", "power_in", "no_connect"].contains(site.pad.pinType)
        }
        func drivesHard(_ site: Site) -> Bool {
            if listens(site) { return false }
            if isReferencePin(site.pad.function) || isOutputPin(site.pad.function) { return true }
            if ["output", "power_out", "tri_state", "open_collector", "open_emitter"].contains(site.pad.pinType) { return true }
            return ["Q", "T", "M"].contains(site.part.prefix) && site.pad.pinType != "input"
        }

        /// Where the resistors leave a net, if they decide it: nodal analysis over the nets they join.
        func settle(_ net: String) -> Settled? {
            var group = [net]
            var boundary: [String] = []
            var result = Settled()
            var index = 0
            while index < group.count {
                let here = group[index]
                index += 1
                let load = loads[here] ?? Load()
                if load.unknown || !load.diodes.isEmpty { return nil }
                for site in load.pins {
                    if drives(site), !result.drivers.contains(site.part.ref) { result.drivers.append(site.part.ref) }
                    if drivesHard(site) { result.hard = true }
                }
                for ref in load.external where !result.drivers.contains(ref) { result.drivers.append(ref) }
                for edge in edges[here] ?? [] {
                    let other = grounds.contains(edge.other) ? "" : edge.other
                    if other.isEmpty || rails.contains(other) {
                        if !boundary.contains(other) { boundary.append(other) }
                        if !result.pulls.contains(where: { $0.ref == edge.ref }) { result.pulls.append((edge.ref, other)) }
                    } else {
                        if !group.contains(other) { group.append(other) }
                        if !result.series.contains(edge.ref) { result.series.append(edge.ref) }
                    }
                }
                if let tie = groundTies[here] {
                    if !boundary.contains("") { boundary.append("") }
                    result.pulls.append((tie, ""))
                }
                if group.count > 8 { return nil }
            }
            guard !boundary.isEmpty else { return nil }

            // One row per net of the group: its conductances, then what it sees of each boundary net.
            let n = group.count, m = boundary.count
            var g = [[Double]](repeating: [Double](repeating: 0, count: n + m), count: n)
            for (i, here) in group.enumerated() {
                for edge in edges[here] ?? [] {
                    let s = 1 / edge.ohms
                    let other = grounds.contains(edge.other) ? "" : edge.other
                    g[i][i] += s
                    if let k = group.firstIndex(of: other) {
                        g[i][k] -= s
                    } else if let j = boundary.firstIndex(of: other) {
                        g[i][n + j] += s
                    }
                }
                if groundTies[here] != nil, let j = boundary.firstIndex(of: "") {
                    g[i][i] += 100
                    g[i][n + j] += 100
                }
            }
            for column in 0..<n {
                var pivot = column
                for row in column..<n where abs(g[row][column]) > abs(g[pivot][column]) { pivot = row }
                guard abs(g[pivot][column]) > 1e-15 else { return nil }
                g.swapAt(column, pivot)
                let divisor = g[column][column]
                for k in column..<(n + m) { g[column][k] /= divisor }
                for row in 0..<n where row != column {
                    let factor = g[row][column]
                    guard factor != 0 else { continue }
                    for k in column..<(n + m) { g[row][k] -= factor * g[column][k] }
                }
            }
            for (j, rail) in boundary.enumerated() where !rail.isEmpty && abs(g[0][n + j]) > 1e-4 {
                result.weights.append((rail, g[0][n + j]))
            }
            return result
        }

        var nodes: [Node] = []
        var taken = Set<String>()
        func isOpen(_ net: String) -> Bool {
            !net.isEmpty && !rails.contains(net) && !grounds.contains(net) && !taken.contains(net)
        }
        func named(_ refs: [String]) -> String {
            list(refs.map { ref in byRef[ref].map { "\(ref) (\($0.value))" } ?? ref })
        }
        func refs(_ sites: [Site]) -> [String] {
            var found: [String] = []
            for site in sites where !found.contains(site.part.ref) { found.append(site.part.ref) }
            return found
        }
        /// "On U6 pin 36 and U7 pin 36."
        func place(_ sites: [Site]) -> String {
            var spots = sites.prefix(3).map { "\($0.part.ref) pin \($0.pad.name)" }
            if sites.count > 3 { spots.append("\(sites.count - 3) more") }
            return "On \(list(spots))."
        }

        // A clock oscillator: a meter set to DC reads the average of its square wave.
        for part in ordered where ["Y", "X", "OSC"].contains(part.prefix) && Set(part.pads.map(\.name)).count > 2 {
            guard let out = part.pads.first(where: { ["OUT", "OUTPUT", "CLK", "CLKOUT", "FOUT"].contains($0.function) && isOpen($0.net) }),
                  let supply = part.pads.first(where: { rails.contains($0.net) && (isSupplyName($0.function) || $0.pinType == "power_in") })
            else { continue }
            taken.insert(out.net)
            let rail = supply.net
            var node = Node(net: out.net, owner: part,
                            title: isAutoName(out.net) ? "\(part.ref) \(pretty(out.function))" : pretty(shortName(out.net)), phase: 5)
            node.terms = [TestCheck.Term(net: rail, weight: 0.5)]
            node.nominal = nominal[rail].map { round3($0.volts / 2) }
            node.nominalSource = "Half of \(display(rail)): a meter set to DC averages the clock's square wave."
            node.spread = TestCheck.Spread(below: 0.4, above: 0.4, isFraction: true)
            node.notes = ["The clock from \(part.ref) (\(part.value)). While it runs, a meter set to DC reads about half its supply."]
            node.hints = ["0 V or the full supply means the oscillator has stopped.",
                          "Check \(part.ref): right way round, every pad soldered, and \(display(rail)) reaching it."]
            nodes.append(node)
        }

        for net in nets.sorted() where isOpen(net) && !shortName(net).hasPrefix("unconnected-(") {
            guard let load = loads[net], !load.pins.isEmpty else { continue }
            let pins = load.pins.sorted {
                let order = $0.part.ref.compare($1.part.ref, options: .numeric)
                return order != .orderedSame ? order == .orderedAscending
                    : $0.pad.name.compare($1.pad.name, options: .numeric) == .orderedAscending
            }
            let gatePins = pins.filter { gate($0.pad.function) != nil }
            let sensePins = pins.filter { isSensePin($0.pad.function) }
            let refPins = pins.filter { isReferencePin($0.pad.function) }
            let supplyPins = pins.filter { site in
                let function = site.pad.function
                if gate(function) != nil || isSensePin(function) || isReferencePin(function) { return false }
                return isInputPin(function) || isSupplyName(function) || site.pad.pinType == "power_in"
            }
            let interest = supplyPins + gatePins + refPins + sensePins
            let resistors = edges[net] ?? []
            func title(_ owner: Component) -> String {
                guard isAutoName(net) else { return pretty(shortName(net)) }
                var names: [String] = []
                for site in pins where site.part.ref == owner.ref {
                    let name = pretty(site.pad.function)
                    if !name.isEmpty, !names.contains(name) { names.append(name) }
                }
                return names.isEmpty ? owner.ref : "\(owner.ref) \(names.joined(separator: " / "))"
            }
            /// What the level means for the chips behind an enable or reset pin.
            func meaning(high: Bool?) -> [String] {
                guard let high, let first = gatePins.first, let gate = gate(first.pad.function) else { return [] }
                let chips = list(refs(gatePins))
                if gate.enables {
                    return [high != gate.activeLow ? "This level switches \(chips) on." : "This level keeps \(chips) switched off."]
                }
                guard gate.activeLow else { return [] }
                return [high ? "High lets \(chips) run. Low is \(gate.word)." : "Low holds \(chips) in \(gate.word)."]
            }

            // Joined to a rail through a series part: a chip's input behind its filter, a pin strapped to a rail.
            if let subject = interest.first, let found = reach(from: net).first {
                var phase = !supplyPins.isEmpty ? 0 : !gatePins.isEmpty ? 1 : !refPins.isEmpty ? 4 : 3
                if isOutputPin(subject.pad.function) { phase = 2 }
                var node = Node(net: net, owner: subject.part, title: title(subject.part), phase: phase)
                node.follows = found.rail
                node.via = found.via
                node.terms = [TestCheck.Term(net: found.rail, weight: 1)]
                node.nominal = nominal[found.rail]?.volts
                node.spread = spreads[found.rail]
                node.nominalSource = "Same as \(display(found.rail)), through \(list(found.via))."
                node.notes = [place(interest)] + meaning(high: node.nominal.map { $0 > 0.9 } ?? true)
                nodes.append(node)
                continue
            }

            // An enable or reset pin strapped to ground.
            if let subject = gatePins.first, let tie = groundTies[net], resistors.isEmpty {
                var node = Node(net: net, owner: subject.part, title: title(subject.part), phase: 1)
                node.nominal = 0
                node.nominalSource = "Tied to ground through \(tie)."
                node.notes = [place(gatePins)] + meaning(high: false)
                node.hints = ["Check \(named([tie])) is fitted in the position the design asks for."]
                nodes.append(node)
                continue
            }

            // A supply pin fed through a diode: the rail less the diode's drop.
            if let subject = supplyPins.first, resistors.isEmpty, !load.unknown, !load.diodes.isEmpty {
                var feeds: [(diode: Component, rail: String)] = []
                var clean = true
                for site in load.diodes {
                    let diode = site.part
                    guard Set(diode.pads.map(\.name)).count == 2, let cathode = cathodePad(diode), site.pad.name == cathode,
                          let anode = diode.pads.first(where: { $0.name != cathode }),
                          let source = rails.contains(anode.net) ? anode.net : reach(from: anode.net).first?.rail else {
                        clean = false
                        break
                    }
                    feeds.append((diode, source))
                }
                if clean, let feed = feeds.first(where: { nominal[$0.rail] != nil }) ?? feeds.first {
                    let schottky = isSchottky(feed.diode)
                    let drop = schottky ? 0.3 : 0.7
                    var node = Node(net: net, owner: subject.part, title: title(subject.part), phase: 0)
                    node.terms = [TestCheck.Term(net: feed.rail, weight: 1)]
                    node.offset = -drop
                    node.nominal = nominal[feed.rail].map { round3($0.volts - drop) }
                    node.spread = TestCheck.Spread(below: 0.3, above: schottky ? 0.2 : 0.3)
                    node.nominalSource = "\(display(feed.rail)) less the drop across \(feed.diode.ref)."
                    node.notes = [place(supplyPins),
                                  "Fed from \(display(feed.rail)) through \(feed.diode.ref). A \(schottky ? "Schottky" : "silicon") diode drops about \(drop) V.",
                                  "\(feed.diode.ref) only lets power through one way, so nothing on this side can feed back into \(display(feed.rail))."]
                    for other in feeds where other.diode.ref != feed.diode.ref {
                        node.notes.append("Also fed from \(display(other.rail)) through \(other.diode.ref). It reads the higher of the two.")
                    }
                    node.hints = ["Check \(feed.diode.ref): fitted the right way round, with its band (the cathode) towards this point.",
                                  "The same reading as \(display(feed.rail)) means \(feed.diode.ref) is bridged. 0 V means it is open or reversed."]
                    nodes.append(node)
                    continue
                }
            }

            // Set by resistors: a pull-up or pull-down on an enable or reset pin, or a divider.
            if let subject = interest.first ?? pins.first, let settled = settle(net) {
                let total = settled.weights.reduce(0) { $0 + $1.weight }
                let isDivider = settled.weights.count >= 2 || (settled.weights.count == 1 && total > 0.02 && total < 0.98)
                if !gatePins.isEmpty || (isDivider && !settled.hard) {
                    let owner = (gatePins.first ?? subject).part
                    var node = Node(net: net, owner: owner, title: title(owner), phase: gatePins.isEmpty ? 3 : 1)
                    node.terms = settled.weights.map { TestCheck.Term(net: $0.rail, weight: $0.weight) }
                    var sum = 0.0
                    var known = true
                    for share in settled.weights {
                        if let volts = nominal[share.rail]?.volts { sum += share.weight * volts } else { known = false }
                    }
                    node.nominal = known ? round3(sum) : nil
                    let pulls = settled.pulls.map(\.ref)
                    let from = list(settled.weights.map { display($0.rail) })
                    if settled.weights.isEmpty {
                        node.nominalSource = "Held at ground through \(named(pulls))."
                    } else if !isDivider {
                        node.nominalSource = "Held at \(from) through \(named(settled.pulls.filter { !$0.to.isEmpty }.map(\.ref)))."
                    } else {
                        node.nominalSource = "Divided from \(from) by \(named(pulls))."
                    }
                    let level: Bool? = node.nominal.map { $0 > 0.9 } ?? (total > 0.6 ? true : total < 0.1 ? false : nil)
                    node.notes = [place(interest.isEmpty ? pins : interest)] + meaning(high: level)
                    node.hints = ["Check \(named(pulls)): fitted, and the right value."]
                    let others = settled.drivers.filter { $0 != owner.ref || !gatePins.isEmpty }
                    if !others.isEmpty {
                        let through = settled.series.isEmpty ? "" : " through \(list(settled.series))"
                        node.notes.append("\(list(others)) can also drive this line\(through).")
                        node.hints.append("A different reading can be \(list(others)) driving the line. That is the firmware or what is plugged in, not the soldering.")
                    }
                    nodes.append(node)
                    continue
                }
            }

            // A pin where a chip brings out its own reference or internal supply for a capacitor.
            if let subject = refPins.first, resistors.isEmpty, groundTies[net] == nil, load.diodes.isEmpty, load.external.isEmpty, !load.unknown {
                let owner = subject.part
                // A capacitor between two pins of the same chip is being switched, not smoothed.
                let flying = !load.capacitors.isEmpty && load.capacitors.allSatisfy { site in
                    guard let far = site.part.pads.first(where: { $0.name != site.pad.name })?.net,
                          !far.isEmpty, !rails.contains(far), !grounds.contains(far) else { return false }
                    return (loads[far]?.pins ?? []).contains { $0.part.ref == owner.ref } && (edges[far] ?? []).isEmpty
                }
                if !flying, !load.capacitors.isEmpty || refPins.count > 1 {
                    var node = Node(net: net, owner: owner, title: title(owner), phase: 4)
                    let chips = refs(refPins)
                    if !isAutoName(net), let volts = voltage(inName: shortName(net)) {
                        node.nominal = volts
                        node.nominalSource = "From the net name."
                    } else {
                        node.unknownNote = "\(list(chips)) \(chips.count == 1 ? "makes" : "make") this voltage internally, so the board does not say "
                            + "what it should be. Look up pin \(pretty(subject.pad.function)) in the \(owner.value) datasheet and type the value under Expected."
                        node.life = .anySign
                        node.alike = "\(owner.value) \(subject.pad.function)"
                    }
                    let capacitors = refs(load.capacitors)
                    node.notes = [place(refPins)] + (capacitors.isEmpty ? [] : ["Smoothed by \(named(Array(capacitors.prefix(3))))."])
                    // A capacitor that returns to a rail hints that the datasheet measures from that rail, not from ground.
                    var returns: [String] = []
                    for site in load.capacitors {
                        guard let far = site.part.pads.first(where: { $0.name != site.pad.name })?.net, !far.isEmpty else { continue }
                        let rail = grounds.contains(far) ? "" : rails.contains(far) ? far : reach(from: far).first?.rail ?? "?"
                        if !returns.contains(rail) { returns.append(rail) }
                    }
                    if node.nominal == nil, returns.count == 1, let rail = returns.first, !rail.isEmpty, rail != "?" {
                        let volts = nominal[rail].map { " (\(TestCheck.format($0.volts)))" } ?? ""
                        node.notes.append("Its capacitor returns to \(display(rail)), not to ground. If the datasheet gives this voltage "
                                          + "relative to \(display(rail)), add the voltage of \(display(rail))\(volts) to get what the meter reads.")
                    }
                    node.hints = ["0 V means this part of \(list(chips)) is not running, or its firmware has not switched it on."]
                    if !capacitors.isEmpty {
                        node.hints.append("Check \(list(Array(capacitors.prefix(3)))): fitted, and not bridged to the next pad.")
                    }
                    nodes.append(node)
                    continue
                }
            }

            // An enable or reset pin that another chip or a connector drives.
            if let subject = gatePins.first(where: { !$0.pad.function.contains("/") }), !load.unknown {
                var others = refs(load.pins.filter { drives($0) })
                for ref in load.external where !others.contains(ref) { others.append(ref) }
                guard !others.isEmpty else { continue }
                var node = Node(net: net, owner: subject.part, title: title(subject.part), phase: 1)
                node.unknownNote = "\(list(others)) \(others.count == 1 ? "drives" : "drive") this pin, so its level depends on the firmware "
                    + "or on what is plugged in. Type the level it should have under Expected."
                node.notes = [place(gatePins)]
                nodes.append(node)
            }
        }

        // A chip that makes no rail gets its own block, after everything it depends on.
        func nodeBlock(_ node: Node) -> String { "\(node.owner.ref) · \(node.owner.value)" }
        for node in nodes where !railBlocks.contains(nodeBlock(node)) {
            var sources = node.terms.map(\.net).filter { rails.contains($0) }
            for pad in node.owner.pads where rails.contains(pad.net) {
                if pad.pinType == "power_in" || isSupplyName(pad.function) || isInputPin(pad.function) { sources.append(pad.net) }
            }
            let value = (sources.map { depth($0) }.max() ?? -1) + 1
            blockDepth[nodeBlock(node)] = max(blockDepth[nodeBlock(node)] ?? 0, value)
        }

        struct Item {
            let net: String
            let block: String
            let phase: Int
            let depth: Double
            let name: String
            let node: Int?
        }
        var items: [Item] = []
        for rail in sortedRails {
            items.append(Item(net: rail, block: block(rail), phase: 2, depth: depth(rail), name: display(rail), node: nil))
        }
        for (index, node) in nodes.enumerated() {
            items.append(Item(net: node.net, block: nodeBlock(node), phase: node.phase, depth: 0, name: node.title, node: index))
        }
        items.sort { a, b in
            let depthA = blockDepth[a.block] ?? 0, depthB = blockDepth[b.block] ?? 0
            if depthA != depthB { return depthA < depthB }
            if a.block != b.block { return a.block.compare(b.block, options: .numeric) == .orderedAscending }
            if a.phase != b.phase { return a.phase < b.phase }
            if a.depth != b.depth { return a.depth < b.depth }
            let order = a.name.compare(b.name, options: [.numeric, .caseInsensitive])
            return order != .orderedSame ? order == .orderedAscending : a.net < b.net
        }
        let inOrder = items.filter { $0.node == nil }.map(\.net)

        // Where to put the probes.
        func point(_ site: Site) -> ProbePoint {
            probePoint(part: site.part, pad: site.pad, bare: site.bare)
        }
        /// Easier to touch and harder to slip off scores higher: test points, then holes, then big pads, then IC pins.
        func score(_ site: Site) -> Double {
            let part = site.part
            var base: Double
            if site.bare, part.prefix == "TP" || part.footprint.lowercased().contains("testpoint") {
                base = 100
            } else if site.pad.isThrough {
                base = 80
            } else if Set(part.pads.map(\.name)).count <= 2 {
                base = 60
            } else if part.isIC {
                base = 20
            } else {
                base = 45
            }
            // Bare copper has no part body in the way.
            if site.bare { base += 8 }
            return base + min(2 * min(site.pad.halfWidth, site.pad.halfHeight), 2) * 10
        }
        func best(on net: String, near: (x: Double, y: Double)? = nil, bottom: Bool? = nil,
                  throughOnly: Bool = false) -> ProbePoint? {
            var candidates = sites[net] ?? []
            if let bottom { candidates = candidates.filter { $0.pad.isThrough || $0.part.isBottom == bottom } }
            if throughOnly { candidates = candidates.filter(\.pad.isThrough) }
            func total(_ site: Site) -> Double {
                guard let near else { return score(site) }
                let at = site.part.boardPoint(site.pad.x, site.pad.y)
                return score(site) - min(hypot(at.x - near.x, at.y - near.y), 40) * 0.2
            }
            // Ties go to the top side, then to the lower reference, so the choice never changes between runs.
            return candidates.max { a, b in
                let ta = total(a), tb = total(b)
                if ta != tb { return ta < tb }
                if a.part.isBottom != b.part.isBottom { return a.part.isBottom }
                let order = a.part.ref.compare(b.part.ref, options: .numeric)
                return order != .orderedSame ? order == .orderedDescending : a.pad.name > b.pad.name
            }.map(point)
        }
        var probes: [String: ProbePoint] = [:]
        for rail in inOrder {
            let maker = makers[rail]
            probes[rail] = best(on: rail, near: maker.map { ($0.part.x, $0.part.y) })
        }
        for node in nodes {
            probes[node.net] = best(on: node.net, near: (node.owner.x, node.owner.y))
        }

        // The black probe should stay in one place if it can. A surface pad is only reachable from its own
        // side, so when the red probe has to visit both sides, a plated hole is the better ground point.
        let surfaceSides = Set(probes.values.filter { !$0.isThrough }.map(\.isBottom))
        let throughGround = (sites[ground] ?? []).contains { $0.pad.isThrough }
            ? best(on: ground, bottom: nil, throughOnly: true) : nil
        let preferred = surfaceSides.count == 1 ? best(on: ground, bottom: surfaceSides.first!) : throughGround
        guard let mainGround = preferred ?? best(on: ground) else {
            return TestPlan(ground: ground, note: "The ground net \(ground) has no pad to put a probe on.")
        }
        func groundPoint(bottom: Bool) -> ProbePoint {
            if mainGround.isThrough || mainGround.isBottom == bottom { return mainGround }
            return best(on: ground, bottom: bottom) ?? mainGround
        }
        func sheet(_ part: Component?) -> String? {
            guard let text = part?.datasheet, text.lowercased().hasPrefix("http") else { return nil }
            return text
        }

        var checks: [TestCheck] = []

        // Power off: one short check for each set of rails joined at DC.
        for rail in inOrder where baseOf[rail] == rail {
            guard let probe = probes[rail] else { continue }
            let set = members[rail] ?? [rail]
            var check = TestCheck(
                id: "short|" + rail, kind: .short, net: rail, name: set.map(display).joined(separator: " / "),
                block: "Power off · check for shorts", probe: probe, ground: groundPoint(bottom: probe.isBottom),
                consumers: consumers(of: set, sites: sites, except: nil))
            if set.contains(where: { batteries[$0] != nil }) { check.notes = ["Unplug the battery for this check."] }
            check.covers = set
            checks.append(check)
        }

        // Power on: every rail's voltage, and the other steady points of each block.
        for item in items {
            guard let probe = probes[item.net] else { continue }
            if let index = item.node {
                let node = nodes[index]
                var check = TestCheck(
                    id: "volt|" + node.net, kind: .voltage, net: node.net, name: node.title, block: item.block,
                    probe: probe, ground: groundPoint(bottom: probe.isBottom),
                    nominal: node.nominal, nominalSource: node.nominalSource, follows: node.follows, via: node.via)
                check.terms = node.terms
                check.offset = node.offset
                check.spread = node.spread
                check.life = node.life
                check.notes = node.notes
                check.hints = node.hints
                check.unknownNote = node.unknownNote
                check.alike = node.alike
                check.datasheet = sheet(node.owner)
                check.covers = [node.net]
                checks.append(check)
                continue
            }
            let rail = item.net
            let maker = makers[rail]
            let base = baseOf[rail] ?? rail
            var check = TestCheck(
                id: "volt|" + rail, kind: .voltage, net: rail, name: display(rail), block: item.block,
                probe: probe, ground: groundPoint(bottom: probe.isBottom),
                nominal: nominal[rail]?.volts, nominalSource: nominal[rail]?.source,
                follows: base == rail ? nil : base, via: via(rail),
                source: maker.map { "\($0.part.ref) (\($0.part.value))" },
                inputs: (maker?.inputs ?? []).map(display),
                entry: base == rail ? entries[rail] : nil,
                consumers: consumers(of: [rail], sites: sites, except: maker?.part.ref))
            if let known = borrowed[rail] { check.terms = [TestCheck.Term(net: known, weight: 1)] }
            check.spread = spreads[rail]
            check.covers = [rail]
            check.datasheet = sheet(maker?.part)
            if let chip = batteries[rail] {
                check.notes = ["This is the battery's positive side. \(chip.ref) (\(chip.value)) runs from it."]
                check.hints = ["A reading below zero means the battery is connected backwards. Unplug it straight away.",
                               "0 V with a battery plugged in: the cell is flat, its protection has tripped, or the connector is not making contact."]
                check.life = .positive
                if check.nominal == nil { check.unknownNote = "Type the voltage of the battery this board uses under Expected." }
            }
            checks.append(check)
        }
        return TestPlan(checks: checks, ground: ground, note: nil)
    }

    /// One pad of a part as a place to put a probe. `bare` says nothing is soldered there.
    static func probePoint(part: Component, pad: Pad, bare: Bool) -> ProbePoint {
        let at = part.boardPoint(pad.x, pad.y)
        let distinctPads = Set(part.pads.map(\.name)).count
        var label = part.ref
        if !(bare && distinctPads == 1) {
            label += distinctPads > 2 ? " pin \(pad.name)" : " pad \(pad.name)"
            let function = pretty(pad.function)
            if !function.isEmpty, function != "~", function != pad.name, !function.hasPrefix("PIN") {
                label += " (\(function))"
            }
            if bare, !["JP", "SB", "H", "MH"].contains(part.prefix) { label += " (not fitted)" }
        }
        return ProbePoint(ref: part.ref, pad: pad.name, label: label, x: at.x, y: at.y,
                          radius: max(pad.halfWidth, pad.halfHeight), isBottom: part.isBottom,
                          isThrough: pad.isThrough, isBare: bare)
    }

    // MARK: Parts

    /// The two ends of each resistor in a part: one pair for a resistor or a link, several for an array.
    private static func resistorPairs(_ part: Component) -> [(Pad, Pad)] {
        if let jumper = part.jumper { return [(jumper.a, jumper.b)] }
        var unique: [Pad] = []
        for pad in part.pads where !unique.contains(where: { $0.name == pad.name }) { unique.append(pad) }
        if unique.count == 2 { return [(unique[0], unique[1])] }
        guard part.prefix == "RN" else { return [] }
        // KiCad names the ends of an array's resistors "R1.1" and "R1.2".
        var elements: [String: [Pad]] = [:]
        for pad in unique {
            guard let dot = pad.function.lastIndex(of: ".") else { return [] }
            elements[String(pad.function[..<dot]), default: []].append(pad)
        }
        guard elements.values.allSatisfy({ $0.count == 2 }) else { return [] }
        return elements.keys.sorted().map { (elements[$0]![0], elements[$0]![1]) }
    }

    /// A diode that only conducts to protect something: TVS, ESD and zener parts.
    private static func isClamp(_ part: Component) -> Bool {
        if Component.isBidirectionalTVS(part.value) { return true }
        let text = (part.value + " " + part.footprint).uppercased()
        return matches(text, #"TVS|ESD|SM[A-D]J[0-9]|SMF[0-9]|P[46]KE|USBLC|PRTR|SP05|ZENER|BZ[TXV][0-9]|MM[SB]Z|MM[35]Z"#)
    }

    private static func isSchottky(_ part: Component) -> Bool {
        let text = (part.value + " " + (part.partNumber ?? "")).uppercased()
        return matches(text, #"SCHOTTKY|(^|[^A-Z0-9])(SS[1-5][0-9]|B[0-9]{3,4}W|BAT[0-9]{2}|MBR[0-9SA]|PMEG|1N58[0-9]{2}|RB[0-9]{3}|NSR[0-9]|CUS[0-9]|STPS|SK[0-9]{2}|BAS[47]0|CDBU)"#)
    }

    /// The name of a two-pad diode's cathode pad.
    private static func cathodePad(_ part: Component) -> String? {
        if let pad = part.pads.first(where: { ["K", "CATHODE", "KATHODE", "CATH"].contains($0.function) }) { return pad.name }
        guard let polarity = part.polarity, polarity.kind == .diode || polarity.kind == .led else { return nil }
        return polarity.padName
    }

    /// Chips that charge, protect or gauge one lithium cell, so their battery reads 3.0 V to 4.2 V.
    static func isLithiumChip(_ value: String) -> Bool {
        matches(value.uppercased(), #"^(IP5[13][0-9]{2}|TP405[4-7]|TP5400|MCP7383[12]|MCP73871|BQ2407[0-9]|BQ2409[0-9]|BQ2104[0-9]|BQ2510[0-9]|BQ2589[0-9]|BQ256[01][0-9]|LTC4054|MAX155[15]|MAX1704[38]|DW01|FS312|CN306[0-9]|LP4054|AXP[0-9]{3,4}|NPM1[13]00)"#)
    }

    /// The output of a power chip that only comes in one voltage and does not say so in its name.
    static func fixedOutput(_ value: String) -> Double? {
        matches(value.uppercased(), #"^IP530[356]"#) ? 5 : nil
    }

    /// ICs that take their supply from any of `rails`.
    private static func consumers(of rails: [String], sites: [String: [Site]], except: String?) -> [String] {
        var refs = Set<String>()
        for rail in rails {
            for site in sites[rail] ?? []
            where !site.bare && site.part.ref != except && site.part.pads.count > 2 && !isConnector(site.part) {
                if site.pad.pinType == "power_in" || isSupplyName(site.pad.function) || isInputPin(site.pad.function) {
                    refs.insert(site.part.ref)
                }
            }
        }
        return refs.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    // MARK: Reading names

    /// A net name without the sheet path KiCad puts in front of it.
    static func shortName(_ net: String) -> String {
        net.split(separator: "/").last.map(String.init) ?? net
    }

    /// Names KiCad invents for nets nobody named.
    static func isAutoName(_ net: String) -> Bool {
        let name = shortName(net)
        return name.hasPrefix("Net-(") || name.hasPrefix("unconnected-(") || name.hasPrefix("N$")
    }

    static func isGroundName(_ name: String) -> Bool {
        name.uppercased().range(of: #"^([ADPS]?GND[A-Z0-9_]*|0V|EARTH|GROUND)$"#, options: .regularExpression) != nil
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Whether a net or pin name reads as a supply: it states a voltage, or is one of the usual supply names.
    static func isSupplyName(_ name: String) -> Bool {
        let upper = name.uppercased()
        let tokens = upper.split { !($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }.map(String.init)
        // "3V3_EN" and "VBAT_SENSE" are signals about a supply, not the supply.
        let signals: Set<String> = ["EN", "PG", "PGOOD", "SENSE", "SNS", "FB", "ADC", "MON", "DET", "OK", "SEL", "CTRL",
                                    "DIV", "MEAS", "FAULT", "INT", "ALERT", "STAT", "CHG"]
        if tokens.isEmpty || tokens.contains(where: signals.contains) { return false }
        if voltage(inName: name) != nil { return true }
        // "USB.VBUS" is two words; the point only belongs to a number.
        let words = tokens.flatMap { $0.split(separator: ".").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "+-")) } }
        return words.contains { core in
            matches(core, #"^([ADP]|IO)?V(CC|DD|SS|EE)([ADP]|IO|[0-9]+)*$"#)
                || matches(core, #"^V(BUS|BAT|BATT|IN|OUT|SYS|REF|PP|AA|M|MOT|IO|CORE|LOGIC|DRV|PWR)[PN]?[0-9]*$"#)
                || matches(core, #"^(V|PWR|POWER|VPWR|BATT?)$"#)
        }
    }

    /// The voltage written in a net name: "+3V3" is 3.3, "-2.5V" is −2.5, "VCC_1V8" is 1.8.
    static func voltage(inName name: String) -> Double? {
        let upper = name.uppercased()
        func number(_ pattern: String) -> Double? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: upper, range: NSRange(upper.startIndex..., in: upper)) else { return nil }
            func group(_ index: Int) -> String {
                Range(match.range(at: index), in: upper).map { String(upper[$0]) } ?? ""
            }
            let text = match.numberOfRanges > 3 && !group(3).isEmpty ? "\(group(2)).\(group(3))" : group(2)
            guard let value = Double(text), value > 0, value <= 1000 else { return nil }
            return group(1) == "-" ? -value : value
        }
        // "3V3" style first, then "3.3V" style. A digit or point just before would mean a longer number.
        let after = #"(?=$|[^A-Z0-9]|[AD]($|[^A-Z0-9])|DC($|[^A-Z0-9]))"#
        return number(#"(?<![0-9.])([+-]?)([0-9]+)V([0-9]+)(?![0-9])"#)
            ?? number(#"(?<![0-9.])([+-]?)([0-9]+(?:\.[0-9]+)?)V"# + after)
    }

    /// The output voltage in a fixed regulator's part number: "AMS1117-3.3" is 3.3.
    static func voltage(inPartNumber value: String) -> Double? {
        guard let range = value.range(of: #"[-_][0-9]{1,2}\.[0-9]{1,2}(?![0-9])"#, options: .regularExpression),
              let volts = Double(value[range].dropFirst()), volts > 0, volts <= 60 else { return nil }
        return volts
    }

    /// A pin or net name as a person would write it: KiCad's "~{RESET}" becomes "~RESET".
    static func pretty(_ name: String) -> String {
        name.replacingOccurrences(of: #"~\{([^}]*)\}"#, with: "~$1", options: .regularExpression)
    }

    /// "A", "A and B", "A, B and C".
    static func list(_ items: [String]) -> String {
        guard items.count > 2 else { return items.joined(separator: " and ") }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    private static func round3(_ volts: Double) -> Double {
        (volts * 1000).rounded() / 1000
    }

    /// What a pin that switches a chip on or off does.
    struct Gate: Equatable {
        /// True for an enable, false for a pin that holds the chip in reset, power-down or standby.
        let enables: Bool
        let activeLow: Bool
        /// The state a hold pin puts the chip in: "reset", "power-down", "standby".
        let word: String
    }

    /// Reads a pin name as an enable or a reset: EN, EN+, CE, ~{RESET}, NRST, ~{PWDN}, SHDN.
    static func gate(_ function: String) -> Gate? {
        let holds = [("RESET|RST|MR|XRES", "reset"), ("PWDN|PDN|PWRDN|SHDN|SHUTDOWN", "power-down"), ("SLEEP|SLP|STBY|STANDBY", "standby")]
        for piece in function.uppercased().split(separator: "/") {
            var name = String(piece)
            var low = false
            if name.hasPrefix("~{"), name.hasSuffix("}") {
                name = String(name.dropFirst(2).dropLast())
                low = true
            } else if name.hasPrefix("~") {
                name.removeFirst()
                low = true
            }
            if name.hasSuffix("#") {
                name.removeLast()
                low = true
            }
            // "EN1", "EN+" and "EN-" are the enables of a chip's separate outputs.
            name = name.replacingOccurrences(of: #"[+\-]?[0-9]*[+\-]?$"#, with: "", options: .regularExpression)
            if matches(name, #"^(EN|ENA|ENABLE|CE|CHIP_?EN|CHIP_?PU|ON|RUN|PWR_?EN|PWR_?ON)$"#) {
                return Gate(enables: true, activeLow: low, word: "")
            }
            for (pattern, word) in holds {
                var core = name
                var marked = low
                if core.hasPrefix("N"), matches(String(core.dropFirst()), "^(\(pattern))[BN]?$") {
                    core.removeFirst()
                    marked = true
                }
                if matches(core, "^(\(pattern))[BN]$") {
                    core.removeLast()
                    marked = true
                }
                if matches(core, "^(\(pattern))$") { return Gate(enables: false, activeLow: marked, word: word) }
            }
        }
        return nil
    }

    /// Pins a regulator or supervisor reads a divided-down voltage on: FB, FB+, ADJ, SENSE, UVLO.
    static func isSensePin(_ function: String) -> Bool {
        function.uppercased().split(separator: "/").contains {
            matches(String($0), #"^(V?FB[0-9]*[+\-]?|ADJ[0-9]*|V?SENSE[0-9]*|V?SNS[0-9]*|UVLO|OVLO|OVP|UVP)$"#)
        }
    }

    /// Pins where a chip brings out its own reference or internal supply for a capacitor: VREFP, VCAP1, CP, VCORE, BYP.
    static func isReferencePin(_ function: String) -> Bool {
        function.uppercased().split(separator: "/").contains {
            matches(String($0), #"^(V?REF(_?(IN|OUT|P|N|H|L|HI|LO|BUF|[0-9]+|[+\-]))*|VCAP[0-9A-Z_]*|CAP[0-9]*|V?CP(OUT)?|VCORE|VDD_?CORE|VREG[0-9A-Z_]*|REGOUT|V?LDO[0-9]*|DEC[0-9A-Z]*|DCOUPL|BYP(ASS)?|NR|VBG|VMID|VCOM|VCM|VOCM|INTVCC|VINT|VBIAS)$"#)
        }
    }

    /// Pins a charger or power-path chip connects the battery to: BAT, VBAT, BATT, BAT+.
    static func isBatteryPin(_ function: String) -> Bool {
        matches(function.uppercased(), #"^V?BAT(T|TERY)?\+?[0-9]*$"#)
    }

    private static func isConnector(_ part: Component) -> Bool {
        ["J", "P", "CN", "CON", "X", "BT", "BAT", "USB", "TP"].contains(part.prefix)
    }

    /// Pin names a regulator uses for its output: OUT, VOUT, OUT+, VO, VOUT1, VBUSOUT, VOUTLDO1.
    /// A pin with two uses is written "LSOUT1/VOUTLDO1"; either half counts.
    static func isOutputPin(_ function: String) -> Bool {
        function.split(separator: "/").contains {
            matches(String($0), #"^((V[A-Z]*)?OUT(PUT)?[A-Z]{0,3}[+\-_]?[PN]?[0-9]*|VO[0-9]*)$"#)
        }
    }

    /// Pin names a regulator uses for its supply input: VIN, IN, PVIN, VI, VBUS, VINLDO1.
    static func isInputPin(_ function: String) -> Bool {
        function.split(separator: "/").contains {
            matches(String($0), #"^([PA]?V?IN(LDO)?[0-9]*|VI|VBUS[0-9]*)$"#)
        }
    }
}
