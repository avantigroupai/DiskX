---
name: diskx
description: Agent-native headless APFS disk scanner (`diskx-cli`) for deterministic JSON space audits, snapshot diffs, and safe build/cache reclaim candidate discovery on macOS.
---

# DiskX CLI (`diskx-cli`)

Headless, read-only Swift CLI built directly on `DiskXCore` (`ScanSession` `getattrlistbulk(2)` APFS scanner + `ReclaimAnalyzer`). Zero GUI/AppKit initialization, zero duplicated scanning logic, and never deletes files.

## Build / Invoke

```sh
swift build --product diskx-cli
.build/debug/diskx-cli --help
```

## Subcommands

### 1. `scan [<path>] [--depth <N>] [--min-mb <N>] [--json]`
Scans `<path>` (defaults to `.`) using DiskX's real APFS `getattrlistbulk(2)` engine and emits deterministic JSON sorted by `(sizeBytes desc, name asc, path asc)`.

- `--depth <N>`: max child depth (`0` = root summary only, `1` = immediate children, omitted = full tree).
- `--min-mb <N>`: omit nodes smaller than `N` decimal MB (`1 MB = 1,000,000 bytes`, matching macOS Finder).
- `--json`: emit machine-readable JSON.

Schema:
```json
{
  "durationMs": 12,
  "fileCount": 42,
  "nodes": [
    {
      "children": [],
      "itemCount": 10,
      "name": "target",
      "path": "/path/to/repo/target",
      "sizeBytes": 4096000
    }
  ],
  "root": "/path/to/repo",
  "scannedAt": "2026-12-16T13:31:00Z",
  "totalBytes": 8192000
}
```

### 2. `diff <baseline.json> <after.json> [--json]`
Computes deterministic byte and item-count deltas per path between two saved `scan --json` snapshots. Unchanged paths are omitted; changes are sorted by `(|deltaBytes| desc, path asc)`.

Schema:
```json
{
  "afterRoot": "/path/to/repo",
  "afterScannedAt": "2026-12-16T13:35:00Z",
  "baselineRoot": "/path/to/repo",
  "baselineScannedAt": "2026-12-16T13:31:00Z",
  "changes": [
    {
      "afterBytes": 8192,
      "afterItemCount": 2,
      "baselineBytes": 4096,
      "baselineItemCount": 1,
      "deltaBytes": 4096,
      "deltaItemCount": 1,
      "name": "artifact.bin",
      "path": "/path/to/repo/artifact.bin",
      "status": "modified"
    }
  ],
  "fileCountDelta": 1,
  "totalBytesDelta": 4096
}
```

### 3. `candidates [<path>] [--min-mb <N>] [--json]`
Identifies safe reclaimable (`Regenerates`) build and cache directories (`target/`, `DerivedData/`, `.build/`, `node_modules/`, `node_modules/.cache/`, `.cache/`, `Caches/`, `.gradle/`, `dist/`, `__pycache__/`, etc.) sorted by `(sizeBytes desc, path asc)`.

Schema:
```json
{
  "candidateCount": 1,
  "candidates": [
    {
      "category": "Build Artifacts",
      "itemCount": 12,
      "name": "target",
      "path": "/path/to/repo/target",
      "reason": "Build artifact — regenerates on next build · untouched today · frees 4.1 MB now",
      "safetyTier": "Regenerates",
      "sizeBytes": 4096000
    }
  ],
  "minMb": 0,
  "root": "/path/to/repo",
  "scannedAt": "2026-12-16T13:31:00Z",
  "totalReclaimableBytes": 4096000
}
```

## Safety & Exclusion Invariants

`diskx-cli` is strictly read-only. In addition, `candidates` NEVER descends into or emits:
- Git metadata: `.git` (`/.git`, `/.git/`)
- Active locks: `*.lock`, `*.lck`, `*.pid`, `lockfile`, `locks/`
- AI agent session stores:
  - `~/.grok/sessions`
  - `~/.codex/sessions`
  - `~/.claude/projects`
  - `orca/antigravity-chat`
  - `orca/agy-sessions`
- macOS protected system prefixes (`/System`, `/usr`, `/bin`, `/sbin`, `/private/var/db`, `/Library/Apple`, `/cores`)

## Composition with `processx`

Pipe `scan --json` directly into `processx` for dry-run cleanup planning:

```sh
diskx-cli scan ~/Projects --depth 3 --min-mb 50 --json \
  | processx cleanup --from-stdin --dry-run --json
```

Track disk impact before and after a build/cleanup:

```sh
diskx-cli scan ~/Projects --json > /tmp/before.json
# ... run build or cleanup ...
diskx-cli scan ~/Projects --json > /tmp/after.json
diskx-cli diff /tmp/before.json /tmp/after.json --json
```
