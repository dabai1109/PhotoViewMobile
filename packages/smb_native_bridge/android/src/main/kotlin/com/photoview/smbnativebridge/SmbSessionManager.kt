package com.photoview.smbnativebridge

import com.hierynomus.msdtyp.AccessMask
import com.hierynomus.msfscc.FileAttributes
import com.hierynomus.mssmb2.SMB2CreateDisposition
import com.hierynomus.mssmb2.SMB2ShareAccess
import com.hierynomus.protocol.commons.EnumWithValue
import com.hierynomus.smbj.SMBClient
import com.hierynomus.smbj.SmbConfig
import com.hierynomus.smbj.auth.AuthenticationContext
import com.hierynomus.smbj.share.DiskShare
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.EnumSet
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

data class AndroidSmbConfig(
    val host: String,
    val port: Int,
    val shareName: String,
    val username: String,
    val password: String,
    val domain: String,
    val isGuest: Boolean
) {
    companion object {
        fun fromMap(map: Map<*, *>): AndroidSmbConfig {
            val isGuest = (map["isGuest"] as? Boolean) ?: false
            return AndroidSmbConfig(
                host = (map["host"] as? String)?.trim().orEmpty(),
                port = (map["port"] as? Number)?.toInt() ?: 445,
                shareName = (map["shareName"] as? String)?.trim().orEmpty(),
                username = if (isGuest) "" else (map["username"] as? String).orEmpty(),
                password = if (isGuest) "" else (map["password"] as? String).orEmpty(),
                domain = (map["domain"] as? String).orEmpty(),
                isGuest = isGuest
            )
        }
    }
}

/**
 * 基于 smbj 0.15.0 的 SMB2/3 客户端（支持头部 Range Read、目录列举与流式进度下载）
 */
class SmbSessionManager {
    private val cancelledTasks = ConcurrentHashMap.newKeySet<String>()
    private val supportedImageExts = setOf("jpg", "jpeg", "png", "heic", "heif", "webp", "gif")

    private val client: SMBClient by lazy {
        val smbConfig = SmbConfig.builder()
            .withTimeout(15, TimeUnit.SECONDS)
            .withSoTimeout(20, TimeUnit.SECONDS)
            .build()
        SMBClient(smbConfig)
    }

    private fun <T> withDiskShare(config: AndroidSmbConfig, block: (DiskShare) -> T): T {
        require(config.host.isNotEmpty()) { "SMB 主机地址不能为空" }
        require(config.shareName.isNotEmpty()) { "共享文件夹名称不能为空" }

        val auth = if (config.isGuest || config.username.isEmpty()) {
            AuthenticationContext.guest()
        } else {
            AuthenticationContext(config.username, config.password.toCharArray(), config.domain)
        }

        return client.connect(config.host, config.port).use { connection ->
            connection.authenticate(auth).use { session ->
                (session.connectShare(config.shareName) as DiskShare).use { share ->
                    block(share)
                }
            }
        }
    }

    fun testConnection(config: AndroidSmbConfig): Boolean {
        return withDiskShare(config) { share ->
            share.list("")
            true
        }
    }

    fun listDirectory(config: AndroidSmbConfig, path: String): List<Map<String, Any>> {
        val normalized = normalizePath(path)
        return withDiskShare(config) { share ->
            val items = share.list(normalized)
            val result = ArrayList<Map<String, Any>>(items.size)
            for (info in items) {
                val name = info.fileName
                if (name == "." || name == ".." || name.startsWith("._")) continue
                val isDir = EnumWithValue.EnumUtils.isSet(
                    info.fileAttributes,
                    FileAttributes.FILE_ATTRIBUTE_DIRECTORY
                )
                if (!isDir && !isSupportedImage(name)) continue
                val relPath = if (normalized.isEmpty()) name else "$normalized/$name"
                result.add(
                    mapOf(
                        "name" to name,
                        "path" to relPath,
                        "isDirectory" to isDir,
                        "size" to info.endOfFile,
                        "modifiedAtMs" to info.lastWriteTime.toEpochMillis(),
                        "createdAtMs" to info.creationTime.toEpochMillis()
                    )
                )
            }
            result
        }
    }

    fun fetchThumbnail(
        config: AndroidSmbConfig,
        path: String,
        maxPixelSize: Int,
        quality: Int,
        preferExifHeader: Boolean
    ): Map<String, Any> {
        val normalized = normalizePath(path)
        return withDiskShare(config) { share ->
            if (preferExifHeader && AndroidImageProcessor.supportsHeaderSlice(normalized)) {
                val header = readRange(share, normalized, 0L, 131_072)
                val extracted = AndroidImageProcessor.extractFromHeader(header, maxPixelSize, quality)
                if (extracted != null) {
                    return@withDiskShare mapOf(
                        "bytes" to extracted.bytes,
                        "source" to "exif_header",
                        "width" to extracted.width,
                        "height" to extracted.height,
                        "bytesRead" to header.size
                    )
                }
            }

            val fullBytes = readAll(share, normalized)
            val downsampled = AndroidImageProcessor.downsampleFullData(fullBytes, maxPixelSize, quality)
                ?: throw IllegalStateException("无法解码图片生成缩略图: $normalized")
            mapOf(
                "bytes" to downsampled.bytes,
                "source" to "full_decode",
                "width" to downsampled.width,
                "height" to downsampled.height,
                "bytesRead" to fullBytes.size
            )
        }
    }

    fun fetchExif(config: AndroidSmbConfig, path: String): Map<String, Any> {
        val normalized = normalizePath(path)
        return withDiskShare(config) { share ->
            val header = readRange(share, normalized, 0L, 196_608)
            val parsed = AndroidImageProcessor.parseExif(header)
            if (parsed.isNotEmpty()) parsed else AndroidImageProcessor.parseExif(readAll(share, normalized))
        }
    }

    fun downloadToFile(
        config: AndroidSmbConfig,
        remotePath: String,
        localFilePath: String,
        taskId: String,
        onProgress: (Long, Long) -> Unit
    ) {
        cancelledTasks.remove(taskId)
        val normalized = normalizePath(remotePath)
        val destFile = File(localFilePath)
        destFile.parentFile?.mkdirs()

        withDiskShare(config) { share ->
            val totalSize = share.getFileInformation(normalized).standardInformation.endOfFile
            share.openFile(
                normalized,
                EnumSet.of(AccessMask.GENERIC_READ),
                null,
                SMB2ShareAccess.ALL,
                SMB2CreateDisposition.FILE_OPEN,
                null
            ).use { remoteFile ->
                FileOutputStream(destFile).use { out ->
                    val buffer = ByteArray(128 * 1024)
                    var offset = 0L
                    var lastReport = 0L
                    while (true) {
                        if (cancelledTasks.contains(taskId)) {
                            throw InterruptedException("下载已取消")
                        }
                        val read = remoteFile.read(buffer, offset, 0, buffer.size)
                        if (read <= 0) break
                        out.write(buffer, 0, read)
                        offset += read
                        val now = System.currentTimeMillis()
                        if (now - lastReport >= 80 || offset >= totalSize) {
                            lastReport = now
                            onProgress(offset, totalSize)
                        }
                    }
                }
            }
        }
    }

    fun cancelDownload(taskId: String) {
        cancelledTasks.add(taskId)
    }

    fun disconnectAll() {
        cancelledTasks.clear()
    }

    private fun readRange(share: DiskShare, path: String, offset: Long, maxBytes: Int): ByteArray {
        return share.openFile(
            path,
            EnumSet.of(AccessMask.GENERIC_READ),
            null,
            SMB2ShareAccess.ALL,
            SMB2CreateDisposition.FILE_OPEN,
            null
        ).use { file ->
            val out = ByteArrayOutputStream()
            val chunk = ByteArray(32 * 1024)
            var currentOffset = offset
            var remaining = maxBytes
            while (remaining > 0) {
                val toRead = minOf(chunk.size, remaining)
                val read = file.read(chunk, currentOffset, 0, toRead)
                if (read <= 0) break
                out.write(chunk, 0, read)
                currentOffset += read
                remaining -= read
            }
            out.toByteArray()
        }
    }

    private fun readAll(share: DiskShare, path: String): ByteArray {
        return share.openFile(
            path,
            EnumSet.of(AccessMask.GENERIC_READ),
            null,
            SMB2ShareAccess.ALL,
            SMB2CreateDisposition.FILE_OPEN,
            null
        ).use { file ->
            val out = ByteArrayOutputStream()
            val chunk = ByteArray(64 * 1024)
            var offset = 0L
            while (true) {
                val read = file.read(chunk, offset, 0, chunk.size)
                if (read <= 0) break
                out.write(chunk, 0, read)
                offset += read
            }
            out.toByteArray()
        }
    }

    private fun normalizePath(path: String): String {
        return path.replace('/', '\\').trim('\\', ' ')
    }

    private fun isSupportedImage(name: String): Boolean {
        val ext = name.substringAfterLast('.', "").lowercase()
        return supportedImageExts.contains(ext)
    }
}
