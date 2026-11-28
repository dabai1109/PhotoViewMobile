package com.photoview.smbnativebridge

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.os.Build
import androidx.exifinterface.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import kotlin.math.abs
import kotlin.math.max

/**
 * Android 端 EXIF 头部切片缩略图提取、BitmapFactory/ImageDecoder 降采样与完整 EXIF 解析
 * - 仅对 JPEG 做头部切片，并严格校验内嵌缩略图 SOI/EOI 完整性与防灰图检查
 * - HEIC/HEIF 及损坏缩略图自动回退完整文件硬件降采样，彻底消除灰色缩略图
 */
object AndroidImageProcessor {
    private val headerSliceExts = setOf("jpg", "jpeg")

    data class ThumbnailOutput(
        val bytes: ByteArray,
        val width: Int,
        val height: Int
    )

    fun supportsHeaderSlice(path: String): Boolean {
        val ext = path.substringAfterLast('.', "").lowercase()
        return headerSliceExts.contains(ext)
    }

    fun extractFromHeader(headerBytes: ByteArray, maxPixelSize: Int, quality: Int): ThumbnailOutput? {
        if (headerBytes.size < 16) return null
        return try {
            val exif = ExifInterface(ByteArrayInputStream(headerBytes))
            val thumbBytes = exif.thumbnailBytes ?: return null
            // 校验内嵌缩略图完整性：必须以 JPEG SOI (FF D8) 开头且包含 EOI (FF D9)
            if (!isCompleteJpegBytes(thumbBytes)) return null

            val rawBitmap = BitmapFactory.decodeByteArray(thumbBytes, 0, thumbBytes.size) ?: return null
            if (max(rawBitmap.width, rawBitmap.height) < 120 || looksCorruptedUniformGray(rawBitmap)) {
                rawBitmap.recycle()
                return null
            }
            val rotated = applyExifOrientation(rawBitmap, exif)
            val encoded = compressBitmap(rotated, maxPixelSize, quality)
            if (rotated !== rawBitmap) rotated.recycle()
            rawBitmap.recycle()
            encoded
        } catch (_: Exception) {
            null
        }
    }

    fun downsampleFullData(fullBytes: ByteArray, maxPixelSize: Int, quality: Int): ThumbnailOutput? {
        if (fullBytes.isEmpty()) return null
        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(fullBytes, 0, fullBytes.size, boundsOpts)

        val decoded: Bitmap? = if (boundsOpts.outWidth > 0 && boundsOpts.outHeight > 0) {
            var sampleSize = 1
            val longest = max(boundsOpts.outWidth, boundsOpts.outHeight)
            while (longest / (sampleSize * 2) >= maxPixelSize) {
                sampleSize *= 2
            }
            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            BitmapFactory.decodeByteArray(fullBytes, 0, fullBytes.size, decodeOpts)
        } else {
            null
        }

        if (decoded != null) {
            val exif = runCatching { ExifInterface(ByteArrayInputStream(fullBytes)) }.getOrNull()
            val rotated = if (exif != null) applyExifOrientation(decoded, exif) else decoded
            val encoded = compressBitmap(rotated, maxPixelSize, quality)
            if (rotated !== decoded) rotated.recycle()
            decoded.recycle()
            return encoded
        }

        // Android 9+ 兜底：部分 HEIC/WebP/特殊色彩空间使用 ImageDecoder 原生硬解
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            return runCatching {
                val source = ImageDecoder.createSource(ByteBuffer.wrap(fullBytes))
                val bitmap = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    val w = info.size.width
                    val h = info.size.height
                    val longest = max(w, h)
                    if (longest > maxPixelSize && maxPixelSize > 0) {
                        val ratio = maxPixelSize.toFloat() / longest.toFloat()
                        decoder.setTargetSize(
                            max(1, (w * ratio).toInt()),
                            max(1, (h * ratio).toInt())
                        )
                    }
                }
                val encoded = compressBitmap(bitmap, maxPixelSize, quality)
                bitmap.recycle()
                encoded
            }.getOrNull()
        }

        return null
    }

    fun parseExif(data: ByteArray): Map<String, Any> {
        if (data.isEmpty()) return emptyMap()
        val map = mutableMapOf<String, Any>()
        try {
            val exif = ExifInterface(ByteArrayInputStream(data))
            val width = exif.getAttributeInt(ExifInterface.TAG_IMAGE_WIDTH, 0)
            val height = exif.getAttributeInt(ExifInterface.TAG_IMAGE_LENGTH, 0)
            if (width > 0) map["pixelWidth"] = width
            if (height > 0) map["pixelHeight"] = height

            exif.getAttribute(ExifInterface.TAG_MAKE)?.trim()?.takeIf { it.isNotEmpty() }?.let {
                map["cameraMake"] = it
            }
            exif.getAttribute(ExifInterface.TAG_MODEL)?.trim()?.takeIf { it.isNotEmpty() }?.let {
                map["cameraModel"] = it
            }
            exif.getAttribute(ExifInterface.TAG_LENS_MODEL)?.trim()?.takeIf { it.isNotEmpty() }?.let {
                map["lensModel"] = it
            }
            exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)?.trim()?.takeIf { it.isNotEmpty() }?.let {
                map["dateTimeOriginal"] = it
            }
            exif.getAttributeDouble(ExifInterface.TAG_F_NUMBER, -1.0).takeIf { it > 0 }?.let {
                map["fNumber"] = it
            }
            exif.getAttributeDouble(ExifInterface.TAG_EXPOSURE_TIME, -1.0).takeIf { it > 0 }?.let {
                map["exposureTime"] = it
            }
            exif.getAttributeInt(ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY, -1).takeIf { it > 0 }?.let {
                map["iso"] = it
            }
            exif.getAttributeDouble(ExifInterface.TAG_FOCAL_LENGTH, -1.0).takeIf { it > 0 }?.let {
                map["focalLength"] = it
            }
            exif.getAttributeInt(ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM, -1).takeIf { it > 0 }?.let {
                map["focalLength35mm"] = it
            }
            exif.latLong?.let { latLong ->
                map["latitude"] = latLong[0]
                map["longitude"] = latLong[1]
            }
        } catch (_: Exception) {
            // 部分非 EXIF 格式（PNG/GIF）解析忽略
        }
        return map
    }

    private fun isCompleteJpegBytes(bytes: ByteArray): Boolean {
        if (bytes.size < 512) return false
        if (bytes[0] != 0xFF.toByte() || bytes[1] != 0xD8.toByte()) return false
        val tailStart = max(2, bytes.size - 16)
        for (i in bytes.size - 2 downTo tailStart) {
            if (bytes[i] == 0xFF.toByte() && bytes[i + 1] == 0xD9.toByte()) {
                return true
            }
        }
        return false
    }

    /// 极速抽样检测典型 JPEG 截断导致的中灰色损坏图
    private fun looksCorruptedUniformGray(bitmap: Bitmap): Boolean {
        val sample = Bitmap.createScaledBitmap(bitmap, 16, 16, false)
        return try {
            val pixels = IntArray(256)
            sample.getPixels(pixels, 0, 16, 0, 0, 16, 16)
            var midGrayCount = 0
            var minLum = 255
            var maxLum = 0
            for (c in pixels) {
                val r = (c shr 16) and 0xFF
                val g = (c shr 8) and 0xFF
                val b = c and 0xFF
                val lum = (r + g + b) / 3
                if (lum < minLum) minLum = lum
                if (lum > maxLum) maxLum = lum
                if (abs(r - g) <= 4 && abs(g - b) <= 4 && lum in 118..138) {
                    midGrayCount++
                }
            }
            (midGrayCount * 100 / 256) >= 90 && (maxLum - minLum) <= 18
        } finally {
            if (sample !== bitmap) sample.recycle()
        }
    }

    private fun applyExifOrientation(bitmap: Bitmap, exif: ExifInterface): Bitmap {
        val orientation = exif.getAttributeInt(
            ExifInterface.TAG_ORIENTATION,
            ExifInterface.ORIENTATION_NORMAL
        )
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            else -> return bitmap
        }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
    }

    private fun compressBitmap(bitmap: Bitmap, maxPixelSize: Int, quality: Int): ThumbnailOutput {
        val longest = max(bitmap.width, bitmap.height)
        val target = if (longest > maxPixelSize) {
            val ratio = maxPixelSize.toFloat() / longest.toFloat()
            val w = max(1, (bitmap.width * ratio).toInt())
            val h = max(1, (bitmap.height * ratio).toInt())
            Bitmap.createScaledBitmap(bitmap, w, h, true)
        } else {
            bitmap
        }

        val out = ByteArrayOutputStream()
        target.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(30, 98), out)
        val w = target.width
        val h = target.height
        if (target !== bitmap) target.recycle()
        return ThumbnailOutput(out.toByteArray(), w, h)
    }
}
