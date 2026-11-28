import Foundation
import ImageIO
import UIKit

/// 原生 ImageIO 极速缩略图提取与 EXIF 解析引擎
enum ImageThumbnailExtractor {
    /// 支持内嵌 EXIF 缩略图头部切片读取的文件扩展名
    static let exifHeaderExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif"]

    /// 判断文件是否适合优先做 128KB 头部切片提取
    static func supportsHeaderSlice(path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return exifHeaderExtensions.contains(ext)
    }

    /// 尝试从文件前 N KB 数据中极速提取内嵌 EXIF 缩略图（若文件很小已完整则直接硬解降采样）
    static func extractFromHeaderData(
        _ data: Data,
        maxPixelSize: Int,
        quality: Int
    ) -> (bytes: Data, width: Int, height: Int)? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        // 1. 优先尝试仅提取内嵌 EXIF 缩略图（不解码主图，避免只读了一半数据时下半截灰块）
        let embeddedOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: false
        ]
        if let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, embeddedOptions as CFDictionary) {
            let longestEdge = max(cgThumb.width, cgThumb.height)
            // 仅当内嵌缩略图达到清晰阈值（长边 >= 120px）时采用，否则回退主图降采样
            if longestEdge >= 120,
               let encoded = encodeJpeg(cgImage: cgThumb, quality: quality) {
                return (encoded, cgThumb.width, cgThumb.height)
            }
        }

        // 2. 如果文件本身已完整落入首包切片内（例如 <= 128KB 的小图），直接硬件降采样
        if CGImageSourceGetStatus(source) == .statusComplete {
            return downsampleFullData(data, maxPixelSize: maxPixelSize, quality: quality)
        }

        return nil
    }

    /// 对完整图片字节流使用 ImageIO 硬件加速降采样，输出轻量 JPEG 缩略图
    static func downsampleFullData(
        _ data: Data,
        maxPixelSize: Int,
        quality: Int
    ) -> (bytes: Data, width: Int, height: Int)? {
        guard !data.isEmpty else { return nil }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary),
              let encoded = encodeJpeg(cgImage: cgImage, quality: quality) else {
            return nil
        }
        return (encoded, cgImage.width, cgImage.height)
    }

    /// 解析 EXIF / TIFF / GPS / 尺寸等拍摄元数据（仅需头部切片即可完成绝大多数解析）
    static func parseExif(from data: Data) -> [String: Any] {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return [:]
        }

        var result: [String: Any] = [:]

        if let width = props[kCGImagePropertyPixelWidth] as? NSNumber {
            result["pixelWidth"] = width.intValue
        }
        if let height = props[kCGImagePropertyPixelHeight] as? NSNumber {
            result["pixelHeight"] = height.intValue
        }
        if let orientation = props[kCGImagePropertyOrientation] as? NSNumber {
            result["orientation"] = orientation.intValue
        }
        if let profile = props[kCGImagePropertyProfileName] as? String {
            result["colorProfile"] = profile
        } else if let model = props[kCGImagePropertyColorModel] as? String {
            result["colorProfile"] = model
        }

        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            if let make = tiff[kCGImagePropertyTIFFMake] as? String {
                result["cameraMake"] = make.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let model = tiff[kCGImagePropertyTIFFModel] as? String {
                result["cameraModel"] = model.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let software = tiff[kCGImagePropertyTIFFSoftware] as? String {
                result["software"] = software.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if let dateStr = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                result["dateTimeOriginal"] = dateStr
            }
            if let lens = exif[kCGImagePropertyExifLensModel] as? String {
                result["lensModel"] = lens.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let fNumber = exif[kCGImagePropertyExifFNumber] as? NSNumber {
                result["fNumber"] = fNumber.doubleValue
            }
            if let exposure = exif[kCGImagePropertyExifExposureTime] as? NSNumber {
                result["exposureTime"] = exposure.doubleValue
            }
            if let isoArray = exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber],
               let firstIso = isoArray.first {
                result["iso"] = firstIso.intValue
            }
            if let focalLength = exif[kCGImagePropertyExifFocalLength] as? NSNumber {
                result["focalLength"] = focalLength.doubleValue
            }
            if let focal35 = exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber {
                result["focalLength35mm"] = focal35.intValue
            }
            if let ev = exif[kCGImagePropertyExifExposureBiasValue] as? NSNumber {
                result["exposureBias"] = ev.doubleValue
            }
        }

        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] {
            if let lat = gps[kCGImagePropertyGPSLatitude] as? NSNumber {
                let ref = (gps[kCGImagePropertyGPSLatitudeRef] as? String) ?? "N"
                result["latitude"] = ref == "S" ? -abs(lat.doubleValue) : abs(lat.doubleValue)
            }
            if let lon = gps[kCGImagePropertyGPSLongitude] as? NSNumber {
                let ref = (gps[kCGImagePropertyGPSLongitudeRef] as? String) ?? "E"
                result["longitude"] = ref == "W" ? -abs(lon.doubleValue) : abs(lon.doubleValue)
            }
        }

        return result
    }

    private static func encodeJpeg(cgImage: CGImage, quality: Int) -> Data? {
        let clamped = CGFloat(max(30, min(98, quality))) / 100.0
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: clamped)
    }
}
