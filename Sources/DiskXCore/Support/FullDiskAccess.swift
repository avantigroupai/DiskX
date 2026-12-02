import Foundation
import Darwin

/// Runtime Full Disk Access (TCC `kTCCServiceSystemPolicyAllFiles`) state for
/// the current process.
public enum FullDiskAccessStatus: Equatable, Sendable {
    /// Full Disk Access is active for the currently running binary.
    case granted
    /// Full Disk Access is not active (either not granted, or granted to a
    /// different/older binary signature or path before relaunch).
    case denied
    /// App Sandbox build — Full Disk Access does not apply; folder access is
    /// managed via user-picked security-scoped bookmarks.
    case notApplicable
}

/// Non-prompting Full Disk Access probe.
///
/// Probing Desktop/Documents/Downloads triggers macOS TCC consent alerts;
/// probing TCC-gated system/user locations such as `~/.Trash` or
/// `~/Library/Safari` never prompts — `open(2)` silently succeeds when Full
/// Disk Access is active and fails with `EPERM`/`EACCES` otherwise.
public enum FullDiskAccess {
    /// Ordered set of FDA-gated locations present on standard macOS installs.
    public static func defaultProbePaths(home: String = NSHomeDirectory()) -> [String] {
        [
            home + "/.Trash",
            home + "/Library/Safari",
            home + "/Library/Mail",
            home + "/Library/Messages",
            "/Library/Preferences/com.apple.TimeMachine.plist",
        ]
    }

    /// Evaluates whether the current process has Full Disk Access without
    /// triggering any system permission prompt.
    public static func check(probePaths: [String] = defaultProbePaths(),
                             isSandboxed: Bool = false) -> FullDiskAccessStatus {
        guard !isSandboxed else { return .notApplicable }

        var openedAny = false
        for path in probePaths {
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            if fd >= 0 {
                close(fd)
                openedAny = true
                continue
            }
            let err = errno
            if err == EPERM || err == EACCES {
                return .denied
            }
            // ENOENT / ENOTDIR / etc.: path not present on this Mac — try the next probe.
        }
        return openedAny ? .granted : .denied
    }
}
