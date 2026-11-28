package com.photoview.smbnativebridge

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import androidx.exifinterface.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import kotlin.math.max

/**
 * Android 端 EXIF 头部切片缩略图提取、BitmapFactory 降采样与完整 EXIF 解析
 */
object AndroidImageProcessor {
    private val headerSliceExts = setOf("jpg", "jpeg", "heic", "heif")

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
        if (headerBytes.isEmpty()) return null
        return try {
            val exif = ExifInterface(ByteArrayInputStream(headerBytes))
            val thumbBytes = exif.thumbnailBytes ?: return null
            val rawBitmap = BitmapFactory.decodeByteArray(thumbBytes, 0, thumbBytes.size) ?: return null
            if (max(rawBitmap.width, rawBitmap.height) < 120) {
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
        if (boundsOpts.outWidth <= 0 || boundsOpts.outHeight <= 0) return null

        var sampleSize = 1
        val longest = max(boundsOpts.outWidth, boundsOpts.outHeight)
        while (longest / (sampleSize * 2) >= maxPixelSize) {
            sampleSize *= 2
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeByteArray(fullBytes, 0, fullBytes.size, decodeOpts) ?: return null
        val exif = runCatching { ExifInterface(ByteArrayInputStream(fullBytes)) }.getOrNull()
        val rotated = if (exif != null) applyExifOrientation(decoded, exif) else decoded
        val encoded = compressBitmap(rotated, maxPixelSize, quality)
        if (rotated !== decoded) rotated.recycle()
        decoded.recycle()
        return encoded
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
