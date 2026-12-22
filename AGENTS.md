# AGENTS.md — MacLimpar Shared Source of Truth

MacLimpar is a modular, native Apple Silicon (`arm64`) macOS 14+ application (GPL-3.0, derived around `tw93/Mole` CLI as an updatable read-only probe engine).

## Build & Packaging Commands (No Full Xcode Required)
- Verify compile (Debug): `./scripts/verify_build.sh`
- Fetch official Mole Seed (optional offline baseline): `./scripts/fetch_mole_seed.sh`
- Package standalone `dist/MacLimpar.app` (Release `arm64`): `./scripts/build_app.sh`

## Architecture & Module Map
1. `Sources/MacLimparCore`:
   - `Models.swift`: Shared entities (`CleanupCandidate`, `ConfidenceTier`, `MacLimparModule`).
   - `ConcurrencyLimiter.swift`: Max-3 concurrent `.utility` + `PRIO_DARWIN_BG` limiter.
   - `DatabaseActor.swift`: Zero-dependency macOS built-in `libsqlite3` (`import SQLite3`) actor for file fingerprints, `.pkg` BOM receipts, trash audit trail, and snapshot index.
   - `SafeTrashEngine.swift`: Single deletion sink (`trashItem` for user files; single-shot admin `bootout` + move to `~/.Trash/MacLimpar-System-*` + `chown -h uid:gid` for root files) + 1-click restore.
   - `LocalizationAndKnowledge.swift`: Reactive `zh-Hans` / `zh-Hant` / `en` strings + human-readable path & vendor alias dictionary (`Ivanti` <-> `net.pulsesecure`).
2. `Sources/MoleBridge`: Dual-layer Mole engine (`Application Support/MacLimpar/Engines/mole` hot-update overlay + `.app/Contents/Resources/MoleSeed` baseline) + read-only `MOLE_DRY_RUN=1` parser.
3. `Sources/DeepUninstaller`: App uninstaller, native `/usr/bin/lsbom -s` receipt indexer, Spotlight-backed Orphaned Files view, and `chflags uchg` Anti-Resurrection tombstone lock (with 1-click unlock list).
4. `Sources/StartupManager`: Full-spectrum autostart & live background process manager (LaunchAgents/Daemons, embedded LoginItems, `sfltool dumpbtm`, `crontab`), TeamID/path vendor grouping, and **Freeze / Wake** without uninstalling.
5. `Sources/DedupEngine`: 3-stage exact hash funnel, **separate APFS shared-block (`EF_MAY_SHARE_BLOCKS`) tab (unchecked by default)**, native Swift PKZIP+Deflate XML text extractor (`.docx/.pptx/.xlsx`), 64-bit SimHash clustering, and Apple Vision `VNGenerateImageFeaturePrintRequest` similar photo grouping.
6. `Sources/DocSnapshot`: Default-OFF opt-in `FSEvents` watcher on user-selected folders, LZFSE compressed CAS store (50MB/file, 20 versions, 2GB quota), `NSFileVersion` reader, and `CollectionDifference` red/green text diff.
7. `Sources/DiskAndSecurity`: True physical disk analyzer (`totalFileAllocatedSizeKey`, iCloud placeholder exclusion, stale files, `.dmg/.pkg` installers) + optional on-demand local `clamscan` wrapper.
8. `Sources/MacLimparApp`: Native SwiftUI UI enforcing Icon + Plain Explanation + Hover Tooltip + `Cmd+F` cross-alias search, and dynamic quit-on-close (`true` unless Module 4 snapshot watcher is explicitly enabled).

Always update `docs/PROGRESS.md` after completing any milestone verification.
