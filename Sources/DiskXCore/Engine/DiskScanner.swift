import Foundation
import Darwin
import os

/// Live counters polled by the UI while a scan runs. Read through
/// `ScanSession.progress`, which takes a snapshot under a lock — the fields are
/// updated from every worker thread and are never individually consistent.
public struct ScanProgress: Sendable {
    public init() {}
    public var filesScanned: Int64 = 0
    public var dirsScanned: Int64 = 0
    public var bytesFound: Int64 = 0
    public var deniedDirs: Int64 = 0
    /// Bounded sample of directory paths that could not be opened during this scan,
    /// surfaced in the UI popover so users can inspect what was skipped and why.
    public var deniedPathsSample: [String] = []
    public var currentPath: String = ""
    public var finished: Bool = false

    public static let maxDeniedPathsSample = 50
}

/// Why a scan did not produce a tree.
///
/// Only the *root* failing is an error. Individual directories that cannot be
/// opened are counted in `ScanProgress.deniedDirs` and surfaced as the honest
/// "unreadable folders" chip, because a partial answer beats no answer — but an
/// unreadable root would otherwise look like an empty disk, which is a lie.
public enum ScanError: Error, LocalizedError {
    case cannotOpenRoot(String, errno: Int32)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .cannotOpenRoot(let path, let err):
            let hint = (err == EACCES || err == EPERM)
                ? " DiskX may need Full Disk Access (System Settings → Privacy & Security)."
                : ""
            return "Could not open \(path): \(String(cString: strerror(err))).\(hint)"
        case .cancelled:
            return "Scan cancelled."
        }
    }
}

/// One scan of a directory tree. Create, call `start`, poll `progress`, read `root` when done.
///
/// Uses `getattrlistbulk(2)` — the bulk enumeration syscall Finder uses — with a
/// work-stealing pool of workers, one buffer per worker. This is the fastest
/// userland directory walk available on APFS.
public final class ScanSession: @unchecked Sendable {
    private struct Job {
        let node: FileNode
        let path: String
    }

    // Attribute constants from <sys/attr.h>, declared locally as UInt32 to avoid
    // sign-conversion issues with the imported macros.
    private static let CMN_RETURNED_ATTRS: UInt32 = 0x8000_0000
    private static let CMN_ERROR: UInt32 = 0x2000_0000
    private static let CMN_NAME: UInt32 = 0x0000_0001
    private static let CMN_DEVID: UInt32 = 0x0000_0002
    private static let CMN_OBJTYPE: UInt32 = 0x0000_0008
    private static let CMN_MODTIME: UInt32 = 0x0000_0400
    private static let CMN_ACCTIME: UInt32 = 0x0000_1000
    private static let CMN_FLAGS: UInt32 = 0x0004_0000
    private static let CMN_FILEID: UInt32 = 0x0200_0000
    /// st_flags bit: dataless placeholder (content held by a file provider).
    private static let SF_DATALESS_FLAG: UInt32 = 0x4000_0000
    private static let FILE_LINKCOUNT: UInt32 = 0x0000_0001
    private static let FILE_TOTALSIZE: UInt32 = 0x0000_0002
    private static let FILE_ALLOCSIZE: UInt32 = 0x0000_0004

    private static let VREG: UInt32 = 1
    private static let VDIR: UInt32 = 2
    private static let VLNK: UInt32 = 5

    /// Bundle-ish directory extensions we don't descend into visually (still sized fully).
    static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "xcarchive", "photoslibrary", "musiclibrary",
        "tvlibrary", "fcpbundle", "imovielibrary", "aplibrary", "plugin", "kext",
        "qlgenerator", "xpc", "prefpane", "appex", "docset", "playground",
        "xcodeproj", "xcworkspace", "pkpass", "scptd", "lproj",
    ]

    /// Paths never descended into when scanning system roots (other volumes, VM, autofs).
    /// /System/Volumes/Data is skipped because its content is already reached through
    /// the root-level firmlinks (/Users, /Applications, …) — descending would count
    /// the whole Data volume twice.
    static let systemSkipPaths: Set<String> = [
        "/Volumes", "/dev", "/net", "/home",
        "/System/Volumes/Preboot", "/System/Volumes/VM", "/System/Volumes/Update",
        "/System/Volumes/Recovery", "/System/Volumes/Hardware", "/System/Volumes/iSCPreboot",
        "/System/Volumes/xarts", "/System/Volumes/Data",
        "/private/var/vm",
    ]

    public let rootPath: String
    public private(set) var root: FileNode?

    private let cond = NSCondition()
    private var pending: [Job] = []
    private var outstanding: Int = 0
    private var cancelled = false

    private struct HardlinkKey: Hashable {
        let dev: UInt32
        let ino: UInt64
    }

    private let progressLock = OSAllocatedUnfairLock(initialState: ScanProgress())
    private let hardlinkLock = OSAllocatedUnfairLock(initialState: Set<HardlinkKey>())
    private let idCounter = OSAllocatedUnfairLock(initialState: UInt64(0))

    private let workerCount: Int
    private let onCompletion: @Sendable (Result<FileNode, ScanError>) -> Void
    private let startedAt = Date()
    public private(set) var duration: TimeInterval = 0

    public init(path: String,
                workerCount: Int = max(4, ProcessInfo.processInfo.activeProcessorCount),
                completion: @escaping @Sendable (Result<FileNode, ScanError>) -> Void) {
        // Resolve symlinks so node paths reconstruct correctly (/tmp → /private/tmp).
        let resolved = (path as NSString).resolvingSymlinksInPath
        self.rootPath = resolved.isEmpty ? path : resolved
        self.workerCount = workerCount
        self.onCompletion = completion
    }

    public var progress: ScanProgress { progressLock.withLock { $0 } }

    public func cancel() {
        cond.lock()
        cancelled = true
        cond.broadcast()
        cond.unlock()
    }

    /// Process-wide: never trigger iCloud/File-Provider downloads while scanning.
    /// Without this, open(2) on a dataless directory (e.g. ~/Library/CloudStorage)
    /// blocks until the provider materializes it — potentially forever.
    /// IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES=3, IOPOL_SCOPE_PROCESS=0, OFF=1.
    private static let datalessPolicyApplied: Bool = {
        setiopolicy_np(3, 0, 1) == 0
    }()

    public func start() {
        _ = Self.datalessPolicyApplied
        // Probe with open(2), not just lstat: an unreadable root must fail loudly
        // instead of completing as an empty "success".
        let probeFD = open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard probeFD >= 0 else {
            let err = errno
            let cb = onCompletion, path = rootPath
            DispatchQueue.main.async { cb(.failure(.cannotOpenRoot(path, errno: err))) }
            return
        }
        close(probeFD)

        let rootName = rootPath == "/" ? "/" : rootPath
        let rootNode = FileNode(id: nextID(), name: rootName, flags: [.directory], parent: nil)
        self.root = rootNode

        cond.lock()
        pending = [Job(node: rootNode, path: rootPath)]
        outstanding = 1
        cond.unlock()

        let group = DispatchGroup()
        for _ in 0..<workerCount {
            DispatchQueue.global(qos: .userInitiated).async(group: group) { [self] in
                workerLoop()
            }
        }
        group.notify(queue: .main) { [self] in
            duration = Date().timeIntervalSince(startedAt)
            let wasCancelled = cond.withLocked { cancelled }
            if wasCancelled {
                onCompletion(.failure(.cancelled))
                return
            }
            rootNode.sortBySizeRecursively()
            rootNode.markScanComplete()
            progressLock.withLock { $0.finished = true }
            onCompletion(.success(rootNode))
        }
    }

    private func nextID() -> UInt64 {
        idCounter.withLock { $0 += 1; return $0 }
    }

    // MARK: - Worker

    private func workerLoop() {
        let bufSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { buffer.deallocate() }

        while true {
            cond.lock()
            while pending.isEmpty && outstanding > 0 && !cancelled {
                cond.wait()
            }
            if cancelled || (pending.isEmpty && outstanding == 0) {
                cond.broadcast()
                cond.unlock()
                return
            }
            let job = pending.removeLast()
            cond.unlock()

            processDirectory(job, buffer: buffer, bufSize: bufSize)

            cond.lock()
            outstanding -= 1
            if outstanding == 0 { cond.broadcast() }
            cond.unlock()
        }
    }

    private func enqueue(_ jobs: [Job]) {
        guard !jobs.isEmpty else { return }
        cond.lock()
        pending.append(contentsOf: jobs)
        outstanding += jobs.count
        cond.broadcast()
        cond.unlock()
    }

    /// DISKX_TRACE=1 logs every directory before open(2) — the tail of the log
    /// identifies directories whose filesystem blocks the scan.
    /// Debug builds only. In a release build this would let anyone who can set an
    /// environment variable for the process turn an FDA-privileged scanner into a
    /// whole-disk path oracle, streaming every directory it visits to stderr.
    #if DEBUG
    private static let traceEnabled = ProcessInfo.processInfo.environment["DISKX_TRACE"] != nil
    #else
    private static let traceEnabled = false
    #endif

    private func processDirectory(_ job: Job, buffer: UnsafeMutableRawPointer, bufSize: Int) {
        if Self.traceEnabled, let data = (job.path + "\n").data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
        // O_NONBLOCK is the guard against a hung scan: opening a directory that
        // sits on a stalled provider/synthetic mount would otherwise block this
        // worker forever, so `outstanding` never reaches 0 and the scan never
        // finishes. Non-blocking returns immediately (EAGAIN/ENOTSUP) instead.
        let fd = open(job.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            let err = errno
            if err == EACCES || err == EPERM || err == EAGAIN || err == ENOTSUP {
                progressLock.withLock {
                    $0.deniedDirs = SaturatingMath.add($0.deniedDirs, 1)
                    if $0.deniedPathsSample.count < ScanProgress.maxDeniedPathsSample {
                        $0.deniedPathsSample.append(job.path)
                    }
                }
            }
            job.node.markScanComplete()
            return
        }
        defer { close(fd) }

        var attrs = attrlist()
        attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = Self.CMN_RETURNED_ATTRS | Self.CMN_ERROR | Self.CMN_NAME | Self.CMN_DEVID
            | Self.CMN_OBJTYPE | Self.CMN_MODTIME | Self.CMN_ACCTIME | Self.CMN_FLAGS | Self.CMN_FILEID
        attrs.fileattr = Self.FILE_LINKCOUNT | Self.FILE_TOTALSIZE | Self.FILE_ALLOCSIZE

        var newJobs: [Job] = []
        var batchAllocated: Int64 = 0
        var batchLogical: Int64 = 0
        var batchFiles: Int64 = 0

        while true {
            if cond.withLocked({ cancelled }) { break }
            let count = getattrlistbulk(fd, &attrs, buffer, bufSize, 0)
            if count <= 0 { break }

            var offset = 0
            for _ in 0..<count {
                // Defence in depth: every field width below is derived from data in
                // this buffer. The kernel is the writer, but VFS drivers (SMB, NFS,
                // FUSE) participate, so a desynced parse must not walk off the end.
                guard offset >= 0, offset + 24 <= bufSize else { break }
                let entry = buffer.advanced(by: offset)
                let entryLength = Int(entry.loadUnaligned(as: UInt32.self))
                // A zero length would re-parse the same entry `count` times; an
                // oversized one would read past the buffer.
                guard entryLength > 0, offset + entryLength <= bufSize else { break }
                let entryEnd = offset + entryLength
                var p = entry.advanced(by: 4)

                // attribute_set_t: five u_int32 groups
                let retCommon = p.loadUnaligned(as: UInt32.self)
                let retFile = p.advanced(by: 12).loadUnaligned(as: UInt32.self)
                p = p.advanced(by: 20)

                if retCommon & Self.CMN_ERROR != 0 {
                    p = p.advanced(by: 4)
                }

                var name = ""
                if retCommon & Self.CMN_NAME != 0 {
                    // attrreference_t: a SIGNED offset from the reference's own
                    // address plus a length. Validate both against this entry, and
                    // bound the C-string read so a missing NUL cannot run away.
                    // Absolute position of the attrreference within the buffer.
                    // `p` already accounts for the entry offset — do not add it twice.
                    let refOffset = buffer.distance(to: p)
                    let nameOffset = Int(p.loadUnaligned(as: Int32.self))
                    let nameLength = Int(p.advanced(by: 4).loadUnaligned(as: UInt32.self))
                    let nameStart = refOffset + nameOffset
                    if nameOffset != 0, nameLength > 0,
                       nameStart >= 0, nameStart + nameLength <= entryEnd {
                        let base = buffer.advanced(by: nameStart)
                            .assumingMemoryBound(to: UInt8.self)
                        // attr_length includes the trailing NUL; stop at the first
                        // one but never read beyond the declared length.
                        var len = 0
                        while len < nameLength && base[len] != 0 { len += 1 }
                        name = String(decoding: UnsafeBufferPointer(start: base, count: len),
                                      as: UTF8.self)
                    }
                    p = p.advanced(by: 8)
                }

                var devID: UInt32 = 0
                if retCommon & Self.CMN_DEVID != 0 {
                    devID = p.loadUnaligned(as: UInt32.self)
                    p = p.advanced(by: 4)
                }

                var objType: UInt32 = 0
                if retCommon & Self.CMN_OBJTYPE != 0 {
                    objType = p.loadUnaligned(as: UInt32.self)
                    p = p.advanced(by: 4)
                }

                var modified: TimeInterval = 0
                if retCommon & Self.CMN_MODTIME != 0 {
                    modified = TimeInterval(p.loadUnaligned(as: Int64.self))
                    p = p.advanced(by: 16)
                }

                var accessed: TimeInterval = 0
                if retCommon & Self.CMN_ACCTIME != 0 {
                    accessed = TimeInterval(p.loadUnaligned(as: Int64.self))
                    p = p.advanced(by: 16)
                }

                var stFlags: UInt32 = 0
                if retCommon & Self.CMN_FLAGS != 0 {
                    stFlags = p.loadUnaligned(as: UInt32.self)
                    p = p.advanced(by: 4)
                }

                var fileID: UInt64 = 0
                if retCommon & Self.CMN_FILEID != 0 {
                    fileID = p.loadUnaligned(as: UInt64.self)
                    p = p.advanced(by: 8)
                }

                var linkCount: UInt32 = 1
                if retFile & Self.FILE_LINKCOUNT != 0 {
                    linkCount = p.loadUnaligned(as: UInt32.self)
                    p = p.advanced(by: 4)
                }

                // Sizes are filesystem-reported and untrusted: sparse files report
                // petabytes, and a hostile SMB/NFS/FUSE server can report Int64.max
                // or a negative off_t. Clamp here so nothing absurd ever reaches the
                // aggregation arithmetic.
                var logicalSize: Int64 = 0
                if retFile & Self.FILE_TOTALSIZE != 0 {
                    logicalSize = SaturatingMath.sanitizeSize(p.loadUnaligned(as: Int64.self))
                    p = p.advanced(by: 8)
                }

                var allocatedSize: Int64 = 0
                if retFile & Self.FILE_ALLOCSIZE != 0 {
                    allocatedSize = SaturatingMath.sanitizeSize(p.loadUnaligned(as: Int64.self))
                }

                offset += entryLength
                if name.isEmpty { continue }

                let childPath = job.path == "/" ? "/" + name : job.path + "/" + name

                if objType == Self.VDIR {
                    var flags: FileNode.Flags = [.directory]
                    let ext = (name as NSString).pathExtension.lowercased()
                    if !ext.isEmpty && Self.packageExtensions.contains(ext) {
                        flags.insert(.package)
                    }
                    // Dataless directories (iCloud/Dropbox/OneDrive placeholders)
                    // are never descended into: even with the materialize-off
                    // policy, a wedged provider can block open(2) forever.
                    let isDataless = stFlags & Self.SF_DATALESS_FLAG != 0
                    if isDataless { flags.insert(.cloudDataless) }
                    let child = FileNode(id: nextID(), name: name, flags: flags,
                                         modified: modified, accessed: accessed, parent: job.node)
                    job.node.appendChild(child)
                    if !isDataless && !Self.systemSkipPaths.contains(childPath) {
                        newJobs.append(Job(node: child, path: childPath))
                    } else {
                        child.markScanComplete()
                    }
                } else if objType == Self.VREG || objType == Self.VLNK {
                    var flags: FileNode.Flags = objType == Self.VLNK ? [.symlink] : []
                    var countedAllocated = allocatedSize
                    var countedLogical = logicalSize
                    // Hard links: count the size only once per (device, inode) —
                    // inode numbers alone can repeat across volumes.
                    if linkCount > 1 && fileID != 0 {
                        let key = HardlinkKey(dev: devID, ino: fileID)
                        let isFirst = hardlinkLock.withLock { seen -> Bool in
                            seen.insert(key).inserted
                        }
                        if !isFirst {
                            flags.insert(.hardlinkDup)
                            countedAllocated = 0
                            countedLogical = 0
                        }
                    }
                    let child = FileNode(id: nextID(), name: name, flags: flags,
                                         modified: modified, accessed: accessed, parent: job.node,
                                         allocatedSize: countedAllocated, logicalSize: countedLogical)
                    job.node.appendChild(child)
                    batchAllocated = SaturatingMath.add(batchAllocated, countedAllocated)
                    batchLogical = SaturatingMath.add(batchLogical, countedLogical)
                    batchFiles = SaturatingMath.add(batchFiles, 1)
                }
                // Sockets, fifos, devices: ignored.
            }
        }

        if batchFiles > 0 || batchAllocated > 0 {
            job.node.propagateSizes(allocated: batchAllocated, logical: batchLogical, files: batchFiles)
        }
        job.node.markScanComplete()
        enqueue(newJobs)

        let files = batchFiles, bytes = batchAllocated
        progressLock.withLock {
            $0.filesScanned = SaturatingMath.add($0.filesScanned, files)
            $0.dirsScanned = SaturatingMath.add($0.dirsScanned, 1)
            $0.bytesFound = SaturatingMath.add($0.bytesFound, bytes)
            $0.currentPath = job.path
        }
    }
}

private extension NSCondition {
    func withLocked<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
