// Chimera Modeler (macOS): the app and its menus.
import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var state: AppState?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        state?.autosaveNow()
        DesktopRender.shared.cancel()                   // a desktop picture still rendering: the app's own child, stopped with it
    }
}

@main
struct ChimeraModelerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState()

    init() {
        if Headless.run(CommandLine.arguments) { exit(0) }    // --selftest / --capture: no window
        if CommandLine.arguments.contains("--tour") { setvbuf(stdout, nil, _IOLBF, 0); print("tour: launching") }

    }

    var body: some Scene {
        WindowGroup("Chimera Modeler") {
            ContentView(state: state)
                .frame(minWidth: 1000, minHeight: 620)
                .onAppear { delegate.state = state }
        }
        .defaultSize(width: 1500, height: 920)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New") { state.newScene() }.keyboardShortcut("n")
                Button("Open…") { state.open() }.keyboardShortcut("o")
                Button("Import Mesh…") { state.importMesh() }.keyboardShortcut("i")
                Button("Grow a Plant…") { state.addPlantDialog() }.keyboardShortcut("g", modifiers: [.command, .shift])
                Menu("Add Light") {
                    Button("Point Light (a Bulb)") { state.addLight("point") }
                    Button("Spotlight") { state.addLight("spot") }
                    Button("Area Light (a Panel)") { state.addLight("area") }
                    Button("Light Fixture…") { state.showFixtures = true }.keyboardShortcut("l", modifiers: [.command, .shift])
                }
                Button("Architecture…") { state.showArchitecture = true }.keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Drawing") { state.toggleDrawing() }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button(state.deviation == nil ? "Deviation from the Selected Part" : "Deviation Overlay Off") { state.toggleDeviation() }
                    .keyboardShortcut("d", modifiers: [.command, .option]).disabled(state.deviation == nil && state.selectedPart == nil)
                Divider()
                Button("SpaceMouse…") { state.showSpaceMouse = true }
                OpenDesktopsButton()
                Divider()
                Button("Open the Demo") { state.loadBuiltIn(demoScene()) }
                Button("Open the Pool") { state.loadBuiltIn(poolScene()) }
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { state.save() }.keyboardShortcut("s")
                Button("Save As…") { state.save(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Export Image…") { state.exportPNG() }.keyboardShortcut("e", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { state.undo() }.keyboardShortcut("z").disabled(!state.canUndo)
                Button("Redo") { state.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!state.canRedo)
            }
            CommandMenu("Part") {
                Button("Duplicate") { state.duplicate() }.keyboardShortcut("d")
                Button("Delete") { state.deleteSelected() }.keyboardShortcut(.delete, modifiers: [])
                Button("Hide / Show") { state.toggleHidden() }
                Divider()
                Button("Earlier in the List") { state.moveSelected(-1) }.keyboardShortcut("[", modifiers: [])
                Button("Later in the List") { state.moveSelected(1) }.keyboardShortcut("]", modifiers: [])
                Divider()
                Button("Focus on It") { state.focusSelected() }
                Button("Frame Everything") { state.frameAll() }
                Button("Deselect") { state.select(nil) }.keyboardShortcut(.escape, modifiers: [])
                Divider()
                Button("Select All Parts") { state.selectAllParts() }
                Button("Group") { state.groupSelected() }.keyboardShortcut("g")
                Button("Ungroup") { state.ungroupSelected() }.keyboardShortcut("g", modifiers: [.command, .option])
                Button("Out a Level") { state.outOneLevel() }
                Button("Into the Group Above") { state.intoGroupAbove() }
            }
        }
        Window("Desktop Backgrounds", id: "desktops") {       // Desktops.swift: a picture per monitor
            DesktopsView(state: state)
        }
        .defaultSize(width: 1040, height: 880)
    }
}
