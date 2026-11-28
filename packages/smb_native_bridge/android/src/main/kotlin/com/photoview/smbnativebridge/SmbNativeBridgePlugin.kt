package com.photoview.smbnativebridge

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.io.File
import java.util.UUID

/**
 * Flutter <-> Android 原生 SMB2/3 桥接插件入口
 */
class SmbNativeBridgePlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var appContext: Context
    private lateinit var credentialStore: KeystoreCredentialStore
    private val sessionManager = SmbSessionManager()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var progressSink: EventChannel.EventSink? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        credentialStore = KeystoreCredentialStore(appContext)
        methodChannel = MethodChannel(binding.binaryMessenger, "com.photoview/smb_bridge")
        methodChannel.setMethodCallHandler(this)
        eventChannel = EventChannel(binding.binaryMessenger, "com.photoview/smb_progress")
        eventChannel.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        sessionManager.disconnectAll()
        scope.cancel()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        progressSink = events
    }

    override fun onCancel(arguments: Any?) {
        progressSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "discoverHosts" -> {
                val timeoutMs = call.argument<Int>("timeoutMs") ?: 2400
                scope.launch {
                    val hosts = SmbDiscoveryService.discover(timeoutMs)
                    mainHandler.post { result.success(hosts) }
                }
            }

            "listShares" -> {
                // smbj 基础库不含 MSRPC 共享列举，返回空列表由 UI 引导用户输入共享名
                result.success(emptyList<Map<String, Any>>())
            }

            "testConnection" -> {
                val config = parseConfig(call, result) ?: return
                scope.launch {
                    runCatching { sessionManager.testConnection(config) }
                        .onSuccess { ok -> mainHandler.post { result.success(ok) } }
                        .onFailure { err -> mainHandler.post { result.error("CONNECT_FAILED", err.message, null) } }
                }
            }

            "listDirectory" -> {
                val config = parseConfig(call, result) ?: return
                val path = call.argument<String>("path").orEmpty()
                scope.launch {
                    runCatching { sessionManager.listDirectory(config, path) }
                        .onSuccess { list -> mainHandler.post { result.success(list) } }
                        .onFailure { err -> mainHandler.post { result.error("LIST_DIR_FAILED", err.message, null) } }
                }
            }

            "fetchThumbnail" -> {
                val config = parseConfig(call, result) ?: return
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "缺少 path 参数", null)
                    return
                }
                val maxPixelSize = call.argument<Int>("maxPixelSize") ?: 420
                val quality = call.argument<Int>("quality") ?: 82
                val preferExifHeader = call.argument<Boolean>("preferExifHeader") ?: true
                scope.launch {
                    runCatching {
                        sessionManager.fetchThumbnail(config, path, maxPixelSize, quality, preferExifHeader)
                    }
                        .onSuccess { data -> mainHandler.post { result.success(data) } }
                        .onFailure { err -> mainHandler.post { result.error("THUMBNAIL_FAILED", err.message, null) } }
                }
            }

            "fetchExif" -> {
                val config = parseConfig(call, result) ?: return
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "缺少 path 参数", null)
                    return
                }
                scope.launch {
                    runCatching { sessionManager.fetchExif(config, path) }
                        .onSuccess { data -> mainHandler.post { result.success(data) } }
                        .onFailure { err -> mainHandler.post { result.error("EXIF_FAILED", err.message, null) } }
                }
            }

            "readFileBytes" -> {
                val config = parseConfig(call, result) ?: return
                val remotePath = call.argument<String>("remotePath")
                val taskId = call.argument<String>("taskId")
                if (remotePath.isNullOrEmpty() || taskId.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "读取原图参数不完整", null)
                    return
                }
                scope.launch {
                    runCatching {
                        sessionManager.readFileBytes(config, remotePath, taskId) { received, total ->
                            mainHandler.post {
                                progressSink?.success(
                                    mapOf(
                                        "taskId" to taskId,
                                        "bytesReceived" to received,
                                        "totalBytes" to total
                                    )
                                )
                            }
                        }
                    }
                        .onSuccess { bytes -> mainHandler.post { result.success(bytes) } }
                        .onFailure { err -> mainHandler.post { result.error("READ_BYTES_FAILED", err.message, null) } }
                }
            }

            "downloadToFile" -> {
                val config = parseConfig(call, result) ?: return
                val remotePath = call.argument<String>("remotePath")
                val localFilePath = call.argument<String>("localFilePath")
                val taskId = call.argument<String>("taskId")
                if (remotePath.isNullOrEmpty() || localFilePath.isNullOrEmpty() || taskId.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "下载参数不完整", null)
                    return
                }
                scope.launch {
                    runCatching {
                        sessionManager.downloadToFile(config, remotePath, localFilePath, taskId) { received, total ->
                            mainHandler.post {
                                progressSink?.success(
                                    mapOf(
                                        "taskId" to taskId,
                                        "bytesReceived" to received,
                                        "totalBytes" to total
                                    )
                                )
                            }
                        }
                    }
                        .onSuccess { mainHandler.post { result.success(null) } }
                        .onFailure { err -> mainHandler.post { result.error("DOWNLOAD_FAILED", err.message, null) } }
                }
            }

            "cancelDownload" -> {
                call.argument<String>("taskId")?.let { sessionManager.cancelDownload(it) }
                result.success(null)
            }

            "saveOriginalToGallery" -> {
                val localFilePath = call.argument<String>("localFilePath")
                val fileName = call.argument<String>("fileName")
                val creationTs = call.argument<Number>("creationTimestampMs")?.toLong()
                if (localFilePath.isNullOrEmpty() || fileName.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "保存相册参数不完整", null)
                    return
                }
                scope.launch {
                    runCatching {
                        MediaStoreSaver.saveOriginal(appContext, localFilePath, fileName, creationTs)
                    }
                        .onSuccess { mainHandler.post { result.success(null) } }
                        .onFailure { err -> mainHandler.post { result.error("SAVE_GALLERY_FAILED", err.message, null) } }
                }
            }

            "saveOriginalBytesToGallery" -> {
                val bytes = call.argument<ByteArray>("bytes")
                val fileName = call.argument<String>("fileName")
                val creationTs = call.argument<Number>("creationTimestampMs")?.toLong()
                if (bytes == null || bytes.isEmpty() || fileName.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "保存相册字节参数不完整", null)
                    return
                }
                scope.launch {
                    runCatching {
                        MediaStoreSaver.saveOriginalBytes(appContext, bytes, fileName, creationTs)
                    }
                        .onSuccess { mainHandler.post { result.success(null) } }
                        .onFailure { err -> mainHandler.post { result.error("SAVE_GALLERY_FAILED", err.message, null) } }
                }
            }

            "saveRemoteOriginalToGallery" -> {
                val config = parseConfig(call, result) ?: return
                val remotePath = call.argument<String>("remotePath")
                val fileName = call.argument<String>("fileName")
                val taskId = call.argument<String>("taskId")
                val creationTs = call.argument<Number>("creationTimestampMs")?.toLong()
                if (remotePath.isNullOrEmpty() || fileName.isNullOrEmpty() || taskId.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "远程保存相册参数不完整", null)
                    return
                }
                scope.launch {
                    val tempFile = File(appContext.cacheDir, "pv_save_${UUID.randomUUID()}_${File(fileName).name}")
                    try {
                        sessionManager.downloadToFile(config, remotePath, tempFile.absolutePath, taskId) { received, total ->
                            mainHandler.post {
                                progressSink?.success(
                                    mapOf(
                                        "taskId" to taskId,
                                        "bytesReceived" to received,
                                        "totalBytes" to total
                                    )
                                )
                            }
                        }
                        MediaStoreSaver.saveOriginal(appContext, tempFile.absolutePath, fileName, creationTs)
                        mainHandler.post { result.success(null) }
                    } catch (err: Exception) {
                        mainHandler.post { result.error("SAVE_GALLERY_FAILED", err.message, null) }
                    } finally {
                        // 无论成功、失败或取消，强制立即删除瞬时文件，确保零磁盘残留
                        runCatching { tempFile.delete() }
                    }
                }
            }

            "disconnectAll" -> {
                scope.launch {
                    sessionManager.disconnectAll()
                    mainHandler.post { result.success(null) }
                }
            }

            "writeSecret" -> {
                val key = call.argument<String>("key")
                val value = call.argument<String>("value")
                if (key == null || value == null) {
                    result.error("INVALID_ARGS", "缺少 key/value", null)
                } else {
                    credentialStore.write(key, value)
                    result.success(null)
                }
            }

            "readSecret" -> {
                val key = call.argument<String>("key")
                if (key == null) {
                    result.error("INVALID_ARGS", "缺少 key", null)
                } else {
                    result.success(credentialStore.read(key))
                }
            }

            "deleteSecret" -> {
                val key = call.argument<String>("key")
                if (key == null) {
                    result.error("INVALID_ARGS", "缺少 key", null)
                } else {
                    credentialStore.delete(key)
                    result.success(null)
                }
            }

            else -> result.notImplemented()
        }
    }

    private fun parseConfig(call: MethodCall, result: MethodChannel.Result): AndroidSmbConfig? {
        val raw = call.argument<Map<*, *>>("config")
        if (raw == null) {
            result.error("INVALID_CONFIG", "SMB 连接配置缺失", null)
            return null
        }
        return AndroidSmbConfig.fromMap(raw)
    }
}
