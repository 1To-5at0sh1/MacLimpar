import Foundation
import Darwin
import MacLimparCore

public struct FilePosixMetadata {
    public let dev: dev_t
    public let inode: ino_t
    public let nlink: nlink_t
    public let mtime: Double
    public let creationTime: Date
    public let byteSize: Int64
    public let mayShareAPFSBlocks: Bool
    public let apfsCloneStreamID: Int64?

    public init(
        dev: dev_t,
        inode: ino_t,
        nlink: nlink_t,
        mtime: Double,
        creationTime: Date,
        byteSize: Int64,
        mayShareAPFSBlocks: Bool,
        apfsCloneStreamID: Int64? = nil
    ) {
        self.dev = dev
        self.inode = inode
        self.nlink = nlink
        self.mtime = mtime
        self.creationTime = creationTime
        self.byteSize = byteSize
        self.mayShareAPFSBlocks = mayShareAPFSBlocks
        self.apfsCloneStreamID = apfsCloneStreamID
    }
}

public enum APFSAndFileSafety {
    /// Black-box package bundle extensions that MUST NEVER be traversed internally during deduplication.
    public static let blackBoxBundleExtensions: Set<String> = [
        "app", "photoslibrary", "photolibrary", "logicx", "band",
        "xcodeproj", "xcworkspace", "playground", "pages", "numbers",
        "key", "rtfd", "scriv", "fcpbundle", "imovielibrary", "framework", "kext", "systemextension"
    ]

    /// Excluded directory names (rebuildable dev environments, VCS internals, virtual machines & containers).
    public static let excludedDirectoryNames: Set<String> = [
        ".git", ".svn", ".hg", "node_modules", ".venv", "venv", "__pycache__",
        ".build", "DerivedData", ".Trash", "Containers", "Docker", "OrbStack"
    ]

    /// Inspects POSIX `lstat` (for hardlink `dev:inode`) + Apple Foundation `mayShareFileContentKey` / `fileContentIdentifierKey` (for APFS clones).
    public static func inspectRegularFile(at url: URL) -> FilePosixMetadata? {
        let info = PhysicalFileInspector.physicalAllocatedBytes(for: url)
        if info.isICloudPlaceholder { return nil }

        let path = url.path
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard st.st_size > 0 else { return nil }

        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        let ctime = Date(timeIntervalSince1970: Double(st.st_birthtimespec.tv_sec))

        let cloneValues = try? url.resourceValues(forKeys: [.mayShareFileContentKey, .fileContentIdentifierKey])
        let sharesBlocks = (cloneValues?.mayShareFileContent == true)
        let cloneStreamID = cloneValues?.fileContentIdentifier

        return FilePosixMetadata(
            dev: st.st_dev,
            inode: st.st_ino,
            nlink: st.st_nlink,
            mtime: mtime,
            creationTime: ctime,
            byteSize: Int64(st.st_size),
            mayShareAPFSBlocks: sharesBlocks,
            apfsCloneStreamID: cloneStreamID
        )
    }

    public static func shouldSkipDirectory(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if excludedDirectoryNames.contains(name) { return true }
        let ext = url.pathExtension.lowercased()
        if blackBoxBundleExtensions.contains(ext) { return true }
        return false
    }
}
