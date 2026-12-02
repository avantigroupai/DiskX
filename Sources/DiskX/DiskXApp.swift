import SwiftUI
import DiskXCore

/// The app entry point.
///
/// Menu commands are the discoverable half of a keyboard-first app: every bare-key
/// action in `KeyboardDispatch` that a newcomer would not guess also appears here
/// with its ⌘ equivalent. The standard Edit items are left intact so text fields
/// keep working — row-scoped ⌘A/⌘C are handled by the dispatcher only when no
/// field is focused.
@main
struct DiskXApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            MainWindowView(model: model)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1200, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Scan Folder…") { model.chooseFolder() }
                    .keyboardShortcut("o")
                Button("Rescan") { model.rescan() }
                    .keyboardShortcut("r")
                Divider()
                Button(model.phase == .scanning ? "Stop Scan" : "Scan Home") {
                    if model.phase == .scanning {
                        model.cancelScan()
                    } else {
                        model.startScan(path: NSHomeDirectory())
                    }
                }
                .keyboardShortcut(".")
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo Move to Trash") { model.undoLastTrash() }
                    .keyboardShortcut("z")
                    .disabled(model.undoStack.isEmpty)
            }
            // Standard Edit items stay intact for text fields; row-scoped ⌘A/⌘C/⌘⌫ are
            // handled by the key dispatcher when no field is focused.
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Find…") {
                    NotificationCenter.default.post(name: .diskxFocusSearch, object: nil)
                }
                .keyboardShortcut("f")
                Button("Copy Path") { model.copyPath() }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                Button(model.selectedIDs.count > 1 ? "Move \(model.selectedIDs.count) Items to Trash…" : "Move to Trash…") {
                    model.requestDelete()
                }
                .keyboardShortcut(.delete, modifiers: .command)
            }
            CommandMenu("Go") {
                Button("Enclosing Folder") { model.ascend() }
                    .keyboardShortcut(.upArrow, modifiers: .command)
                Button("Reveal in Finder") { model.revealInFinder() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Open") { model.openSelection() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Quick Look") { model.quickLook() }
                    .keyboardShortcut("y", modifiers: .command)
            }
            CommandMenu("Sort") {
                Picker("Show", selection: Binding(get: { model.listingFilter }, set: { model.selectListingFilter($0) })) {
                    ForEach(ListingFilter.allCases) { filter in
                        Text(filter.label).tag(filter)
                    }
                }
                Button(model.listingFilter == .allFiles ? "Switch to Reclaimable Only" : "Switch to All Files") {
                    model.toggleListingFilter()
                }
                Toggle("Show Hidden Files", isOn: $model.showHidden)
                    .keyboardShortcut(".", modifiers: [.command, .shift])
                Divider()
                Picker("Sort By", selection: Binding(get: { model.sortMode }, set: { model.selectSort($0) })) {
                    ForEach(SortMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                Divider()
                Picker("Direction", selection: $model.sortReversed) {
                    Text("Descending").tag(false)
                    Text("Ascending").tag(true)
                }
                Divider()
                Button("Reverse Sort Direction") { model.toggleSortDirection() }
                    .keyboardShortcut("s", modifiers: [.shift])
                Divider()
                Button("Top Files (flat)") { model.flatTop.toggle() }
                    .keyboardShortcut("t")
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") { model.cheatSheetVisible = true }
                    .keyboardShortcut("/", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView(model: model)
        }
    }
}
