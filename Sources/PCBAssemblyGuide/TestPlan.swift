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

    /// The limits a measurement must fall inside to pass, for a given expected voltage.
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
/// Everything here is inferred from net names, schematic pin names and which parts join which nets, so
/// it finds supply rails and regulators. It knows nothing about what signals should look like.
enum TestPlanner {
    private struct Site {
        let part: Component
        let pad: Pad
        let bare: Bool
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

        // Supply rails: named nets that look like a supply or feed power pins.
        var rails = nets.filter { net in
            guard !grounds.contains(net), !isAutoName(net) else { return false }
            return isSupplyName(shortName(net))
                || sites[net]!.contains { !$0.bare && ($0.pad.pinType == "power_in" || $0.pad.pinType == "power_out") }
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
        let ordered = components.sorted { $0.ref.compare($1.ref, options: .numeric) == .orderedAscending }
        for _ in 0..<3 {
            let before = (rails.count, makers.count)
            for part in ordered where part.pads.count >= 3 {
                let outputs = part.pads.filter { isOutputPin($0.function) && !$0.net.isEmpty && !grounds.contains($0.net) }
                guard !outputs.isEmpty else { continue }
                var inputs: [String] = []
                for pad in part.pads where isInputPin(pad.function) && !pad.net.isEmpty && !grounds.contains(pad.net) {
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
            shortCount[shortName(rail)] == 1 ? shortName(rail) : String(rail.drop { $0 == "/" })
        }
        func byName(_ a: String, _ b: String) -> Bool {
            let order = display(a).compare(display(b), options: [.numeric, .caseInsensitive])
            return order != .orderedSame ? order == .orderedAscending : a < b
        }
        let sortedRails = rails.sorted(by: byName)

        // Connectors a rail comes in on, when nothing on the board makes it. A plain header could just as well
        // be an output, so the rail or the connector has to say it is a supply input.
        var entries: [String: String] = [:]
        for rail in sortedRails where makers[rail] == nil {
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
        for rail in sortedRails where nominal[rail] == nil {
            guard let base = baseOf[rail], let set = members[base] else { continue }
            if let known = ([base] + set).first(where: { nominal[$0] != nil && $0 != rail }), let value = nominal[known] {
                let through = via(rail)
                nominal[rail] = (value.volts, "Same as \(display(known))"
                                 + (known == base && !through.isEmpty ? ", through \(through.joined(separator: " and "))." : "."))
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
        let inOrder = sortedRails.sorted {
            let a = (blockDepth[block($0)]!, block($0), depth($0)), b = (blockDepth[block($1)]!, block($1), depth($1))
            return a != b ? a < b : byName($0, $1)
        }

        // Where to put the probes.
        func point(_ site: Site) -> ProbePoint {
            let at = site.part.boardPoint(site.pad.x, site.pad.y)
            let distinctPads = Set(site.part.pads.map(\.name)).count
            var label = site.part.ref
            if !(site.bare && distinctPads == 1) {
                label += distinctPads > 2 ? " pin \(site.pad.name)" : " pad \(site.pad.name)"
                let function = site.pad.function
                if !function.isEmpty, function != "~", function != site.pad.name, !function.hasPrefix("PIN") {
                    label += " (\(function))"
                }
                if site.bare, !["JP", "SB", "H", "MH"].contains(site.part.prefix) { label += " (not fitted)" }
            }
            return ProbePoint(ref: site.part.ref, pad: site.pad.name, label: label, x: at.x, y: at.y,
                              radius: max(site.pad.halfWidth, site.pad.halfHeight), isBottom: site.part.isBottom,
                              isThrough: site.pad.isThrough, isBare: site.bare)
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

        var checks: [TestCheck] = []

        // Power off: one short check for each set of rails joined at DC.
        for rail in inOrder where baseOf[rail] == rail {
            guard let probe = probes[rail] else { continue }
            let set = members[rail] ?? [rail]
            checks.append(TestCheck(
                id: "short|" + rail, kind: .short, net: rail, name: set.map(display).joined(separator: " / "),
                block: "Power off · check for shorts", probe: probe, ground: groundPoint(bottom: probe.isBottom),
                consumers: consumers(of: set, sites: sites, except: nil)))
        }

        // Power on: every rail's voltage.
        for rail in inOrder {
            guard let probe = probes[rail] else { continue }
            let maker = makers[rail]
            let base = baseOf[rail] ?? rail
            checks.append(TestCheck(
                id: "volt|" + rail, kind: .voltage, net: rail, name: display(rail), block: block(rail),
                probe: probe, ground: groundPoint(bottom: probe.isBottom),
                nominal: nominal[rail]?.volts, nominalSource: nominal[rail]?.source,
                follows: base == rail ? nil : base, via: via(rail),
                source: maker.map { "\($0.part.ref) (\($0.part.value))" },
                inputs: (maker?.inputs ?? []).map(display),
                entry: base == rail ? entries[rail] : nil,
                consumers: consumers(of: [rail], sites: sites, except: maker?.part.ref)))
        }
        return TestPlan(checks: checks, ground: ground, note: nil)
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
