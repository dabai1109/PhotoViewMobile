package com.photoview.smbnativebridge

import com.hierynomus.msdtyp.AccessMask
import com.hierynomus.msfscc.FileAttributes
import com.hierynomus.mssmb2.SMB2CreateDisposition
import com.hierynomus.mssmb2.SMB2ShareAccess
import com.hierynomus.protocol.commons.EnumWithValue
import com.hierynomus.smbj.SMBClient
import com.hierynomus.smbj.SmbConfig
import com.hierynomus.smbj.auth.AuthenticationContext
import com.hierynomus.smbj.connection.Connection
import com.hierynomus.smbj.session.Session
import com.hierynomus.smbj.share.DiskShare
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.EnumSet
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

data class AndroidSmbConfig(
    val host: String,
    val port: Int,
    val shareName: String,
    val username: String,
    val password: String,
    val domain: String,
    val isGuest: Boolean
) {
    val poolKey: String
        get() = "${host.lowercase()}:$port|$domain|$username|${shareName.lowercase()}"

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
 * 基于 smbj 0.15.0 的多通道长连接复用 SMB2/3 客户端：
 * - 分离「浏览/缩略图通道」(2 路长连接复用) 与「原图高优专属通道」(独立长连接)，消除每次请求重复 TCP+NTLM 握手开销
 * - 512KB 流式大缓冲直读原图内存，兼顾极速打开与零落盘
 * - 连接异常自动失效并重连重试 1 次
 */
class SmbSessionManager {
    private class PooledChannel(
        val connection: Connection,
        val session: Session,
        val share: DiskShare,
        @Volatile var lastUsedMs: Long = System.currentTimeMillis()
    ) {
        val lock = Any()

        fun closeQuietly() {
            runCatching { share.close() }
            runCatching { session.close() }
            runCatching { connection.close() }
        }
    }

    private val pool = ConcurrentHashMap<String, PooledChannel>()
    private val poolCreationLock = Any()
    private val thumbSlotCounter = AtomicInteger(0)
    private val cancelledTasks = ConcurrentHashMap.newKeySet<String>()
    private val supportedImageExts = setOf("jpg", "jpeg", "png", "heic", "heif", "webp", "gif")
    private val maxIdleMs = 90_000L

    private val client: SMBClient by lazy {
        val smbConfig = SmbConfig.builder()
            .withTimeout(12, TimeUnit.SECONDS)
            .withSoTimeout(15, TimeUnit.SECONDS)
            .withBufferSize(1024 * 1024)
            .build()
        SMBClient(smbConfig)
    }

    private fun acquireChannel(config: AndroidSmbConfig, channel: String): PooledChannel {
        require(config.host.isNotEmpty()) { "SMB 主机地址不能为空" }
        require(config.shareName.isNotEmpty()) { "共享文件夹名称不能为空" }

        val now = System.currentTimeMillis()
        val key = "${config.poolKey}#$channel"

        val existing = pool[key]
        if (existing != null && existing.connection.isConnected && (now - existing.lastUsedMs) < maxIdleMs) {
            existing.lastUsedMs = now
            return existing
        }

        synchronized(poolCreationLock) {
            val rechecked = pool[key]
            if (rechecked != null && rechecked.connection.isConnected && (now - rechecked.lastUsedMs) < maxIdleMs) {
                rechecked.lastUsedMs = now
                return rechecked
            }
            pool.remove(key)?.closeQuietly()

            val auth = if (config.isGuest || config.username.isEmpty()) {
                AuthenticationContext.guest()
            } else {
                AuthenticationContext(config.username, config.password.toCharArray(), config.domain)
            }
            val connection = client.connect(config.host, config.port)
            try {
                val session = connection.authenticate(auth)
                val share = session.connectShare(config.shareName) as DiskShare
                val created = PooledChannel(connection, session, share, now)
                pool[key] = created
                return created
            } catch (e: Exception) {
                runCatching { connection.close() }
                throw e
            }
        }
    }

    private fun invalidateChannel(config: AndroidSmbConfig, channel: String) {
        val key = "${config.poolKey}#$channel"
        pool.remove(key)?.closeQuietly()
    }

    private fun <T> withPooledShare(
        config: AndroidSmbConfig,
        channel: String,
        allowRetry: Boolean = true,
        block: (DiskShare) -> T
    ): T {
        val pooled = acquireChannel(config, channel)
        return try {
            synchronized(pooled.lock) {
                pooled.lastUsedMs = System.currentTimeMillis()
                block(pooled.share)
            }
        } catch (e: Exception) {
            if (e is InterruptedException || !allowRetry) {
                if (e !is InterruptedException) {
                    invalidateChannel(config, channel)
                }
                throw e
            }
            invalidateChannel(config, channel)
            val fresh = acquireChannel(config, channel)
            synchronized(fresh.lock) {
                fresh.lastUsedMs = System.currentTimeMillis()
                block(fresh.share)
            }
        }
    }

    fun testConnection(config: AndroidSmbConfig): Boolean {
        return withPooledShare(config, channel = "browse_0", allowRetry = false) { share ->
            share.list("")
            true
        }
    }

    fun listDirectory(config: AndroidSmbConfig, path: String): List<Map<String, Any>> {
        val normalized = normalizePath(path)
        return withPooledShare(config, channel = "browse_0") { share ->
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
        val slot = (thumbSlotCounter.getAndIncrement() and 0x7FFFFFFF) % 2
        return withPooledShare(config, channel = "thumb_$slot") { share ->
            if (preferExifHeader && AndroidImageProcessor.supportsHeaderSlice(normalized)) {
                val header = readRange(share, normalized, 0L, 196_608)
                val extracted = AndroidImageProcessor.extractFromHeader(header, maxPixelSize, quality)
                if (extracted != null) {
                    return@withPooledShare mapOf(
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
        return withPooledShare(config, channel = "browse_0") { share ->
            val header = readRange(share, normalized, 0L, 196_608)
            val parsed = AndroidImageProcessor.parseExif(header)
            if (parsed.isNotEmpty()) parsed else AndroidImageProcessor.parseExif(readAll(share, normalized))
        }
    }

    /**
     * 零落盘极速流式读取原图字节至内存（专属 original 通道 + 512KB 大缓冲）
     */
    fun readFileBytes(
        config: AndroidSmbConfig,
        remotePath: String,
        taskId: String,
        onProgress: (Long, Long) -> Unit
    ): ByteArray {
        cancelledTasks.remove(taskId)
        val normalized = normalizePath(remotePath)

        return try {
            withPooledShare(config, channel = "original") { share ->
                val totalSize = share.getFileInformation(normalized).standardInformation.endOfFile
                val initialCapacity = if (totalSize in 1..(64L * 1024 * 1024)) totalSize.toInt() else 512 * 1024
                val out = ByteArrayOutputStream(initialCapacity)
                share.openFile(
                    normalized,
                    EnumSet.of(AccessMask.GENERIC_READ),
                    null,
                    SMB2ShareAccess.ALL,
                    SMB2CreateDisposition.FILE_OPEN,
                    null
                ).use { remoteFile ->
                    val buffer = ByteArray(512 * 1024)
                    var offset = 0L
                    var lastReport = 0L
                    while (true) {
                        if (cancelledTasks.contains(taskId)) {
                            throw InterruptedException("加载已取消")
                        }
                        val read = remoteFile.read(buffer, offset, 0, buffer.size)
                        if (read <= 0) break
                        out.write(buffer, 0, read)
                        offset += read
                        val now = System.currentTimeMillis()
                        if (now - lastReport >= 80 || (totalSize > 0 && offset >= totalSize)) {
                            lastReport = now
                            onProgress(offset, totalSize)
                        }
                    }
                }
                out.toByteArray()
            }
        } finally {
            cancelledTasks.remove(taskId)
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

        try {
            withPooledShare(config, channel = "original") { share ->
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
                        val buffer = ByteArray(512 * 1024)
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
                            if (now - lastReport >= 80 || (totalSize > 0 && offset >= totalSize)) {
                                lastReport = now
                                onProgress(offset, totalSize)
                            }
                        }
                    }
                }
            }
        } finally {
            cancelledTasks.remove(taskId)
        }
    }

    fun cancelDownload(taskId: String) {
        cancelledTasks.add(taskId)
    }

    fun disconnectAll() {
        cancelledTasks.clear()
        val entries = pool.values.toList()
        pool.clear()
        entries.forEach { it.closeQuietly() }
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
            val out = ByteArrayOutputStream(minOf(maxBytes, 256 * 1024))
            val chunk = ByteArray(64 * 1024)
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
            val out = ByteArrayOutputStream(256 * 1024)
            val chunk = ByteArray(256 * 1024)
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
