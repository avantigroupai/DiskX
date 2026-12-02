import Foundation

/// Top-level content lens toggling between viewing all files & folders taking
/// up space on disk vs. only reclaimable cleanup candidates (build folders,
/// caches, logs, installers, Trash, and folders containing them).
public enum ListingFilter: String, CaseIterable, Identifiable, Sendable {
    case allFiles = "all"
    case reclaimable = "reclaimable"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .allFiles: return "All Files"
        case .reclaimable: return "Reclaimable"
        }
    }

    public var symbolName: String {
        switch self {
        case .allFiles: return "internaldrive"
        case .reclaimable: return "sparkles"
        }
    }

    /// Whether `node` should appear under this filter given its `ReclaimInfo`.
    ///
    /// - `.allFiles`: every file and folder is shown.
    /// - `.reclaimable`: only nodes that are safe to reclaim themselves or
    ///   directories containing safe-to-reclaim descendants (`safeReclaimBytes > 0`).
    public func includes(_ node: FileNode, info: ReclaimInfo) -> Bool {
        switch self {
        case .allFiles:
            return true
        case .reclaimable:
            return info.tier.isSafeReclaim || info.safeReclaimBytes > 0
        }
    }

    /// Primary byte size shown and weighted for `node` under this filter.
    ///
    /// - `.allFiles`: always honest on-disk `allocatedSize`.
    /// - `.reclaimable`: aggregate safe-to-reclaim bytes (`safeReclaimBytes`),
    ///   falling back to `allocatedSize` for directly safe items if unanalyzed.
    public func displayBytes(for node: FileNode, info: ReclaimInfo) -> Int64 {
        switch self {
        case .allFiles:
            return node.allocatedSize
        case .reclaimable:
            if info.safeReclaimBytes > 0 { return info.safeReclaimBytes }
            return info.tier.isSafeReclaim ? node.allocatedSize : 0
        }
    }

    /// Default sort ordering associated with each content lens.
    public var defaultSortMode: SortMode {
        switch self {
        case .allFiles: return .size
        case .reclaimable: return .reclaim
        }
    }
}
