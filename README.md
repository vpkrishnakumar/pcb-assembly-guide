<h1 align="center">PCB Assembly Guide</h1>

<p align="center">
  A Mac app that walks you through hand-soldering a KiCad board, one part at a time, on a 3D view of the real board.
</p>

<p align="center">
  <img alt="Platforms: macOS app, Linux and Windows command line" src="https://img.shields.io/badge/platform-macOS%20%7C%20Linux%20%7C%20Windows-blue">
  <img alt="Swift 5.9+" src="https://img.shields.io/badge/Swift-5.9%2B-orange">
  <img alt="KiCad 10" src="https://img.shields.io/badge/KiCad-10-314cb0">
  <a href="LICENSE"><img alt="Licence: MIT" src="https://img.shields.io/badge/licence-MIT-green"></a>
</p>

![The Assemble view: the next part is ringed on the 3D board, with its value, package and pin-1 position](docs/screenshots/assemble-ic.png)

Open a `.kicad_pcb` file and the app shows you which part to pick up, where it goes and which way round. Press Space when it is soldered and it moves to the next one.

It reads the board file directly, so there is no BOM export, plugin or position file to prepare. It never writes to your KiCad project.

## Features

- **3D board, one part at a time.** The board is rendered with KiCad's own 3D models. The part to place is ringed in green and the camera moves to it. Parts already soldered stay on the board, so the screen matches what is on your bench.
- **Big value and package.** The value (`470R`, `100nF`) and size (`0402`, `QFN-32`) are shown large enough to read from across the bench, with the body dimensions in millimetres.
- **Polarity and pin 1.** Diodes, LEDs, polarised capacitors and ICs get a red dot on the board at the cathode, positive pad or pin 1, plus a plain-language note on how to find that mark on the part. Parts that fit either way round say so.
- **Kit list first.** A new board opens on a pick list with the quantity of every value, so you can take the right number of each part before you start.
- **One side at a time.** A **Top / Bottom** switch turns the board over, and the guide steps through the parts of the side that is up. When a side is finished it says so and waits for you to turn the board. It never turns the board by itself.
- **Sensible order.** On each side: surface-mount before through-hole, ICs first, then small to large. Identical parts are grouped and walked in a short path across the board. Pick the other preset or drag groups into your own order.
- **Flat view.** A top-down view that matches the silkscreen drawing, for when the perspective view is harder to read.
- **Marking hints.** Shows the code printed on a resistor (`471`, `4700`) and warns when a part is normally unmarked.
- **Jumper links.** For three-pad solder jumpers with a value such as `0R (pads 2-3)`, the two pads to bridge are highlighted.
- **Connections.** Lists the nets on each pad, so you can check a joint with a multimeter.
- **Power-up test.** When the board is built, a Test tab works out a test plan from the board and walks you through it with a multimeter, one block at a time: the supply rails, then each chip's input, enable, feedback, reference and clock points. It shows where the red and black probes go, what voltage to expect, and whether your reading passes. Click any part to see what its pads should read. See [Testing the board](#testing-the-board).
- **Find any part.** Type a reference such as `R101` or `C12`, a value or a package, and press Return to go to it. Or click the part on the 3D board.
- **Notes and flags.** Mark a part as out of stock, needing rework or substituted, and review them all on the Notes tab.
- **Several boards.** Build a batch from one design. Progress and notes are kept per physical board.
- **Bench display.** A second window with very large type for a spare monitor.
- **Hands-free stepping.** Space, Return, arrow keys and Page Up/Down all work, so a foot pedal or presenter clicker does too.
- **Voice control (experimental).** Say "next", "back" or "skip". This has had little testing; please report problems.
- **Progress is saved.** Close the app mid-board and it reopens where you stopped.
- **KiCad plugin.** A toolbar button in KiCad's PCB editor makes the web guide for the open board. See [KiCad plugin](#kicad-plugin).
- **Web guide export.** Save the whole guide as one HTML file and send it to anyone. It opens in any browser on any device, with no app and no KiCad. See [Sharing a guide](#sharing-a-guide).

## Screenshots

| | |
|---|---|
| ![Kit list with the quantity of each part](docs/screenshots/kit.png) **Kit** shows how many of each part to take | ![A polarised LED with the cathode marked](docs/screenshots/assemble-led.png) **Polarity** marks the cathode in red |
| ![A resistor step with its marking code](docs/screenshots/assemble-resistor.png) **Resistors** show the printed code | ![Flat top-down view](docs/screenshots/flat.png) **Flat view** matches the silkscreen |
| ![Assembly order list](docs/screenshots/order.png) **Order** can be rearranged by dragging | ![Bench display window with large type](docs/screenshots/bench.png) **Bench display** for a second screen |

The board in the screenshots is the [RoyalBlue54L Feather](https://github.com/Lords-Boards/RoyalBlue54L-Feather) by Lord's Boards, one of KiCad's demo projects, released under CERN-OHL-P v2.

## Requirements

- macOS 14 (Sonoma) or later.
- [KiCad](https://www.kicad.org/download/macos/) installed in `/Applications`. The app uses KiCad's `kicad-cli` to export the board's 3D model and reads KiCad's standard 3D model library. It was developed against KiCad 10.
- To build: the Swift toolchain, either from Xcode or the Command Line Tools (`xcode-select --install`). Xcode itself is not needed.

Without KiCad the app still opens a board and guides you through it, but it draws a plain slab with boxes for the parts.

## Build and install

```sh
git clone https://github.com/vpkrishnakumar/pcb-assembly-guide.git
cd pcb-assembly-guide
./build.sh install
```

`./build.sh` builds `build/PCB Assembly Guide.app`. Adding `install` also copies it to `/Applications`.

The app is ad-hoc signed. If you copy a build to another Mac, right-click it and choose Open the first time.

## Linux and Windows

The Mac app's window does not run on other systems, but the guide does. A small command-line tool reads the board and writes the same web guide, then opens it in your browser:

```sh
git clone https://github.com/vpkrishnakumar/pcb-assembly-guide.git
python3 pcb-assembly-guide/cli/pcb_assembly_guide.py my-board.kicad_pcb
```

It needs Python 3.8 or later and nothing else: no packages to install. On Windows use `py` instead of `python3`.

With KiCad 8 or later installed, the page shows the board in 3D. The tool looks for `kicad-cli` on your `PATH`, then in the usual install locations (including the snap and Flatpak packages). If yours is somewhere else, set `KICAD_CLI=/path/to/kicad-cli`. Without KiCad you still get the full guide, with parts drawn as simple boxes.

| Option | Effect |
|---|---|
| `-o guide.html` | Where to write the page. The default is `<board>-assembly-guide.html` in the current folder. |
| `--order smallest-first` | Order of the parts on each side: `smd-first` (default: ICs first, then smallest to largest) or `smallest-first`. Which side to work on is chosen in the guide. |
| `--no-3d` | Skip the KiCad export and draw simple boxes. |
| `--no-fill` | Do not borrow KiCad library models for chip parts that have none. |
| `--no-open` | Do not open the browser afterwards. |

The tool never writes into your KiCad project; exports are cached in `~/.cache/pcb-assembly-guide`.

It runs on macOS too, and produces the same page as the app's **Export Web Guide**. Automated tests check that the two agree.

## KiCad plugin

The same guide is one click away inside KiCad. The plugin adds an **Assembly Guide** button to the PCB editor's toolbar; it asks for the order of the parts and where to save the page, then opens the guide in your browser. It works on macOS, Linux and Windows.

To install it:

1. In KiCad's main window open **Plugin and Content Manager**. On the **Plugins** tab find **PCB Assembly Guide**, press **Install**, then **Apply Pending Changes**. It is listed in KiCad's official repository.
2. Open a board in the PCB editor. The button is on the top toolbar, and under **Tools > External Plugins**.

To install from a file instead, download `pcb-assembly-guide-kicad-plugin-<version>.zip` from the [latest release](https://github.com/vpkrishnakumar/pcb-assembly-guide/releases/latest) and choose **Install from File…** in the Plugin and Content Manager. To build the file yourself, run `python3 kicad-plugin/package.py`; it is written to `build/`.

The guide is made from the board file as last saved, and the page is the only file the plugin writes. The plugin uses KiCad's older Python plugin interface, which KiCad 10 still supports; it has been tried with KiCad 10 on macOS only so far.

## Using it

1. Open a `.kicad_pcb` file with the folder button, **File > Open Board…** (⌘O), or by dragging it onto the window. The first load takes a few seconds while KiCad exports the 3D model. Later loads use a cache.
2. On the **Kit** tab, take the listed quantity of each part and tick each line off. Then choose **Start Assembling**.
3. On the **Assemble** tab, place the ringed part and press Space. Repeat.
4. When the panel says **Top side finished**, turn the board over on your bench, then choose **Bottom** in the toolbar. The guide carries on with the bottom-side parts.

### Working on one side

The **Top / Bottom** switch in the toolbar (⌘T) turns the board over. The step list, the progress bar and the keys all follow the side that is up, so Space never takes you to a part on the other side. To start with the bottom side, choose **Bottom** first.

The guide only turns the board for you when you ask for a part by name: a search result on the other side is marked **Top** or **Bottom**, and going to it turns the board to that side.

On each side the surface-mount parts come before the through-hole parts, with a checkpoint between them. If you solder the surface-mount parts of both sides before any through-hole part, turn the board over at that checkpoint.

### Finding a part

Type in the search field above the step list (⌘F): a reference such as `R101` or `C12`, a value such as `10k`, or a package such as `0402`. References are matched first. Press Return to go to the best match, or click any result. Escape clears the search.

### Keys

| Key | Action |
|---|---|
| Space, Return, Page Down | Part placed, go to the next |
| ←, Page Up | Go back one part |
| → | Skip this part for now |
| ⌘T | Turn the board over |
| ⌘F | Find a part |
| ⌘1 to ⌘5 | Assemble, Kit, Order, Notes, Test |
| ⇧⌘F | Flat view |
| ⌘B | Bench display |
| ⇧⌘E | Export web guide |
| ⌘O | Open a board |

Drag on the 3D view to orbit, scroll to zoom, and click a part to jump to it. A part that is not on the board yet can be clicked by its footprint. A click only picks parts on the side that is up.

On the Test tab the same keys step through the checks: Space, Return or Page Down records a pass and moves on, ← goes back, and → skips a check without recording anything. While a part is picked on the board, these keys only go back to the check. There the Top / Bottom switch only turns the view, and the view still goes to whichever side the next probe pad is on.

### Testing the board

When the board is built, the **Test** tab (⌘5) takes you through a first power-up with a multimeter.

![The Test tab: the pad for the red probe is ringed on the board, with the expected voltage and the reading](docs/screenshots/test.png)

The app reads the board's nets and works out the plan itself:

1. **Power off: short checks.** One for each supply rail, with the meter on continuity, so a solder bridge is found before it can do damage.
2. **Power on: each rail's voltage,** in the order the power flows. The supply input comes first, then each regulator's output, then the rails filtered from those. When a check fails, everything upstream of it has already passed.
3. **Power on: each block's own points.** These are listed under the chip they belong to, after the rails that feed it. They are the points that hold a steady voltage while the block works:

| Point | Example | What it should read |
|---|---|---|
| Battery | The connector a charger's `BAT` pin leads to | 3.0 V to 4.2 V for a lithium cell. Below zero means the battery is in backwards. |
| A chip's input behind a series part | A regulator's `IN` after a small resistor or ferrite | The same as the rail it comes from |
| A supply fed through a diode | A module's `VBUS` behind a Schottky diode | The rail less the diode's drop |
| Enable, reset and power-down pins | `EN`, `~RESET` or `~PWDN` with a pull-up | The rail the resistor goes to, with a note on what that level does |
| Feedback and other dividers | A regulator's `FB` pin | Worked out from the resistor values and the rail |
| Reference and internal-supply pins | `VREFP`, `VCAP1`, `DEC1`, a charge pump's `CP` | Not known from the board, so the app points you to the datasheet. Until you type a value, only a reading of 0 V fails. |
| A clock oscillator's output | `OUT` of a four-pad oscillator | About half its supply, because a meter set to DC averages the square wave |

For each check the 3D board shows where the red probe goes (ringed, tagged **V**) and where the black probe goes (tagged **COM**). The app picks test points first, then through-hole pins, then large pads, and avoids fine-pitch IC pins. The black probe stays on one ground point where it can.

Click any part on the board, or its pads, or find it by name in the search field, to pick it. The panel then lists what each of its pads should read: the rail or point the pad is on, the expected voltage, and the result if that check is already done. **Measure Here** opens that check with the red probe moved to the pad you picked, for when the suggested pad is hard to reach. A ground pad offers **Put the Black Probe Here**. Both choices are remembered for that board design, and **Use Suggested Pad** undoes them. Click an empty part of the board, or press **Done**, to go back to the current check.

Type the reading and press Return. It is judged against the expected voltage ±5 % (at least ±0.1 V) and saved for that physical board. A battery, a diode drop and a clock have wider limits of their own. A failed check lists what to look at: the regulator that makes the rail, its input, the parts the rail feeds, or the resistor, diode or capacitor that sets the point.

How the plan is worked out:

- **Rails.** A net is a supply rail if its name says so (`+3V3`, `VCC`, `VBUS`, `AVDD`) or it feeds power pins in the schematic.
- **Expected voltage.** It comes from the net name: `+3V3` is 3.3 V and `-2.5V` is −2.5 V. VBUS is taken as 5 V. A rail joined to another through a ferrite bead, inductor, fuse or small resistor is expected to read the same. Where the design does not say, type the value once under **Expected** and it is remembered for that board design.
- **Regulators.** A part with a pin named like an output (`OUT`, `VOUT`), fed from a rail on a pin named like an input (`VIN`, `IN`). A few power chips that only come in one output voltage are known by part number.
- **Each block's points.** They are found from schematic pin names (`EN`, `~RESET`, `FB`, `VREF`, `VCAP`, `BAT`) and from the resistors, diodes and capacitors on the pin's net. A divider's voltage is worked out from its resistor values, so it follows when you type a different voltage for its rail. A value typed for one chip's reference pin is also used for the same pin on the board's other chips of that type.
- **Left out.** Signal lines, including bus lines with pull-ups, because nothing on the board says what they should be doing. Also any net with a transistor, LED or op-amp output on it, where the resistors alone do not decide the voltage.

This is a first power-up check, not a full functional test. It covers what a multimeter can show and knows nothing about signals. The expected values come from names and resistor values, so confirm them against your schematic. If a Markdown file with "test" in its name sits next to the board file, the tab has a button to open it.

To print the plan without opening the app:

```sh
.build/release/PCBAssemblyGuide --tests board.kicad_pcb
```

### Sharing a guide

**File > Export Web Guide…** (⇧⌘E) writes a single `.html` file containing the 3D board, the step-by-step plan, the kit list and the polarity notes. Email it, put it on a shared drive or host it anywhere. The person building the board opens it in a browser on a Mac, Windows or Linux PC, a tablet or a phone. Nothing is installed and the page works offline.

| Desktop browser | Phone |
|---|---|
| ![The exported web guide in a desktop browser](docs/screenshots/web-guide.png) | ![The exported web guide at phone width](docs/screenshots/web-guide-phone.png) |

The page has the Assemble and Kit views, the Top / Bottom switch, search, click-to-jump, flat view and the same keys as the app; `/` puts the cursor in the search field. Progress is saved in that browser. Notes, batches of several boards, custom ordering, voice control and the power-up test are only in the Mac app.

The file is usually 5 to 15 MB, because the board's 3D model is inside it. The 3D view uses [three.js](https://threejs.org) (MIT), which is bundled into the page.

From the command line:

```sh
.build/release/PCBAssemblyGuide --export-web board.kicad_pcb guide.html
```

### What gets assembled

Footprints marked *Do not populate*, *Exclude from BOM* or *Board only* are left out, as are footprints with no pads.

### Parts without a 3D model

If a two-pad resistor, capacitor, inductor, ferrite, diode or LED has no 3D model assigned, the app borrows the matching model from KiCad's standard library, working on a private copy of the board. Other parts without a model are drawn as boxes the size of their footprint. You can turn the borrowing off under the gear menu.

## How it works

1. **Parse.** `SExpr.swift` and `KiCadBoard.swift` read the `.kicad_pcb` S-expressions into components with their position, side, pads, nets and schematic pin functions.
2. **Work out polarity.** The cathode, positive pad or pin 1 comes from the schematic pin function stored on each pad (`K`, `A`, `+`), falling back to pad 1.
3. **Export.** `BoardLoader.swift` runs `kicad-cli pcb export glb` and caches the result in `~/Library/Caches/PCBAssemblyGuide`. KiCad names each node in the export after its reference, which is how the app can show and hide individual parts.
4. **Render.** `GLB.swift` loads the export into SceneKit, and `BoardScene.swift` handles visibility, the highlight ring, the polarity marker and the camera.
5. **Plan.** `AssemblyPlan.swift` groups and orders the parts.
6. **Test.** `TestPlan.swift` finds the supply rails, the regulators between them, the other points of each block that hold a steady voltage, and a pad to probe on each.

The interface is SwiftUI (`Views.swift`) driven by one observable model (`AppModel.swift`). The app itself has no third-party dependencies. The exported web guide (`WebExport.swift`, `Resources/web/guide.html`) inlines three.js.

### Command-line mode

The binary can render a step without opening a window, which is useful for checking a board:

```sh
.build/release/PCBAssemblyGuide --snapshot board.kicad_pcb out.png 12          # step 12
.build/release/PCBAssemblyGuide --snapshot board.kicad_pcb out.png U3 --flat   # the step for U3, flat view
.build/release/PCBAssemblyGuide --snapshot board.kicad_pcb out.png all --list  # whole board, and print the plan
.build/release/PCBAssemblyGuide --snapshot board.kicad_pcb out.png all --test 7 # check 7 of the test plan
.build/release/PCBAssemblyGuide --snapshot board.kicad_pcb out.png all --pick-check # a click on every footprint picks its part
```

The app itself takes a few options after the board file: `--tab Test` opens on that tab, `--side bottom` on that side, `--part R5` at that part's step, `--find R1` with that typed in the search field, `--flat` in the flat view, `--check 7` on that check, `--select U3` with that part picked on the Test tab, and `--bench` opens the bench display as well.

## Known limitations

- Polarity comes from the schematic and footprint, not from the physical part. Always confirm against the datasheet for anything expensive or unfamiliar. In particular, a TVS diode drawn with a cathode in the schematic is marked as polarised even if the fitted part is bidirectional.
- Switches and some connectors get no orientation mark.
- The power-up test covers what a multimeter can show: supply rails and the steady points of each block. Its expected voltages come from net names, pin names and resistor values, so check them against the schematic before trusting a pass or a fail. Voltages a chip sets internally have to be typed in from its datasheet. Regulators whose pins are not named `OUT` or `VOUT`, such as some switching converters, are listed as plain rails without a source.
- IC top markings are not predicted; the app links to the datasheet instead.
- Voice control is experimental.
- The Mac app is developed and tested on Apple Silicon with KiCad 10 only.
- In the web guide a part that is not drawn yet is clicked by its body outline; the Mac app also takes a click on its pads.
- Guides made with version 1.0 had ready-made orders that mixed the two sides. They are gone: the side is chosen while assembling. A board saved with one of them opens with the default order.
- On Linux and Windows the guide runs in the browser; there is no native window. Notes, batches of boards, drag-to-reorder, voice control and the power-up test are Mac-only.
- The KiCad plugin makes the web guide; it does not embed the Mac app's window in KiCad. KiCad plans to retire the plugin interface it uses, and the plugin will need porting to the newer one when that happens.
- The Flatpak and snap KiCad packages are detected but have had little testing.

## Contributing

Issues and pull requests are welcome. If a board loads wrongly, a small `.kicad_pcb` that reproduces it helps most.

The board parsing, polarity and ordering logic exists twice: in Swift for the Mac app and in `cli/pcb_assembly_guide.py` for other systems. A change to one needs the same change in the other; the build checks that both write the same guide for `tests/fixtures/sample.kicad_pcb`. Run the tests with `python3 -m unittest discover -s tests`. The KiCad plugin (`kicad-plugin/`) is a thin dialog around the same Python file, which `package.py` copies into the plugin archive.

Note for contributors building without Xcode: the Command Line Tools do not ship the SwiftUI macro plugin, so `@State` does not compile. View state lives in `AppModel` as `@Published` properties for that reason.

## Licence

[MIT](LICENSE).

KiCad is a trademark of the KiCad project. This app is not affiliated with or endorsed by KiCad.
