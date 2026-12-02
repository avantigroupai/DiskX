import SwiftUI
import DiskXCore

/// The Truth Bar — a 48pt full-width strip under the toolbar.
///
/// Honest byte accounting that reconciles DiskX's scan with what Finder and
/// Storage Settings report (the "System Data mystery"). Left 60% is a stacked
/// capacity bar of `model.truth`; the right side shows the safe-reclaim headline,
/// a ticking "freed this session" counter, and a Full Disk Access chip when the
/// scan hit unreadable folders.
///
/// Mouse interactions only (tooltips + one chip button) — the global key
/// dispatcher owns the keyboard.
struct TruthBarView: View {
    let model: AppModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingAccessPopover = false

    private static let stripHeight: CGFloat = 72
    private static let barHeight: CGFloat = 20
    private static let horizontalPadding: CGFloat = 22

    // MARK: - Segments

    private struct Segment: Identifiable {
        enum Style {
            case fill(Double)   // Color.primary at the given opacity
            case hatched        // purgeable: faint fill + 45° hatch lines
            case outline        // free: stroke-only, no fill
        }
        let id: Int
        let label: String
        let bytes: Int64
        let help: String
        let style: Style
        var width: CGFloat = 0
    }

    private var segments: [Segment] {
        let t = model.truth
        let scannedRest = max(0, t.scannedTotal - t.scannedSafe)
        return [
            Segment(id: 0, label: "Reclaimable", bytes: max(0, t.scannedSafe),
                    help: "Safe to delete right now — caches and build artifacts apps rebuild automatically.",
                    style: .fill(0.45)),
            Segment(id: 1, label: "Your scanned files", bytes: scannedRest,
                    help: "Files DiskX scanned in the current target.",
                    style: .fill(0.28)),
            Segment(id: 2, label: "Other & System", bytes: max(0, t.otherUsed),
                    help: "macOS, apps, and areas outside this scan — what Storage Settings calls System Data.",
                    style: .fill(0.15)),
            Segment(id: 3, label: "Purgeable", bytes: max(0, t.purgeable),
                    help: "Space macOS frees automatically when needed (snapshots, offloaded files). Finder counts it as free.",
                    style: .hatched),
            Segment(id: 4, label: "Free", bytes: max(0, t.free),
                    help: "Truly free space.",
                    style: .outline),
        ]
    }

    /// Denominator for proportional widths; falls back to the segment sum before
    /// volume stats exist (never divides by zero) and normalizes when scanned bytes
    /// exceed the volume total (e.g. residual double-counting) so no segment is
    /// ever pushed off the clipped right edge.
    private var totalBytes: Int64 {
        let sum = segments.reduce(Int64(0)) { $0 + $1.bytes }
        return max(model.truth.total, sum)
    }

    private func barSegments(totalWidth: CGFloat) -> [Segment] {
        let denominator = Double(totalBytes)
        guard denominator > 0, totalWidth > 0 else { return [] }
        var result: [Segment] = []
        for segment in segments {
            let width = CGFloat(Double(segment.bytes) / denominator) * totalWidth
            guard width >= 1 else { continue }   // skip sub-point slivers
            var sized = segment
            sized.width = width
            result.append(sized)
        }
        // Ensure segments cleanly span the exact total width without subpixel truncation gaps or overflow
        if let lastIndex = result.indices.last {
            let precedingWidth = result.dropLast().reduce(CGFloat(0)) { $0 + $1.width }
            result[lastIndex].width = max(1, totalWidth - precedingWidth)
        }
        return result
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { geo in
            let innerWidth = max(0, geo.size.width - Self.horizontalPadding * 2)
            HStack(alignment: .center, spacing: 12) {
                capacitySection
                    .frame(width: innerWidth * 0.6, alignment: .leading)
                Spacer(minLength: 0)
                reclaimSection
            }
            .padding(.horizontal, Self.horizontalPadding)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: Self.stripHeight)
    }

    // MARK: - Left: capacity bar + legend

    private var capacitySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            capacityBar
            legend
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilitySummary))
    }

    private var capacityBar: some View {
        GeometryReader { geo in
            let visible = barSegments(totalWidth: geo.size.width)
            ZStack(alignment: .leading) {
                // Track background
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .allowsHitTesting(false)

                if !visible.isEmpty {
                    HStack(spacing: 0) {
                        ForEach(visible) { segment in
                            barSegmentView(segment.style)
                                .frame(width: segment.width)
                                .help(segment.help)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: model.truth.scannedTotal)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: model.truth.scannedSafe)
                }

                // Outer border around the entire bar ensuring smooth rounded edges on both ends
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: Self.barHeight)
    }

    private var legend: some View {
        HStack(spacing: 10) {
            ForEach(segments.filter { $0.bytes > 0 }) { segment in
                HStack(spacing: 4) {
                    legendSwatch(segment.style)
                        .frame(width: 8, height: 8)
                    Text(segment.label)
                    Text(Format.bytes(segment.bytes))
                        .monospacedDigit()
                }
                .help(segment.help)
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    @ViewBuilder
    private func barSegmentView(_ style: Segment.Style) -> some View {
        switch style {
        case .fill(let opacity):
            Rectangle()
                .fill(Color.primary.opacity(opacity))
        case .hatched:
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .overlay(hatchLines)
        case .outline:
            Color.clear
                .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func legendSwatch(_ style: Segment.Style) -> some View {
        switch style {
        case .fill(let opacity):
            Rectangle()
                .fill(Color.primary.opacity(opacity))
        case .hatched:
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .overlay(hatchLines)
        case .outline:
            Rectangle()
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    Rectangle()
                        .strokeBorder(Color.primary.opacity(0.3), lineWidth: 0.5)
                )
        }
    }

    /// 45° diagonal hatch — the visual convention for "purgeable" space.
    private var hatchLines: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let spacing: CGFloat = 4
            var path = Path()
            var x = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            context.stroke(path, with: .color(Color.primary.opacity(0.25)), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }

    private var accessibilitySummary: String {
        let parts = segments.filter { $0.bytes > 0 }
            .map { "\($0.label) \(Format.bytes($0.bytes))" }
        return parts.isEmpty ? "Disk capacity: no data yet" : "Disk capacity: " + parts.joined(separator: ", ")
    }

    // MARK: - Right: reclaim headline, session counter, FDA chip

    private var reclaimSection: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                // Never show "Zero KB safe" while the reclaim pass hasn't run yet.
                if model.analyzer == nil && model.phase != .idle {
                    Text("Reclaimable now: computing…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Reclaimable now: ~\(Format.bytes(model.truth.scannedSafe)) safe")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                }
            }
            Text("Freed this session: \(Format.bytes(model.freedThisSession))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .default, value: model.freedThisSession)

            if model.progress.deniedDirs > 0 {
                fullDiskAccessChip
            }
        }
        .lineLimit(1)
    }

    private var fullDiskAccessChip: some View {
        let count = model.progress.deniedDirs
        let status = model.fullDiskAccessStatus
        let symbol: String
        let label: String
        let helpText: String

        switch status {
        case .granted:
            symbol = "checkmark.shield"
            label = "(\(count)) macOS-protected folders skipped"
            helpText = "Full Disk Access is active. Click to inspect folders restricted by macOS (root-only, SIP, or cloud placeholders)."
        case .denied:
            symbol = "lock"
            label = "(\(count)) folders unreadable — Full Disk Access"
            helpText = "Full Disk Access is not active for this running app. Click for details and System Settings link."
        case .notApplicable:
            symbol = "lock"
            label = "(\(count)) folders unreadable"
            helpText = "Some folders could not be read. Click to inspect skipped folders."
        }

        return Button {
            model.refreshFullDiskAccessStatus()
            showingAccessPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .medium))
                Text(label)
                    .font(.caption2)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .contentShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(helpText)
        .popover(isPresented: $showingAccessPopover, arrowEdge: .bottom) {
            accessPopoverContent(count: count, status: status)
        }
    }

    private func accessPopoverContent(count: Int64, status: FullDiskAccessStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: status == .granted ? "checkmark.circle" : "lock")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Text(status == .granted
                     ? "Full Disk Access is active"
                     : status == .denied
                        ? "Full Disk Access not active for this build"
                        : "Restricted folders")
                    .font(.headline)
            }

            switch status {
            case .granted:
                Text("DiskX has Full Disk Access. The \(Format.count(count)) skipped folder\(count == 1 ? "" : "s") below are restricted by macOS itself (root-only permissions, SIP, or cloud placeholders).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .denied:
                Text("macOS blocked \(Format.count(count)) folder\(count == 1 ? "" : "s"). Grant Full Disk Access in System Settings → Privacy & Security, then relaunch DiskX.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Already enabled in Settings?")
                        .font(.caption.weight(.semibold))
                    Text("After updating DiskX or running a different copy, remove the old entry from Full Disk Access, add this exact app, and relaunch:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text(model.currentAppBundlePath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Button("Copy") { model.copyCurrentAppPath() }
                            .controlSize(.mini)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
                }
            case .notApplicable:
                Text("Some folders inside the chosen location could not be read due to macOS permissions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !model.progress.deniedPathsSample.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Skipped folders\(count > Int64(model.progress.deniedPathsSample.count) ? " (showing first \(model.progress.deniedPathsSample.count) of \(Format.count(count)))" : "")")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(model.progress.deniedPathsSample, id: \.self) { path in
                                Text(path)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 110)
                    .padding(6)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            HStack(spacing: 8) {
                if status == .denied {
                    Button("Open Full Disk Access Settings…") {
                        showingAccessPopover = false
                        model.openFullDiskAccessSettings()
                    }
                    .controlSize(.small)
                    Button("Recheck & Rescan") {
                        showingAccessPopover = false
                        model.recheckFullDiskAccessAndRescan()
                    }
                    .controlSize(.small)
                } else if status == .notApplicable {
                    Button("Choose Folder…") {
                        showingAccessPopover = false
                        model.chooseFolder()
                    }
                    .controlSize(.small)
                }
                Spacer()
                Button("Done") { showingAccessPopover = false }
                    .controlSize(.small)
            }
        }
        .lineLimit(nil)
        .padding(14)
        .frame(width: 400)
    }
}
