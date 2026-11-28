import Foundation
import Photos

/// iOS 系统相册无损原片写入器（支持零落盘内存 Data 直存与临时文件写入，100% 保留原始格式、EXIF 与拍摄时间）
enum PhotoLibrarySaver {
    /// 直接从内存原始字节无损写入系统相册（零手机磁盘临时文件）
    static func saveOriginalData(
        _ data: Data,
        fileName: String,
        creationTimestampMs: Int64?
    ) async throws {
        guard !data.isEmpty else {
            throw NSError(
                domain: "PhotoLibrarySaver",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "待保存的原片数据为空"]
            )
        }

        try await ensureAddOnlyAuthorization()

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = fileName
            request.addResource(with: .photo, data: data, options: options)
            if let ts = creationTimestampMs, ts > 0 {
                request.creationDate = Date(timeIntervalSince1970: Double(ts) / 1000.0)
            }
        }
    }

    /// 从瞬时本地文件路径写入系统相册
    static func saveOriginal(
        localFilePath: String,
        fileName: String,
        creationTimestampMs: Int64?
    ) async throws {
        let fileURL = URL(fileURLWithPath: localFilePath)
        guard FileManager.default.fileExists(atPath: localFilePath) else {
            throw NSError(
                domain: "PhotoLibrarySaver",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "待保存的临时原片文件不存在"]
            )
        }

        try await ensureAddOnlyAuthorization()

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = fileName
            options.shouldMoveFile = false
            request.addResource(with: .photo, fileURL: fileURL, options: options)
            if let ts = creationTimestampMs, ts > 0 {
                request.creationDate = Date(timeIntervalSince1970: Double(ts) / 1000.0)
            }
        }
    }

    private static func ensureAddOnlyAuthorization() async throws {
        // 仅请求 .addOnly 最小相册权限
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(
                domain: "PhotoLibrarySaver",
                code: 403,
                userInfo: [NSLocalizedDescriptionKey: "未获得相册写入权限，请在系统设置中允许访问照片"]
            )
        }
    }
}
