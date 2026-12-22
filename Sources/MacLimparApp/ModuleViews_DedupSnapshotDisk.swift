import SwiftUI
import AppKit
import MacLimparCore
import DedupEngine
import DocSnapshot
import DiskAndSecurity

@MainActor
public final class DedupViewModel: ObservableObject {
    public static let shared = DedupViewModel()
    @Published public var targetFolders: [URL] = [
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
    ]
    @Published public var modeTab: Int = 0
    @Published public var nearDocClusters: [NearDuplicateDocCluster] = []
    @Published public var photoClusters: [SimilarPhotoCluster] = []
    private init() {}
}

public struct DedupAndSimHashView: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var taskCenter = BackgroundTaskCenter.shared
    @ObservedObject var L = LocalizationManager.shared
    @ObservedObject var vm = DedupViewModel.shared

    public init() {}

    private var isJobActive: Bool { taskCenter.runningOrQueuedJob(for: .dedupAndSimilar) != nil }

    private var reclaimableDuplicates: [CleanupCandidate] {
        appState.previewPool.filter {
            $0.module == .dedupAndSimilar && !$0.isAPFSClone && $0.matchesSearch(appState.globalSearchText)
        }
    }

    private var apfsCloneDuplicates: [CleanupCandidate] {
        appState.previewPool.filter {
            $0.module == .dedupAndSimilar && $0.isAPFSClone && $0.matchesSearch(appState.globalSearchText)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.tr("精确去重与近似文档/相似照片聚簇", "精確去重與近似文件/相似照片聚簇", "Exact Deduplication & Near-Duplicate Grouping"))
                        .font(.title2.bold())
                    Text(L.tr("支持切页后台扫描与结果持久化；自动跳过硬链接、iCloud 占位与包黑盒，APFS 共享块单独分栏且默认不勾选。",
                              "支援切頁背景掃描與結果持久化；自動跳過硬連結、iCloud 佔位與套件黑盒，APFS 共享區塊單獨分欄且預設不勾選。",
                              "Runs in background queue with persisted results; skips hardlinks & package bundles, isolating APFS clones unchecked."))
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button(L.tr("添加目录...", "新增目錄...", "Add Folder...")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK {
                        for u in panel.urls where !vm.targetFolders.contains(u) { vm.targetFolders.append(u) }
                    }
                }
                Button {
                    enqueueSelectedDedupJob()
                } label: {
                    Label(isJobActive ? L.tr("后台排队/扫描中...", "背景排隊/掃描中...", "Running in BG...") : L.tr("后台扫描当前分类", "背景掃描目前分類", "Scan Current Tab"), systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isJobActive)
            }

            ModuleInlineProgressBanner(module: .dedupAndSimilar)
            ModuleScanHistoryBar(module: .dedupAndSimilar)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(vm.targetFolders, id: \.path) { folder in
                        HStack(spacing: 4) {
                            Image(systemName: "folder.fill").foregroundColor(MacLimparTheme.azulejoBlue)
                            Text(folder.path).font(.caption)
                            Button {
                                vm.targetFolders.removeAll { $0 == folder }
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(MacLimparTheme.azulejoBlue.opacity(0.10)).clipShape(Capsule())
                    }
                }
            }

            Picker("", selection: $vm.modeTab) {
                Text(L.tr("精确重复 (\(reclaimableDuplicates.count))", "精確重複 (\(reclaimableDuplicates.count))", "Exact Duplicates (\(reclaimableDuplicates.count))")).tag(0)
                Text(L.tr("⚡ APFS 共享块 (\(apfsCloneDuplicates.count))", "⚡ APFS 共享區塊 (\(apfsCloneDuplicates.count))", "⚡ APFS Clones (\(apfsCloneDuplicates.count))")).tag(1)
                Text(L.tr("近似文档 SimHash (\(vm.nearDocClusters.count))", "近似文件 SimHash (\(vm.nearDocClusters.count))", "Similar Docs (\(vm.nearDocClusters.count))")).tag(2)
                Text(L.tr("相似照片 Vision (\(vm.photoClusters.count))", "相似照片 Vision (\(vm.photoClusters.count))", "Similar Photos (\(vm.photoClusters.count))")).tag(3)
            }
            .pickerStyle(.segmented)

            UniversalSearchHeader(placeholder: L.tr("搜索重复文件名、新增或所在文件夹路径...", "搜尋重複檔名、新增或所在資料夾路徑...", "Search duplicate filename, new, or folder path..."))

            if vm.modeTab == 0 {
                List(reclaimableDuplicates) { item in
                    HumanCandidateRow(item: item) { appState.toggleCandidate(item.id) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if vm.modeTab == 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L.tr("以下文件属于 APFS 克隆共享块（如访达 Cmd+D 复制产生）。删除不额外增加可用物理空间，因此单独归拢在此且默认全部不勾选。",
                              "以下檔案屬於 APFS 複製共享區塊（如 Finder Cmd+D 複製產生）。刪除不額外增加可用物理空間，因此單獨歸攏在此且預設全部不勾選。",
                              "These files share APFS extents with their kept original. Trashing does not free extra disk space, so they stay here unchecked."))
                        .font(.caption).foregroundColor(MacLimparTheme.azulejoBlue)
                    List(apfsCloneDuplicates) { item in
                        HumanCandidateRow(item: item) { appState.toggleCandidate(item.id) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            } else if vm.modeTab == 2 {
                List(vm.nearDocClusters) { cluster in
                    Section(L.tr("近似文档组：\(cluster.normalizedBaseName)（SimHash 汉明距离 ≤ \(cluster.maxHammingDistance)）",
                                 "近似文件組：\(cluster.normalizedBaseName)（SimHash 漢明距離 ≤ \(cluster.maxHammingDistance)）",
                                 "Near-Duplicate Docs: \(cluster.normalizedBaseName) (Hamming ≤ \(cluster.maxHammingDistance))")) {
                        ForEach(cluster.files, id: \.path) { fileURL in
                            HStack {
                                RealFileIconView(path: fileURL.path, size: 24)
                                VStack(alignment: .leading) {
                                    Text(fileURL.lastPathComponent).font(.subheadline.weight(.medium))
                                    Text(fileURL.path).font(.caption2.monospaced()).foregroundColor(.secondary)
                                }
                                Spacer()
                                Button(L.tr("加入废纸篓预览", "加入垃圾桶預覽", "Stage Trash")) {
                                    let sz = PhysicalFileInspector.physicalAllocatedBytes(for: fileURL).bytes
                                    appState.mergeIntoPreviewPool([CleanupCandidate(
                                        url: fileURL, physicalBytes: sz, confidence: .reviewSuggested, isSelected: true,
                                        module: .dedupAndSimilar, categoryKey: "Near-Duplicate Document",
                                        humanTitle: fileURL.lastPathComponent,
                                        humanDescription: L.tr("与同组文档文本高度近似（如 v1/v2/最终版修订稿）", "與同組文件文字高度近似（如 v1/v2/最終版修訂稿）", "High text similarity via 64-bit SimHash"),
                                        hoverImpactNote: L.tr("请确认已保留最新定稿后再将旧草稿移入废纸篓。", "請確認已保留最新定稿後再將舊草稿移入垃圾桶。", "Verify you kept your final revision before trashing older drafts.")
                                    )])
                                }
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                List(vm.photoClusters) { cluster in
                    Section(L.tr("视觉相似照片组（特征距离 \(String(format: "%.2f", cluster.minDistance))）",
                                 "視覺相似照片組（特徵距離 \(String(format: "%.2f", cluster.minDistance))）",
                                 "Visually Similar Photos (Distance \(String(format: "%.2f", cluster.minDistance)))")) {
                        ForEach(cluster.photos, id: \.path) { photoURL in
                            HStack {
                                RealFileIconView(path: photoURL.path, size: 26)
                                Text(photoURL.path).font(.caption.monospaced())
                                Spacer()
                                Button(L.tr("加入废纸篓预览", "加入垃圾桶預覽", "Stage Trash")) {
                                    let sz = PhysicalFileInspector.physicalAllocatedBytes(for: photoURL).bytes
                                    appState.mergeIntoPreviewPool([CleanupCandidate(
                                        url: photoURL, physicalBytes: sz, confidence: .reviewSuggested, isSelected: true,
                                        module: .dedupAndSimilar, categoryKey: "Similar Photo",
                                        humanTitle: photoURL.lastPathComponent,
                                        humanDescription: L.tr("Apple Vision 识别出的连拍或构图相似图片", "Apple Vision 識別出的連拍或構圖相似圖片", "Visually similar photo detected by Apple Vision"),
                                        hoverImpactNote: L.tr("移入废纸篓后仍可随时还原。", "移入垃圾桶後仍可隨時還原。", "Moves to Trash; restorable anytime.")
                                    )])
                                }
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(18)
    }

    private func enqueueSelectedDedupJob() {
        let folders = vm.targetFolders
        guard !folders.isEmpty else { return }
        let currentMode = vm.modeTab

        if currentMode == 0 || currentMode == 1 {
            taskCenter.enqueue(
                key: "scan.dedup_exact",
                module: .dedupAndSimilar,
                title: L.tr("三级漏斗精确去重扫描", "三級漏斗精確去重掃描", "3-Stage Exact Duplicate Scan"),
                initialStep: L.tr("正在枚举目标目录文件...", "正在列舉目標目錄檔案...", "Enumerating files...")
            ) { reporter in
                let res = await ExactDedupScanner.shared.scanDirectories(folders, reporter: reporter)
                let allCands = res.reclaimableGroups.flatMap { $0.duplicateCandidates } + res.apfsSharedBlockGroups.flatMap { $0.duplicateCandidates }
                if !reporter.isCancelled {
                    await AppState.shared.commitModuleScanResults(allCands, for: .dedupAndSimilar)
                }
                return L.tr("精确重复 \(res.reclaimableGroups.count) 组 · APFS 共享块 \(res.apfsSharedBlockGroups.count) 组",
                            "精確重複 \(res.reclaimableGroups.count) 組 · APFS 共享區塊 \(res.apfsSharedBlockGroups.count) 組",
                            "\(res.reclaimableGroups.count) duplicate groups · \(res.apfsSharedBlockGroups.count) APFS clone groups")
            }
        } else if currentMode == 2 {
            taskCenter.enqueue(
                key: "scan.dedup_simhash",
                module: .dedupAndSimilar,
                title: L.tr("近似文档 SimHash 聚簇", "近似文件 SimHash 聚簇", "Near-Duplicate Document SimHash"),
                initialStep: L.tr("正在流式抽取 Office/PDF 前 4,000 字文本...", "正在串流抽取 Office/PDF 前 4,000 字文字...", "Extracting Office/PDF plain text...")
            ) { reporter in
                reporter.report(0.35, L.tr("正在计算 64 位 SimHash 汉明距离...", "正在計算 64 位元 SimHash 漢明距離...", "Clustering 64-bit SimHash..."), force: true)
                let clusters = await OfficeTextExtractorAndSimHash.scanNearDuplicateDocuments(in: folders)
                await MainActor.run {
                    DedupViewModel.shared.nearDocClusters = clusters
                }
                return L.tr("发现 \(clusters.count) 组近似修订文档", "發現 \(clusters.count) 組近似修訂文件", "Found \(clusters.count) similar doc clusters")
            }
        } else {
            taskCenter.enqueue(
                key: "scan.dedup_photos",
                module: .dedupAndSimilar,
                title: L.tr("Apple Vision 相似照片分组", "Apple Vision 相似照片分組", "Apple Vision Similar Photos"),
                initialStep: L.tr("正在调用 M 芯片神经引擎提取图像特征...", "正在呼叫 M 晶片神經引擎提取影像特徵...", "Running Apple Vision feature prints...")
            ) { reporter in
                reporter.report(0.40, L.tr("正在比对视觉特征距离...", "正在比對視覺特徵距離...", "Comparing feature print distances..."), force: true)
                let clusters = await SimilarPhotoScanner.shared.scanSimilarPhotos(in: folders)
                await MainActor.run {
                    DedupViewModel.shared.photoClusters = clusters
                }
                return L.tr("发现 \(clusters.count) 组相似图片", "發現 \(clusters.count) 組相似圖片", "Found \(clusters.count) photo clusters")
            }
        }
    }
}

@MainActor
public final class DocSnapshotViewModel: ObservableObject {
    public static let shared = DocSnapshotViewModel()
    @Published public var olderSnap: DatabaseActor.SnapshotRow? = nil
    @Published public var newerSnap: DatabaseActor.SnapshotRow? = nil
    private init() {}
}

public struct DocSnapshotView: View {
    @ObservedObject var service = DocSnapshotService.shared
    @ObservedObject var L = LocalizationManager.shared
    @ObservedObject var vm = DocSnapshotViewModel.shared

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.tr("文档本地版本快照与红绿差异对比（可选副驾）", "文件本機版本快照與紅綠差異對比（可選副駕）", "Local Document Version Snapshots & Text Diff (Opt-In)"))
                        .font(.title2.bold())
                    Text(L.tr("默认关闭。开启后仅通过 FSEvents 监听你指定的文件夹（.docx/.pptx/.xlsx/.md/.txt），单文件 ≤50MB，总配额 ≤2GB。",
                              "預設關閉。開啟後僅透過 FSEvents 監聽你指定的資料夾（.docx/.pptx/.xlsx/.md/.txt），單檔 ≤50MB，總配額 ≤2GB。",
                              "OFF by default. When ON, watches only your chosen folders (<=50MB/file, <=2GB LZFSE quota)."))
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Toggle(L.tr("启用定点工作目录快照监听", "啟用定點工作目錄快照監聽", "Enable Work-Folder Watcher"), isOn: $service.isMonitoringEnabled)
                    .toggleStyle(.switch)
            }

            HStack {
                Button(L.tr("添加监听工作目录...", "新增監聽工作目錄...", "Add Work Folder...")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let u = panel.url {
                        _ = service.addWatchedFolder(u)
                    }
                }
                ForEach(service.watchedFolders, id: \.self) { path in
                    HStack(spacing: 4) {
                        Text(path).font(.caption)
                        Button { service.removeWatchedFolder(path) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(MacLimparTheme.azulejoBlue.opacity(0.12)).clipShape(Capsule())
                }
            }

            HStack(spacing: 14) {
                BentoCard(padding: 10) {
                    List(service.snapshots) { snap in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(URL(fileURLWithPath: snap.filePath).lastPathComponent).font(.subheadline.bold())
                            Text(snap.createdAt.formatted(date: .abbreviated, time: .standard) + " · SHA \(snap.sha256.prefix(8))")
                                .font(.caption2.monospaced()).foregroundColor(.secondary)
                            HStack {
                                Button(L.tr("设为旧版 (A)", "設為舊版 (A)", "Set Older (A)")) { vm.olderSnap = snap }.font(.caption2)
                                Button(L.tr("设为新版 (B)", "設為新版 (B)", "Set Newer (B)")) { vm.newerSnap = snap }.font(.caption2)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .frame(width: 310)

                BentoCard(padding: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L.tr("纯文本段落差异视图（红删绿增 · Swift CollectionDifference）",
                                  "純文字段落差異視圖（紅刪綠增 · Swift CollectionDifference）",
                                  "Plain-Text Paragraph Diff (Red = Removed, Green = Inserted)"))
                            .font(.subheadline.bold())

                        if let a = vm.olderSnap, let b = vm.newerSnap {
                            let diffLines = DocSnapshotService.computeParagraphDiff(olderText: a.textExcerpt, newerText: b.textExcerpt)
                            List(diffLines) { line in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(line.kind == .removed ? "−" : (line.kind == .inserted ? "+" : " "))
                                        .font(.system(.caption, design: .monospaced).bold())
                                        .foregroundColor(line.kind == .removed ? .red : (line.kind == .inserted ? .green : .secondary))
                                    Text(line.text)
                                        .font(.system(size: 12))
                                        .foregroundColor(line.kind == .removed ? .red : (line.kind == .inserted ? .green : .primary))
                                }
                            }
                        } else {
                            Spacer()
                            Text(L.tr("在左侧选择两个历史快照分别设为旧版 (A) 与新版 (B) 即可对比文字增删",
                                      "在左側選擇兩個歷史快照分別設為舊版 (A) 與新版 (B) 即可對比文字增刪",
                                      "Pick Older (A) and Newer (B) snapshots on the left to view red/green paragraph diff"))
                                .font(.caption).foregroundColor(.secondary)
                                .frame(maxWidth: .infinity)
                            Spacer()
                        }
                    }
                }
            }
        }
        .padding(18)
        .task { await service.reloadSnapshots() }
    }
}

@MainActor
public final class DiskAndClamAVViewModel: ObservableObject {
    public static let shared = DiskAndClamAVViewModel()
    @Published public var tab: Int = 0
    private init() {}
}

public struct DiskAndClamAVView: View {
    @ObservedObject var appState = AppState.shared
    @ObservedObject var taskCenter = BackgroundTaskCenter.shared
    @ObservedObject var clam = ClamAVScanner.shared
    @ObservedObject var L = LocalizationManager.shared
    @ObservedObject var vm = DiskAndClamAVViewModel.shared

    public init() {}

    private var isAnalyzing: Bool { taskCenter.isKeyActive("scan.home_disk") }

    private var diskCandidates: [CleanupCandidate] {
        let catFilter: String = {
            switch vm.tab {
            case 0: return "Large Files"
            case 1: return "Large Folders"
            case 2: return "Stale Files"
            case 3: return "Installers"
            default: return ""
            }
        }()
        return appState.previewPool.filter {
            $0.module == .diskAnalyzer &&
            $0.categoryKey == catFilter &&
            $0.matchesSearch(appState.globalSearchText)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.tr("真实物理空间洞察、安装包、ClamAV 按需扫描与还原账本",
                              "真實物理空間洞察、安裝檔、ClamAV 按需掃描與還原帳本",
                              "Physical Disk Analyzer, Installers, Optional ClamAV & Undo History"))
                        .font(.title2.bold())
                    Text(L.tr("基于 totalFileAllocatedSizeKey 计算真实物理占用（剔除稀疏虚报与未下载 iCloud 占位文件），结果持久化并支持增减量对比。",
                              "基於 totalFileAllocatedSizeKey 計算真實物理佔用（剔除稀疏虛報與未下載 iCloud 佔位檔案），結果持久化並支援增減量對比。",
                              "True physical disk blocks (excludes sparse & un-downloaded iCloud stubs); persisted with Delta tracking."))
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button {
                    taskCenter.enqueue(
                        key: "scan.home_disk",
                        module: .diskAnalyzer,
                        title: L.tr("分析用户目录真实物理空间", "分析使用者目錄真實物理空間", "Analyze Home Physical Disk Space"),
                        initialStep: L.tr("正在遍历用户目录统计物理占用块...", "正在走訪使用者目錄統計物理佔用區塊...", "Scanning home directory physical blocks...")
                    ) { reporter in
                        let rep = await PhysicalDiskAnalyzer.shared.analyze(reporter: reporter)
                        let combined = rep.largeFiles + rep.largeFolders + rep.staleFiles + rep.installers
                        if !reporter.isCancelled {
                            await AppState.shared.commitModuleScanResults(combined, for: .diskAnalyzer)
                        }
                        return L.tr("大文件 \(rep.largeFiles.count) 项 · 安装包 \(rep.installers.count) 项",
                                    "大檔案 \(rep.largeFiles.count) 項 · 安裝檔 \(rep.installers.count) 項",
                                    "\(rep.largeFiles.count) large files · \(rep.installers.count) installers")
                    }
                } label: {
                    Label(isAnalyzing ? L.tr("后台统计中...", "背景統計中...", "Analyzing in BG...") : L.tr("分析用户目录空间", "分析使用者目錄空間", "Analyze Home Disk"), systemImage: "internaldrive")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isAnalyzing)
            }

            ModuleInlineProgressBanner(module: .diskAnalyzer)
            ModuleScanHistoryBar(module: .diskAnalyzer)

            Picker("", selection: $vm.tab) {
                Text(L.tr("大文件 (>50MB)", "大檔案 (>50MB)", "Large Files")).tag(0)
                Text(L.tr("大文件夹汇总", "大資料夾彙總", "Large Folders")).tag(1)
                Text(L.tr("久未访问 (>180天)", "久未存取 (>180天)", "Stale (>180d)")).tag(2)
                Text(L.tr(".dmg/.pkg 安装包", ".dmg/.pkg 安裝檔", "Installers")).tag(3)
                Text(L.tr("可选 ClamAV 扫描", "可選 ClamAV 掃描", "ClamAV Plugin")).tag(4)
                Text(L.tr("废纸篓还原账本 (\(appState.trashHistory.count))", "垃圾桶還原帳本 (\(appState.trashHistory.count))", "Undo History (\(appState.trashHistory.count))")).tag(5)
            }
            .pickerStyle(.segmented)

            UniversalSearchHeader(placeholder: L.tr("搜索大文件、安装包名、新增或历史清理路径...", "搜尋大檔案、安裝檔名、新增或歷史清理路徑...", "Search large files, installers, new, or history path..."))

            if vm.tab <= 3 {
                List(diskCandidates) { item in
                    HumanCandidateRow(item: item) { appState.toggleCandidate(item.id) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if vm.tab == 4 {
                clamAVSection
            } else {
                trashUndoHistorySection
            }
        }
        .padding(18)
        .task { await appState.refreshTrashHistory() }
    }

    private var clamAVSection: some View {
        BentoCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L.tr("边界声明：默认不安装、不后台常驻，仅按需调用本机可选安装的 ClamAV (clamscan) 扫描指定目录（注：多源实时开源特征库模块将在下一阶段扩展）。",
                          "邊界聲明：預設不安裝、不背景常駐，僅按需呼叫本機可選安裝的 ClamAV (clamscan) 掃描指定目錄（註：多源即時開源特徵庫模組將在下一階段擴充）。",
                          "Scope Notice: Never pre-installed or resident. Invokes local ClamAV (`clamscan`) on demand; multi-feed open-source threat signatures planned next."))
                    .font(.caption)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(MacLimparTheme.amberGold.opacity(0.12)))

                if let bin = clam.detectedBinaryPath {
                    HStack {
                        Text(L.tr("已检测到本机 ClamAV：\(bin)", "已偵測到本機 ClamAV：\(bin)", "Detected local ClamAV: \(bin)"))
                            .font(.subheadline)
                        Spacer()
                        Button(L.tr("选择目录按需扫描...", "選擇目錄按需掃描...", "Pick Folder & Scan...")) {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = true
                            if panel.runModal() == .OK, let target = panel.url {
                                taskCenter.enqueue(
                                    key: "scan.clamav",
                                    module: .diskAnalyzer,
                                    title: "ClamAV: \(target.lastPathComponent)",
                                    initialStep: L.tr("正在后台调用 clamscan...", "正在背景呼叫 clamscan...", "Running clamscan in background...")
                                ) { reporter in
                                    reporter.report(0.3, target.path, force: true)
                                    let hits = await clam.scanDirectory(target)
                                    await AppState.shared.commitModuleScanResults(hits, for: .clamAVScanner)
                                    return L.tr("命中特征 \(hits.count) 项", "命中特徵 \(hits.count) 項", "\(hits.count) signature matches")
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(clam.isRunning)
                    }
                    Text(clam.lastLogSummary).font(.caption).foregroundColor(.secondary)
                } else {
                    Text(L.tr("本机尚未安装 ClamAV（保持零膨胀未内置；如需按需扫描可在终端执行 brew install clamav）。",
                              "本機尚未安裝 ClamAV（保持零膨脹未內建；如需按需掃描可在終端機執行 brew install clamav）。",
                              "ClamAV not installed (optional via `brew install clamav`)."))
                        .font(.subheadline).foregroundColor(.secondary).padding(.top, 8)
                }
            }
        }
    }

    private var trashUndoHistorySection: some View {
        List(appState.trashHistory.filter {
            let q = appState.globalSearchText.lowercased()
            return q.isEmpty || $0.originalPath.lowercased().contains(q)
        }) { rec in
            HStack {
                RealFileIconView(path: rec.trashedPath, size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(URL(fileURLWithPath: rec.originalPath).lastPathComponent).font(.subheadline.bold())
                    Text(L.tr("原位置：\(rec.originalPath)", "原位置：\(rec.originalPath)", "Original: \(rec.originalPath)"))
                        .font(.caption2.monospaced()).foregroundColor(.secondary)
                }
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: rec.byteSize, countStyle: .file))
                    .font(.caption.monospacedDigit())
                Button(L.tr("一键放回原处", "一鍵放回原處", "Put Back")) {
                    Task {
                        _ = await SafeTrashEngine.shared.restoreFromTrash(rec)
                        await appState.refreshTrashHistory()
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
