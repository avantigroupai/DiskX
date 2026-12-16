import XCTest
@testable import DiskXCore

final class CLITests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        let raw = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiskXCLITests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        // Resolve symlinks (/var -> /private/var) to match ScanSession's resolved rootPath.
        tempDir = URL(fileURLWithPath: (raw.path as NSString).resolvingSymlinksInPath)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeFile(_ relative: String, blocks: Int) throws {
        let url = tempDir.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        // 4096-byte APFS block-aligned non-zero data so allocatedSize == logicalSize deterministically.
        let data = Data(repeating: 0xCD, count: blocks * 4096)
        try data.write(to: url)
    }

    // MARK: - Parser Unit Tests

    func testParserSubcommandsAndFlags() throws {
        XCTAssertEqual(try DiskXCLIParser.parse(arguments: []), .help)
        XCTAssertEqual(try DiskXCLIParser.parse(arguments: ["--help"]), .help)
        XCTAssertEqual(try DiskXCLIParser.parse(arguments: ["--version"]), .version)

        XCTAssertEqual(
            try DiskXCLIParser.parse(arguments: ["scan", "/tmp/x", "--depth", "2", "--min-mb", "10", "--json"]),
            .scan(path: "/tmp/x", depth: 2, minMb: 10, json: true)
        )
        XCTAssertEqual(
            try DiskXCLIParser.parse(arguments: ["scan"]),
            .scan(path: ".", depth: nil, minMb: 0, json: false)
        )
        XCTAssertEqual(
            try DiskXCLIParser.parse(arguments: ["diff", "a.json", "b.json", "--json"]),
            .diff(baselinePath: "a.json", afterPath: "b.json", json: true)
        )
        XCTAssertEqual(
            try DiskXCLIParser.parse(arguments: ["candidates", "/tmp/y", "--min-mb", "5", "--json"]),
            .candidates(path: "/tmp/y", minMb: 5, json: true)
        )
    }

    func testParserRejectsInvalidInputs() {
        XCTAssertThrowsError(try DiskXCLIParser.parse(arguments: ["unknown"]))
        XCTAssertThrowsError(try DiskXCLIParser.parse(arguments: ["scan", "--depth", "-1"]))
        XCTAssertThrowsError(try DiskXCLIParser.parse(arguments: ["scan", "--min-mb", "-5"]))
        XCTAssertThrowsError(try DiskXCLIParser.parse(arguments: ["diff", "only-one.json"]))
        XCTAssertThrowsError(try DiskXCLIParser.parse(arguments: ["candidates", "--bogus"]))
    }

    // MARK: - Exclusion Invariant Unit Tests

    func testExclusionInvariants() {
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/repo/.git", name: ".git"))
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/repo/.git/objects/cache", name: "cache"))
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/repo/build.lock", name: "build.lock"))
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/repo/daemon.pid", name: "daemon.pid"))
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/repo/locks", name: "locks"))
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/Users/qai/.grok/sessions/s1", name: "s1"))
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/Users/qai/.codex/sessions/s2", name: "s2"))
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/Users/qai/.claude/projects/p1", name: "p1"))
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/Users/qai/Library/Application Support/orca/antigravity-chat/c1", name: "c1"))
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/Users/qai/Library/Application Support/orca/agy-sessions/a1", name: "a1"))
        XCTAssertTrue(DiskXCLIEngine.isExcludedCandidatePath("/System/Library/Caches", name: "Caches"))

        XCTAssertFalse(DiskXCLIEngine.isExcludedCandidatePath("/Users/qai/repo/target", name: "target"))
        XCTAssertFalse(DiskXCLIEngine.isExcludedCandidatePath("/Users/qai/repo/.build", name: ".build"))
        XCTAssertFalse(DiskXCLIEngine.isExcludedCandidatePath("/Users/qai/repo/DerivedData", name: "DerivedData"))
        XCTAssertFalse(DiskXCLIEngine.isExcludedCandidatePath("/Users/qai/repo/node_modules", name: "node_modules"))
    }

    // MARK: - Real-Filesystem End-to-End Tests

    func testScanDiffAndCandidatesEndToEnd() throws {
        // Reclaimable build/cache dirs
        try makeFile("project-a/target/debug/app.bin", blocks: 10)       // 40,960
        try makeFile("project-a/.build/release.o", blocks: 5)            // 20,480
        try makeFile("DerivedData/Index/store.db", blocks: 8)            // 32,768
        try makeFile("node_modules/.cache/babel.json", blocks: 3)        // 12,288

        // Non-reclaimable source + protected dirs/locks/session stores
        try makeFile("project-a/src/main.swift", blocks: 2)              //  8,192
        try makeFile("project-a/.git/objects/pack.idx", blocks: 4)       // 16,384
        try makeFile("project-a/active.lock", blocks: 1)                 //  4,096
        try makeFile(".grok/sessions/s1/cache/data.json", blocks: 6)     // 24,576
        try makeFile(".codex/sessions/s2/cache/data.json", blocks: 2)    //  8,192
        try makeFile(".claude/projects/p1/cache/data.json", blocks: 2)   //  8,192
        try makeFile("orca/antigravity-chat/c1/cache/x.bin", blocks: 2)  //  8,192
        try makeFile("orca/agy-sessions/a1/cache/x.bin", blocks: 2)      //  8,192

        let expectedFiles: Int64 = 12
        let expectedBytes: Int64 = 47 * 4096 // 192,512

        // 1. scan --json
        var scanStdout = ""
        let scanCode = DiskXCLIRunner.run(
            arguments: ["scan", tempDir.path, "--json"],
            stdout: { scanStdout += $0 },
            stderr: { XCTFail("Unexpected stderr: \($0)") }
        )
        XCTAssertEqual(scanCode, 0)

        let baselineData = try XCTUnwrap(scanStdout.data(using: .utf8))
        let baselineReport = try JSONDecoder().decode(ScanReport.self, from: baselineData)
        XCTAssertEqual(baselineReport.root, tempDir.path)
        XCTAssertEqual(baselineReport.fileCount, expectedFiles)
        XCTAssertEqual(baselineReport.totalBytes, expectedBytes)
        XCTAssertFalse(baselineReport.nodes.isEmpty)

        // Verify --depth 1 caps children
        var depthStdout = ""
        let depthCode = DiskXCLIRunner.run(
            arguments: ["scan", tempDir.path, "--depth", "1", "--json"],
            stdout: { depthStdout += $0 },
            stderr: { XCTFail("Unexpected stderr: \($0)") }
        )
        XCTAssertEqual(depthCode, 0)
        let depthReport = try JSONDecoder().decode(ScanReport.self, from: Data(depthStdout.utf8))
        XCTAssertTrue(depthReport.nodes.allSatisfy { $0.children.isEmpty })

        // 2. diff --json
        let baselineFile = tempDir.appendingPathComponent("baseline.json")
        let afterFile = tempDir.appendingPathComponent("after.json")
        try baselineData.write(to: baselineFile)

        // Mutate tree: add 3 blocks (12,288 bytes) inside project-a/target/debug/extra.bin
        try makeFile("project-a/target/debug/extra.bin", blocks: 3)

        var afterStdout = ""
        let afterCode = DiskXCLIRunner.run(
            arguments: ["scan", tempDir.path, "--json"],
            stdout: { afterStdout += $0 },
            stderr: { XCTFail("Unexpected stderr: \($0)") }
        )
        XCTAssertEqual(afterCode, 0)
        try Data(afterStdout.utf8).write(to: afterFile)

        var diffStdout = ""
        let diffCode = DiskXCLIRunner.run(
            arguments: ["diff", baselineFile.path, afterFile.path, "--json"],
            stdout: { diffStdout += $0 },
            stderr: { XCTFail("Unexpected stderr: \($0)") }
        )
        XCTAssertEqual(diffCode, 0)

        let diffReport = try JSONDecoder().decode(DiffReport.self, from: Data(diffStdout.utf8))
        // baseline.json itself was written inside tempDir before after scan, so delta includes baseline.json + extra.bin
        XCTAssertGreaterThanOrEqual(diffReport.totalBytesDelta, 3 * 4096)
        XCTAssertGreaterThanOrEqual(diffReport.fileCountDelta, 1)
        let extraPath = tempDir.appendingPathComponent("project-a/target/debug/extra.bin").path
        let extraChange = diffReport.changes.first { $0.path == extraPath }
        XCTAssertEqual(extraChange?.status, .added)
        XCTAssertEqual(extraChange?.deltaBytes, 3 * 4096)

        // 3. candidates --json
        var candStdout = ""
        let candCode = DiskXCLIRunner.run(
            arguments: ["candidates", tempDir.path, "--json"],
            stdout: { candStdout += $0 },
            stderr: { XCTFail("Unexpected stderr: \($0)") }
        )
        XCTAssertEqual(candCode, 0)

        let candReport = try JSONDecoder().decode(CandidatesReport.self, from: Data(candStdout.utf8))
        let candPaths = Set(candReport.candidates.map(\.path))

        XCTAssertTrue(candPaths.contains(tempDir.appendingPathComponent("project-a/target").path))
        XCTAssertTrue(candPaths.contains(tempDir.appendingPathComponent("project-a/.build").path))
        XCTAssertTrue(candPaths.contains(tempDir.appendingPathComponent("DerivedData").path))
        XCTAssertTrue(candPaths.contains(tempDir.appendingPathComponent("node_modules").path))

        // Verify exact byte count for target (10 + 3 = 13 blocks = 53,248 bytes)
        let targetEntry = candReport.candidates.first { $0.name == "target" }
        XCTAssertEqual(targetEntry?.sizeBytes, 13 * 4096)

        // Verify exclusions: NONE of the protected paths may appear anywhere in candidates
        let forbiddenSubstrings = [
            ".git",
            "active.lock",
            ".grok/sessions",
            ".codex/sessions",
            ".claude/projects",
            "orca/antigravity-chat",
            "orca/agy-sessions",
        ]
        for entry in candReport.candidates {
            for forbidden in forbiddenSubstrings {
                XCTAssertFalse(
                    entry.path.contains(forbidden),
                    "Protected path '\(forbidden)' leaked into candidates: \(entry.path)"
                )
            }
        }
    }
}
