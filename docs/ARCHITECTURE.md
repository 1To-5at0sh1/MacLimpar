# MacLimpar 详细架构规范

## 1. 模块化 SwiftPM 拓扑（单 `.app` 封装）
- `MacLimparCore`: 数据模型、`ConcurrencyLimiter` (`.utility` + `PRIO_DARWIN_BG`, 并发上限 3)、`DatabaseActor` (系统原生 `SQLite3` WAL 模式)、`SafeTrashEngine` (唯一删除出口 + 单次提权 UID 归还 + 原权限还原)、`LocalizationManager` (`zh-Hans` / `zh-Hant` / `en`) 与 `HumanKnowledgeBase` (人话文件解释器 + 厂商马甲词典)。
- `MoleBridge` (模块 1): 双层 Mole 核心管理 (`~/Library/Application Support/MacLimpar/Engines/mole/current` 热更新软链 + `.app/Contents/Resources/MoleSeed` 保底基线)，强制注入 `MOLE_DRY_RUN=1` 与 `MOLE_TEST_NO_AUTH=1` 只读采集。
- `DeepUninstaller` (模块 2): `/usr/bin/lsbom -s` 极速 `.pkg` 回执索引器、Spotlight 全盘宿主交叉反查的独立“孤立无主残留”视图、精确/模糊置信度分级，以及 `chflags uchg` 防复活占位锁（带一键解锁面板）。
- `StartupManager` (模块 7): 全角落开机自启穿透（三大 LaunchAgents/Daemons 目录、`.app/Contents/Library/LoginItems` 内嵌项、用户 `crontab`）+ 活跃非 Apple 背景进程监控；通过代码签名 Team ID、可执行路径与马甲字典将 `net.pulsesecure.*` 自动归拢至 **Ivanti Secure Access**，支持不删软件的 **整组休眠冻结 (`launchctl bootout + disable`) / 一键唤醒 (`enable + bootstrap`)**。
- `DedupEngine` (模块 3): 三级精确重复漏斗（字节大小 -> 首尾 4KB 快速哈希 -> 流式 SHA-256），硬链接 `dev:inode` 过滤，`getattrlist(ATTR_CMN_EXTENDED_FLAGS)` `EF_MAY_SHARE_BLOCKS` **独立 APFS 共享块分栏（默认全部不勾选）**，原生 PKZIP+Deflate OpenXML 流式前 4,000 字抽提 + 64 位 SimHash 近似文档聚簇，以及 Apple Vision `VNGenerateImageFeaturePrintRequest` 相似照片分组。
- `DocSnapshot` (模块 4): 默认关闭；开启后仅用 `FSEvents` 监听用户手动指定的文件夹，LZFSE 压缩内容寻址存储（≤50MB/文件、≤20版本/文件、≤2GB 总配额），`CollectionDifference` 纯文本段落红删绿增对比。
- `DiskAndSecurity` (模块 5 & 6): `totalFileAllocatedSizeKey` 真实物理占用统计（排除未下载 iCloud 占位文件）与本机可选 `clamscan` 按需扫描插件。
- `MacLimparApp`: 统一遵循“真实图标 + 人话解释 + 0.2s 悬停后果提示 + `Cmd+F` 跨别名实时搜索”的 SwiftUI 原生界面。
