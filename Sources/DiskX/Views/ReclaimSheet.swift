import SwiftUI
import DiskXCore

/// Checklist of safe-to-delete items found beneath a folder.
struct ReclaimSheet: View {
    let model: AppModel
    let selection: ReclaimSelection

    @State private var selectedIDs: Set<UInt64>

    init(model: AppModel, selection: ReclaimSelection) {
        self.model = model
        self.selection = selection
        _selectedIDs = State(initialValue: Set(selection.items.map(\.id)))
    }

    private var selectedItems: [FileNode] {
        selection.items.filter { selectedIDs.contains($0.id) }
    }

    private var selectedBytes: Int64 {
        selectedItems.reduce(Int64(0)) { SaturatingMath.add($0, $1.allocatedSize) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Reclaim from \(selection.folder.name)")
                    .font(.title3.weight(.semibold))
                Text("Safe-to-delete items are checked. Fully safe folders are grouped together.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(selection.items) { node in
                        itemRow(node)
                        if node.id != selection.items.last?.id {
                            Divider().padding(.leading, 24)
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
            .frame(maxHeight: 300)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )

            HStack {
                Text("\(selectedItems.count) selected · \(Format.bytes(selectedBytes)) reclaimable")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.cancelReclaim() }
                    .keyboardShortcut(.cancelAction)
                Button("Review for Trash") {
                    model.requestDelete(nodes: selectedItems)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selectedItems.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .frame(maxHeight: 500)
    }

    private func itemRow(_ node: FileNode) -> some View {
        Toggle(isOn: Binding(
            get: { selectedIDs.contains(node.id) },
            set: { isSelected in
                if isSelected {
                    selectedIDs.insert(node.id)
                } else {
                    selectedIDs.remove(node.id)
                }
            }
        )) {
            HStack(spacing: 8) {
                Image(systemName: node.isDirectory ? "folder" : "doc")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.name)
                        .lineLimit(1)
                    Text(detail(for: node))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(Format.bytes(node.allocatedSize))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
        }
        .toggleStyle(.checkbox)
    }

    private func detail(for node: FileNode) -> String {
        guard node.id != selection.folder.id else { return "Entire folder" }
        let prefix = selection.folder.path.hasSuffix("/")
            ? selection.folder.path
            : selection.folder.path + "/"
        let relativePath = node.path.hasPrefix(prefix)
            ? String(node.path.dropFirst(prefix.count))
            : node.path
        let tier = model.analyzer?.info(for: node).tier.label ?? "Safe to delete"
        return "\(relativePath) · \(tier)"
    }
}
