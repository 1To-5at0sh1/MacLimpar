# MacLimpar 里程碑同步帳本

- [x] **M0–M4 (v1.0.0 – v1.1.0)**: 原生 `arm64` 零 Xcode Command Line Tools 編譯通過；`SafeSubprocessRunner` 消除子行程死鎖；`BackgroundTaskCenter` 雙槽背景排程佇列與切頁不中斷掃描；葡萄牙 Azulejo 藍金玻璃 Bento UI 與專屬圖示、一鍵全景體檢、設定與雙軌 OTA 中心。
- [x] **M5 (v1.2.0 / build v7.2)**: 右側即時效能艙雙層記憶體環（外藍環已調用容量 + 內球 XNU `kern.memorystatus_*` 動態水位波浪壓力球）。
- [x] **M6 (v1.3.0 / build v8)**:
  - 本地 SQLite 掃描結果持久化與啟動秒級自動載入（自動剔除磁碟已消失路徑，告別重開空白頁）。
  - 全景體檢歷史紀錄時間軸與再次掃描 $\Delta$ 增減量對比（模組級 `較前次 +XX / −YY` 與單項 `🆕 新增` / `📈 +XX MB` 標籤）。
  - macOS 27.3 `System & App Protection Override` 越權覆寫、`TCC.db` 唯讀幽靈殘留權限（`?immutable=1` 零 SIP 風險）、系統延伸功能與流氓 `chflags uchg/schg` 防刪自保鎖全景審計，支援一鍵休眠關聯自啟、`tccutil reset All` 重置特權，以及 `SafeTrashEngine` 移入垃圾桶前自動破除流氓防刪鎖。
- [ ] **M7 (v1.4.0 / build v9 規劃中)**: 多源開源即時惡意特徵與持久化木馬按需掃描模組（MalwareBazaar SHA-256 + Objective-See 規則 + XProtect/YARA + ClamAV 雙重簽章白名單防誤殺）。
