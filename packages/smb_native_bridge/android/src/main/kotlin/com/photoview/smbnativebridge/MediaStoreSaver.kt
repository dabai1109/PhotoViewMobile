package com.photoview.smbnativebridge

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.io.FileInputStream

/**
 * Android MediaStore 零重编码原片保存（支持零落盘内存字节直存与瞬时文件写入，保留完整原始字节流与 EXIF 元数据）
 */
object MediaStoreSaver {
    fun saveOriginalBytes(
        context: Context,
        bytes: ByteArray,
        fileName: String,
        creationTimestampMs: Long?
    ) {
        require(bytes.isNotEmpty()) { "待保存的原片数据为空" }
        saveViaMediaStore(context, fileName, creationTimestampMs) { out ->
            out.write(bytes)
        }
    }

    fun saveOriginal(
        context: Context,
        localFilePath: String,
        fileName: String,
        creationTimestampMs: Long?
    ) {
        val sourceFile = File(localFilePath)
        require(sourceFile.exists()) { "待保存的原片临时文件不存在" }
        saveViaMediaStore(context, fileName, creationTimestampMs) { out ->
            FileInputStream(sourceFile).use { input ->
                input.copyTo(out, bufferSize = 256 * 1024)
            }
        }
    }

    private fun saveViaMediaStore(
        context: Context,
        fileName: String,
        creationTimestampMs: Long?,
        writer: (java.io.OutputStream) -> Unit
    ) {
        val mimeType = detectMimeType(fileName)
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, fileName)
            put(MediaStore.Images.Media.MIME_TYPE, mimeType)
            if (creationTimestampMs != null && creationTimestampMs > 0) {
                put(MediaStore.Images.Media.DATE_TAKEN, creationTimestampMs)
                put(MediaStore.Images.Media.DATE_MODIFIED, creationTimestampMs / 1000L)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/PhotoView")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
        }

        val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("无法创建系统相册媒体条目")

        try {
            resolver.openOutputStream(uri)?.use { out ->
                writer(out)
            } ?: throw IllegalStateException("无法打开相册输出流")

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val completeValues = ContentValues().apply {
                    put(MediaStore.Images.Media.IS_PENDING, 0)
                }
                resolver.update(uri, completeValues, null, null)
            }
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
    }

    private fun detectMimeType(fileName: String): String {
        return when (fileName.substringAfterLast('.', "").lowercase()) {
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "heic" -> "image/heic"
            "heif" -> "image/heif"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            else -> "image/jpeg"
        }
    }
}
