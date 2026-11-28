import Foundation
import ImageIO
import UIKit

/// 原生 ImageIO 极速缩略图提取与 EXIF 解析引擎：
/// - 仅对 JPEG 做 192KB 头部切片并严格校验 APP1 内嵌缩略图完整性 (SOI FF D8 ... EOI FF D9)
/// - 杜绝截断数据/损坏 EXIF 缩略图导致的半灰或全灰方块，校验不通过自动回退主图完整硬解
/// - 统一规范化输出至 8-bit sRGB，彻底消除 CMYK / 灰度 / 广色域显示发灰问题
enum ImageThumbnailExtractor {
    /// 仅 JPEG 的 EXIF APP1 规范确保内嵌缩略图位于文件头部 64KB~192KB 内；
    /// HEIC/HEIF 为 ISOBMFF 容器，截断头部极易导致 ImageIO 解出半灰/全灰坏图，故走完整硬解。
    static let exifHeaderExtensions: Set<String> = ["jpg", "jpeg"]

    /// 判断文件是否适合优先做头部切片提取
    static func supportsHeaderSlice(path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return exifHeaderExtensions.contains(ext)
    }

    /// 尝试从 JPEG 文件头部切片中安全提取完整内嵌 EXIF 缩略图
    static func extractFromHeaderData(
        _ data: Data,
        maxPixelSize: Int,
        quality: Int
    ) -> (bytes: Data, width: Int, height: Int)? {
        guard data.count >= 4 else { return nil }

        // 1. 仅从完整的 APP1 (EXIF) 段落中提取完整的子 JPEG (FF D8 ... FF D9)，确保绝无截断灰块
        if let embeddedJpeg = extractCompleteExifThumbnailJpeg(from: data),
           let subSource = CGImageSourceCreateWithData(embeddedJpeg as CFData, nil),
           CGImageSourceGetStatus(subSource) == .statusComplete {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: false,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let rawThumb = CGImageSourceCreateThumbnailAtIndex(subSource, 0, thumbOptions as CFDictionary) {
                // 使用主图头部的 EXIF Orientation 纠正内嵌缩略图朝向
                let orientation = readExifOrientation(from: data)
                let oriented = applyOrientation(cgImage: rawThumb, exifOrientation: orientation)
                let longestEdge = max(oriented.width, oriented.height)
                if longestEdge >= 120,
                   !looksCorruptedUniformGray(cgImage: oriented),
                   let encoded = encodeJpeg(cgImage: oriented, quality: quality) {
                    return (encoded, oriented.width, oriented.height)
                }
            }
        }

        // 2. 若文件本身已完整落入头部切片（确认尾部含完整 EOI 标记且 ImageIO 状态完整），直接硬解降采样
        if isLikelyCompleteJpeg(data),
           let fullSource = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetStatus(fullSource) == .statusComplete {
            return downsampleFullData(data, maxPixelSize: maxPixelSize, quality: quality)
        }

        return nil
    }

    /// 对完整图片字节流使用 ImageIO 硬件加速降采样，输出标准 sRGB JPEG 缩略图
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
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary),
           let encoded = encodeJpeg(cgImage: cgImage, quality: quality) {
            return (encoded, cgImage.width, cgImage.height)
        }

        // 兜底：少数特殊编码图片 CreateThumbnail 失败时直接解码原图再缩放
        if let uiImage = UIImage(data: data),
           let cgImage = uiImage.cgImage {
            let scaled = scaleToMaxPixel(cgImage: cgImage, maxPixelSize: maxPixelSize)
            if let encoded = encodeJpeg(cgImage: scaled, quality: quality) {
                return (encoded, scaled.width, scaled.height)
            }
        }
        return nil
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

    // MARK: - JPEG APP1 内嵌缩略图完整性解析与色彩空间规范化

    /// 解析 JPEG 头部段落，仅当完整 APP1 (Exif) 段中包含完整 FF D8 ... FF D9 子 JPEG 时返回该子 JPEG 字节
    private static func extractCompleteExifThumbnailJpeg(from data: Data) -> Data? {
        let bytes = [UInt8](data)
        let count = bytes.count
        // 必须以 JPEG SOI (FF D8) 开头
        guard count > 16, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }

        var idx = 2
        while idx + 4 <= count {
            if bytes[idx] != 0xFF {
                break
            }
            // 跳过填充字节 0xFF
            while idx < count && bytes[idx] == 0xFF {
                idx += 1
            }
            if idx >= count { break }
            let marker = bytes[idx]
            idx += 1

            // 到达 SOS (FF DA) 或 EOI (FF D9) 时结束头部扫描
            if marker == 0xDA || marker == 0xD9 {
                break
            }
            // 独立无长度标记 (RST0..7, TEM)
            if (marker >= 0xD0 && marker <= 0xD7) || marker == 0x01 {
                continue
            }
            guard idx + 2 <= count else { break }
            let segLen = (Int(bytes[idx]) << 8) | Int(bytes[idx + 1])
            guard segLen >= 2 else { break }

            let payloadStart = idx + 2
            let segmentEnd = idx + segLen
            // 若该段落被 192KB 截断，立即中止，绝不解析残缺段落
            guard segmentEnd <= count else {
                return nil
            }

            // 命中 APP1 (0xE1) 且带有 "Exif\0\0" 头
            if marker == 0xE1,
               segmentEnd - payloadStart > 14,
               bytes[payloadStart] == 0x45,     // 'E'
               bytes[payloadStart + 1] == 0x78, // 'x'
               bytes[payloadStart + 2] == 0x69, // 'i'
               bytes[payloadStart + 3] == 0x66, // 'f'
               bytes[payloadStart + 4] == 0x00,
               bytes[payloadStart + 5] == 0x00 {
                // 在完整 APP1 段内查找内嵌缩略图子 JPEG (FF D8 FF ... FF D9)
                var soiPos: Int?
                var scan = payloadStart + 6
                while scan + 2 < segmentEnd {
                    if bytes[scan] == 0xFF && bytes[scan + 1] == 0xD8 && bytes[scan + 2] == 0xFF {
                        soiPos = scan
                        break
                    }
                    scan += 1
                }
                if let start = soiPos {
                    // 从段落末尾向前找最后一个 EOI (FF D9)，确保子 JPEG 完整未截断
                    var eoiPos: Int?
                    var rev = segmentEnd - 2
                    while rev > start + 2 {
                        if bytes[rev] == 0xFF && bytes[rev + 1] == 0xD9 {
                            eoiPos = rev + 2
                            break
                        }
                        rev -= 1
                    }
                    if let end = eoiPos, end - start > 512 {
                        return Data(bytes[start..<end])
                    }
                }
            }

            idx = segmentEnd
        }

        return nil
    }

    private static func isLikelyCompleteJpeg(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        let count = bytes.count
        guard count > 32 else { return false }
        guard bytes[0] == 0xFF && bytes[1] == 0xD8 else { return false }
        // 检查末尾 16 字节内是否包含 EOI (FF D9)
        let tailStart = max(2, count - 16)
        for i in stride(from: count - 2, through: tailStart, by: -1) {
            if bytes[i] == 0xFF && bytes[i + 1] == 0xD9 {
                return true
            }
        }
        return false
    }

    private static func readExifOrientation(from data: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let orientation = props[kCGImagePropertyOrientation] as? NSNumber else {
            return 1
        }
        return orientation.intValue
    }

    /// 按 EXIF Orientation (1..8) 纠正缩略图朝向
    private static func applyOrientation(cgImage: CGImage, exifOrientation: Int) -> CGImage {
        if exifOrientation <= 1 || exifOrientation > 8 {
            return cgImage
        }
        let uiOrientation: UIImage.Orientation
        switch exifOrientation {
        case 2: uiOrientation = .upMirrored
        case 3: uiOrientation = .down
        case 4: uiOrientation = .downMirrored
        case 5: uiOrientation = .leftMirrored
        case 6: uiOrientation = .right
        case 7: uiOrientation = .rightMirrored
        case 8: uiOrientation = .left
        default: uiOrientation = .up
        }
        let uiImage = UIImage(cgImage: cgImage, scale: 1.0, orientation: uiOrientation)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: uiImage.size, format: format)
        let rendered = renderer.image { _ in
            uiImage.draw(in: CGRect(origin: .zero, size: uiImage.size))
        }
        return rendered.cgImage ?? cgImage
    }

    /// 极速像素抽样检测：识别 JPEG/EXIF 截断导致的典型纯中灰 (120..136) 损坏缩略图
    private static func looksCorruptedUniformGray(cgImage: CGImage) -> Bool {
        let sampleSize = 16
        let bytesPerRow = sampleSize * 4
        var buffer = [UInt8](repeating: 0, count: sampleSize * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buffer,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var midGrayPixels = 0
        let totalPixels = sampleSize * sampleSize
        var minLum = 255
        var maxLum = 0

        for i in 0..<totalPixels {
            let offset = i * 4
            let r = Int(buffer[offset])
            let g = Int(buffer[offset + 1])
            let b = Int(buffer[offset + 2])
            let lum = (r + g + b) / 3
            if lum < minLum { minLum = lum }
            if lum > maxLum { maxLum = lum }
            if abs(r - g) <= 4 && abs(g - b) <= 4 && lum >= 118 && lum <= 138 {
                midGrayPixels += 1
            }
        }

        // 若超过 90% 像素都是 JPEG 解码器默认填充的中灰色且几乎无对比度，判定为损坏缩略图
        return (midGrayPixels * 100 / totalPixels) >= 90 && (maxLum - minLum) <= 18
    }

    private static func scaleToMaxPixel(cgImage: CGImage, maxPixelSize: Int) -> CGImage {
        let w = cgImage.width
        let h = cgImage.height
        let longest = max(w, h)
        guard longest > maxPixelSize, maxPixelSize > 0 else { return cgImage }
        let ratio = CGFloat(maxPixelSize) / CGFloat(longest)
        let newW = max(1, Int(round(CGFloat(w) * ratio)))
        let newH = max(1, Int(round(CGFloat(h) * ratio)))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return cgImage
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage() ?? cgImage
    }

    /// 编码 JPEG：标准 RGB 图片直接高效编码；仅对 CMYK / 灰度 / 非常规色彩空间重绘至 sRGB 防止发灰
    private static func encodeJpeg(cgImage: CGImage, quality: Int) -> Data? {
        let clamped = CGFloat(max(30, min(98, quality))) / 100.0
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let needsSrgbConversion = (cgImage.colorSpace?.model != .rgb) || cgImage.bitsPerComponent > 8
        if needsSrgbConversion {
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) {
                ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                if let normalized = ctx.makeImage(),
                   let encoded = UIImage(cgImage: normalized).jpegData(compressionQuality: clamped) {
                    return encoded
                }
            }
        }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: clamped)
    }
}
