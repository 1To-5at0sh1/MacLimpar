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
            $0.module == .dedupAndSimilar &&
            !$0.isAPFSClone &&
            $0.categoryKey != "Near-Duplicate Document" &&
            $0.categoryKey != "Similar Photo" &&
            (!appState.showSelectedOnly || $0.isSelected) &&
            $0.matchesSearch(appState.globalSearchText)
        }
    }

    private var apfsCloneDuplicates: [CleanupCandidate] {
        appState.previewPool.filter {
            $0.module == .dedupAndSimilar &&
            $0.isAPFSClone &&
            (!appState.showSelectedOnly || $0.isSelected) &&
            $0.matchesSearch(appState.globalSearchText)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.tr("精确去重与近似文档/相似照片聚簇", "精確去重與近似文件/相似照片聚簇", "Exact Deduplication & Near-Duplicate Grouping"))
                        .font(.title2.bold())
                    Text(L.tr("所有重复项、近似草稿与连拍照片统一通过左侧打勾汇入底部待清理购物车；APFS 共享块单独分栏且默认不勾选。",
                              "所有重複項、近似草稿與連拍照片統一透過左側打勾匯入底部待清理購物車；APFS 共享區塊單獨分欄且預設不勾選。",
                              "Check any duplicate, revised draft, or burst photo on the left to stage it in your Cleanup Cart below."))
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button(L.tr("添加目录", "新增目錄", "Add Folder")) {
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
                    Label(isJobActive ? L.tr("扫描中...", "掃描中...", "Scanning...") : L.tr("扫描当前分类", "掃描目前分類", "Scan Tab"), systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isJobActive)
            }

            ModuleInlineProgressBanner(module: .dedupAndSimilar)
            ModuleScanHistoryBar(module: .dedupAndSimilar)

            HStack(spacing: 8) {
                ForEach(vm.targetFolders, id: \.path) { folder in
                    HStack(spacing: 4) {
                        Image(systemName: "folder.fill").foregroundColor(MacLimparTheme.azulejoBlue)
                        Text(folder.path).font(.caption).lineLimit(1).truncationMode(.middle)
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
                Spacer()
            }

            Picker("", selection: $vm.modeTab) {
                Text(L.tr("精确重复 (\(reclaimableDuplicates.count))", "精確重複 (\(reclaimableDuplicates.count))", "Exact (\(reclaimableDuplicates.count))")).tag(0)
                Text(L.tr("⚡ APFS 共享块 (\(apfsCloneDuplicates.count))", "⚡ APFS 共享區塊 (\(apfsCloneDuplicates.count))", "⚡ APFS Clones (\(apfsCloneDuplicates.count))")).tag(1)
                Text(L.tr("近似文档 (\(vm.nearDocClusters.count))", "近似文件 (\(vm.nearDocClusters.count))", "Similar Docs (\(vm.nearDocClusters.count))")).tag(2)
                Text(L.tr("相似照片 (\(vm.photoClusters.count))", "相似照片 (\(vm.photoClusters.count))", "Similar Photos (\(vm.photoClusters.count))")).tag(3)
            }
            .pickerStyle(.segmented)

            UniversalSearchHeader(placeholder: L.tr("搜索重复文件名、新增或所在文件夹路径...", "搜尋重複檔名、新增或所在資料夾路徑...", "Search duplicate filename, new, or folder path..."))

            if vm.modeTab == 0 {
                WheelFriendlyScrollList {
                    ForEach(reclaimableDuplicates) { item in
                        HumanCandidateRow(item: item) { appState.toggleCandidate(item.id) }
                    }
                }
            } else if vm.modeTab == 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L.tr("以下文件属于 APFS 克隆共享块（如访达 Cmd+D 复制产生）。删除不额外释放物理空间，因此默认全部不勾选。",
                              "以下檔案屬於 APFS 複製共享區塊（如 Finder Cmd+D 複製產生）。刪除不額外釋放物理空間，因此預設全部不勾選。",
                              "These files share APFS extents with their kept original. Trashing does not free extra disk space, so they default to unchecked."))
                        .font(.caption).foregroundColor(MacLimparTheme.azulejoBlue)
                    WheelFriendlyScrollList {
                        ForEach(apfsCloneDuplicates) { item in
                            HumanCandidateRow(item: item) { appState.toggleCandidate(item.id) }
                        }
                    }
                }
            } else if vm.modeTab == 2 {
                WheelFriendlyScrollList(spacing: 10) {
                    ForEach(vm.nearDocClusters) { cluster in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L.tr("近似文档组：\(cluster.normalizedBaseName)（SimHash 汉明距离 ≤ \(cluster.maxHammingDistance)）",
                                      "近似文件組：\(cluster.normalizedBaseName)（SimHash 漢明距離 ≤ \(cluster.maxHammingDistance)）",
                                      "Near-Duplicate Docs: \(cluster.normalizedBaseName) (Hamming ≤ \(cluster.maxHammingDistance))"))
                                .font(.subheadline.bold())
                                .padding(.horizontal, 8)

                            ForEach(Array(cluster.files.enumerated()), id: \.element.path) { idx, fileURL in
                                simHashOrPhotoCheckboxRow(
                                    fileURL: fileURL,
                                    isSuggestedKeep: idx == 0,
                                    categoryKey: "Near-Duplicate Document",
                                    desc: L.tr("与同组文档文本高度近似（如 v1/v2/最终版修订稿）", "與同組文件文字高度近似（如 v1/v2/最終版修訂稿）", "High text similarity via 64-bit SimHash")
                                )
                            }
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.025)))
                    }
                }
            } else {
                WheelFriendlyScrollList(spacing: 10) {
                    ForEach(vm.photoClusters) { cluster in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L.tr("视觉相似照片组（特征距离 \(String(format: "%.2f", cluster.minDistance))）",
                                      "視覺相似照片組（特徵距離 \(String(format: "%.2f", cluster.minDistance))）",
                                      "Visually Similar Photos (Distance \(String(format: "%.2f", cluster.minDistance)))"))
                                .font(.subheadline.bold())
                                .padding(.horizontal, 8)

                            ForEach(Array(cluster.photos.enumerated()), id: \.element.path) { idx, photoURL in
                                simHashOrPhotoCheckboxRow(
                                    fileURL: photoURL,
                                    isSuggestedKeep: idx == 0,
                                    categoryKey: "Similar Photo",
                                    desc: L.tr("Apple Vision 识别出的连拍或构图相似图片", "Apple Vision 識別出的連拍或構圖相似圖片", "Visually similar photo detected by Apple Vision")
                                )
                            }
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.025)))
                    }
                }
            }
        }
        .padding(18)
    }

    private func simHashOrPhotoCheckboxRow(
        fileURL: URL,
        isSuggestedKeep: Bool,
        categoryKey: String,
        desc: String
    ) -> some View {
        let isChecked = appState.isPathSelectedInCart(fileURL.path)
        let bytes = PhysicalFileInspector.physicalAllocatedBytes(for: fileURL).bytes

        return HStack(spacing: 12) {
            Button {
                appState.togglePathInCart {
                    CleanupCandidate(
                        url: fileURL,
                        physicalBytes: bytes,
                        confidence: .reviewSuggested,
                        isSelected: true,
                        module: .dedupAndSimilar,
                        categoryKey: categoryKey,
                        humanTitle: fileURL.lastPathComponent,
                        humanDescription: desc,
                        hoverImpactNote: L.tr("请确认保留至少一份定稿/原图后再将多余副本移入废纸篓。", "請確認保留至少一份定稿/原圖後再將多餘副本移入垃圾桶。", "Keep at least one copy before trashing redundant revisions.")
                    )
                }
            } label: {
                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(isChecked ? MacLimparTheme.azulejoBlue : .secondary.opacity(0.6))
            }
            .buttonStyle(.plain)

            RealFileIconView(path: fileURL.path, size: 26)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(fileURL.lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if isSuggestedKeep {
                        Text(L.tr("建议保留", "建議保留", "Keep"))
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(MacLimparTheme.emeraldSafe.opacity(0.15))
                            .foregroundColor(MacLimparTheme.emeraldSafe)
                            .clipShape(Capsule())
                    }
                }
                Text(fileURL.path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .font(.system(size: 12, weight: .semibold, design: .rounded))

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            } label: {
                Image(systemName: "arrow.up.forward.square")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help(L.tr("在访达中定位", "在 Finder 中定位", "Reveal in Finder"))
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isChecked ? MacLimparTheme.azulejoBlue.opacity(0.09) : Color.clear)
        )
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
                Toggle(L.tr("启用监听", "啟用監聽", "Watch Folders"), isOn: $service.isMonitoringEnabled)
                    .toggleStyle(.switch)
            }

            HStack {
                Button(L.tr("添加监听目录", "新增監聽目錄", "Add Folder")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let u = panel.url {
                        _ = service.addWatchedFolder(u)
                    }
                }
                ForEach(service.watchedFolders, id: \.self) { path in
                    HStack(spacing: 4) {
                        Text(path).font(.caption).lineLimit(1).truncationMode(.middle)
                        Button { service.removeWatchedFolder(path) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(MacLimparTheme.azulejoBlue.opacity(0.12)).clipShape(Capsule())
                }
                Spacer()
            }

            HStack(spacing: 14) {
                BentoCard(padding: 10) {
                    WheelFriendlyScrollList {
                        ForEach(service.snapshots) { snap in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(URL(fileURLWithPath: snap.filePath).lastPathComponent).font(.subheadline.bold())
                                Text(snap.createdAt.formatted(date: .abbreviated, time: .standard) + " · SHA \(snap.sha256.prefix(8))")
                                    .font(.caption2.monospaced()).foregroundColor(.secondary)
                                HStack {
                                    Button(L.tr("设为旧版 (A)", "設為舊版 (A)", "Set A")) { vm.olderSnap = snap }.font(.caption2)
                                    Button(L.tr("设为新版 (B)", "設為新版 (B)", "Set B")) { vm.newerSnap = snap }.font(.caption2)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
                        }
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
                            WheelFriendlyScrollList(spacing: 4) {
                                ForEach(diffLines) { line in
                                    HStack(alignment: .top, spacing: 8) {
                                        Text(line.kind == .removed ? "−" : (line.kind == .inserted ? "+" : " "))
                                            .font(.system(.caption, design: .monospaced).bold())
                                            .foregroundColor(line.kind == .removed ? .red : (line.kind == .inserted ? .green : .secondary))
                                        Text(line.text)
                                            .font(.system(size: 12))
                                            .foregroundColor(line.kind == .removed ? .red : (line.kind == .inserted ? .green : .primary))
                                    }
                                    .padding(.vertical, 2)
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

    private var activeCategoryKey: String {
        switch vm.tab {
        case 0: return "Large Files"
        case 1: return "Large Folders"
        case 2: return "Stale Files"
        case 3: return "Installers"
        default: return ""
        }
    }

    private var diskCandidates: [CleanupCandidate] {
        let catFilter = activeCategoryKey
        return appState.previewPool.filter {
            $0.module == .diskAnalyzer &&
            $0.categoryKey == catFilter &&
            (!appState.showSelectedOnly || $0.isSelected) &&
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
                    Text(L.tr("基于 totalFileAllocatedSizeKey 计算真实物理占用；勾选任意大文件或安装包都会汇入底部待清理购物车。",
                              "基於 totalFileAllocatedSizeKey 計算真實物理佔用；勾選任意大檔案或安裝檔都會匯入底部待清理購物車。",
                              "True physical disk blocks; check any large file or old installer to stage it in your Cleanup Cart."))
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
                    Label(isAnalyzing ? L.tr("统计中...", "統計中...", "Analyzing...") : L.tr("分析空间", "分析空間", "Analyze"), systemImage: "internaldrive")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isAnalyzing)
            }

            ModuleInlineProgressBanner(module: .diskAnalyzer)
            ModuleScanHistoryBar(module: .diskAnalyzer)

            Picker("", selection: $vm.tab) {
                Text(L.tr("大文件 (>50MB)", "大檔案 (>50MB)", "Large Files")).tag(0)
                Text(L.tr("大文件夹", "大資料夾", "Folders")).tag(1)
                Text(L.tr("久未访问 (>180天)", "久未存取 (>180天)", "Stale (>180d)")).tag(2)
                Text(L.tr(".dmg/.pkg 安装包", ".dmg/.pkg 安裝檔", "Installers")).tag(3)
                Text(L.tr("ClamAV 扫描", "ClamAV 掃描", "ClamAV")).tag(4)
                Text(L.tr("还原账本 (\(appState.trashHistory.count))", "還原帳本 (\(appState.trashHistory.count))", "Undo (\(appState.trashHistory.count))")).tag(5)
            }
            .pickerStyle(.segmented)

            UniversalSearchHeader(placeholder: L.tr("搜索大文件、安装包名、新增或历史清理路径...", "搜尋大檔案、安裝檔名、新增或歷史清理路徑...", "Search large files, installers, new, or history path..."))

            if vm.tab <= 3 {
                if !diskCandidates.isEmpty {
                    HStack {
                        let cat = activeCategoryKey
                        Button(L.tr("全选本栏", "全選本欄", "Check All in Tab")) {
                            for idx in appState.previewPool.indices where appState.previewPool[idx].module == .diskAnalyzer && appState.previewPool[idx].categoryKey == cat {
                                appState.previewPool[idx].isSelected = true
                            }
                        }
                        Button(L.tr("取消本栏勾选", "取消本欄勾選", "Uncheck Tab")) {
                            for idx in appState.previewPool.indices where appState.previewPool[idx].module == .diskAnalyzer && appState.previewPool[idx].categoryKey == cat {
                                appState.previewPool[idx].isSelected = false
                            }
                        }
                        Spacer()
                        Text(L.tr("共 \(diskCandidates.count) 项", "共 \(diskCandidates.count) 項", "\(diskCandidates.count) items"))
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
                WheelFriendlyScrollList {
                    ForEach(diskCandidates) { item in
                        HumanCandidateRow(item: item) { appState.toggleCandidate(item.id) }
                    }
                }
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
                Text(L.tr("边界声明：默认不安装、不后台常驻，仅按需调用本机可选安装的 ClamAV (clamscan) 扫描指定目录。",
                          "邊界聲明：預設不安裝、不背景常駐，僅按需呼叫本機可選安裝的 ClamAV (clamscan) 掃描指定目錄。",
                          "Scope Notice: Never pre-installed or resident. Invokes local ClamAV (`clamscan`) on demand."))
                    .font(.caption)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(MacLimparTheme.amberGold.opacity(0.12)))

                if let bin = clam.detectedBinaryPath {
                    HStack {
                        Text(L.tr("已检测到本机 ClamAV：\(bin)", "已偵測到本機 ClamAV：\(bin)", "Detected local ClamAV: \(bin)"))
                            .font(.subheadline)
                        Spacer()
                        Button(L.tr("选择目录扫描", "選擇目錄掃描", "Pick & Scan")) {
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
        let filteredHistory = appState.trashHistory.filter {
            let q = appState.globalSearchText.lowercased()
            return q.isEmpty || $0.originalPath.lowercased().contains(q)
        }
        return WheelFriendlyScrollList {
            ForEach(filteredHistory) { rec in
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
                    Button(L.tr("放回原处", "放回原處", "Put Back")) {
                        Task {
                            _ = await SafeTrashEngine.shared.restoreFromTrash(rec)
                            await appState.refreshTrashHistory()
                        }
                    }
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.025)))
            }
        }
    }
}
