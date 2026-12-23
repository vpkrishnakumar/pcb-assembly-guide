import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A remark attached to one part on one physical board.
struct PartNote: Codable, Equatable {
    enum Flag: String, Codable, CaseIterable {
        case none, outOfStock, rework, substituted

        var title: String {
            switch self {
            case .none: return "No flag"
            case .outOfStock: return "Out of stock"
            case .rework: return "Needs rework"
            case .substituted: return "Substituted"
            }
        }

        var symbol: String {
            switch self {
            case .none: return "flag"
            case .outOfStock: return "shippingbox"
            case .rework: return "wrench.and.screwdriver"
            case .substituted: return "arrow.triangle.swap"
            }
        }
    }

    var flag = Flag.none
    var text = ""
    var isEmpty: Bool { flag == .none && text.isEmpty }
}

/// What was found at one test check on one physical board.
struct TestResult: Codable, Equatable {
    /// The voltage read, in volts.
    var measured: Double?
    /// A verdict given by hand. Without one, a reading is judged against the expected voltage.
    var passed: Bool?
}

/// Everything remembered about one board design between launches.
struct BoardState: Codable {
    /// Number of physical boards being built from this design.
    var unitCount = 1
    var unit = 0
    /// Per physical board: the references already soldered.
    var placed: [Set<String>] = [[]]
    /// Per physical board: notes by reference.
    var notes: [[String: PartNote]] = [[:]]
    /// Kit lines (value|footprint) already pulled from stock.
    var kitted: Set<String> = []
    var preset = OrderPreset.smdThenTHT
    /// Group keys in the order the user arranged them, if they did.
    var customOrder: [String]?
    // The two below are optional so that state saved before the Test tab existed still loads.
    /// Per physical board: test results by check id.
    var results: [[String: TestResult]]?
    /// Expected voltages typed in by the user, by net.
    var expected: [String: Double]?
    /// Where the user chose to put the red probe instead of the plan's pad, by check id, as "reference|pad".
    var probes: [String: String]?
    /// Where the user chose to put the black probe, as "reference|pad".
    var groundProbe: String?
    /// Per physical board: true while its bottom side is the one being assembled. A board not listed is on
    /// its top side. Optional so that state saved before the side could be chosen still loads.
    var bottomSide: [Int: Bool]?
}

/// One net of the part picked on the board while testing: which pads it is on and what they should read.
struct PartPin: Identifiable {
    enum Role: Equatable {
        case ground
        /// Index of the check that covers this net.
        case check(Int)
        /// A net with no steady voltage to check.
        case signal
    }

    /// The net.
    let id: String
    /// The pad to put a probe on.
    let pad: Pad
    /// "Pad 2", or "Pins 19, 21, 22 and 3 more" when the net is on several.
    let label: String
    /// The schematic name of the pin, if it has one worth showing.
    let function: String
    /// The net as the Test tab names it.
    let net: String
    let role: Role
}

/// One line of the kitting list: a distinct part to pull from stock.
struct KitRow: Identifiable {
    let id: String
    let kind: String
    let value: String
    let sizeLabel: String?
    let footprint: String
    let refs: [String]

    /// One line per distinct value and footprint, grouped by kind of part.
    static func rows(for components: [Component]) -> [KitRow] {
        // Written as separate typed steps: as one chained expression, older Swift compilers give up type-checking it.
        let buckets: [String: [Component]] = Dictionary(grouping: components) { $0.value + "|" + $0.footprint }
        var rows: [KitRow] = []
        for (key, members) in buckets {
            let refs: [String] = members.map(\.ref).sorted { $0.compare($1, options: .numeric) == .orderedAscending }
            rows.append(KitRow(id: key, kind: members[0].kindName, value: members[0].value, sizeLabel: members[0].sizeLabel,
                               footprint: members[0].footprint, refs: refs))
        }
        rows.sort { (a: KitRow, b: KitRow) -> Bool in
            if a.kind != b.kind { return a.kind < b.kind }
            let order: ComparisonResult = a.value.compare(b.value, options: .numeric)
            return order != .orderedSame ? order == .orderedAscending : a.footprint < b.footprint
        }
        return rows
    }
}

@MainActor
final class AppModel: ObservableObject {
    enum Phase {
        case empty
        case loading(String)
        case ready
        case failed(String)
    }

    enum Tab: String, CaseIterable, Identifiable {
        case assemble = "Assemble", kit = "Kit", order = "Order", issues = "Notes", test = "Test"
        var id: String { rawValue }
    }

    // View state lives here rather than in `@State`: that needs Xcode's macro plugin, which the
    // Command Line Tools alone do not ship.
    @Published private(set) var phase: Phase = .empty
    @Published var tab = Tab.assemble {
        // The 3D view is shared: assembling shows progress so far, testing shows the finished board and the probes.
        didSet {
            guard (oldValue == .test) != (tab == .test) else { return }
            selectedRef = nil
            refresh(focus: true)
        }
    }
    @Published var search = ""
    @Published var confirmingReset = false
    @Published var confirmingTestReset = false
    @Published var showAll = false {
        didSet { refresh(focus: false) }
    }
    @Published var flatView = false {
        didSet { scene.setFlat(flatView) }
    }
    @Published private(set) var voiceOn = false
    @Published private(set) var voiceMessage: String?
    @Published private(set) var fillModels = UserDefaults.standard.object(forKey: "fillModels") as? Bool ?? true
    @Published private(set) var recents = UserDefaults.standard.stringArray(forKey: "recents")
        ?? [UserDefaults.standard.string(forKey: "lastBoard")].compactMap { $0 }  // from the first version

    @Published private(set) var boardName = ""
    @Published private(set) var plan = AssemblyPlan()
    @Published private(set) var state = BoardState()
    /// Index into `plan.steps`; equal to the step count when nothing is left to place on the side being assembled.
    @Published private(set) var currentIndex = 0
    /// Which face of the board the 3D view shows. While assembling it is the side being worked on.
    @Published private(set) var viewBottom = false
    /// The steps of each side as indices into `plan.steps`: top, then bottom.
    private var sideSteps: [[Int]] = [[], []]
    /// The search field, so that Find (⌘F) can put the cursor in it.
    weak var searchField: NSSearchField?
    @Published private(set) var kitRows: [KitRow] = []
    @Published private(set) var warning: String?
    @Published private(set) var modelSummary = ""
    /// A pause shown when one stage is finished, before the next begins.
    @Published var checkpoint: String?
    @Published private(set) var testPlan: URL?
    /// The power-up checks worked out from the board, in the order to make them.
    @Published private(set) var checks: [TestCheck] = [] {
        didSet {
            voltageChecks = [:]
            voltageIndex = [:]
            shortIndex = [:]
            for (index, check) in checks.enumerated() {
                if check.kind == .voltage {
                    voltageChecks[check.net] = check
                    voltageIndex[check.net] = index
                } else {
                    for net in check.covers { shortIndex[net] = index }
                }
            }
        }
    }
    /// The voltage check of each net, for working one check's expected voltage out from another's.
    private var voltageChecks: [String: TestCheck] = [:]
    private var voltageIndex: [String: Int] = [:]
    private var shortIndex: [String: Int] = [:]
    /// The net every voltage is measured against.
    private var testGround = ""
    /// The part clicked on the board while testing, shown with what each of its pads should read.
    @Published private(set) var selectedRef: String?
    @Published private(set) var testIndex = 0
    /// Why there are no checks, when there are none.
    @Published private(set) var testNote: String?
    /// What is typed in the reading and expected-voltage fields of the current check.
    @Published var measuredText = ""
    @Published var expectedText = ""
    @Published private(set) var entryProblem: String?

    let scene = BoardSceneController()
    private let voice = VoiceControl()
    private var byRef: [String: Component] = [:]
    private var components: [Component] = []
    private var boardURL: URL?
    private var loadedBoard: LoadedBoard?
    private var benchWindow: NSWindow?
    private var launchOptionsApplied = false
    /// The part named by `--part` on the command line, until the first board has loaded.
    private var launchPart: String?

    init() {
        // Plain keys step the guide, so a foot pedal or presenter clicker works too. They are handled
        // here rather than as button shortcuts so that typing in a text field is never hijacked.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.handleKey(event) else { return event }
            return nil
        }
        voice.onCommand = { [weak self] command in
            switch command {
            case .next: self?.stepForward()
            case .back: self?.stepBack()
            case .skip: self?.stepSkip()
            }
        }
        voice.onFailure = { [weak self] message in
            self?.voiceOn = false
            self?.voiceMessage = message
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard isReady, tab == .assemble || tab == .test || NSApp.keyWindow === benchWindow,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let window = NSApp.keyWindow, window.attachedSheet == nil,
              !(window.firstResponder is NSTextView) else { return false }
        switch event.keyCode {
        case 49, 36, 76, 121: stepForward()  // Space, Return, Enter, Page Down
        case 123, 116: stepBack()  // Left arrow, Page Up
        case 124: stepSkip()  // Right arrow
        default: return false
        }
        return true
    }

    // The same keys and voice commands drive whichever of the two step-by-step tabs is showing.
    // While a part is picked on the Test tab its card hides the check, so a key only puts the check back.
    private func stepForward() {
        if tab == .test { if selectedRef != nil { pick(nil) } else { markCheck(passed: true) } } else { markPlaced() }
    }

    private func stepBack() {
        if tab == .test { if selectedRef != nil { pick(nil) } else { previousCheck() } } else { back() }
    }

    private func stepSkip() {
        if tab == .test { if selectedRef != nil { pick(nil) } else { nextCheck() } } else { skip() }
    }

    var placed: Set<String> { state.placed[state.unit] }

    var current: Component? {
        currentIndex < plan.steps.count ? byRef[plan.steps[currentIndex]] : nil
    }

    var currentGroup: PartGroup? {
        currentIndex < plan.steps.count ? plan.groups[plan.groupOfStep[currentIndex]] : nil
    }

    var isReady: Bool {
        if case .ready = phase { return true }
        return false
    }

    func component(_ ref: String) -> Component? { byRef[ref] }

    // MARK: Sides

    /// The side being assembled. The guide only ever steps through this side's parts.
    var isBottomSide: Bool {
        // A board with parts on the bottom only starts there.
        state.bottomSide?[state.unit] ?? (sideSteps[0].isEmpty && !sideSteps[1].isEmpty)
    }

    private var activeSteps: [Int] { sideSteps[isBottomSide ? 1 : 0] }

    /// The side the side switch shows: the one being assembled, or while testing the one in view.
    var shownBottom: Bool { tab == .test ? viewBottom : isBottomSide }

    /// The groups of the side being assembled, in order.
    var sideGroups: [PartGroup] { plan.groups.filter { $0.stage.isBottom == isBottomSide } }

    func total(bottom: Bool) -> Int { sideSteps[bottom ? 1 : 0].count }

    func remaining(bottom: Bool) -> Int {
        sideSteps[bottom ? 1 : 0].filter { !placed.contains(plan.steps[$0]) }.count
    }

    var allPlaced: Bool { plan.steps.allSatisfy(placed.contains) }

    var canGoBack: Bool { activeSteps.contains { $0 < currentIndex } }

    private func firstUnplaced() -> Int {
        activeSteps.first { !placed.contains(plan.steps[$0]) } ?? plan.steps.count
    }

    private func storeSide(_ bottom: Bool) {
        var sides = state.bottomSide ?? [:]
        sides[state.unit] = bottom
        state.bottomSide = sides
    }

    /// Turns the board over. While assembling, the guide then works on that side. Nothing else turns the board
    /// except going to a part by name: when one side is finished the guide says so and waits.
    func turn(toBottom bottom: Bool) {
        guard isReady else { return }
        if tab == .test {
            // Testing has no side of its own, so this only turns the view.
            guard bottom != viewBottom else { return }
            viewBottom = bottom
            scene.fitBoard(bottom: bottom)
            return
        }
        guard bottom != isBottomSide else { return }
        storeSide(bottom)
        checkpoint = nil
        currentIndex = firstUnplaced()
        stepChanged()
    }

    // MARK: Opening boards

    func openPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open KiCad Board"
        if let type = UTType(filenameExtension: "kicad_pcb") { panel.allowedContentTypes = [type] }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func openInitialBoard() {
        guard case .empty = phase else { return }
        let argument = CommandLine.arguments.dropFirst().first { $0.hasSuffix(".kicad_pcb") }
        if let path = argument ?? recents.first, FileManager.default.fileExists(atPath: path) {
            open(URL(fileURLWithPath: path))
        }
    }

    func open(_ url: URL) {
        guard url.pathExtension == "kicad_pcb" else {
            phase = .failed("\(url.lastPathComponent) is not a .kicad_pcb board file.")
            return
        }
        phase = .loading("Exporting 3D model of \(url.lastPathComponent) with KiCad…")
        let fill = fillModels
        Task.detached(priority: .userInitiated) {
            do {
                let board = try BoardLoader.load(url: url, fillModels: fill)
                await MainActor.run { self.install(board) }
            } catch {
                await MainActor.run { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    private func install(_ board: LoadedBoard) {
        scene.install(board)
        loadedBoard = board
        boardURL = board.url
        boardName = board.url.deletingPathExtension().lastPathComponent
        components = board.components
        byRef = Dictionary(uniqueKeysWithValues: components.map { ($0.ref, $0) })
        warning = board.warning

        let drawn = components.filter(\.hasModel).count + board.filledModels
        // Only worth saying when some parts are drawn as plain boxes.
        modelSummary = board.model == nil || drawn >= components.count ? "" :
            "\(drawn) of \(components.count) parts have a 3D model"
            + (board.filledModels > 0 ? " (\(board.filledModels) from KiCad's standard library)." : ".")

        state = loadState()
        buildKit()
        let tests = TestPlanner.plan(components: board.components, bare: board.bare)
        checks = tests.checks
        testNote = tests.note
        testGround = tests.ground
        selectedRef = nil
        testIndex = checks.firstIndex { verdict(for: $0) != true } ?? 0
        syncTestFields()
        let directory = board.url.deletingLastPathComponent()
        testPlan = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .first { $0.uppercased().contains("TEST") && $0.lowercased().hasSuffix(".md") }
            .map { directory.appendingPathComponent($0) }

        recents = ([board.url.path] + recents.filter { $0 != board.url.path }).prefix(8).map { $0 }
        UserDefaults.standard.set(recents, forKey: "recents")
        checkpoint = nil
        search = ""
        // A fresh board starts on the kit list, so the right number of each part is on the bench first.
        tab = placed.isEmpty && state.kitted.count < kitRows.count ? .kit : .assemble
        applyLaunchOptions()
        phase = .ready
        rebuildPlan(animated: false)
        scene.setFlat(flatView, animated: false)
        if let ref = launchPart {
            launchPart = nil
            if tab == .assemble { jump(toRef: ref) }
        }
    }

    /// `--tab Test` on the command line opens the first board on that tab, `--check 7` on that check,
    /// `--select U3` with that part picked, `--side bottom` on that side, `--part R5` at that part's step,
    /// `--find R1` with that typed in the search field, `--flat` in the flat view, and `--bench` with the
    /// bench display open.
    private func applyLaunchOptions() {
        guard !launchOptionsApplied else { return }
        launchOptionsApplied = true
        let arguments = CommandLine.arguments
        func value(after flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        if let name = value(after: "--tab"),
           let wanted = Tab.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }) {
            tab = wanted
        }
        if let side = value(after: "--side")?.lowercased(), ["top", "bottom"].contains(side) {
            storeSide(side == "bottom")
        }
        if let text = value(after: "--find") { search = text }
        if arguments.contains("--flat") { flatView = true }
        launchPart = value(after: "--part")
        if let number = value(after: "--check").flatMap(Int.init), number >= 1, number <= checks.count {
            testIndex = number - 1
            syncTestFields()
        }
        if tab == .test, let ref = value(after: "--select") {
            pick(ref)
            if let part = selectedPart {
                scene.focus(on: part, animated: false)
                viewBottom = part.isBottom
            }
        }
        if arguments.contains("--bench") {
            DispatchQueue.main.async { [weak self] in self?.openBenchDisplay() }
        }
    }

    func setFillModels(_ on: Bool) {
        fillModels = on
        UserDefaults.standard.set(on, forKey: "fillModels")
        if let boardURL { open(boardURL) }
    }

    // MARK: Saved state

    private var stateKey: String { "state|" + (boardURL?.path ?? "") }

    private func loadState() -> BoardState {
        let defaults = UserDefaults.standard
        var loaded = BoardState()
        if let data = defaults.data(forKey: stateKey), let decoded = try? JSONDecoder().decode(BoardState.self, from: data) {
            loaded = decoded
        } else if let old = defaults.stringArray(forKey: "placed|" + (boardURL?.path ?? "")) {
            loaded.placed = [Set(old)]  // progress saved by the first version of the app
        }
        loaded.unitCount = max(1, loaded.unitCount)
        while loaded.placed.count < loaded.unitCount { loaded.placed.append([]) }
        while loaded.notes.count < loaded.unitCount { loaded.notes.append([:]) }
        var results = loaded.results ?? []
        while results.count < loaded.unitCount { results.append([:]) }
        loaded.results = results
        loaded.unit = min(max(0, loaded.unit), loaded.unitCount - 1)
        loaded.placed = loaded.placed.map { $0.intersection(byRef.keys) }
        return loaded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: stateKey) }
    }

    // MARK: Stepping

    /// Marks the current part as placed and moves to the next unplaced one.
    func markPlaced() {
        guard isReady, currentIndex < plan.steps.count else { return }
        state.placed[state.unit].insert(plan.steps[currentIndex])
        advance()
    }

    /// Leaves the current part unplaced and moves on; it comes round again at the end.
    func skip() {
        guard isReady, currentIndex < plan.steps.count else { return }
        advance()
    }

    /// Returns to the previous part on this side and marks it as not placed.
    func back() {
        guard isReady, let previous = activeSteps.last(where: { $0 < currentIndex }) else { return }
        currentIndex = previous
        state.placed[state.unit].remove(plan.steps[currentIndex])
        checkpoint = nil
        stepChanged()
    }

    func jump(to index: Int) {
        guard index < plan.steps.count else { return }
        // Going to a part by name is the one time the board is turned for the user: they asked for that part.
        let bottom = plan.groups[plan.groupOfStep[index]].stage.isBottom
        if bottom != isBottomSide { storeSide(bottom) }
        currentIndex = index
        checkpoint = nil
        tab = .assemble
        stepChanged()
    }

    func jump(toRef ref: String) {
        if let index = plan.steps.firstIndex(of: ref) { jump(to: index) }
    }

    func resetProgress() {
        state.placed[state.unit] = []
        currentIndex = firstUnplaced()
        checkpoint = nil
        stepChanged()
    }

    func fitBoard() {
        scene.fitBoard()
    }

    private func advance() {
        let previousStage = currentGroup?.stage
        // Only this side's parts come up, wrapping round to any that were skipped. The other side waits
        // until the user turns the board over.
        let side = activeSteps
        let order = side.filter { $0 > currentIndex } + side.filter { $0 <= currentIndex }
        currentIndex = order.first { !placed.contains(plan.steps[$0]) } ?? plan.steps.count

        // Pause for inspection once every part of a stage is on the board.
        checkpoint = nil
        if let previousStage, let next = currentGroup?.stage, next != previousStage {
            let stageDone = plan.groups.filter { $0.stage == previousStage }.allSatisfy { $0.refs.allSatisfy(placed.contains) }
            if stageDone {
                var text = "\(previousStage.title) is finished. Inspect the joints and check for solder bridges before starting \(next.title)."
                // Soldering the surface-mount parts of both sides before any through-hole part is a common order.
                let otherSMD: Stage = isBottomSide ? .topSMD : .bottomSMD
                let waiting = plan.groups.filter { $0.stage == otherSMD }.flatMap(\.refs).filter { !placed.contains($0) }.count
                if previousStage == (isBottomSide ? .bottomSMD : .topSMD), waiting > 0 {
                    text += " To solder the surface-mount parts on the \(isBottomSide ? "top" : "bottom") side first (\(waiting) left), turn the board over now."
                }
                checkpoint = text
            }
        }
        stepChanged()
    }

    private func stepChanged() {
        save()
        refresh(focus: true)
    }

    private func refresh(focus: Bool, animated: Bool = true) {
        guard isReady else { return }
        if tab == .test {
            if let part = selectedPart {
                // The picked part is shown as it is while assembling: glowing, pads marked, pin 1 dotted.
                scene.apply(placed: [], current: part, upcoming: [], showAll: true)
            } else if let check = currentCheck {
                scene.showProbes(red: probe(for: check), black: ground(for: check))
                if focus {
                    // A probe pad has to be seen to be used, so the view goes to whichever side it is on.
                    scene.focus(on: probe(for: check), animated: animated)
                    viewBottom = probe(for: check).isBottom
                }
            } else {
                scene.apply(placed: [], current: nil, upcoming: [], showAll: true)
                if focus { scene.fitBoard(animated: animated) }
            }
            return
        }
        let current = current
        // Identical parts still to come are shown faintly, so the right reel stays in hand.
        let upcoming = Set(currentGroup?.refs ?? []).subtracting(placed)
        // A finished side shows what is really on the board; only a finished board shows every part.
        scene.apply(placed: placed, current: current, upcoming: upcoming, showAll: showAll || allPlaced)
        guard focus else { return }
        viewBottom = isBottomSide
        if let current {
            scene.focus(on: current, animated: animated)
        } else {
            scene.fitBoard(bottom: isBottomSide, animated: animated)
        }
    }

    // MARK: Order

    private func rebuildPlan(animated: Bool = true) {
        plan = AssemblyPlan(components: components, preset: state.preset, customOrder: state.customOrder)
        sideSteps = [plan.steps(bottom: false), plan.steps(bottom: true)]
        currentIndex = firstUnplaced()
        save()
        refresh(focus: true, animated: animated)
    }

    func setPreset(_ preset: OrderPreset) {
        state.preset = preset
        state.customOrder = nil
        rebuildPlan()
    }

    /// Moves groups within one side's list; `source` and `destination` count within that side.
    func moveGroups(bottom: Bool, from source: IndexSet, to destination: Int) {
        var top = plan.groups.filter { !$0.stage.isBottom }.map(\.key)
        var under = plan.groups.filter { $0.stage.isBottom }.map(\.key)
        if bottom { under.move(fromOffsets: source, toOffset: destination) } else { top.move(fromOffsets: source, toOffset: destination) }
        state.customOrder = top + under
        rebuildPlan()
    }

    func resetOrder() {
        state.customOrder = nil
        rebuildPlan()
    }

    // MARK: Physical boards

    func selectUnit(_ unit: Int) {
        guard unit >= 0, unit < state.unitCount else { return }
        state.unit = unit
        checkpoint = nil
        testIndex = checks.firstIndex { verdict(for: $0) != true } ?? 0
        syncTestFields()
        rebuildPlan()
    }

    func addUnit() {
        state.unitCount += 1
        state.placed.append([])
        state.notes.append([:])
        state.results?.append([:])
        selectUnit(state.unitCount - 1)
    }

    /// Removes the highest-numbered board, which is only offered while it has no progress or notes.
    func removeLastUnit() {
        guard canRemoveLastUnit else { return }
        state.unitCount -= 1
        state.placed.removeLast()
        state.notes.removeLast()
        state.bottomSide?[state.unitCount] = nil
        if let results = state.results, results.count > state.unitCount { state.results?.removeLast() }
        selectUnit(min(state.unit, state.unitCount - 1))
    }

    var canRemoveLastUnit: Bool {
        state.unitCount > 1 && state.placed[state.unitCount - 1].isEmpty && state.notes[state.unitCount - 1].isEmpty
            && (state.results?.last?.isEmpty ?? true)
    }

    // MARK: Testing

    var currentCheck: TestCheck? {
        testIndex < checks.count ? checks[testIndex] : nil
    }

    private var unitResults: [String: TestResult] {
        get { state.unit < (state.results?.count ?? 0) ? state.results![state.unit] : [:] }
        set {
            var all = state.results ?? []
            while all.count <= state.unit { all.append([:]) }
            all[state.unit] = newValue
            state.results = all
        }
    }

    func result(for check: TestCheck) -> TestResult? {
        unitResults[check.id]
    }

    /// The voltage a check should read: what the user typed for it, else what the design says. A point worked out
    /// from other nets, such as a divider, follows what the user typed for those.
    func expected(for check: TestCheck) -> Double? {
        guard check.kind == .voltage else { return nil }
        return expected(for: check, typed: state.expected ?? [:], depth: 0)
    }

    private func expected(for check: TestCheck, typed: [String: Double], depth: Int) -> Double? {
        if let volts = typed[check.net] { return volts }
        // The same pin on another chip of the same type reads the same.
        if let alike = check.alike,
           let twin = checks.first(where: { $0.alike == alike && typed[$0.net] != nil }), let volts = typed[twin.net] {
            return volts
        }
        if !check.terms.isEmpty, depth < 6 {
            var sum = check.offset
            var known = true
            for term in check.terms {
                guard let source = voltageChecks[term.net],
                      let volts = expected(for: source, typed: typed, depth: depth + 1) else {
                    known = false
                    break
                }
                sum += term.weight * volts
            }
            if known { return (sum * 1000).rounded() / 1000 }
        }
        return check.nominal ?? check.follows.flatMap { typed[$0] }
    }

    /// What the Test tab calls a net: its check's name, such as "Battery", or else the net's own short name.
    func checkName(forNet net: String) -> String {
        voltageChecks[net]?.name ?? TestPlanner.shortName(net)
    }

    func isExpectedOverridden(_ check: TestCheck) -> Bool {
        state.expected?[check.net] != nil
    }

    /// The readings that pass a check, or nil while nobody knows what it should read.
    func limits(for check: TestCheck) -> ClosedRange<Double>? {
        guard let expected = expected(for: check) else { return nil }
        // Limits such as a battery's range belong to the design's figure, not to one the user typed.
        return isExpectedOverridden(check) ? TestCheck.limits(for: expected) : check.limits(around: expected)
    }

    /// True for a pass, false for a fail, nil while the check is not done or cannot be judged yet.
    func verdict(for check: TestCheck) -> Bool? {
        guard let result = result(for: check) else { return nil }
        if let passed = result.passed { return passed }
        guard let measured = result.measured else { return nil }
        if let limits = limits(for: check) { return limits.contains(measured) }
        // With nothing to compare against, no voltage at all is still a failure.
        switch check.life {
        case .anySign?: return abs(measured) < 0.05 ? false : nil
        case .positive?: return measured < 0.05 ? false : nil
        case nil: return nil
        }
    }

    var testSummary: (passed: Int, failed: Int) {
        let verdicts = checks.map { verdict(for: $0) }
        return (verdicts.filter { $0 == true }.count, verdicts.filter { $0 == false }.count)
    }

    func selectCheck(_ index: Int) {
        guard index >= 0, index < checks.count else { return }
        selectedRef = nil
        testIndex = index
        syncTestFields()
        refresh(focus: true)
    }

    func nextCheck() {
        selectCheck(testIndex + 1)
    }

    func previousCheck() {
        selectCheck(testIndex - 1)
    }

    /// Stores the typed reading for the current check and moves on if it is within limits.
    func recordMeasurement() {
        guard let check = currentCheck, check.kind == .voltage else { return }
        let text = measuredText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        guard let volts = TestCheck.parseVolts(text) else {
            entryProblem = "“\(text)” is not a voltage. Type a number such as 3.31."
            return
        }
        unitResults[check.id] = TestResult(measured: volts, passed: nil)
        save()
        entryProblem = nil
        if verdict(for: check) == true { nextCheck() }
    }

    /// Passes or fails the current check by hand, keeping any reading that was typed.
    func markCheck(passed: Bool) {
        guard isReady, let check = currentCheck else { return }
        let typed = check.kind == .voltage ? TestCheck.parseVolts(measuredText) : nil
        unitResults[check.id] = TestResult(measured: typed ?? result(for: check)?.measured, passed: passed)
        save()
        entryProblem = nil
        if passed { nextCheck() }
    }

    func clearResult() {
        guard let check = currentCheck else { return }
        unitResults[check.id] = nil
        save()
        syncTestFields()
    }

    func clearTestResults() {
        unitResults = [:]
        save()
        selectCheck(0)
    }

    /// Sets the voltage the current rail should read from what is typed. An empty field goes back to the design's value.
    func setExpected() {
        guard let check = currentCheck, check.kind == .voltage else { return }
        let text = expectedText.trimmingCharacters(in: .whitespaces)
        var table = state.expected ?? [:]
        table[check.net] = nil
        if text.isEmpty {
            // Back to the design's value.
        } else if let volts = TestCheck.parseVolts(text) {
            // Typing the design's own figure is not an override.
            let designed = expected(for: check, typed: table, depth: 0)
            if designed.map({ abs($0 - volts) < 0.0005 }) != true { table[check.net] = volts }
        } else {
            entryProblem = "“\(text)” is not a voltage. Type a number such as 3.3."
            return
        }
        state.expected = table
        save()
        entryProblem = nil
        expectedText = expected(for: check).map(Self.plain) ?? ""
    }

    func showProbePoint() {
        guard let check = currentCheck else { return }
        scene.focus(on: probe(for: check))
        viewBottom = probe(for: check).isBottom
    }

    func showGroundPoint() {
        guard let check = currentCheck else { return }
        scene.focus(on: ground(for: check))
        viewBottom = ground(for: check).isBottom
    }

    // MARK: Finding parts by name

    /// Parts that match what is typed in the search field, best first: the reference itself, then references
    /// that start with it, then references that contain it, then a value, package or part number that does.
    var searchMatches: [Component] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        // A part number only counts once enough of it is typed. Supplier numbers such as C15849 would
        // otherwise turn up for every search that starts like a capacitor's reference.
        let byNumber = query.count >= 4
        func rank(_ part: Component) -> Int? {
            if part.ref.caseInsensitiveCompare(query) == .orderedSame { return 0 }
            if part.ref.range(of: query, options: [.caseInsensitive, .anchored]) != nil { return 1 }
            if part.ref.localizedCaseInsensitiveContains(query) { return 2 }
            let words = [part.value, part.sizeLabel ?? "", part.footprint, byNumber ? part.partNumber ?? "" : ""]
            return words.contains { $0.localizedCaseInsensitiveContains(query) } ? 3 : nil
        }
        var found: [(part: Component, rank: Int)] = []
        for part in components {
            if let rank = rank(part) { found.append((part, rank)) }
        }
        found.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            return a.part.ref.compare(b.part.ref, options: .numeric) == .orderedAscending
        }
        return found.map(\.part)
    }

    /// Shows a part found by name: its step while assembling, what its pads should read while testing.
    /// The board is turned to the part's side, because the user asked for that part.
    func show(_ ref: String) {
        guard isReady, let part = byRef[ref] else { return }
        if tab == .test {
            pick(ref)
            scene.focus(on: part)
            viewBottom = part.isBottom
        } else {
            jump(toRef: ref)
        }
    }

    /// Return in the search field goes to the best match.
    func submitSearch() {
        if let best = searchMatches.first { show(best.ref) }
    }

    func focusSearch() {
        if let field = searchField { field.window?.makeFirstResponder(field) }
    }

    // MARK: Picking parts on the board

    /// A click on the 3D board. While assembling it goes to the part's step. While testing it picks the part,
    /// so the panel can show what each of its pads should read; a click on nothing puts the check back.
    func pick(_ ref: String?) {
        guard tab == .test else {
            // A click never turns the board over. Parts on the other side are reached with the side switch
            // or by name; a plated hole seen from this side belongs to a part that sits on the other.
            if let ref, let part = byRef[ref], part.isBottom == isBottomSide { jump(toRef: ref) }
            return
        }
        let wanted = ref.flatMap { byRef[$0] == nil ? nil : $0 }
        guard wanted != selectedRef else { return }
        selectedRef = wanted
        refresh(focus: false)
    }

    var selectedPart: Component? {
        selectedRef.flatMap { byRef[$0] }
    }

    /// The nets of the picked part, those with something to measure first.
    var selectedPins: [PartPin] {
        guard let part = selectedPart else { return [] }
        let many = Set(part.pads.map(\.name)).count > 2
        var order: [String] = []
        var pads: [String: [Pad]] = [:]
        for pad in part.pads where !pad.net.isEmpty && !TestPlanner.shortName(pad.net).hasPrefix("unconnected-(") {
            if pads[pad.net] == nil { order.append(pad.net) }
            if pads[pad.net]?.contains(where: { $0.name == pad.name }) != true { pads[pad.net, default: []].append(pad) }
        }
        let shorting = currentCheck?.kind == .short
        let pins = order.map { net -> PartPin in
            let on = pads[net]!
            var names = on.prefix(3).map(\.name)
            if on.count > 3 { names.append("\(on.count - 3) more") }
            let label = (on.count > 1 ? (many ? "Pins " : "Pads ") : (many ? "Pin " : "Pad ")) + TestPlanner.list(names)
            // Pin names worth showing: not the bare pad number, and each one once.
            var functions: [String] = []
            for pad in on {
                let name = TestPlanner.pretty(pad.function)
                if name.isEmpty || name == pad.name || name == "~" || name.hasPrefix("PIN") || functions.contains(name) { continue }
                functions.append(name)
            }
            if functions.count > 3 { functions = Array(functions.prefix(3)) + ["…"] }
            var role = PartPin.Role.signal
            if net == testGround {
                role = .ground
            } else if let index = (shorting ? shortIndex[net] : nil) ?? voltageIndex[net] ?? shortIndex[net] {
                role = .check(index)
            }
            return PartPin(id: net, pad: on[0], label: label, function: functions.joined(separator: ", "),
                           net: role == .ground ? TestPlanner.shortName(net) : checkName(forNet: net), role: role)
        }
        func rank(_ pin: PartPin) -> Int {
            switch pin.role {
            case .check: return 0
            case .ground: return 1
            case .signal: return 2
            }
        }
        return pins.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// The pad for the red probe: the one the user chose on the board, else the plan's.
    func probe(for check: TestCheck) -> ProbePoint {
        chosenPoint(state.probes?[check.id], on: check.covers) ?? check.probe
    }

    /// The pad for the black probe: the one the user chose on the board, else the plan's.
    func ground(for check: TestCheck) -> ProbePoint {
        chosenPoint(state.groundProbe, on: [testGround]) ?? check.ground
    }

    func isProbeMoved(_ check: TestCheck) -> Bool {
        chosenPoint(state.probes?[check.id], on: check.covers) != nil
    }

    var isGroundMoved: Bool {
        chosenPoint(state.groundProbe, on: [testGround]) != nil
    }

    /// Reads a saved "reference|pad". It only counts while that pad is still on one of `nets`.
    private func chosenPoint(_ key: String?, on nets: [String]) -> ProbePoint? {
        guard let key, let bar = key.firstIndex(of: "|"), let part = byRef[String(key[..<bar])],
              let pad = part.pads.first(where: { $0.name == key[key.index(after: bar)...] }), nets.contains(pad.net) else { return nil }
        return TestPlanner.probePoint(part: part, pad: pad, bare: false)
    }

    /// Whether a pad of the picked part is where its check's probe already goes.
    func isProbe(_ pin: PartPin) -> Bool {
        guard let part = selectedPart else { return false }
        switch pin.role {
        case .check(let index):
            let point = probe(for: checks[index])
            return point.ref == part.ref && point.pad == pin.pad.name
        case .ground:
            guard let check = currentCheck ?? checks.first else { return false }
            let point = ground(for: check)
            return point.ref == part.ref && point.pad == pin.pad.name
        case .signal:
            return false
        }
    }

    /// Goes to the check for a pad of the picked part, with the red probe moved to that pad.
    func measure(at pin: PartPin) {
        guard let part = selectedPart, case .check(let index) = pin.role else { return }
        let check = checks[index]
        var table = state.probes ?? [:]
        let isPlanned = check.probe.ref == part.ref && check.probe.pad == pin.pad.name
        table[check.id] = isPlanned ? nil : "\(part.ref)|\(pin.pad.name)"
        state.probes = table
        save()
        selectCheck(index)
    }

    /// Makes a ground pad of the picked part the place for the black probe, for every check.
    func useAsGround(_ pin: PartPin) {
        guard let part = selectedPart, pin.role == .ground else { return }
        state.groundProbe = "\(part.ref)|\(pin.pad.name)"
        save()
        pick(nil)
    }

    /// Puts the current check's red probe back on the pad the plan suggests.
    func resetProbe() {
        guard let check = currentCheck else { return }
        state.probes?[check.id] = nil
        save()
        refresh(focus: true)
    }

    func resetGround() {
        state.groundProbe = nil
        save()
        refresh(focus: false)
    }

    private func syncTestFields() {
        let check = currentCheck
        measuredText = check.flatMap { result(for: $0)?.measured }.map(Self.plain) ?? ""
        expectedText = check.flatMap { expected(for: $0) }.map(Self.plain) ?? ""
        entryProblem = nil
    }

    private static func plain(_ volts: Double) -> String {
        String(format: "%g", volts)
    }

    // MARK: Kit

    private func buildKit() {
        kitRows = KitRow.rows(for: components)
    }

    /// Writes the guide for this board as a single web page that opens in any browser.
    func exportWebGuide() {
        guard isReady, let board = loadedBoard else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = boardName + " Assembly Guide.html"
        panel.allowedContentTypes = [.html]
        panel.message = "The page holds the whole guide and works on any device, without this app or KiCad."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try WebExport.write(board: board, plan: plan, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            let alert = NSAlert()
            alert.messageText = "The web guide could not be saved."
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// How many of this exact part (same value and footprint) one board needs, on both sides together.
    func boardQuantity(of part: Component) -> Int {
        kitRows.first { $0.id == part.value + "|" + part.footprint }?.refs.count ?? 1
    }

    func toggleKitted(_ id: String) {
        if !state.kitted.insert(id).inserted { state.kitted.remove(id) }
        save()
    }

    // MARK: Notes

    func note(for ref: String) -> PartNote {
        state.notes[state.unit][ref] ?? PartNote()
    }

    func setNote(_ note: PartNote, for ref: String) {
        state.notes[state.unit][ref] = note.isEmpty ? nil : note
        save()
    }

    /// Parts with a flag or note on the current board, in assembly order.
    var notedRefs: [String] {
        plan.steps.filter { state.notes[state.unit][$0] != nil }
    }

    // MARK: Hands-free, second screen, links

    func setVoice(_ on: Bool) {
        voiceMessage = nil
        voiceOn = on
        if on { voice.start() } else { voice.stop() }
    }

    /// Opens a clean, large-type window to put on a second display or an iPad used as one.
    func openBenchDisplay() {
        if benchWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = "Bench Display"
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.fullScreenPrimary]
            window.contentView = NSHostingView(rootView: BenchView().environmentObject(self))
            window.center()
            benchWindow = window
        }
        benchWindow?.makeKeyAndOrderFront(nil)
    }

    func openDatasheet(_ part: Component) {
        if let text = part.datasheet, let url = URL(string: text), url.scheme?.hasPrefix("http") == true {
            NSWorkspace.shared.open(url)
        }
    }

    /// Looks up the part's top marking in the default browser's search engine.
    func searchMarking(_ part: Component) {
        var components = URLComponents(string: "https://duckduckgo.com/")!
        components.queryItems = [URLQueryItem(name: "q", value: "\(part.partNumber ?? part.value) top marking code")]
        if let url = components.url { NSWorkspace.shared.open(url) }
    }

    func openTestPlan() {
        if let testPlan { NSWorkspace.shared.open(testPlan) }
    }
}
