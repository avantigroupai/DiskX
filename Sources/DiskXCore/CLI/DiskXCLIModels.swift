import Foundation

/// Deterministic JSON output for `diskx-cli scan --json`.
public struct ScanReport: Codable, Equatable, Sendable {
    public let root: String
    public let scannedAt: String
    public let totalBytes: Int64
    public let fileCount: Int64
    public let durationMs: Int64
    public let nodes: [ScanNode]

    public init(root: String,
                scannedAt: String,
                totalBytes: Int64,
                fileCount: Int64,
                durationMs: Int64,
                nodes: [ScanNode]) {
        self.root = root
        self.scannedAt = scannedAt
        self.totalBytes = totalBytes
        self.fileCount = fileCount
        self.durationMs = durationMs
        self.nodes = nodes
    }
}

/// One node in a `ScanReport` tree.
public struct ScanNode: Codable, Equatable, Sendable {
    public let path: String
    public let name: String
    public let sizeBytes: Int64
    public let itemCount: Int64
    public let children: [ScanNode]

    public init(path: String,
                name: String,
                sizeBytes: Int64,
                itemCount: Int64,
                children: [ScanNode]) {
        self.path = path
        self.name = name
        self.sizeBytes = sizeBytes
        self.itemCount = itemCount
        self.children = children
    }
}

/// Deterministic JSON output for `diskx-cli diff --json`.
public struct DiffReport: Codable, Equatable, Sendable {
    public let baselineRoot: String
    public let afterRoot: String
    public let baselineScannedAt: String
    public let afterScannedAt: String
    public let totalBytesDelta: Int64
    public let fileCountDelta: Int64
    public let changes: [DiffChange]

    public init(baselineRoot: String,
                afterRoot: String,
                baselineScannedAt: String,
                afterScannedAt: String,
                totalBytesDelta: Int64,
                fileCountDelta: Int64,
                changes: [DiffChange]) {
        self.baselineRoot = baselineRoot
        self.afterRoot = afterRoot
        self.baselineScannedAt = baselineScannedAt
        self.afterScannedAt = afterScannedAt
        self.totalBytesDelta = totalBytesDelta
        self.fileCountDelta = fileCountDelta
        self.changes = changes
    }
}

/// Per-path delta entry in `DiffReport`.
public struct DiffChange: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        case added
        case removed
        case modified
    }

    public let path: String
    public let name: String
    public let status: Status
    public let baselineBytes: Int64
    public let afterBytes: Int64
    public let deltaBytes: Int64
    public let baselineItemCount: Int64
    public let afterItemCount: Int64
    public let deltaItemCount: Int64

    public init(path: String,
                name: String,
                status: Status,
                baselineBytes: Int64,
                afterBytes: Int64,
                deltaBytes: Int64,
                baselineItemCount: Int64,
                afterItemCount: Int64,
                deltaItemCount: Int64) {
        self.path = path
        self.name = name
        self.status = status
        self.baselineBytes = baselineBytes
        self.afterBytes = afterBytes
        self.deltaBytes = deltaBytes
        self.baselineItemCount = baselineItemCount
        self.afterItemCount = afterItemCount
        self.deltaItemCount = deltaItemCount
    }
}

/// Deterministic JSON output for `diskx-cli candidates --json`.
public struct CandidatesReport: Codable, Equatable, Sendable {
    public let root: String
    public let scannedAt: String
    public let minMb: Double
    public let totalReclaimableBytes: Int64
    public let candidateCount: Int
    public let candidates: [CandidateEntry]

    public init(root: String,
                scannedAt: String,
                minMb: Double,
                totalReclaimableBytes: Int64,
                candidateCount: Int,
                candidates: [CandidateEntry]) {
        self.root = root
        self.scannedAt = scannedAt
        self.minMb = minMb
        self.totalReclaimableBytes = totalReclaimableBytes
        self.candidateCount = candidateCount
        self.candidates = candidates
    }
}

/// One safe reclaimable build/cache directory candidate.
public struct CandidateEntry: Codable, Equatable, Sendable {
    public let path: String
    public let name: String
    public let category: String
    public let safetyTier: String
    public let sizeBytes: Int64
    public let itemCount: Int64
    public let reason: String

    public init(path: String,
                name: String,
                category: String,
                safetyTier: String,
                sizeBytes: Int64,
                itemCount: Int64,
                reason: String) {
        self.path = path
        self.name = name
        self.category = category
        self.safetyTier = safetyTier
        self.sizeBytes = sizeBytes
        self.itemCount = itemCount
        self.reason = reason
    }
}
