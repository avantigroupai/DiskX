import Foundation
import os

public enum DiskXCLIError: Error, LocalizedError, Equatable {
    case usage(String)
    case invalidArgument(String)
    case ioError(String)
    case scanFailed(String)

    public var errorDescription: String? {
        switch self {
        case .usage(let msg),
             .invalidArgument(let msg),
             .ioError(let msg),
             .scanFailed(let msg):
            return msg
        }
    }
}

public enum DiskXCLICommand: Equatable, Sendable {
    case scan(path: String, depth: Int?, minMb: Double, json: Bool)
    case diff(baselinePath: String, afterPath: String, json: Bool)
    case candidates(path: String, minMb: Double, json: Bool)
    case help
    case version
}

public enum DiskXCLIParser {
    public static func parse(arguments: [String]) throws -> DiskXCLICommand {
        guard let first = arguments.first else {
            return .help
        }

        switch first {
        case "-h", "--help", "help":
            return .help
        case "-v", "--version", "version":
            return .version
        case "scan":
            return try parseScan(Array(arguments.dropFirst()))
        case "diff":
            return try parseDiff(Array(arguments.dropFirst()))
        case "candidates":
            return try parseCandidates(Array(arguments.dropFirst()))
        default:
            throw DiskXCLIError.usage("Unknown subcommand '\(first)'. Run 'diskx-cli --help' for usage.")
        }
    }

    private static func parseScan(_ args: [String]) throws -> DiskXCLICommand {
        var path: String?
        var depth: Int?
        var minMb: Double = 0
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--json":
                json = true
            case "--depth":
                i += 1
                guard i < args.count, let val = Int(args[i]), val >= 0 else {
                    throw DiskXCLIError.invalidArgument("--depth requires a non-negative integer.")
                }
                depth = val
            case "--min-mb":
                i += 1
                guard i < args.count, let val = Double(args[i]), val.isFinite, val >= 0 else {
                    throw DiskXCLIError.invalidArgument("--min-mb requires a non-negative number.")
                }
                minMb = val
            case "-h", "--help":
                return .help
            default:
                if arg.hasPrefix("-") {
                    throw DiskXCLIError.invalidArgument("Unknown option '\(arg)' for 'scan'.")
                }
                if path != nil {
                    throw DiskXCLIError.invalidArgument("Unexpected positional argument '\(arg)' for 'scan'.")
                }
                path = arg
            }
            i += 1
        }

        return .scan(path: path ?? ".", depth: depth, minMb: minMb, json: json)
    }

    private static func parseDiff(_ args: [String]) throws -> DiskXCLICommand {
        var positionals: [String] = []
        var json = false

        for arg in args {
            switch arg {
            case "--json":
                json = true
            case "-h", "--help":
                return .help
            default:
                if arg.hasPrefix("-") {
                    throw DiskXCLIError.invalidArgument("Unknown option '\(arg)' for 'diff'.")
                }
                positionals.append(arg)
            }
        }

        guard positionals.count == 2 else {
            throw DiskXCLIError.usage("Usage: diskx-cli diff <baseline.json> <after.json> [--json]")
        }
        return .diff(baselinePath: positionals[0], afterPath: positionals[1], json: json)
    }

    private static func parseCandidates(_ args: [String]) throws -> DiskXCLICommand {
        var path: String?
        var minMb: Double = 0
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--json":
                json = true
            case "--min-mb":
                i += 1
                guard i < args.count, let val = Double(args[i]), val.isFinite, val >= 0 else {
                    throw DiskXCLIError.invalidArgument("--min-mb requires a non-negative number.")
                }
                minMb = val
            case "-h", "--help":
                return .help
            default:
                if arg.hasPrefix("-") {
                    throw DiskXCLIError.invalidArgument("Unknown option '\(arg)' for 'candidates'.")
                }
                if path != nil {
                    throw DiskXCLIError.invalidArgument("Unexpected positional argument '\(arg)' for 'candidates'.")
                }
                path = arg
            }
            i += 1
        }

        return .candidates(path: path ?? ".", minMb: minMb, json: json)
    }
}

public enum DiskXCLIEngine {
    public static let cliVersion = "0.1.0"
    public static let bytesPerMB: Double = 1_000_000

    /// Protected AI agent session store path markers (checked against both home-expanded prefixes and subpaths).
    public static let protectedSessionMarkers: [String] = [
        "/.grok/sessions",
        "/.codex/sessions",
        "/.claude/projects",
        "/orca/antigravity-chat",
        "/orca/agy-sessions",
    ]

    private static let protectedLockSuffixes: [String] = [".lock", ".lck", ".pid"]
    private static let protectedLockNames: Set<String> = ["lockfile", "locks"]

    /// Returns true if `path` or `name` must never be proposed for deletion or descended into by `candidates`.
    public static func isExcludedCandidatePath(_ path: String, name: String) -> Bool {
        let lowerName = name.lowercased()
        let lowerPath = path.lowercased()

        // 1. Never touch Git repositories.
        if lowerName == ".git" || lowerPath.hasSuffix("/.git") || lowerPath.contains("/.git/") {
            return true
        }

        // 2. Never touch active lock files or lock directories.
        if protectedLockNames.contains(lowerName) {
            return true
        }
        for suffix in protectedLockSuffixes where lowerName.hasSuffix(suffix) {
            return true
        }

        // 3. Never touch AI agent session stores (anywhere under home or test fixtures).
        let home = NSHomeDirectory().lowercased()
        for marker in protectedSessionMarkers {
            if lowerPath == home + marker || lowerPath.hasPrefix(home + marker + "/") {
                return true
            }
            if lowerPath.hasSuffix(marker) || lowerPath.contains(marker + "/") {
                return true
            }
        }

        // 4. Never touch macOS protected system prefixes.
        if ReclaimAnalyzer.isProtectedSystemPath(path) {
            return true
        }

        return false
    }

    /// Runs `ScanSession` synchronously on top of DiskX's real APFS `getattrlistbulk` engine.
    public static func scanSync(path: String) throws -> (root: FileNode, durationMs: Int64) {
        let start = Date()
        let resultLock = OSAllocatedUnfairLock<Result<FileNode, ScanError>?>(initialState: nil)
        let semaphore = Thread.isMainThread ? nil : DispatchSemaphore(value: 0)

        let session = ScanSession(path: path) { result in
            resultLock.withLock { $0 = result }
            semaphore?.signal()
        }
        session.start()

        if let semaphore {
            semaphore.wait()
        } else {
            while resultLock.withLock({ $0 == nil }) {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
            }
        }

        let durationMs = max(0, Int64((Date().timeIntervalSince(start) * 1000.0).rounded()))
        guard let result = resultLock.withLock({ $0 }) else {
            throw DiskXCLIError.scanFailed("Scan did not produce a result.")
        }
        switch result {
        case .success(let root):
            return (root, durationMs)
        case .failure(let error):
            throw DiskXCLIError.scanFailed(error.localizedDescription)
        }
    }

    /// Converts a scanned `FileNode` tree into a deterministic `ScanReport`.
    public static func buildScanReport(root: FileNode,
                                       durationMs: Int64,
                                       scannedAt: String = isoTimestamp(),
                                       depth: Int? = nil,
                                       minMb: Double = 0) -> ScanReport {
        let minBytes = Int64((minMb * bytesPerMB).rounded(.down))
        let maxDepth = depth ?? Int.max

        func convertChildren(of parent: FileNode, currentDepth: Int) -> [ScanNode] {
            guard currentDepth < maxDepth else { return [] }
            let sorted = parent.children.sorted {
                if $0.allocatedSize != $1.allocatedSize {
                    return $0.allocatedSize > $1.allocatedSize
                }
                if $0.name != $1.name {
                    return $0.name < $1.name
                }
                return $0.path < $1.path
            }

            var result: [ScanNode] = []
            result.reserveCapacity(sorted.count)
            for child in sorted {
                let size = child.allocatedSize
                guard size >= minBytes else { continue }
                let grandchildren = child.isDirectory
                    ? convertChildren(of: child, currentDepth: currentDepth + 1)
                    : []
                result.append(ScanNode(
                    path: child.path,
                    name: child.name,
                    sizeBytes: size,
                    itemCount: child.fileCount,
                    children: grandchildren
                ))
            }
            return result
        }

        let nodes = maxDepth > 0 ? convertChildren(of: root, currentDepth: 0) : []
        return ScanReport(
            root: root.path,
            scannedAt: scannedAt,
            totalBytes: root.allocatedSize,
            fileCount: root.fileCount,
            durationMs: durationMs,
            nodes: nodes
        )
    }

    /// Computes deterministic per-path byte/item deltas between two `ScanReport` snapshots.
    public static func diff(baseline: ScanReport, after: ScanReport) -> DiffReport {
        var baselineMap: [String: ScanNode] = [:]
        var afterMap: [String: ScanNode] = [:]

        func index(_ nodes: [ScanNode], into map: inout [String: ScanNode]) {
            for node in nodes {
                map[node.path] = node
                if !node.children.isEmpty {
                    index(node.children, into: &map)
                }
            }
        }

        index(baseline.nodes, into: &baselineMap)
        index(after.nodes, into: &afterMap)

        let allPaths = Set(baselineMap.keys).union(afterMap.keys)
        var changes: [DiffChange] = []
        changes.reserveCapacity(allPaths.count)

        for path in allPaths {
            let b = baselineMap[path]
            let a = afterMap[path]
            let bBytes = b?.sizeBytes ?? 0
            let aBytes = a?.sizeBytes ?? 0
            let dBytes = aBytes - bBytes
            let bItems = b?.itemCount ?? 0
            let aItems = a?.itemCount ?? 0
            let dItems = aItems - bItems

            let status: DiffChange.Status
            if b == nil {
                status = .added
            } else if a == nil {
                status = .removed
            } else if dBytes != 0 || dItems != 0 {
                status = .modified
            } else {
                continue
            }

            let name = a?.name ?? b?.name ?? URL(fileURLWithPath: path).lastPathComponent
            changes.append(DiffChange(
                path: path,
                name: name,
                status: status,
                baselineBytes: bBytes,
                afterBytes: aBytes,
                deltaBytes: dBytes,
                baselineItemCount: bItems,
                afterItemCount: aItems,
                deltaItemCount: dItems
            ))
        }

        changes.sort {
            let lhsAbs = abs($0.deltaBytes)
            let rhsAbs = abs($1.deltaBytes)
            if lhsAbs != rhsAbs { return lhsAbs > rhsAbs }
            return $0.path < $1.path
        }

        return DiffReport(
            baselineRoot: baseline.root,
            afterRoot: after.root,
            baselineScannedAt: baseline.scannedAt,
            afterScannedAt: after.scannedAt,
            totalBytesDelta: after.totalBytes - baseline.totalBytes,
            fileCountDelta: after.fileCount - baseline.fileCount,
            changes: changes
        )
    }

    /// Identifies safe reclaimable build/cache directories while enforcing all exclusion invariants.
    public static func findCandidates(root: FileNode,
                                      analyzer: ReclaimAnalyzer = ReclaimAnalyzer(),
                                      minMb: Double = 0,
                                      scannedAt: String = isoTimestamp()) -> CandidatesReport {
        analyzer.analyze(root: root)
        let minBytes = Int64((minMb * bytesPerMB).rounded(.down))
        var entries: [CandidateEntry] = []

        func walk(_ node: FileNode, isRoot: Bool) {
            let nodePath = node.path
            if isExcludedCandidatePath(nodePath, name: node.name) {
                return
            }

            guard node.isDirectory else { return }

            let info = analyzer.info(for: node)
            if info.tier == .protected {
                return
            }

            if !isRoot && info.tier == .regenerates {
                let size = node.allocatedSize
                if size >= minBytes {
                    entries.append(CandidateEntry(
                        path: nodePath,
                        name: node.name,
                        category: info.category.rawValue,
                        safetyTier: info.tier.label,
                        sizeBytes: size,
                        itemCount: node.fileCount,
                        reason: analyzer.whyLine(for: node)
                    ))
                }
                // Whole regenerable directory is one candidate; do not double-count nested subdirs.
                return
            }

            for child in node.children where child.isDirectory {
                walk(child, isRoot: false)
            }
        }

        walk(root, isRoot: true)

        entries.sort {
            if $0.sizeBytes != $1.sizeBytes { return $0.sizeBytes > $1.sizeBytes }
            return $0.path < $1.path
        }

        let totalBytes = entries.reduce(Int64(0)) { SaturatingMath.add($0, $1.sizeBytes) }
        return CandidatesReport(
            root: root.path,
            scannedAt: scannedAt,
            minMb: minMb,
            totalReclaimableBytes: totalBytes,
            candidateCount: entries.count,
            candidates: entries
        )
    }

    public static func isoTimestamp(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    public static func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        guard let str = String(data: data, encoding: .utf8) else {
            throw DiskXCLIError.ioError("Failed to encode JSON as UTF-8.")
        }
        return str
    }
}

public enum DiskXCLIRunner {
    public static let helpText = """
    diskx-cli \(DiskXCLIEngine.cliVersion) — Agent-native headless APFS disk scanner

    USAGE:
      diskx-cli scan [<path>] [--depth <N>] [--min-mb <N>] [--json]
      diskx-cli diff <baseline.json> <after.json> [--json]
      diskx-cli candidates [<path>] [--min-mb <N>] [--json]
      diskx-cli --help | --version

    NOTES:
      - Read-only by default; never deletes files.
      - --min-mb uses decimal MB (1 MB = 1,000,000 bytes, matching macOS Finder).
      - candidates excludes .git, lock files, and AI agent session stores.
    """

    @discardableResult
    public static func run(arguments: [String],
                           stdout: (String) -> Void = { print($0) },
                           stderr: (String) -> Void = { fputs($0 + "\n", Darwin.stderr) }) -> Int32 {
        do {
            let cmd = try DiskXCLIParser.parse(arguments: arguments)
            switch cmd {
            case .help:
                stdout(helpText)
                return 0
            case .version:
                stdout("diskx-cli \(DiskXCLIEngine.cliVersion)")
                return 0
            case .scan(let path, let depth, let minMb, let json):
                let (root, durationMs) = try DiskXCLIEngine.scanSync(path: path)
                let report = DiskXCLIEngine.buildScanReport(
                    root: root,
                    durationMs: durationMs,
                    depth: depth,
                    minMb: minMb
                )
                if json {
                    stdout(try DiskXCLIEngine.encodeJSON(report))
                } else {
                    stdout(formatScanHuman(report))
                }
                return 0
            case .diff(let baselinePath, let afterPath, let json):
                let baseline = try loadScanReport(at: baselinePath)
                let after = try loadScanReport(at: afterPath)
                let report = DiskXCLIEngine.diff(baseline: baseline, after: after)
                if json {
                    stdout(try DiskXCLIEngine.encodeJSON(report))
                } else {
                    stdout(formatDiffHuman(report))
                }
                return 0
            case .candidates(let path, let minMb, let json):
                let (root, _) = try DiskXCLIEngine.scanSync(path: path)
                let report = DiskXCLIEngine.findCandidates(root: root, minMb: minMb)
                if json {
                    stdout(try DiskXCLIEngine.encodeJSON(report))
                } else {
                    stdout(formatCandidatesHuman(report))
                }
                return 0
            }
        } catch let error as DiskXCLIError {
            stderr("error: \(error.localizedDescription)")
            return 2
        } catch {
            stderr("error: \(error.localizedDescription)")
            return 1
        }
    }

    private static func loadScanReport(at path: String) throws -> ScanReport {
        let url = URL(fileURLWithPath: path)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw DiskXCLIError.ioError("Could not read '\(path)': \(error.localizedDescription)")
        }
        do {
            return try JSONDecoder().decode(ScanReport.self, from: data)
        } catch {
            throw DiskXCLIError.ioError("Invalid scan JSON in '\(path)': \(error.localizedDescription)")
        }
    }

    private static func formatScanHuman(_ report: ScanReport) -> String {
        var lines = [
            "Root: \(report.root)",
            "Total: \(Format.bytes(report.totalBytes)) (\(report.totalBytes) bytes) · \(report.fileCount) files · \(report.durationMs) ms",
        ]
        for node in report.nodes.prefix(20) {
            lines.append("  \(Format.bytes(node.sizeBytes))\t\(node.name)\t(\(node.itemCount) items)")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatDiffHuman(_ report: DiffReport) -> String {
        var lines = [
            "Diff: \(report.baselineRoot) -> \(report.afterRoot)",
            "Total delta: \(report.totalBytesDelta) bytes · File count delta: \(report.fileCountDelta)",
        ]
        for change in report.changes.prefix(30) {
            lines.append("  [\(change.status.rawValue)] \(change.deltaBytes) bytes\t\(change.path)")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatCandidatesHuman(_ report: CandidatesReport) -> String {
        var lines = [
            "Candidates under \(report.root): \(report.candidateCount) · Reclaimable: \(Format.bytes(report.totalReclaimableBytes))",
        ]
        for c in report.candidates.prefix(30) {
            lines.append("  \(Format.bytes(c.sizeBytes))\t\(c.path)\t[\(c.category)]")
        }
        return lines.joined(separator: "\n")
    }
}
