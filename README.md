<div align="center">
  <img src="Resources/AppIcon.png" width="118" height="118" alt="MacLimpar Logo" />
  <h1>MacLimpar</h1>
  <p><strong>Native Apple Silicon (<code>arm64</code>) macOS Cleaner, Deep Uninstaller, Stealth Launchd &amp; Protection Override Auditor, and SimHash Deduplicator</strong></p>
  <p>
    <img src="https://img.shields.io/badge/Platform-macOS_14.0%2B_%7C_27.3-0D3B66?style=flat-square" alt="Platform" />
    <img src="https://img.shields.io/badge/Arch-Apple_Silicon_arm64-1F6E8C?style=flat-square" alt="Architecture" />
    <img src="https://img.shields.io/badge/Build-CLT_Only_(Zero_Xcode.app)-E39A2D?style=flat-square" alt="Zero Xcode" />
    <img src="https://img.shields.io/badge/Safety-100%25_Trash_Only_(Zero_rm_-rf)-1FA873?style=flat-square" alt="Trash Only" />
    <img src="https://img.shields.io/badge/License-GPL--3.0-2B5B84?style=flat-square" alt="License" />
  </p>
</div>

**MacLimpar** (*"Limpar"* — Portuguese for *"to clean"*) is an open-source, 100% native Apple Silicon (`arm64`, zero Rosetta, zero Electron) macOS maintenance and security transparency suite. It combines an independently hot-updatable **read-only [`tw93/Mole`](https://github.com/tw93/Mole) cache probe engine** with a strict **unified Cleanup Shopping Cart & Trash-only removal sink**, local **SQLite scan persistence & $\Delta$ delta tracking**, full-spectrum **`Launchd` / `KeepAlive` Stop & Freeze control**, **macOS 27.3 `System & App Protection Override` + read-only `TCC.db` ghost grant auditing**, and zero-dependency **Office/PDF 64-bit `SimHash` + Apple Vision deduplication** — compiling in seconds using only the 1.5 GB macOS Command Line Tools without installing the 30 GB+ `Xcode.app`.

---

## Part I — English Documentation

### 1. Four Non-Negotiable Safety & Performance Red Lines

1. **On-Demand & Quit-on-Close by Default**: Zero heavy resident background helper daemons (`SMJobBless` / `PrivilegedHelperTools` are strictly forbidden). Closing the main window terminates the process completely (`0 MB` idle footprint) unless you explicitly opt into Menu-Bar Residence in Settings or enable the opt-in Document Snapshot watcher.
2. **100% Unified Cleanup Shopping Cart + Safe macOS Trash Routing**: Direct `rm -rf` on user data and automatic emptying of `~/.Trash` are strictly prohibited. Every candidate enters the unified bottom Cleanup Shopping Cart first (only verified rebuildable caches are pre-checked; personal configs, App Groups, and APFS shared clones default to unchecked). Root-owned `/Library` leftovers batch into a **single on-demand macOS administrator prompt**, automatically clear rogue `chflags uchg/schg` self-protection locks, return ownership (`chown -h uid:gid`) inside `~/.Trash/MacLimpar-System-<timestamp>/`, pop up a clear post-cleanup Trash summary dialog, and log original permissions in SQLite for **1-click Undo ("Put Back")**.
3. **Bounded Low-Priority Multithreaded Queue**: All disk enumeration, streaming SHA-256 hashing, OpenXML/PDF text extraction, 64-bit `SimHash`, and Apple Vision neural feature prints run on `.utility` QoS + Darwin kernel background I/O throttling (`PRIO_DARWIN_BG`) inside a 2-slot concurrent `BackgroundTaskCenter` FIFO queue. Switching pages never interrupts active scans.
4. **Zero-Dependency Local SQLite Persistence & $\Delta$ Tracking**: Powered directly by macOS's built-in `/usr/lib/libsqlite3.dylib` (WAL mode) to cache file fingerprints, index `/var/db/receipts/*.bom` `.pkg` receipts, persist your latest scan results across restarts (auto-pruning deleted paths on launch so screens are never blank), record Checkup History, and highlight re-scan deltas (`🆕 New` and `📈 +Size` badges).

### 2. Core Modules Matrix

| Module | What It Solves | Key Technical Highlights |
| :--- | :--- | :--- |
| **Smart Checkup & $\Delta$ History** | Beginner-friendly 1-click full health sweep with historical comparison | Queues 4 parallel background scans (Caches, Orphans, Startup/Override, Installers), restores last results instantly from SQLite, shows Last Checkup elapsed time, and tracks net space $\Delta$ |
| **System & Dev Caches (`MoleBridge`)** | Xcode `DerivedData`, browser media caches, `npm`/`pnpm`/`brew`/cargo caches & logs | Dual-layer overlay (`Application Support` hot-update + bundled `MoleSeed`) invoking `tw93/Mole` strictly with `MOLE_DRY_RUN=1` & `MOLE_TEST_NO_AUTH=1` |
| **Deep Uninstaller (`DeepUninstaller`)** | Multi-app batch uninstallation, orphaned `~/Library` leftovers, and rogue updater resurrection | Crash-free 0ms multi-app checkboxes, native `/usr/bin/lsbom -s` `.pkg` BOM indexer, Spotlight Orphaned Leftovers scanner, and `chflags uchg` Anti-Resurrection Tombstone Locks |
| **Startup, Background & Override Audit (`StartupManager`)** | Stealth `LaunchDaemons` (e.g. `net.pulsesecure.*` under Ivanti VPN), `KeepAlive` loops & privilege creep | Correlates 3 `Launchd` directories, embedded `LoginItems`, `crontab`, and live background PIDs; **Stop & Freeze / Wake** (`SIGTERM` + `launchctl bootout + disable`); read-only `TCC.db` + `systemextensionsctl` audit for macOS 27.3 **`System & App Protection Override`**, `.plist` Trash checkboxes, and `tccutil` 1-click reset |
| **Exact Dedup, SimHash & Vision (`DedupEngine`)** | Duplicate files, near-duplicate revised Office/PDF drafts, and burst photos | 3-stage hash funnel (size -> 4 KB head/tail -> 64 KB streaming SHA-256), hardlink/bundle/iCloud stub skip, **separate unchecked APFS Clone (`mayShareFileContentKey`) tab**, pure Swift PKZIP+Deflate `.docx/.pptx/.xlsx` text extractor + 64-bit `SimHash`, and `VNGenerateImageFeaturePrintRequest` |
| **Opt-In Document Snapshots (`DocSnapshot`)** | Accidental overwrites on active working drafts without Git | Default OFF; watches only user-picked folders via `FSEvents`, stores LZFSE-compressed CAS snapshots (`<= 50 MB/file`, `<= 20 versions`, `<= 2 GB` quota), and renders red/green `CollectionDifference` paragraph diffs |
| **Physical Disk & Undo Ledger (`DiskAndSecurity`)** | True physical block usage vs. sparse/iCloud illusions + recovery ledger | `totalFileAllocatedSizeKey` large files/folders, stale files (`> 180d`), `.dmg/.pkg` installers, optional on-demand local `clamscan` wrapper, and 1-click Trash Undo Ledger |
| **Mission Control HUD & Settings** | Live system load visibility, permission clarity, and Dual-OTA updates | Zero-subprocess Mach CPU & Disk rings, **dual-layer Outer RAM Capacity Ring + Inner XNU Rising Liquid-Wave Memory Pressure Sphere**, macOS 27.3 3-step live Full Disk Access verifier, 4-language UI (`System`, `zh-Hans`, `zh-Hant`, `en`), `SMAppService` Launch-at-Login, and Dual-Engine OTA |

### 3. Installation & Zero-Xcode Local Build

#### Option A: Download Prebuilt Apple Silicon Release (`.dmg` / `.zip`)
1. Download the latest `MacLimpar-<version>-arm64.dmg` from [GitHub Releases](https://github.com/1To-5at0sh1/MacLimpar/releases) and drag **MacLimpar.app** into `/Applications`.
2. Because releases are compiled locally without a paid Apple Developer ID notarization subscription, clear the quarantine attribute once on first launch:
   ```zsh
   xattr -cr /Applications/MacLimpar.app && open /Applications/MacLimpar.app
   ```
3. **macOS 27.3+ Full Disk Access Tip**: Open MacLimpar and click **Enable Disk Access ->** (or **Settings -> Setup**) to launch the built-in 3-step live verifier. In System Settings -> **Privacy & Security -> Full Disk Access**, toggle **MacLimpar** ON and select **`Bypass System Protections`** (bottom-left) rather than `Choose Folders` so Safari caches, sandbox containers, and `TCC.db` read-only auditing are unlocked.

#### Option B: Build Locally from Source (1.5 GB Command Line Tools Only — Zero 30 GB Xcode!)
Requires an Apple Silicon Mac (`M1` / `M2` / `M3` / `M4`) running macOS 14.0+ with `xcode-select --install`:

```zsh
git clone https://github.com/1To-5at0sh1/MacLimpar.git
cd MacLimpar
./scripts/verify_build.sh && ./scripts/build_app.sh && open /Applications/MacLimpar.app
```

#### Maintainer Local-First Release Workflow (Zero Cloud Runner Queue)
MacLimpar compiles and packages Release artifacts (`.dmg`, `.zip`, and `SHA256SUMS.txt`) directly on local Apple Silicon hardware and publishes straight to GitHub Releases via `gh`:

```zsh
./scripts/publish_to_github.sh 1.9.3
```

### 4. Open-Source Attribution & License
- **Upstream Cache Probe Attribution**: Module 1's hot-updatable read-only cache discovery rules build around the open-source [`tw93/Mole`](https://github.com/tw93/Mole) CLI project (GPL-3.0). MacLimpar is an independent community project and is not affiliated with or endorsed by the official commercial *Mole for Mac* GUI app.
- **License**: Distributed under the **GNU General Public License v3.0 ([GPL-3.0](LICENSE))**.

---

## Part II — 中文完整說明

**MacLimpar**（*Limpar* 源自葡萄牙語「清掃、潔淨」）是一款 100% 原生運行於 Apple Silicon（`arm64`，零 Rosetta 轉譯、零 Electron 臃腫框架）的開源 macOS 深度清理、無主殘留卸載、流氓自啟休眠、越權自保審計與近似文件去重工具。底層快取規則探測圍繞開源項目 [`tw93/Mole`](https://github.com/tw93/Mole) 構建（支援獨立熱更新且強制唯讀探測），無需安裝 30GB+ 的完整版 `Xcode.app`，僅憑系統 1.5GB **Command Line Tools** 即可在十餘秒內完成本機原生編譯與打包。

### 1. 四大安全與性能紅線

1. **按需運行、用完即退（零常駐特權守護行程）**：嚴禁安裝任何 `SMJobBless` / `PrivilegedHelper` 背景常駐 root 服務。預設關閉主視窗即徹底退出程序（0 MB 背景佔用）；僅在您於「設定」主動切換為「保留頂部選單列常駐」或開啟模組 4 文件快照監聽時，才會保留輕量選單列圖示。
2. **100% 統一待清理購物車 + 唯一系統垃圾桶出口（嚴禁 `rm -rf` 直刪）**：所有待清理項目統一透過左側核取方塊加入底部「待清理購物車」抽屜（預設僅自動勾選可安全重建的純快取；個人配置、`App Group` 與 APFS 共享區塊預設絕不勾選）。涉及 `/Library` 的系統級殘留按需合併彈出**單次**管理員授權框，自動破除流氓軟體自設的 `chflags uchg/schg` 防刪鎖，移入 `~/.Trash/MacLimpar-System-<時間戳>/` 並將所有權歸還當前使用者；結算後彈出清理完成摘要（可一鍵打開系統垃圾桶檢查或手動清空，或於「還原帳本」一鍵原權限放回）。
3. **雙槽背景排程佇列 + XNU 動態水位記憶體壓力球**：所有磁碟遍歷、串流雜湊、Office/PDF 文字抽提、`SimHash` 與 Apple Vision 特徵運算均限制在 `.utility` 與 Darwin `PRIO_DARWIN_BG` 背景低優先級佇列中並行執行，隨意切換功能頁面絕不中斷掃描；右側效能艙採用 Mach 核心直讀，外藍環展示已調用記憶體容量，內球以動態波浪水位即時呈現 XNU 核心真實**記憶體壓力（綠=輕鬆 / 黃=偏高 / 紅=吃緊）**。
4. **零外網依賴本機 SQLite 斷點記憶與 $\Delta$ 增減量對比**：直接呼叫 macOS 內建 `libsqlite3`（WAL 模式）持久化保存每次掃描結果、已裝軟體清單、自啟快照與全景體檢歷史時間軸。重開軟體秒級恢復上次列表（自動剔除磁碟已消失路徑，告別重開空白頁），再次掃描自動標註 `🆕 新增`、`📈 +體積增長` 與 `較前次 +XX / −YY` 淨變化。

### 2. 八大核心功能模組

| 功能模組 | 解決痛點 | 核心技術亮點 |
| :--- | :--- | :--- |
| **智慧全景體檢與歷史趨勢** | 新手打開軟體不知從何下手、重開後列表空白 | 一鍵並行排入四大背景掃描，顯示上次體檢時間與間隔提示，SQLite 自動記憶上次清單並繪製歷次體檢空間增減時間軸 |
| **系統垃圾與開發快取 (`MoleBridge`)** | Xcode 編譯產物、瀏覽器快取、`npm`/`brew` 與日誌堆積 | 雙層 Overlay 熱更新機制，強制注入 `MOLE_DRY_RUN=1` 唯讀借用 Mole 探測規則，不破壞 `.app` 簽章 |
| **增強卸載與孤立殘留 (`DeepUninstaller`)** | 直接拖垃圾桶刪 App 留下的孤島資料夾、流氓軟體死灰復燃 | 零延遲多款軟體批量打勾入購物車、原生 `/usr/bin/lsbom -s` 極速 `.pkg` 回執索引、Spotlight 全碟反查無主殘留、`chflags uchg` 防復活佔位鎖 |
| **開機自啟穿透 & 越權自保審計 (`StartupManager`)** | 繞過系統設定的隱藏守護行程（如 Ivanti VPN 的 `net.pulsesecure.*`）與越權常駐 | 穿透三大 `Launchd` 目錄、內嵌登入項與 `crontab`，**「停止並休眠」**立即終止背景偷跑行程並停用自啟（不刪軟體），左側打勾可將 `.plist` 移入購物車刪除；唯讀審計 `TCC.db` 與系統延伸功能，揪出 macOS 27.3 **`System & App Protection Override` 越權覆寫 + 背景偷跑**，支援一鍵停止休眠與 `tccutil` 撤銷權限 |
| **三級去重、SimHash 與相似照片 (`DedupEngine`)** | 重複下載檔案、`v1/v2/最終版` 近似修訂稿與連拍照片 | 三級雜湊漏斗、**獨立未勾選的 APFS 克隆共享區塊分欄**、純 Swift 原生 PKZIP+Deflate 串流抽提 Office/PDF 前 4,000 字 + 64 位元 `SimHash` 聚簇、Apple Vision 神經引擎相似照片分組 |
| **定點文件快照與紅綠對比 (`DocSnapshot`)** | 未建 Git 的重要簡報/文稿改錯後想找回舊段落 | 預設關閉；按需透過 `FSEvents` 監聽指定工作目錄，LZFSE 壓縮儲存（單檔 ≤50MB、總配額 ≤2GB），純文字段落紅刪綠增直觀對比 |
| **真實物理空間洞察與還原帳本 (`DiskAndSecurity`)** | 稀疏檔案與未下載 iCloud 佔位檔虛報體積、誤刪後悔 | 基於 `totalFileAllocatedSizeKey` 統計真實物理區塊（大檔案、大資料夾、`>180天` 陳舊檔、閒置 `.dmg/.pkg` 安裝檔）、可選按需呼叫本機 `clamscan`、垃圾桶一鍵放回原處帳本 |
| **設定、三步權限引導與雙軌 OTA** | macOS 27.3 磁碟權限彈窗複雜難懂、語言與更新分散 | 內建 **macOS 27.3 三步圖文引導與每秒當場檢測精靈**、四語系即時切換（跟隨系統 / 簡中 / 繁中 / English）、官方 `SMAppService` 透明登入自啟、主程式 GitHub Release + Mole 核心雙軌熱更新 |

### 3. 安裝與本機免 Xcode 極速編譯 / 發佈指南

#### 方式一：直接下載 Release 安裝包（`.dmg` / `.zip`）
1. 前往 [GitHub Releases](https://github.com/1To-5at0sh1/MacLimpar/releases) 下載最新 `MacLimpar-<版本>-arm64.dmg`，將 **MacLimpar.app** 拖入 `/Applications`（應用程式）。
2. 因採用本機開源直編（未使用付費企業公證憑證），首次開啟如遇 macOS Gatekeeper 提示，在終端機執行一次即可放行：
   ```zsh
   xattr -cr /Applications/MacLimpar.app && open /Applications/MacLimpar.app
   ```
3. **macOS 27.3+ 完全磁碟取用權限三步引導**：打開軟體點擊「開啟磁碟權限 ->」或「設定 -> 授權引導」，按視窗提示在系統設定點 `+` 加入 `/Applications/MacLimpar.app`，並在系統彈窗左下角選擇 **`Bypass System Protections`**（切勿選右側 `Choose Folders`），引導視窗即會每秒自動檢測並即時變為綠燈。

#### 方式二：從源碼本機編譯（僅需 1.5GB Command Line Tools，免裝 30GB Xcode）
```zsh
git clone https://github.com/1To-5at0sh1/MacLimpar.git
cd MacLimpar
./scripts/verify_build.sh && ./scripts/build_app.sh && open /Applications/MacLimpar.app
```

#### 維護者本機直發 GitHub Release（免排隊雲端 M 晶片主機）
本專案統一採用**本機 Apple Silicon 原生編譯 + `gh release` 直傳**架構，一行指令即可在十餘秒內完成編譯、打包 `.dmg` / `.zip` / `SHA256SUMS.txt`、推送 Git 標籤並發佈 GitHub Release：
```zsh
./scripts/publish_to_github.sh 1.9.3
```

### 4. 開源致謝與授權協議
- **上游探測規則致謝**：快取規則探測層致謝 [`tw93/Mole`](https://github.com/tw93/Mole) 開源 CLI 專案（GPL-3.0）。MacLimpar 為獨立開發的開源衍生專案，與閉源商業版 *Mole for Mac* 無隸屬或官方背書關係。
- **開源協議**：本專案遵循 **GNU General Public License v3.0 ([GPL-3.0](LICENSE))** 開源發佈。
