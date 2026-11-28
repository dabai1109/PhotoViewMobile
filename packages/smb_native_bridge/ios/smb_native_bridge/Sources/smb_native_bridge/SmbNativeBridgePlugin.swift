import Flutter
import UIKit

/// Flutter <-> iOS 原生 SMB2/3 桥接插件主入口
@objc(SmbNativeBridgePlugin)
public class SmbNativeBridgePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    private let sessionPool = SmbSessionPool()
    private let discoveryService = SmbDiscoveryService()
    private let keychainStore = KeychainStore()
    private var progressSink: FlutterEventSink?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let methodChannel = FlutterMethodChannel(
            name: "com.photoview/smb_bridge",
            binaryMessenger: registrar.messenger()
        )
        let eventChannel = FlutterEventChannel(
            name: "com.photoview/smb_progress",
            binaryMessenger: registrar.messenger()
        )

        let instance = SmbNativeBridgePlugin()
        registrar.addMethodCallDelegate(instance, channel: methodChannel)
        eventChannel.setStreamHandler(instance)
    }

    // MARK: - FlutterStreamHandler

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        self.progressSink = events
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        self.progressSink = nil
        return nil
    }

    // MARK: - FlutterMethodCall 分发

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]

        switch call.method {
        case "discoverHosts":
            let timeoutMs = (args["timeoutMs"] as? Int) ?? 2500
            Task {
                let hosts = await discoveryService.discover(timeoutMs: timeoutMs)
                await MainActor.run {
                    result(hosts.map { $0.toDictionary() })
                }
            }

        case "listShares":
            guard let config = parseConfig(args, result: result) else { return }
            Task {
                do {
                    let shares = try await sessionPool.listShares(config: config)
                    await MainActor.run { result(shares) }
                } catch {
                    await MainActor.run { result(flutterError(code: "LIST_SHARES_FAILED", error: error)) }
                }
            }

        case "testConnection":
            guard let config = parseConfig(args, result: result) else { return }
            Task {
                do {
                    let ok = try await sessionPool.testConnection(config: config)
                    await MainActor.run { result(ok) }
                } catch {
                    await sessionPool.invalidateSession(config: config)
                    await MainActor.run { result(flutterError(code: "CONNECT_FAILED", error: error)) }
                }
            }

        case "listDirectory":
            guard let config = parseConfig(args, result: result) else { return }
            let path = (args["path"] as? String) ?? ""
            Task {
                do {
                    let entries = try await sessionPool.listDirectory(config: config, path: path)
                    await MainActor.run { result(entries) }
                } catch {
                    // 连接断开自动失效并重试一次
                    await sessionPool.invalidateSession(config: config)
                    do {
                        let retried = try await sessionPool.listDirectory(config: config, path: path)
                        await MainActor.run { result(retried) }
                    } catch let retryError {
                        await MainActor.run { result(flutterError(code: "LIST_DIR_FAILED", error: retryError)) }
                    }
                }
            }

        case "fetchThumbnail":
            guard let config = parseConfig(args, result: result),
                  let path = args["path"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "缺少 path 参数", details: nil))
                return
            }
            let maxPixelSize = (args["maxPixelSize"] as? Int) ?? 420
            let quality = (args["quality"] as? Int) ?? 82
            let preferExifHeader = (args["preferExifHeader"] as? Bool) ?? true

            Task {
                do {
                    var payload = try await sessionPool.fetchThumbnail(
                        config: config,
                        path: path,
                        maxPixelSize: maxPixelSize,
                        quality: quality,
                        preferExifHeader: preferExifHeader
                    )
                    if let rawBytes = payload["bytes"] as? Data {
                        payload["bytes"] = FlutterStandardTypedData(bytes: rawBytes)
                    }
                    await MainActor.run { result(payload) }
                } catch {
                    await MainActor.run { result(flutterError(code: "THUMBNAIL_FAILED", error: error)) }
                }
            }

        case "fetchExif":
            guard let config = parseConfig(args, result: result),
                  let path = args["path"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "缺少 path 参数", details: nil))
                return
            }
            Task {
                do {
                    let exif = try await sessionPool.fetchExif(config: config, path: path)
                    await MainActor.run { result(exif) }
                } catch {
                    await MainActor.run { result(flutterError(code: "EXIF_FAILED", error: error)) }
                }
            }

        case "downloadToFile":
            guard let config = parseConfig(args, result: result),
                  let remotePath = args["remotePath"] as? String,
                  let localFilePath = args["localFilePath"] as? String,
                  let taskId = args["taskId"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "下载参数不完整", details: nil))
                return
            }
            Task {
                defer {
                    Task { await sessionPool.clearCancelFlag(taskId: taskId) }
                }
                do {
                    try await sessionPool.downloadToFile(
                        config: config,
                        remotePath: remotePath,
                        localFilePath: localFilePath,
                        taskId: taskId
                    ) { [weak self] received, total in
                        DispatchQueue.main.async {
                            self?.progressSink?([
                                "taskId": taskId,
                                "bytesReceived": received,
                                "totalBytes": total
                            ])
                        }
                    }
                    await MainActor.run { result(nil) }
                } catch {
                    await MainActor.run { result(flutterError(code: "DOWNLOAD_FAILED", error: error)) }
                }
            }

        case "cancelDownload":
            if let taskId = args["taskId"] as? String {
                Task {
                    await sessionPool.cancelDownload(taskId: taskId)
                    await MainActor.run { result(nil) }
                }
            } else {
                result(nil)
            }

        case "saveOriginalToGallery":
            guard let localFilePath = args["localFilePath"] as? String,
                  let fileName = args["fileName"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "保存相册参数不完整", details: nil))
                return
            }
            let creationTimestampMs = (args["creationTimestampMs"] as? NSNumber)?.int64Value
            Task {
                do {
                    try await PhotoLibrarySaver.saveOriginal(
                        localFilePath: localFilePath,
                        fileName: fileName,
                        creationTimestampMs: creationTimestampMs
                    )
                    await MainActor.run { result(nil) }
                } catch {
                    await MainActor.run { result(flutterError(code: "SAVE_GALLERY_FAILED", error: error)) }
                }
            }

        case "disconnectAll":
            Task {
                await sessionPool.disconnectAll()
                await MainActor.run { result(nil) }
            }

        case "writeSecret":
            guard let key = args["key"] as? String,
                  let value = args["value"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "缺少 key/value", details: nil))
                return
            }
            do {
                try keychainStore.write(key: key, value: value)
                result(nil)
            } catch {
                result(flutterError(code: "KEYCHAIN_WRITE_FAILED", error: error))
            }

        case "readSecret":
            guard let key = args["key"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "缺少 key", details: nil))
                return
            }
            do {
                let value = try keychainStore.read(key: key)
                result(value)
            } catch {
                result(flutterError(code: "KEYCHAIN_READ_FAILED", error: error))
            }

        case "deleteSecret":
            guard let key = args["key"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "缺少 key", details: nil))
                return
            }
            do {
                try keychainStore.delete(key: key)
                result(nil)
            } catch {
                result(flutterError(code: "KEYCHAIN_DELETE_FAILED", error: error))
            }

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func parseConfig(_ args: [String: Any], result: @escaping FlutterResult) -> SmbConnectionConfig? {
        guard let raw = args["config"] as? [String: Any],
              let config = SmbConnectionConfig(dictionary: raw) else {
            result(FlutterError(code: "INVALID_CONFIG", message: "SMB 连接配置无效", details: nil))
            return nil
        }
        return config
    }

    private func flutterError(code: String, error: Error) -> FlutterError {
        FlutterError(code: code, message: error.localizedDescription, details: nil)
    }
}
