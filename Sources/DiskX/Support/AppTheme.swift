import SwiftUI
import AppKit
import DiskXCore

/// App-wide appearance: follow the system, or pin light/dark.
enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "appTheme"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var symbolName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    @MainActor
    func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// The ⌘, settings pane. Appearance only — DiskX has no accounts, no telemetry
/// toggles and nothing to configure about scanning.
struct SettingsView: View {
    @Bindable var model: AppModel
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.system.rawValue

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $themeRaw) {
                    ForEach(AppTheme.allCases) { theme in
                        Label(theme.label, systemImage: theme.symbolName).tag(theme.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: themeRaw) { _, raw in
                    (AppTheme(rawValue: raw) ?? .system).apply()
                }
            }
            Section("Browsing") {
                Picker("Show", selection: Binding(get: { model.listingFilter }, set: { model.selectListingFilter($0) })) {
                    ForEach(ListingFilter.allCases) { filter in
                        Text(filter.label).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("Show hidden files & folders (e.g. .cargo, .Trash)", isOn: $model.showHidden)
            }
            if model.fullDiskAccessStatus != .notApplicable {
                Section("Permissions") {
                    LabeledContent("Full Disk Access") {
                        HStack(spacing: 6) {
                            Image(systemName: model.hasFullDiskAccess ? "checkmark.circle" : "lock")
                                .foregroundStyle(model.hasFullDiskAccess ? .primary : .secondary)
                            Text(model.hasFullDiskAccess ? "Granted" : "Not granted for this build")
                                .foregroundStyle(model.hasFullDiskAccess ? .primary : .secondary)
                        }
                    }
                    LabeledContent("Running App") {
                        Text(model.currentAppBundlePath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    HStack(spacing: 8) {
                        Button("Open Full Disk Access Settings…") {
                            model.openFullDiskAccessSettings()
                        }
                        Button("Recheck") {
                            model.refreshFullDiskAccessStatus()
                        }
                    }
                }
            }
            Section("Privacy") {
                LabeledContent("Telemetry") { Text("None — DiskX never phones home").foregroundStyle(.secondary) }
                LabeledContent("Analysis") { Text("Entirely on-device").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize()
        .onAppear { model.refreshFullDiskAccessStatus() }
    }
}
