import Foundation
import AMSMB2

/// SMB 连接配置解析对象
struct SmbConnectionConfig: Sendable {
    let host: String
    let port: Int
    let shareName: String
    let username: String
    let password: String
    let domain: String
    let isGuest: Bool

    init?(dictionary: [String: Any]) {
        guard let host = dictionary["host"] as? String, !host.trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }
        self.host = host.trimmingCharacters(in: .whitespaces)
        self.port = (dictionary["port"] as? Int) ?? 445
        self.shareName = ((dictionary["shareName"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        self.isGuest = (dictionary["isGuest"] as? Bool) ?? false
        self.username = self.isGuest ? "guest" : ((dictionary["username"] as? String) ?? "")
        self.password = self.isGuest ? "" : ((dictionary["password"] as? String) ?? "")
        self.domain = (dictionary["domain"] as? String) ?? ""
    }

    var poolKey: String {
        "\(host.lowercased()):\(port)|\(domain)|\(username)|\(shareName.lowercased())"
    }

    func buildServerURL() throws -> URL {
        var components = URLComponents()
        components.scheme = "smb"
        components.host = host
        if port != 445 && port > 0 {
            components.port = port
        }
        guard let url = components.url else {
            throw NSError(
                domain: "SmbSessionPool",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "无效的 SMB 服务器地址: \(host)"]
            )
        }
        return url
    }

    func buildCredential() -> URLCredential? {
        if isGuest || username.isEmpty {
            return URLCredential(user: "guest", password: "", persistence: .forSession)
        }
        return URLCredential(user: username, password: password, persistence: .forSession)
    }
}

/// 线程安全的 AMSMB2 单一稳定长连接池：
/// - 同一共享源所有操作（目录/缩略图/原图/EXIF）统一复用已建立的稳定连接，
///   彻底避免向同一 Windows/NAS 主机发起第二条并发 SMB 会话时触发连接限流或握手挂死 30 秒
/// - 通过 pendingConnects 合并并发握手，避免 Actor 重入覆盖与互踢
/// - 原图下载享有最高优先级，进行中时自动拦截后台缩略图让路
actor SmbSessionPool {
    private struct PooledSession {
        let manager: SMB2Manager
        var lastUsed: Date
    }

    private final class CancelRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var taskIds: Set<String> = []

        func isCancelled(_ taskId: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return taskIds.contains(taskId)
        }

        func markCancelled(_ taskId: String) {
            lock.lock()
            taskIds.insert(taskId)
            lock.unlock()
        }

        func clear(_ taskId: String) {
            lock.lock()
            taskIds.remove(taskId)
            lock.unlock()
        }
    }

    /// 线程安全的下载进度节流器（兼容 Swift 6 严格并发检查）
    private final class ProgressThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var lastReportTime: CFAbsoluteTime = 0

        func shouldReport(received: Int64, total: Int64) -> Bool {
            let now = CFAbsoluteTimeGetCurrent()
            lock.lock()
            defer { lock.unlock() }
            if now - lastReportTime >= 0.08 || (total > 0 && received >= total) {
                lastReportTime = now
                return true
            }
            return false
        }
    }

    private var sessions: [String: PooledSession] = [:]
    private var pendingConnects: [String: Task<SMB2Manager, Error>] = [:]
    private var activeOriginalTasks: Int = 0
    private let cancelRegistry = CancelRegistry()
    private let maxIdleSeconds: TimeInterval = 150
    private let operationTimeoutSeconds: TimeInterval = 25.0

    /// 列出主机上的全部非隐藏共享目录
    func listShares(config: SmbConnectionConfig) async throws -> [[String: Any]] {
        let manager = try createManager(config: config)
        let shares = try await manager.listShares(enumerateHidden: false)
        return shares
            .filter { !$0.name.hasSuffix("$") }
            .map { share in
                [
                    "name": share.name,
                    "comment": share.comment
                ]
            }
    }

    /// 测试连接（若指定 shareName 则验证目录可读，否则验证能列出共享）
    func testConnection(config: SmbConnectionConfig) async throws -> Bool {
        if config.shareName.isEmpty {
            _ = try await listShares(config: config)
            return true
        }
        let manager = try await acquireConnectedManager(config: config)
        _ = try await manager.contentsOfDirectory(atPath: "")
        return true
    }

    /// 列出目录内容（包含文件夹与支持的图片格式）
    func listDirectory(config: SmbConnectionConfig, path: String) async throws -> [[String: Any]] {
        let manager = try await acquireConnectedManager(config: config)
        let normalized = normalizePath(path)
        let rawEntries = try await manager.contentsOfDirectory(atPath: normalized)

        var results: [[String: Any]] = []
        results.reserveCapacity(rawEntries.count)

        for entry in rawEntries {
            guard let name = entry[.nameKey] as? String,
                  !name.isEmpty,
                  name != ".",
                  name != "..",
                  !name.hasPrefix("._") else {
                continue
            }

            let fileType = entry[.fileResourceTypeKey] as? URLFileResourceType
            let isDirectory = (fileType == .directory)

            if !isDirectory && !Self.isSupportedImageFile(name) {
                continue
            }

            let relativePath = normalized.isEmpty ? name : "\(normalized)/\(name)"
            let size = (entry[.fileSizeKey] as? Int64) ?? Int64((entry[.fileSizeKey] as? Int) ?? 0)
            let modifiedDate = (entry[.contentModificationDateKey] as? Date)
            let createdDate = (entry[.creationDateKey] as? Date)

            results.append([
                "name": name,
                "path": relativePath,
                "isDirectory": isDirectory,
                "size": size,
                "modifiedAtMs": Int64((modifiedDate?.timeIntervalSince1970 ?? 0) * 1000),
                "createdAtMs": Int64((createdDate?.timeIntervalSince1970 ?? 0) * 1000)
            ])
        }

        return results
    }

    /// 极速缩略图加载：复用单一稳定长连接，原图高优加载期间主动让路
    func fetchThumbnail(
        config: SmbConnectionConfig,
        path: String,
        maxPixelSize: Int,
        quality: Int,
        preferExifHeader: Bool
    ) async throws -> [String: Any] {
        // 若当前正在高优加载原图，让路避免排队阻塞原图
        if activeOriginalTasks > 0 {
            throw NSError(
                domain: "SmbSessionPool",
                code: NSUserCancelledError,
                userInfo: [NSLocalizedDescriptionKey: "正在优先加载原图"]
            )
        }

        let normalized = normalizePath(path)
        let manager = try await acquireConnectedManager(config: config)

        do {
            return try await fetchThumbnailWithManager(
                manager: manager,
                normalizedPath: normalized,
                maxPixelSize: maxPixelSize,
                quality: quality,
                preferExifHeader: preferExifHeader
            )
        } catch {
            invalidateManagerIfSame(config: config, failedManager: manager)
            if activeOriginalTasks > 0 {
                throw error
            }
            let freshManager = try await acquireConnectedManager(config: config)
            return try await fetchThumbnailWithManager(
                manager: freshManager,
                normalizedPath: normalized,
                maxPixelSize: maxPixelSize,
                quality: quality,
                preferExifHeader: preferExifHeader
            )
        }
    }

    private func fetchThumbnailWithManager(
        manager: SMB2Manager,
        normalizedPath: String,
        maxPixelSize: Int,
        quality: Int,
        preferExifHeader: Bool
    ) async throws -> [String: Any] {
        // Phase 1: 针对 JPEG 优先读取前 192KB 头部，严格校验提取完整内嵌 EXIF 缩略图
        if preferExifHeader && ImageThumbnailExtractor.supportsHeaderSlice(path: normalizedPath) {
            let headerLength: UInt64 = 196_608
            if let headerData = try? await manager.contents(atPath: normalizedPath, range: 0..<headerLength),
               let extracted = ImageThumbnailExtractor.extractFromHeaderData(
                   headerData,
                   maxPixelSize: maxPixelSize,
                   quality: quality
               ) {
                return [
                    "bytes": extracted.bytes,
                    "source": "exif_header",
                    "width": extracted.width,
                    "height": extracted.height,
                    "bytesRead": headerData.count
                ]
            }
        }

        // 若刚准备走完整原图解码时用户已点开大图，立刻让路给原图
        if activeOriginalTasks > 0 {
            throw NSError(
                domain: "SmbSessionPool",
                code: NSUserCancelledError,
                userInfo: [NSLocalizedDescriptionKey: "正在优先加载原图"]
            )
        }

        // Phase 2: 回退读取完整原图并在原生侧 ImageIO 硬解降采样
        let fullData = try await manager.contents(atPath: normalizedPath)
        guard let downsampled = ImageThumbnailExtractor.downsampleFullData(
            fullData,
            maxPixelSize: maxPixelSize,
            quality: quality
        ) else {
            throw NSError(
                domain: "SmbSessionPool",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "无法解码图片生成缩略图: \(normalizedPath)"]
            )
        }

        return [
            "bytes": downsampled.bytes,
            "source": "full_decode",
            "width": downsampled.width,
            "height": downsampled.height,
            "bytesRead": fullData.count
        ]
    }

    /// 仅读取文件前 192KB 头部快速提取完整 EXIF 元数据
    func fetchExif(config: SmbConnectionConfig, path: String) async throws -> [String: Any] {
        let manager = try await acquireConnectedManager(config: config)
        let normalized = normalizePath(path)

        let headerLength: UInt64 = 196_608
        if let headerData = try? await manager.contents(atPath: normalized, range: 0..<headerLength) {
            let parsed = ImageThumbnailExtractor.parseExif(from: headerData)
            if !parsed.isEmpty {
                return parsed
            }
        }

        // 少数把 EXIF 写在文件尾部的格式，回退读取全文解析
        let fullData = try await manager.contents(atPath: normalized)
        return ImageThumbnailExtractor.parseExif(from: fullData)
    }

    /// 流式读取原图字节至内存（直接复用已连好的稳定会话，0 握手延迟）
    func readFileBytes(
        config: SmbConnectionConfig,
        remotePath: String,
        taskId: String,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void
    ) async throws -> Data {
        clearCancelFlag(taskId: taskId)
        activeOriginalTasks += 1
        defer { activeOriginalTasks = max(0, activeOriginalTasks - 1) }

        let normalized = normalizePath(remotePath)
        let manager = try await acquireConnectedManager(config: config)

        do {
            return try await readFileBytesWithManager(
                manager: manager,
                normalizedPath: normalized,
                taskId: taskId,
                onProgress: onProgress
            )
        } catch {
            if cancelRegistry.isCancelled(taskId) {
                clearCancelFlag(taskId: taskId)
                throw NSError(
                    domain: "SmbSessionPool",
                    code: NSUserCancelledError,
                    userInfo: [NSLocalizedDescriptionKey: "加载已取消"]
                )
            }
            invalidateManagerIfSame(config: config, failedManager: manager)
            let freshManager = try await acquireConnectedManager(config: config)
            return try await readFileBytesWithManager(
                manager: freshManager,
                normalizedPath: normalized,
                taskId: taskId,
                onProgress: onProgress
            )
        }
    }

    private func readFileBytesWithManager(
        manager: SMB2Manager,
        normalizedPath: String,
        taskId: String,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void
    ) async throws -> Data {
        let throttle = ProgressThrottle()
        let registry = cancelRegistry
        let data = try await manager.contents(
            atPath: normalizedPath,
            range: Range<UInt64>?.none,
            progress: { received, total in
                if throttle.shouldReport(received: received, total: total) {
                    onProgress(received, total)
                }
                return !registry.isCancelled(taskId)
            }
        )

        if cancelRegistry.isCancelled(taskId) {
            clearCancelFlag(taskId: taskId)
            throw NSError(
                domain: "SmbSessionPool",
                code: NSUserCancelledError,
                userInfo: [NSLocalizedDescriptionKey: "加载已取消"]
            )
        }
        return data
    }

    /// 流式下载原片到本地 1 GB 上限缓存路径（直接复用已连通的主会话，0 新连接握手延迟）
    func downloadToFile(
        config: SmbConnectionConfig,
        remotePath: String,
        localFilePath: String,
        taskId: String,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void
    ) async throws {
        clearCancelFlag(taskId: taskId)
        activeOriginalTasks += 1
        defer { activeOriginalTasks = max(0, activeOriginalTasks - 1) }

        let normalized = normalizePath(remotePath)
        let destinationURL = URL(fileURLWithPath: localFilePath)

        let parentDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let manager = try await acquireConnectedManager(config: config)
        do {
            try await downloadToFileWithManager(
                manager: manager,
                normalizedPath: normalized,
                destinationURL: destinationURL,
                taskId: taskId,
                onProgress: onProgress
            )
        } catch {
            if cancelRegistry.isCancelled(taskId) {
                try? FileManager.default.removeItem(at: destinationURL)
                clearCancelFlag(taskId: taskId)
                throw NSError(
                    domain: "SmbSessionPool",
                    code: NSUserCancelledError,
                    userInfo: [NSLocalizedDescriptionKey: "下载已取消"]
                )
            }
            invalidateManagerIfSame(config: config, failedManager: manager)
            try? FileManager.default.removeItem(at: destinationURL)
            let freshManager = try await acquireConnectedManager(config: config)
            try await downloadToFileWithManager(
                manager: freshManager,
                normalizedPath: normalized,
                destinationURL: destinationURL,
                taskId: taskId,
                onProgress: onProgress
            )
        }
    }

    private func downloadToFileWithManager(
        manager: SMB2Manager,
        normalizedPath: String,
        destinationURL: URL,
        taskId: String,
        onProgress: @Sendable @escaping (Int64, Int64) -> Void
    ) async throws {
        let throttle = ProgressThrottle()
        let registry = cancelRegistry
        try await manager.downloadItem(atPath: normalizedPath, to: destinationURL) { received, total in
            if throttle.shouldReport(received: received, total: total) {
                onProgress(received, total)
            }
            return !registry.isCancelled(taskId)
        }

        if cancelRegistry.isCancelled(taskId) {
            try? FileManager.default.removeItem(at: destinationURL)
            clearCancelFlag(taskId: taskId)
            throw NSError(
                domain: "SmbSessionPool",
                code: NSUserCancelledError,
                userInfo: [NSLocalizedDescriptionKey: "下载已取消"]
            )
        }
    }

    func cancelDownload(taskId: String) {
        cancelRegistry.markCancelled(taskId)
    }

    func clearCancelFlag(taskId: String) {
        cancelRegistry.clear(taskId)
    }

    func disconnectAll() async {
        pendingConnects.values.forEach { $0.cancel() }
        pendingConnects.removeAll()
        let existing = sessions.values.map(\.manager)
        sessions.removeAll()
        for manager in existing {
            try? await manager.disconnectShare()
        }
    }

    // MARK: - 内部会话管理（单一稳定连接 + 并发握手去重）

    private func createManager(config: SmbConnectionConfig) throws -> SMB2Manager {
        let serverURL = try config.buildServerURL()
        guard let manager = SMB2Manager(url: serverURL, domain: config.domain, credential: config.buildCredential()) else {
            throw NSError(
                domain: "SmbSessionPool",
                code: 500,
                userInfo: [NSLocalizedDescriptionKey: "无法初始化 SMB2 客户端"]
            )
        }
        manager.timeout = operationTimeoutSeconds
        return manager
    }

    private func acquireConnectedManager(config: SmbConnectionConfig) async throws -> SMB2Manager {
        guard !config.shareName.isEmpty else {
            throw NSError(
                domain: "SmbSessionPool",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "共享目录名称不能为空"]
            )
        }

        let now = Date()
        let key = config.poolKey

        let expiredKeys = sessions
            .filter { $0.key != key && now.timeIntervalSince($0.value.lastUsed) > maxIdleSeconds }
            .map(\.key)
        for expiredKey in expiredKeys {
            sessions.removeValue(forKey: expiredKey)
        }

        if var cached = sessions[key] {
            if now.timeIntervalSince(cached.lastUsed) <= maxIdleSeconds {
                cached.lastUsed = now
                sessions[key] = cached
                return cached.manager
            }
            sessions.removeValue(forKey: key)
        }

        if let inFlight = pendingConnects[key] {
            return try await inFlight.value
        }

        let manager = try createManager(config: config)
        let shareName = config.shareName
        let connectTask = Task<SMB2Manager, Error> {
            try await manager.connectShare(name: shareName)
            return manager
        }
        pendingConnects[key] = connectTask

        do {
            let connected = try await connectTask.value
            pendingConnects.removeValue(forKey: key)
            sessions[key] = PooledSession(manager: connected, lastUsed: Date())
            return connected
        } catch {
            pendingConnects.removeValue(forKey: key)
            throw error
        }
    }

    /// 失效指定共享源的会话
    func invalidateSession(config: SmbConnectionConfig) async {
        let key = config.poolKey
        sessions.removeValue(forKey: key)
        pendingConnects.removeValue(forKey: key)?.cancel()
    }

    private func invalidateManagerIfSame(
        config: SmbConnectionConfig,
        failedManager: SMB2Manager
    ) {
        let key = config.poolKey
        if let current = sessions[key], current.manager === failedManager {
            sessions.removeValue(forKey: key)
        }
    }

    private func normalizePath(_ path: String) -> String {
        path
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    private static let supportedImageExts: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "gif"
    ]

    private static func isSupportedImageFile(_ fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return supportedImageExts.contains(ext)
    }
}
