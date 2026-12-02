import XCTest
@testable import DiskXCore

final class ListingFilterTests: XCTestCase {
    private var nextID: UInt64 = 0
    private func makeID() -> UInt64 { nextID += 1; return nextID }

    private func timestamp(daysOld: Double) -> TimeInterval {
        Date().timeIntervalSince1970 - daysOld * 86_400
    }

    @discardableResult
    private func dir(_ name: String, in parent: FileNode?, daysOld: Double = 10) -> FileNode {
        let ts = timestamp(daysOld: daysOld)
        let node = FileNode(id: makeID(), name: name, flags: [.directory],
                            modified: ts, accessed: ts, parent: parent)
        parent?.appendChild(node)
        return node
    }

    @discardableResult
    private func file(_ name: String, in parent: FileNode, bytes: Int64, daysOld: Double = 10) -> FileNode {
        let ts = timestamp(daysOld: daysOld)
        let node = FileNode(id: makeID(), name: name, flags: [],
                            modified: ts, accessed: ts, parent: parent,
                            allocatedSize: bytes, logicalSize: bytes)
        parent.appendChild(node)
        parent.propagateSizes(allocated: bytes, logical: bytes, files: 1)
        return node
    }

    func testAllFilesIncludesEveryNodeAndUsesAllocatedBytes() {
        let root = FileNode(id: makeID(), name: "/Users/tester", flags: [.directory], parent: nil)
        let movies = dir("Movies", in: root)
        let video = file("film.mkv", in: movies, bytes: 50_000_000_000)
        let projects = dir("Projects", in: root)
        let src = file("main.swift", in: projects, bytes: 20_000_000_000)
        let target = dir("target", in: projects)
        file("artifact.o", in: target, bytes: 5_000_000_000)
        let cargo = dir(".cargo", in: root)
        let sharedTarget = dir("shared-target", in: cargo)
        file("deps.rlib", in: sharedTarget, bytes: 44_000_000_000)

        let analyzer = ReclaimAnalyzer()
        analyzer.analyze(root: root)

        for node in [movies, video, projects, src, target, cargo, sharedTarget] {
            let info = analyzer.info(for: node)
            XCTAssertTrue(ListingFilter.allFiles.includes(node, info: info),
                          "All Files must include \(node.name)")
            XCTAssertEqual(ListingFilter.allFiles.displayBytes(for: node, info: info),
                           node.allocatedSize,
                           "All Files must always display honest allocated bytes for \(node.name)")
        }
    }

    func testReclaimableFilterIncludesSafeNodesAndParentContainersOnly() {
        let root = FileNode(id: makeID(), name: "/Users/tester", flags: [.directory], parent: nil)
        let movies = dir("Movies", in: root)
        let video = file("film.mkv", in: movies, bytes: 50_000_000_000)
        let projects = dir("Projects", in: root)
        let src = file("main.swift", in: projects, bytes: 20_000_000_000)
        let target = dir("target", in: projects)
        file("artifact.o", in: target, bytes: 5_000_000_000)
        let cargo = dir(".cargo", in: root)
        let sharedTarget = dir("shared-target", in: cargo)
        file("deps.rlib", in: sharedTarget, bytes: 44_000_000_000)

        let analyzer = ReclaimAnalyzer()
        analyzer.analyze(root: root)

        // Pure personal media folder/file: excluded in Reclaimable mode
        XCTAssertFalse(ListingFilter.reclaimable.includes(movies, info: analyzer.info(for: movies)))
        XCTAssertFalse(ListingFilter.reclaimable.includes(video, info: analyzer.info(for: video)))
        XCTAssertFalse(ListingFilter.reclaimable.includes(src, info: analyzer.info(for: src)))

        // Build artifact directories (including Cargo shared-target): included directly
        XCTAssertTrue(ListingFilter.reclaimable.includes(target, info: analyzer.info(for: target)))
        XCTAssertTrue(ListingFilter.reclaimable.includes(sharedTarget, info: analyzer.info(for: sharedTarget)))
        XCTAssertEqual(analyzer.info(for: sharedTarget).category, .buildArtifact)
        XCTAssertEqual(analyzer.info(for: sharedTarget).tier, .regenerates)

        // Parent folders containing reclaimable items: included with reclaimable byte count
        let projectsInfo = analyzer.info(for: projects)
        XCTAssertTrue(ListingFilter.reclaimable.includes(projects, info: projectsInfo))
        XCTAssertEqual(ListingFilter.reclaimable.displayBytes(for: projects, info: projectsInfo),
                       5_000_000_000,
                       "Reclaimable mode must show only the 5 GB reclaimable share of the 25 GB Projects folder")

        let cargoInfo = analyzer.info(for: cargo)
        XCTAssertTrue(ListingFilter.reclaimable.includes(cargo, info: cargoInfo))
        XCTAssertEqual(ListingFilter.reclaimable.displayBytes(for: cargo, info: cargoInfo),
                       44_000_000_000)
    }

    func testDefaultSortModesMatchLensIntent() {
        XCTAssertEqual(ListingFilter.allFiles.defaultSortMode, .size)
        XCTAssertEqual(ListingFilter.reclaimable.defaultSortMode, .reclaim)
        XCTAssertEqual(ListingFilter.allCases, [.allFiles, .reclaimable])
    }
}

final class FullDiskAccessTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiskXFDA-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Restore permissions so cleanup succeeds
        if let items = try? FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) {
            for item in items {
                chmod(item.path, 0o755)
            }
        }
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testSandboxedReturnsNotApplicable() {
        XCTAssertEqual(FullDiskAccess.check(probePaths: [], isSandboxed: true), .notApplicable)
    }

    func testReadableProbesReturnGrantedAndSkipMissing() throws {
        let readable = tempDir.appendingPathComponent("readableDir")
        try FileManager.default.createDirectory(at: readable, withIntermediateDirectories: true)
        let missing = tempDir.appendingPathComponent("doesNotExist")

        let status = FullDiskAccess.check(probePaths: [missing.path, readable.path], isSandboxed: false)
        XCTAssertEqual(status, .granted)
    }

    func testUnreadableProbeReturnsDeniedEvenIfAnotherSucceeds() throws {
        let readable = tempDir.appendingPathComponent("readableDir")
        let blocked = tempDir.appendingPathComponent("blockedDir")
        try FileManager.default.createDirectory(at: readable, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(blocked.path, 0o000), 0)

        let status = FullDiskAccess.check(probePaths: [readable.path, blocked.path], isSandboxed: false)
        // Running as root ignores chmod 000; only assert denied for non-root users
        if geteuid() != 0 {
            XCTAssertEqual(status, .denied)
        }
    }

    func testAllMissingProbesReturnDenied() {
        let missing = tempDir.appendingPathComponent("nope").path
        XCTAssertEqual(FullDiskAccess.check(probePaths: [missing], isSandboxed: false), .denied)
    }

    func testScannerRecordsDeniedPathSample() throws {
        let blocked = tempDir.appendingPathComponent("secret")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(blocked.path, 0o000), 0)

        let exp = expectation(description: "scan")
        let session = ScanSession(path: tempDir.path) { _ in exp.fulfill() }
        session.start()
        wait(for: [exp], timeout: 10)

        if geteuid() != 0 {
            XCTAssertEqual(session.progress.deniedDirs, 1)
            XCTAssertEqual(session.progress.deniedPathsSample.count, 1)
            XCTAssertTrue(session.progress.deniedPathsSample.first?.hasSuffix("/secret") == true)
        }
    }
}
