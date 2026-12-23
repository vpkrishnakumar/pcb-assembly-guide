import SceneKit
import SwiftUI
import UniformTypeIdentifiers

struct GuideApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("PCB Assembly Guide", id: "main") {
            ContentView()
                .environmentObject(model)
                .onAppear { model.openInitialBoard() }
                .onOpenURL { model.open($0) }
        }
        // Wide enough that every toolbar control is on show, not folded into the overflow menu.
        .defaultSize(width: 1320, height: 820)
        .commands {
            CommandGroup(replacing: .textEditing) {
                Button("Find Part…") { model.focusSearch() }
                    .keyboardShortcut("f")
                    .disabled(!model.isReady)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Board…") { model.openPanel() }
                    .keyboardShortcut("o")
                Menu("Open Recent") {
                    ForEach(model.recents, id: \.self) { path in
                        Button(URL(fileURLWithPath: path).lastPathComponent) { model.open(URL(fileURLWithPath: path)) }
                    }
                }
                .disabled(model.recents.isEmpty)
                Divider()
                Button("Export Web Guide…") { model.exportWebGuide() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(!model.isReady)
            }
            CommandGroup(before: .toolbar) {
                ForEach(Array(AppModel.Tab.allCases.enumerated()), id: \.element) { index, tab in
                    Button(tab.rawValue) { model.tab = tab }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
                .disabled(!model.isReady)
                Divider()
                Button(model.shownBottom ? "Turn Board to Top Side" : "Turn Board to Bottom Side") {
                    model.turn(toBottom: !model.shownBottom)
                }
                .keyboardShortcut("t")
                .disabled(!model.isReady)
                Toggle("Flat View", isOn: $model.flatView)
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(!model.isReady)
                Button("Bench Display") { model.openBenchDisplay() }
                    .keyboardShortcut("b")
                    .disabled(!model.isReady)
                Divider()
            }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            switch model.phase {
            case .empty:
                StartView(message: nil)
            case .failed(let message):
                StartView(message: message)
            case .loading(let message):
                ProgressView(message)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready:
                GuideView()
            }
        }
        .frame(minWidth: 1080, minHeight: 660)
        .navigationTitle(model.boardName.isEmpty ? "PCB Assembly Guide" : model.boardName)
        .toolbar {
            if model.isReady {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $model.tab) {
                        ForEach(AppModel.Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .help("Assemble step by step, pull the kit, change the order, review notes, or test the finished board")
                }
            }
            ToolbarItemGroup {
                if model.isReady {
                    // Words, not an icon: which side is up has to be unmistakable.
                    Picker("Side", selection: Binding(get: { model.shownBottom }, set: { model.turn(toBottom: $0) })) {
                        Text("Top").tag(false)
                        Text("Bottom").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .help("Turn the board over (⌘T). The guide works on the side shown and never turns the board by itself.")
                    Toggle("Flat View", systemImage: "view.2d", isOn: $model.flatView)
                        .help("Flat top-down view, like the silkscreen drawing")
                    Button("Whole Board", systemImage: "arrow.up.left.and.arrow.down.right") { model.fitBoard() }
                        .help("Zoom out to the whole board")
                    Toggle("Show All Parts", systemImage: "eye", isOn: $model.showAll)
                        .help("Preview the fully assembled board")
                    UnitMenu()
                    Button("Bench Display", systemImage: "rectangle.on.rectangle") { model.openBenchDisplay() }
                        .help("Open a large-type window for a second screen or iPad")
                    Toggle("Voice", systemImage: "mic", isOn: Binding(get: { model.voiceOn }, set: { model.setVoice($0) }))
                        .help("Step by saying “next”, “back” or “skip”")
                    Menu("Options", systemImage: "gearshape") {
                        Toggle("Use Standard Models for Parts Without One",
                               isOn: Binding(get: { model.fillModels }, set: { model.setFillModels($0) }))
                        Divider()
                        Button("Clear Progress on This Board…") { model.confirmingReset = true }
                        Button("Clear Test Results on This Board…") { model.confirmingTestReset = true }
                    }
                }
                Button("Open", systemImage: "folder") { model.openPanel() }
                    .help("Open a KiCad board")
            }
        }
        .confirmationDialog("Clear all progress for board \(model.state.unit + 1)?", isPresented: $model.confirmingReset) {
            Button("Clear Progress", role: .destructive) { model.resetProgress() }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.open(url) } }
            }
            return true
        }
    }
}

/// Chooses which physical board is being built when several are made from one design.
private struct UnitMenu: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Menu("Board \(model.state.unit + 1) of \(model.state.unitCount)") {
            ForEach(0..<model.state.unitCount, id: \.self) { unit in
                let done = model.state.placed[unit].count
                Button("Board \(unit + 1): \(done) of \(model.plan.steps.count) placed") { model.selectUnit(unit) }
            }
            Divider()
            Button("Add Another Board") { model.addUnit() }
            Button("Remove Board \(model.state.unitCount)") { model.removeLastUnit() }
                .disabled(!model.canRemoveLastUnit)
        }
        .help("Track each physical board separately")
    }
}

private struct StartView: View {
    @EnvironmentObject private var model: AppModel
    let message: String?

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text("Open a KiCad board to start assembling")
                .font(.title2)
            Text("Choose a .kicad_pcb file, or drop one on this window.")
                .foregroundStyle(.secondary)
            if let message {
                Text(message)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 520)
            }
            Button("Open Board…") { model.openPanel() }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
            if !model.recents.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent")
                        .font(.headline)
                    ForEach(model.recents, id: \.self) { path in
                        Button {
                            model.open(URL(fileURLWithPath: path))
                        } label: {
                            VStack(alignment: .leading) {
                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                Text(URL(fileURLWithPath: path).deletingLastPathComponent().path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.link)
                    }
                }
                .padding(.top, 12)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct GuideView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 380)
        } detail: {
            switch model.tab {
            case .assemble, .test:
                // Assembling and testing share one 3D view, so the camera carries over between them.
                HStack(spacing: 0) {
                    SceneContainer(controller: model.scene, isPrimary: true) { model.pick($0) }
                    Divider()
                    if model.tab == .test { TestPanel() } else { InfoPanel() }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if model.tab == .test { TestBar() } else { ControlBar() }
                }
            case .kit:
                KitView()
            case .order:
                OrderView()
            case .issues:
                NotesView()
            }
        }
        .confirmationDialog("Clear the test results for board \(model.state.unit + 1)?", isPresented: $model.confirmingTestReset) {
            Button("Clear Test Results", role: .destructive) { model.clearTestResults() }
        }
    }
}

// MARK: 3D view

/// A SceneKit view that reports plain clicks (not drags) so parts can be picked.
final class PickingSCNView: SCNView {
    var onClick: ((CGPoint) -> Void)?
    private var downPoint: CGPoint?

    override func mouseDown(with event: NSEvent) {
        downPoint = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let downPoint, hypot(point.x - downPoint.x, point.y - downPoint.y) < 4 { onClick?(point) }
        super.mouseUp(with: event)
    }
}

/// The primary view owns the camera controls; secondary views (the bench display) mirror the same camera.
struct SceneContainer: NSViewRepresentable {
    let controller: BoardSceneController
    let isPrimary: Bool
    /// Called with the part under a click, or nil for a click on nothing.
    var onPick: (String?) -> Void = { _ in }

    func makeNSView(context: Context) -> PickingSCNView {
        let view = PickingSCNView()
        view.scene = controller.scene
        view.pointOfView = controller.cameraNode
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = NSColor(white: 0.11, alpha: 1)
        view.onClick = { [weak view] point in
            if let view { onPick(controller.pick(at: point, in: view)) }
        }
        if isPrimary {
            view.allowsCameraControl = true
            view.defaultCameraController.interactionMode = .orbitTurntable
            controller.view = view
            controller.viewAttached()
        }
        return view
    }

    func updateNSView(_ view: PickingSCNView, context: Context) {}
}

// MARK: Sidebar

/// The system search field. Return goes to the best match and Escape clears it, as in any Mac app.
private struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void
    /// Hands the field to the model, so Find (⌘F) can put the cursor in it.
    let onCreate: (NSSearchField) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel("Find a part")
        field.stringValue = text
        onCreate(field)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchField

        init(_ parent: SearchField) { self.parent = parent }

        /// Typing, and the field's own clear button.
        @objc func changed(_ field: NSSearchField) {
            if parent.text != field.stringValue { parent.text = field.stringValue }
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { changed(field) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.onSubmit()
            return true
        }
    }
}

private struct Sidebar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $model.search, prompt: "Find R101, C12, 10k…",
                        onSubmit: { model.submitSearch() }, onCreate: { model.searchField = $0 })
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            if !model.search.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchResults()
            } else if model.tab == .test {
                TestList()
            } else {
                StepList()
            }
        }
    }
}

/// A list row that is a real button: it takes a click, the keyboard and VoiceOver alike.
private struct RowButton<Label: View>: View {
    let isCurrent: Bool
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            label
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        // Orange is the part in hand: the same colour the part glows on the board.
        .listRowBackground(isCurrent ? Color.orange.opacity(0.2) : Color.clear)
    }
}

private struct StepRow: View {
    @EnvironmentObject private var model: AppModel
    let ref: String
    let index: Int

    var body: some View {
        let isCurrent = index == model.currentIndex
        let isPlaced = model.placed.contains(ref)
        let note = model.note(for: ref)
        RowButton(isCurrent: isCurrent, action: { model.jump(to: index) }) {
            HStack {
                // The mark says what has been done; the highlight says which row is the current one.
                Image(systemName: isPlaced ? "checkmark.circle.fill" : isCurrent ? "arrow.right.circle.fill" : "circle")
                    .foregroundStyle(isPlaced ? Color.green : isCurrent ? Color.orange : Color.secondary)
                    .accessibilityLabel(isPlaced ? "Placed" : isCurrent ? "Current" : "Not placed")
                Text(ref)
                    .fontWeight(isCurrent ? .semibold : .regular)
                    .foregroundStyle(isPlaced && !isCurrent ? .secondary : .primary)
                Spacer()
                if !note.isEmpty {
                    Image(systemName: note.flag == .none ? "note.text" : note.flag.symbol)
                        .foregroundStyle(.yellow)
                        .accessibilityLabel(note.flag == .none ? "Has a note" : note.flag.title)
                }
            }
        }
    }
}

/// The parts of the side being assembled, in order.
private struct StepList: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let groups = model.sideGroups
        if groups.isEmpty {
            Text("No parts on the \(model.isBottomSide ? "bottom" : "top") side.")
                .foregroundStyle(.secondary)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollViewReader { proxy in
                List {
                    ForEach(groups) { group in
                        Section {
                            ForEach(Array(group.refs.enumerated()), id: \.element) { offset, ref in
                                StepRow(ref: ref, index: group.firstStep + offset)
                                    .id(ref)
                            }
                        } header: {
                            header(group)
                        }
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: model.currentIndex) { _, index in
                    guard index < model.plan.steps.count else { return }
                    withAnimation { proxy.scrollTo(model.plan.steps[index], anchor: .center) }
                }
                .onAppear {
                    // A board reopened part-way through starts with its current step in view.
                    guard model.currentIndex < model.plan.steps.count else { return }
                    let ref = model.plan.steps[model.currentIndex]
                    DispatchQueue.main.async { proxy.scrollTo(ref, anchor: .center) }
                }
            }
        }
    }

    private func header(_ group: PartGroup) -> some View {
        let done = group.refs.filter(model.placed.contains).count
        let stage = group.stage == .topTHT || group.stage == .bottomTHT ? "Through-hole" : "SMD"
        return VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(group.value.isEmpty ? group.footprint : group.value)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(done)/\(group.refs.count)")
                    .monospacedDigit()
            }
            Text("\(stage) · \(group.sizeLabel ?? group.footprint)")
                .font(.caption)
                .lineLimit(1)
                .help(group.footprint)
        }
    }
}

/// Parts found by name, on either side of the board. Choosing one goes to it.
private struct SearchResults: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let matches = model.searchMatches
        let shown = model.shownBottom
        List {
            if matches.isEmpty {
                Text("No part matches “\(model.search.trimmingCharacters(in: .whitespaces))”.")
                    .foregroundStyle(.secondary)
            }
            ForEach(matches) { part in
                let isCurrent = model.tab == .test ? model.selectedRef == part.ref : model.current?.ref == part.ref
                RowButton(isCurrent: isCurrent, action: { model.show(part.ref) }) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(part.ref)
                            .fontWeight(.semibold)
                        Text([part.value, part.sizeLabel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        // Said in words for a part on the other side, because going to it turns the board over.
                        if part.isBottom != shown {
                            Text(part.isBottom ? "Bottom" : "Top")
                                .font(.caption.weight(.semibold))
                        } else if model.placed.contains(part.ref), model.tab != .test {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.green)
                                .accessibilityLabel("Placed")
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

// MARK: Part details

private struct InfoPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let checkpoint = model.checkpoint {
                    CheckpointNote(text: checkpoint)
                }
                if let part = model.current, let group = model.currentGroup {
                    PartHeadline(part: part)
                    // Left out when it would only repeat the package name above it.
                    if part.footprint != part.sizeLabel, !part.value.isEmpty {
                        Text(part.footprint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Divider()
                    Label("\(part.isBottom ? "Bottom" : "Top") side · \(part.isTHT ? "through-hole" : "surface-mount")",
                          systemImage: part.isBottom ? "square.bottomhalf.filled" : "square.tophalf.filled")
                    PickCount(part: part, group: group)
                    JumperNote(part: part)
                    PolarityNote(part: part)
                    NetList(part: part)
                    MarkingNote(part: part)
                    Divider()
                    NoteEditor(ref: part.ref)
                } else {
                    SideFinished()
                }
                if !model.modelSummary.isEmpty || model.warning != nil || model.voiceMessage != nil {
                    Divider()
                    ForEach([model.voiceMessage, model.warning, model.modelSummary].compactMap { $0 }.filter { !$0.isEmpty },
                            id: \.self) { line in
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 340)
    }
}

/// Shown when nothing is left to place on the side being assembled. The board is never turned over from
/// here by itself: the person at the bench turns the real board first, then says so.
private struct SideFinished: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let bottom = model.isBottomSide
        let side = bottom ? "bottom" : "top", other = bottom ? "top" : "bottom"
        let total = model.total(bottom: bottom), left = model.remaining(bottom: !bottom)
        if model.allPlaced {
            Text("All parts placed")
                .font(.title.bold())
            Text("\(model.plan.steps.count) parts on board \(model.state.unit + 1). Inspect every joint, check for solder bridges, and clean off the flux.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Start Testing") { model.tab = .test }
                    .help("Go to the power-up test for this board (⌘5)")
                if model.testPlan != nil {
                    Button("Open Test Plan") { model.openTestPlan() }
                }
            }
        } else {
            Text(total == 0 ? "Nothing to place on the \(side) side" : "\(bottom ? "Bottom" : "Top") side finished")
                .font(.title.bold())
                .fixedSize(horizontal: false, vertical: true)
            if total > 0 {
                Text("All \(total) parts on the \(side) side are placed. Inspect the joints and check for solder bridges before you turn the board over.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("\(left) \(left == 1 ? "part is" : "parts are") left on the \(other) side. Turn the board over on the bench, then turn it here.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Turn to \(bottom ? "Top" : "Bottom") Side") { model.turn(toBottom: !bottom) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}

/// Type that is read from across the bench: a value, a package, a voltage. The sizes are fixed on purpose,
/// because the distance to the screen sets them, not the reader's text-size setting.
extension Font {
    static func bench(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight)
    }
}

/// A small copy of a marker drawn on the 3D board, put beside the words that explain it. The dark ground is
/// the 3D view's own, so the marker looks here as it does there, in a light window too.
private struct MarkerKey: View {
    enum Mark {
        /// The red dot at the cathode, positive pad or pin 1.
        case dot
        /// The blue outline round a jumper's two pads.
        case pads
        /// A probe tag: "V" in red or "COM" in white.
        case tag(String, isRed: Bool)
    }

    let mark: Mark

    private static let ground = Color(white: 0.11)
    private static let red = Color(.sRGB, red: 1, green: 0.15, blue: 0.15)
    private static let blue = Color(.sRGB, red: 0.1, green: 0.85, blue: 1)

    var body: some View {
        Group {
            switch mark {
            case .dot:
                Circle()
                    .fill(Self.red)
                    .frame(width: 9, height: 9)
                    .frame(width: 22, height: 22)
            case .pads:
                HStack(spacing: 3) {
                    ForEach(0..<2, id: \.self) { _ in
                        Rectangle()
                            .strokeBorder(Self.blue, lineWidth: 1.5)
                            .frame(width: 6, height: 10)
                    }
                }
                .frame(width: 22, height: 22)
            case .tag(let text, let isRed):
                Text(text)
                    .font(.bench(12))
                    .foregroundStyle(isRed ? Self.red : Color(white: 0.97))
                    .padding(.horizontal, 5)
                    .frame(minWidth: 22, minHeight: 22)
            }
        }
        .background(Self.ground, in: RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}

/// What to look for on the reel or bag: value first, then package size.
private struct PartHeadline: View {
    let part: Component

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(part.ref)
                    .font(.bench(22, .semibold))
                Spacer()
                Text(part.kindName)
                    .foregroundStyle(.secondary)
            }
            Text(part.value.isEmpty ? part.footprint : part.value)
                .font(.bench(46))
                .minimumScaleFactor(0.4)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if let size = part.sizeLabel {
                    Text(size)
                        .font(.bench(32, .semibold))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(part.dimensions)
                        .font(.title3)
                    if part.pinCount > 2 {
                        Text("\(part.pinCount) pins")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// How many of this part to take out before starting the run of identical parts.
private struct PickCount: View {
    @EnvironmentObject private var model: AppModel
    let part: Component
    let group: PartGroup

    var body: some View {
        let left = group.refs.filter { !model.placed.contains($0) }.count
        let onBoard = model.boardQuantity(of: part)
        HStack(alignment: .center, spacing: 12) {
            Text("×\(group.refs.count)")
                .font(.bench(34))
                .monospacedDigit()
            VStack(alignment: .leading, spacing: 2) {
                Text(group.refs.count == 1 ? "Take 1 of these" : "Take \(group.refs.count) of these")
                    .font(.headline)
                // Said only when it adds something: some are already on the board, or the other side has more.
                let more = [left < group.refs.count ? "\(left) still to place" : nil,
                            onBoard > group.refs.count ? "\(onBoard) on the whole board" : nil].compactMap { $0 }
                if !more.isEmpty {
                    Text(more.joined(separator: " · "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A warning that must not be missed: which way round a part goes, or that power is about to go on.
/// These are the only filled blocks in a panel. Everything else is plain type.
private struct Warning<Content: View>: View {
    let color: Color
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) { content }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// A plain note: a headline with what it refers to, and the detail under it.
private struct Note<Lead: View, Content: View>: View {
    @ViewBuilder let lead: Lead
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            lead
            VStack(alignment: .leading, spacing: 4) { content }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CheckpointNote: View {
    @EnvironmentObject private var model: AppModel
    let text: String

    var body: some View {
        Note {
            Image(systemName: "pause.circle.fill")
                .font(.title3)
                .foregroundStyle(.yellow)
                .accessibilityHidden(true)
        } content: {
            Text("Checkpoint")
                .font(.headline)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if model.testPlan != nil {
                    Button("Open Test Plan") { model.openTestPlan() }
                }
                Button("Continue") { model.checkpoint = nil }
            }
        }
        Divider()
    }
}

/// Says which two pads of a multi-pad jumper footprint the link goes across.
private struct JumperNote: View {
    let part: Component

    var body: some View {
        if let jumper = part.jumper {
            let unused = part.pads.map(\.name).filter { $0 != jumper.a.name && $0 != jumper.b.name }
            Note {
                MarkerKey(mark: .pads)
            } content: {
                Text("Bridge pads \(jumper.a.name) and \(jumper.b.name)")
                    .font(.headline)
                Text("Solder the link across the two pads outlined in blue."
                     + (unused.isEmpty ? "" : " Leave pad \(unused.joined(separator: ", ")) empty."))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Says which way round the part goes and how to tell on the physical part.
private struct PolarityNote: View {
    let part: Component

    var body: some View {
        if let polarity = part.polarity {
            Warning(color: .red) {
                HStack(spacing: 8) {
                    MarkerKey(mark: .dot)
                    Text(polarity.title)
                        .font(.headline)
                }
                Text(polarity.detail)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if part.isReversible {
            Label(part.reversibleNote, systemImage: "arrow.left.arrow.right")
                .foregroundStyle(.secondary)
        }
    }
}

/// What each pad connects to, for checking a joint with a multimeter.
private struct NetList: View {
    let part: Component

    var body: some View {
        let nets = part.nets
        if !nets.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("Connections")
                    .font(.subheadline.weight(.semibold))
                if nets.count <= 8 {
                    ForEach(nets, id: \.pad) { entry in
                        row(entry.pad, entry.net)
                    }
                } else if let mark = part.polarity, let entry = nets.first(where: { $0.pad == mark.padName }) {
                    row(entry.pad, entry.net)
                    Text("\(nets.count - 1) more pins")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ pad: String, _ net: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(pad)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .frame(minWidth: 22, alignment: .trailing)
            Text(net.hasPrefix("unconnected-(") ? "not connected" : net)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
    }
}

private struct MarkingNote: View {
    @EnvironmentObject private var model: AppModel
    let part: Component

    var body: some View {
        let hint = Marking.hint(for: part)
        let hasDatasheet = part.datasheet?.hasPrefix("http") == true
        let canSearch = !["R", "RN", "C", "L", "FB"].contains(part.prefix)
        if hint != nil || hasDatasheet {
            VStack(alignment: .leading, spacing: 4) {
                if let hint {
                    Label(hint, systemImage: "character.textbox")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if hasDatasheet {
                        Button("Datasheet") { model.openDatasheet(part) }
                    }
                    if canSearch {
                        Button("Look Up Marking") { model.searchMarking(part) }
                            .help("Searches the web for this part's top marking code")
                    }
                }
            }
        }
    }
}

private struct NoteEditor: View {
    @EnvironmentObject private var model: AppModel
    let ref: String

    var body: some View {
        let note = model.note(for: ref)
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                ForEach(PartNote.Flag.allCases, id: \.self) { flag in
                    Button(flag.title, systemImage: flag.symbol) {
                        var changed = note
                        changed.flag = flag
                        model.setNote(changed, for: ref)
                    }
                }
            } label: {
                Label(note.flag == .none ? "Flag a Problem" : note.flag.title, systemImage: note.flag.symbol)
            }
            .fixedSize()
            TextField("Note for \(ref)", text: Binding(
                get: { model.note(for: ref).text },
                set: { text in
                    var changed = model.note(for: ref)
                    changed.text = text
                    model.setNote(changed, for: ref)
                }))
                .textFieldStyle(.roundedBorder)
        }
    }
}

private struct ControlBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        // Progress is counted on the side being assembled; the board menu has the count for the whole board.
        let bottom = model.isBottomSide
        let total = model.total(bottom: bottom), done = total - model.remaining(bottom: bottom)
        let isDone = model.current == nil
        HStack(spacing: 12) {
            Button("Back", systemImage: "chevron.left") { model.back() }
                .disabled(!model.canGoBack)
                .help("Go back and un-mark the previous part (← or Page Up)")
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .accessibilityLabel("\(bottom ? "Bottom" : "Top") side progress")
            Text("\(bottom ? "Bottom" : "Top") \(done) / \(total)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button("Skip", systemImage: "chevron.right") { model.skip() }
                .disabled(isDone)
                .help("Come back to this part later (→)")
            Button("Placed · Next", systemImage: "checkmark") { model.markPlaced() }
                .buttonStyle(.borderedProminent)
                .disabled(isDone)
                .help("Mark this part as soldered and show the next one (Space, Return or Page Down)")
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

// MARK: Test

/// The power-up checks in order, grouped by the block of the circuit each one verifies.
private struct TestList: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.checks.isEmpty {
            Text(model.testNote ?? "No checks for this board.")
                .foregroundStyle(.secondary)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollViewReader { proxy in
                List {
                    ForEach(sections, id: \.first) { section in
                        Section(section.title) {
                            ForEach(section.first..<section.end, id: \.self) { index in
                                TestRow(index: index)
                                    .id(index)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: model.testIndex) { _, index in
                    withAnimation { proxy.scrollTo(index, anchor: .center) }
                }
                .onAppear {
                    // A long plan reopens part-way down; bring the current check into view.
                    DispatchQueue.main.async { proxy.scrollTo(model.testIndex, anchor: .center) }
                }
            }
        }
    }

    /// Runs of consecutive checks that belong to the same block.
    private var sections: [(title: String, first: Int, end: Int)] {
        var out: [(title: String, first: Int, end: Int)] = []
        for (index, check) in model.checks.enumerated() {
            if let last = out.last, last.title == check.block {
                out[out.count - 1].end = index + 1
            } else {
                out.append((check.block, index, index + 1))
            }
        }
        return out
    }
}

private struct TestRow: View {
    @EnvironmentObject private var model: AppModel
    let index: Int

    var body: some View {
        let check = model.checks[index]
        let isCurrent = index == model.testIndex
        let verdict = model.verdict(for: check)
        RowButton(isCurrent: isCurrent, action: { model.selectCheck(index) }) {
            HStack {
                // The mark says how the check went; the highlight says which row is the current one.
                Image(systemName: verdict == true ? "checkmark.circle.fill" : verdict == false ? "xmark.circle.fill"
                      : isCurrent ? "arrow.right.circle.fill" : "circle")
                    .foregroundStyle(verdict == true ? Color.green : verdict == false ? Color.red : isCurrent ? Color.orange : Color.secondary)
                    .accessibilityLabel(verdict == true ? "Passed" : verdict == false ? "Failed" : isCurrent ? "Current" : "Not done")
                VStack(alignment: .leading, spacing: 1) {
                    Text(check.name)
                        .fontWeight(isCurrent ? .semibold : .regular)
                        .lineLimit(1)
                    Text(check.kind == .short ? "No short to ground"
                         : model.expected(for: check).map { "Expect " + TestCheck.format($0) } ?? "Expected voltage not set")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let measured = model.result(for: check)?.measured {
                    Text(TestCheck.format(measured))
                        .monospacedDigit()
                        .foregroundStyle(verdict == false ? Color.red : Color.secondary)
                }
            }
        }
    }
}

/// What to measure for the current check, where to put the probes, and what it should read.
private struct TestPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let part = model.selectedPart {
                    PartCard(part: part)
                } else if let check = model.currentCheck {
                    HStack(alignment: .firstTextBaseline) {
                        Text(check.block)
                            .lineLimit(1)
                        Spacer()
                        Text("Check \(model.testIndex + 1) of \(model.checks.count)")
                            .monospacedDigit()
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    Text(check.name)
                        .font(.bench(22, .semibold))
                        .lineLimit(2)
                    if check.kind == .short {
                        shortCheck(check)
                    } else {
                        voltageCheck(check)
                    }
                } else {
                    Text("Nothing to Test")
                        .font(.title.bold())
                    Text(model.testNote ?? "No checks could be worked out for this board.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.testPlan != nil {
                    Divider()
                    Text("A written test plan was found next to the board file.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Open Test Plan") { model.openTestPlan() }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 340)
    }

    @ViewBuilder
    private func shortCheck(_ check: TestCheck) -> some View {
        let verdict = model.verdict(for: check)
        Text("No short")
            .font(.bench(46))
        Text("Power off · meter on continuity")
            .font(.title3)
        ForEach(check.notes, id: \.self) { line in
            Label(line, systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        probes(check)
        Text("It passes if the meter stays silent, or reads more than about 10 Ω. A short beep that stops is only the capacitors charging.")
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        if let verdict {
            Label(verdict ? "Passed: no short" : "Failed: shorted to ground",
                  systemImage: verdict ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.headline)
                .foregroundStyle(verdict ? Color.green : Color.red)
        }
        if verdict == false {
            hints(["Do not power the board until this is found.",
                   "Look for solder bridges on the fine-pitch parts on this rail"
                       + (check.consumers.isEmpty ? "." : ": \(check.consumers.joined(separator: ", "))."),
                   "Check that diodes and polarised capacitors on this rail are the right way round."])
        }
    }

    @ViewBuilder
    private func voltageCheck(_ check: TestCheck) -> some View {
        let expected = model.expected(for: check)
        let verdict = model.verdict(for: check)
        let reading = model.result(for: check)?.measured
        Text("Should read")
            .font(.callout)
            .foregroundStyle(.secondary)
        Text(expected.map(TestCheck.format) ?? "Not set")
            .font(.bench(46))
            .monospacedDigit()
            .minimumScaleFactor(0.4)
            .lineLimit(1)
        if let limits = model.limits(for: check) {
            Text("Pass between \(String(format: "%.2f", limits.lowerBound)) and \(TestCheck.format(limits.upperBound))")
                .font(.title3)
                .monospacedDigit()
        } else {
            Text(check.unknownNote ?? "The design does not say what this point should read. Type it under Expected below.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let datasheet = check.datasheet, let url = URL(string: datasheet) {
                Button("Open Datasheet") { NSWorkspace.shared.open(url) }
            }
        }
        if model.checks.first(where: { $0.kind == .voltage })?.id == check.id {
            powerNotice
        }
        probes(check)

        HStack(alignment: .firstTextBaseline) {
            Text("Reading")
                .font(.headline)
            TextField("0.00", text: $model.measuredText)
                .textFieldStyle(.roundedBorder)
                .font(.title3.monospacedDigit())
                .frame(width: 96)
                .onSubmit { model.recordMeasurement() }
            Text("V")
                .font(.headline)
            Button("Record") { model.recordMeasurement() }
                .help("Save this reading and judge it against the limits (Return)")
        }
        if let problem = model.entryProblem {
            Text(problem)
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let verdict {
            Label((verdict ? "Passed" : "Failed") + (reading.map { ": read " + TestCheck.format($0) } ?? ""),
                  systemImage: verdict ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.headline)
                .foregroundStyle(verdict ? Color.green : Color.red)
        } else if let reading {
            Label("Recorded \(TestCheck.format(reading)). Set the expected voltage to judge it, or press Pass or Fail yourself.",
                  systemImage: "questionmark.circle")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        if verdict == false {
            hints(failureHints(check, reading: reading))
        }

        Divider()
        ForEach(facts(check), id: \.self) { line in
            Text(line)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack(alignment: .firstTextBaseline) {
            Text("Expected")
            TextField("volts", text: $model.expectedText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
                .onSubmit { model.setExpected() }
            Text("V")
            Button("Set") { model.setExpected() }
        }
        Text(model.isExpectedOverridden(check)
             ? "Typed in by you. Clear the field and press Set to go back to the design's value."
             : expected == nil ? "Not known from the design."
             : check.nominalSource ?? "Same as \(model.checkName(forNet: check.follows ?? check.terms.first?.net ?? "")).")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Shown on the first powered check: the point where the board is switched on.
    private var powerNotice: some View {
        let shorted = model.checks.contains { $0.kind == .short && model.verdict(for: $0) == false }
        let untested = model.checks.contains { $0.kind == .short && model.verdict(for: $0) == nil }
        return Warning(color: shorted ? .red : .yellow) {
            Label(shorted ? "A short check failed" : "Connect power now", systemImage: shorted ? "xmark.octagon.fill" : "bolt.fill")
                .font(.headline)
            Text(shorted ? "Do not power the board until the short is fixed."
                 : untested ? "Some short checks are not done yet. Finish them before powering the board for the first time."
                 : "From here on the board is powered. Use a current-limited supply if you have one.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func probes(_ check: TestCheck) -> some View {
        let red = model.probe(for: check), black = model.ground(for: check)
        // Each probe is introduced by the tag it carries on the board.
        return VStack(alignment: .leading, spacing: 10) {
            Divider()
            Note {
                MarkerKey(mark: .tag("V", isRed: true))
            } content: {
                Text("Red probe: \(red.label)")
                    .font(.headline)
                Text("\(red.sideNote). Ringed in green and tagged V.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Show It") { model.showProbePoint() }
                        .accessibilityLabel("Show the red probe's pad")
                    if model.isProbeMoved(check) {
                        Button("Use Suggested Pad") { model.resetProbe() }
                            .help("Go back to \(check.probe.label), the pad the plan suggests")
                    }
                }
            }
            Note {
                MarkerKey(mark: .tag("COM", isRed: false))
            } content: {
                Text("Black probe: \(black.label)")
                    .font(.headline)
                Text("Ground. \(black.sideNote). Tagged COM.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Show It") { model.showGroundPoint() }
                        .accessibilityLabel("Show the black probe's pad")
                    if model.isGroundMoved {
                        Button("Use Suggested Pad") { model.resetGround() }
                            .help("Go back to \(check.ground.label), the pad the plan suggests")
                    }
                }
            }
            Text("Click any part on the board, or find it by name, to see what its pads should read or to measure there instead.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
        }
    }

    private func hints(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("What to check")
                .font(.headline)
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•")
                    Text(line)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
            }
        }
    }

    /// Where the voltage comes from and what it feeds.
    private func facts(_ check: TestCheck) -> [String] {
        var lines: [String] = []
        if let source = check.source {
            lines.append("Made by \(source)" + (check.inputs.isEmpty ? "." : " from \(TestPlanner.list(check.inputs))."))
        }
        if let follows = check.follows {
            lines.append("Joined to \(model.checkName(forNet: follows))"
                         + (check.via.isEmpty ? "." : " through \(TestPlanner.list(check.via))."))
        }
        if let entry = check.entry {
            lines.append("Comes in on \(entry). It only reads this while power is connected there.")
        }
        if !check.consumers.isEmpty {
            lines.append("Powers \(check.consumers.joined(separator: ", ")).")
        }
        return lines + check.notes
    }

    private func failureHints(_ check: TestCheck, reading: Double?) -> [String] {
        var lines = ["Switch the power off before touching the board with an iron."]
        if let reading, let expected = model.expected(for: check), abs(expected) > 0.5, abs(reading) > 0.2,
           (reading < 0) != (expected < 0), check.hints.isEmpty {
            lines.append("The sign is wrong. Check that the meter's probes are the right way round.")
        }
        if let source = check.source {
            lines.append("Check \(source): right way round, and every pin soldered."
                         + (check.inputs.isEmpty ? "" : " Its input, \(TestPlanner.list(check.inputs)), should already have passed."))
        }
        if let follows = check.follows {
            let name = model.checkName(forNet: follows)
            lines.append(check.via.isEmpty ? "Check the link to \(name)."
                         : "Check \(TestPlanner.list(check.via)), which \(check.via.count == 1 ? "joins" : "join") this point to \(name).")
        }
        if let entry = check.entry {
            lines.append("Check that the supply is on and connected at \(entry).")
        }
        lines += check.hints
        if !check.consumers.isEmpty {
            lines.append("A part fitted the wrong way round can pull the rail down. Feel for one getting warm: \(check.consumers.joined(separator: ", ")).")
        }
        return lines
    }
}

/// The part clicked on the board: what each of its pads should read, and a way to measure at any of them.
private struct PartCard: View {
    @EnvironmentObject private var model: AppModel
    let part: Component

    var body: some View {
        let pins = model.selectedPins
        let listed = pins.filter { $0.role != .signal }
        let signals = pins.count - listed.count
        HStack(alignment: .firstTextBaseline) {
            Text("Part picked on the board")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Done") { model.pick(nil) }
                .keyboardShortcut(.cancelAction)
                .help("Go back to the current check (Esc)")
        }
        Text("\(part.ref) · \(part.value)")
            .font(.bench(22, .semibold))
            .lineLimit(2)
        Text("\(part.kindName) · \(part.isBottom ? "Bottom side" : "Top side")")
            .font(.callout)
            .foregroundStyle(.secondary)
        if listed.isEmpty {
            Text("None of this part's pads is on a supply rail or on a point the test plan checks.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("What its pads should read")
                .font(.headline)
                .padding(.top, 4)
            ForEach(listed) { pin in row(pin) }
        }
        if signals > 0 {
            Text(signals == 1 ? "One more net on this part carries a signal, which a multimeter cannot judge."
                 : "\(signals) more nets on this part carry signals, which a multimeter cannot judge.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func row(_ pin: PartPin) -> some View {
        let title = pin.label + (pin.function.isEmpty ? "" : " (\(pin.function))")
        switch pin.role {
        case .check(let index):
            let check = model.checks[index]
            let verdict = model.verdict(for: check)
            let reading = model.result(for: check)?.measured
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.headline)
                    Spacer()
                    Text(check.kind == .short ? "No short" : model.expected(for: check).map(TestCheck.format) ?? "Not set")
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                }
                Text(pin.net + " · check \(index + 1)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if check.kind == .voltage, let limits = model.limits(for: check) {
                    Text("Pass between \(String(format: "%.2f", limits.lowerBound)) and \(TestCheck.format(limits.upperBound))")
                        .font(.callout)
                }
                if let verdict {
                    Label((verdict ? "Passed" : "Failed") + (reading.map { ": read " + TestCheck.format($0) } ?? ""),
                          systemImage: verdict ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(verdict ? Color.green : Color.red)
                } else if let reading {
                    Text("Read \(TestCheck.format(reading)), not judged yet")
                        .font(.callout)
                }
                Button(model.isProbe(pin) ? "Go to This Check" : "Measure Here") { model.measure(at: pin) }
                    .help(model.isProbe(pin) ? "Open check \(index + 1), which is measured at this pad"
                          : "Open check \(index + 1) with the red probe on this pad")
            }
        case .ground:
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.headline)
                    Spacer()
                    Text("Ground")
                        .font(.title3.weight(.bold))
                }
                Text(pin.net)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if model.isProbe(pin) {
                    Text("The black probe goes here.")
                        .font(.callout)
                } else {
                    Button("Put the Black Probe Here") { model.useAsGround(pin) }
                        .help("Use this pad as the ground point for every check")
                }
            }
        case .signal:
            EmptyView()
        }
    }
}

private struct TestBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let total = model.checks.count
        let summary = model.testSummary
        let isShort = model.currentCheck?.kind == .short
        HStack(spacing: 12) {
            Button("Back", systemImage: "chevron.left") { model.previousCheck() }
                .disabled(model.testIndex == 0)
                .help("Go to the previous check (← or Page Up)")
            ProgressView(value: Double(summary.passed), total: Double(max(total, 1)))
            Text("\(summary.passed) / \(total) passed" + (summary.failed > 0 ? " · \(summary.failed) failed" : ""))
                .monospacedDigit()
                .foregroundStyle(summary.failed > 0 ? Color.red : Color.secondary)
            Button("Skip", systemImage: "chevron.right") { model.nextCheck() }
                .disabled(model.testIndex + 1 >= total)
                .help("Go to the next check without recording a result (→)")
            // While a part is picked the check is out of sight, so it cannot be passed or failed by accident.
            Button(isShort ? "Shorted" : "Fail", systemImage: "xmark") { model.markCheck(passed: false) }
                .disabled(total == 0 || model.selectedRef != nil)
                .help("Record that this check failed")
            Button(isShort ? "No Short · Next" : "Pass · Next", systemImage: "checkmark") { model.markCheck(passed: true) }
                .buttonStyle(.borderedProminent)
                .disabled(total == 0 || model.selectedRef != nil)
                .help("Record a pass and show the next check (Space, Return or Page Down)")
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

// MARK: Kit

/// A checklist of every distinct part to pull from stock before soldering starts.
private struct KitView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let rows = model.kitRows
        let boards = model.state.unitCount
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Take These Parts")
                        .font(.largeTitle.bold())
                    Spacer()
                    Button("Start Assembling", systemImage: "arrow.right") { model.tab = .assemble }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                Text("\(rows.filter { model.state.kitted.contains($0.id) }.count) of \(rows.count) lines pulled · "
                     + "\(rows.reduce(0) { $0 + $1.refs.count }) parts per board"
                     + (boards > 1 ? " · quantities shown for \(boards) boards" : ""))
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            List {
                ForEach(Dictionary(grouping: rows, by: \.kind).sorted { $0.key < $1.key }, id: \.key) { kind, lines in
                    Section(kind) {
                        ForEach(lines) { line in
                            row(line, boards: boards)
                        }
                    }
                }
            }
        }
    }

    private func row(_ line: KitRow, boards: Int) -> some View {
        let pulled = model.state.kitted.contains(line.id)
        // One button per line, so a line is ticked off with a click, the keyboard or VoiceOver.
        return Button {
            model.toggleKitted(line.id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: pulled ? "checkmark.square.fill" : "square")
                    .font(.title2)
                    .foregroundStyle(pulled ? Color.green : Color.secondary)
                    .accessibilityHidden(true)
                Text("×\(line.refs.count * boards)")
                    .font(.bench(28))
                    .monospacedDigit()
                    .frame(width: 84, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(line.value.isEmpty ? line.footprint : line.value)
                            .font(.title3.weight(.semibold))
                        // Two lines can differ only by package, so it is as dark as the value.
                        if let size = line.sizeLabel {
                            Text(size)
                                .font(.title3)
                        }
                    }
                    Text(line.refs.joined(separator: " "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
            }
            .opacity(pulled ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(pulled ? .isSelected : [])
        .accessibilityHint(pulled ? "Pulled from stock" : "Not pulled yet")
    }
}

// MARK: Order

/// Choose a ready-made order or drag groups into your own.
private struct OrderView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Assembly Order")
                    .font(.largeTitle.bold())
                Picker("Start from", selection: Binding(get: { model.state.preset }, set: { model.setPreset($0) })) {
                    ForEach(OrderPreset.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 460)
                HStack {
                    Text(model.state.customOrder == nil
                         ? "The guide works on one side at a time. Drag a group to move it earlier or later on its side."
                         : "You have rearranged the groups by hand.")
                        .foregroundStyle(.secondary)
                    if model.state.customOrder != nil {
                        Button("Undo My Changes") { model.resetOrder() }
                    }
                }
            }
            .padding(16)
            List {
                ForEach([false, true], id: \.self) { bottom in
                    let groups = model.plan.groups.filter { $0.stage.isBottom == bottom }
                    if !groups.isEmpty {
                        Section(bottom ? "Bottom side" : "Top side") {
                            ForEach(Array(groups.enumerated()), id: \.element.id) { offset, group in
                                row(group, number: offset + 1)
                            }
                            .onMove { model.moveGroups(bottom: bottom, from: $0, to: $1) }
                        }
                    }
                }
            }
        }
    }

    private func row(_ group: PartGroup, number: Int) -> some View {
        HStack {
            Text("\(number).")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            Text(group.value.isEmpty ? group.footprint : group.value)
                .fontWeight(.semibold)
            Text(group.sizeLabel ?? group.footprint)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Text(group.stage == .topTHT || group.stage == .bottomTHT ? "Through-hole" : "SMD")
                .foregroundStyle(.secondary)
            Text("×\(group.refs.count)")
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
    }
}

// MARK: Notes

/// Every part with a flag or note on the current board.
private struct NotesView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let refs = model.notedRefs
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Notes for Board \(model.state.unit + 1)")
                    .font(.largeTitle.bold())
                Text(refs.isEmpty ? "No flags or notes yet. Add them from a part's details while assembling."
                                  : "Click a part to go to it.")
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            List(refs, id: \.self) { ref in
                let note = model.note(for: ref)
                RowButton(isCurrent: false, action: { model.jump(toRef: ref) }) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: note.flag == .none ? "note.text" : note.flag.symbol)
                            .foregroundStyle(.yellow)
                            .accessibilityHidden(true)
                        Text(ref)
                            .fontWeight(.semibold)
                            .frame(width: 60, alignment: .leading)
                        Text(model.component(ref)?.value ?? "")
                            .frame(width: 160, alignment: .leading)
                            .lineLimit(1)
                        if note.flag != .none {
                            Text(note.flag.title)
                        }
                        Text(note.text)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
        }
    }
}

// MARK: Bench display

/// A clean, large-type view of the current step for a second screen or an iPad used as one.
struct BenchView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            SceneContainer(controller: model.scene, isPrimary: false)
            if model.tab == .test, let check = model.currentCheck {
                let verdict = model.verdict(for: check)
                VStack(alignment: .leading, spacing: 6) {
                    Text(check.name)
                        .font(.bench(40, .semibold))
                        .lineLimit(1)
                    Text(check.kind == .short ? "No short" : model.expected(for: check).map(TestCheck.format) ?? "Not set")
                        .font(.bench(84))
                        .minimumScaleFactor(0.4)
                        .lineLimit(1)
                    Text("Red probe: \(model.probe(for: check).label)")
                        .font(.bench(30))
                        .foregroundStyle(.red)
                    Text("Black probe: \(model.ground(for: check).label)")
                        .font(.bench(30))
                    if let verdict {
                        Text(verdict ? "Passed" : "Failed")
                            .font(.bench(30))
                            .foregroundStyle(verdict ? Color.green : Color.red)
                    }
                    Text("Check \(model.testIndex + 1) / \(model.checks.count)")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: 560, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(20)
            } else if let part = model.current {
                VStack(alignment: .leading, spacing: 6) {
                    Text(part.ref)
                        .font(.bench(40, .semibold))
                    Text(part.value.isEmpty ? part.footprint : part.value)
                        .font(.bench(84))
                        .minimumScaleFactor(0.4)
                        .lineLimit(1)
                    Text([part.sizeLabel, part.kindName, part.isBottom ? "Bottom side" : "Top side"]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.bench(34))
                    if let jumper = part.jumper {
                        Text("Bridge pads \(jumper.a.name) and \(jumper.b.name)")
                            .font(.bench(30))
                            .foregroundStyle(.cyan)
                    }
                    if let polarity = part.polarity {
                        Text(polarity.title)
                            .font(.bench(30))
                            .foregroundStyle(.red)
                    }
                    if let group = model.currentGroup {
                        Text("Take ×\(group.refs.count)")
                            .font(.bench(30))
                    }
                    Text("\(part.isBottom ? "Bottom" : "Top") \(model.total(bottom: part.isBottom) - model.remaining(bottom: part.isBottom)) / \(model.total(bottom: part.isBottom))")
                        .font(.title2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: 560, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(20)
            } else if model.tab != .test {
                // Nothing left on this side. The board is turned over by hand, then in the main window.
                let bottom = model.isBottomSide
                let left = model.remaining(bottom: !bottom)
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.allPlaced ? "All parts placed" : "\(bottom ? "Bottom" : "Top") side finished")
                        .font(.bench(64))
                        .minimumScaleFactor(0.4)
                        .lineLimit(1)
                    if !model.allPlaced {
                        Text("\(left) left on the \(bottom ? "top" : "bottom") side. Turn the board over.")
                            .font(.bench(30))
                    }
                }
                .padding(20)
                .frame(maxWidth: 640, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(20)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
    }
}
