import Foundation
import Network
import Darwin

/// 局域网 SMB 主机双引擎发现服务：
/// 1) Bonjour (_smb._tcp) 发现 macOS / NAS / 开启 mDNS 的主机
/// 2) 本机 Wi-Fi 同网段 TCP 445 端口并发快速探测（精准发现默认未广播 mDNS 的 Windows 10/11 共享主机）
final class SmbDiscoveryService {
    struct DiscoveredHost: Sendable {
        let host: String
        let displayName: String
        let port: Int
        let source: String

        func toDictionary() -> [String: Any] {
            [
                "host": host,
                "displayName": displayName,
                "port": port,
                "source": source
            ]
        }
    }

    func discover(timeoutMs: Int) async -> [DiscoveredHost] {
        let clampedMs = max(1000, min(6000, timeoutMs))

        async let bonjourHosts = discoverViaBonjour(timeoutMs: clampedMs)
        async let lanScanHosts = discoverViaSubnetPort445(timeoutMs: clampedMs)

        let combined = await bonjourHosts + lanScanHosts

        // 按 host 去重，优先保留名称信息更丰富的 Bonjour 结果
        var dedup: [String: DiscoveredHost] = [:]
        for item in combined {
            let key = item.host.lowercased()
            if let existing = dedup[key] {
                if existing.displayName == existing.host && item.displayName != item.host {
                    dedup[key] = item
                }
            } else {
                dedup[key] = item
            }
        }

        return dedup.values.sorted { lhs, rhs in
            lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    // MARK: - 引擎 1：Bonjour _smb._tcp

    private final class BonjourCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(name: String, endpoint: NWEndpoint)] = []
        private var finished = false

        func add(name: String, endpoint: NWEndpoint) {
            lock.lock()
            defer { lock.unlock() }
            if !entries.contains(where: { $0.name == name }) {
                entries.append((name: name, endpoint: endpoint))
            }
        }

        func finishAndSnapshot() -> [(name: String, endpoint: NWEndpoint)]? {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return nil }
            finished = true
            return entries
        }
    }

    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false

        func tryAcquire() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if fired { return false }
            fired = true
            return true
        }
    }

    private func discoverViaBonjour(timeoutMs: Int) async -> [DiscoveredHost] {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.photoview.smb.bonjour")
            let descriptor = NWBrowser.Descriptor.bonjour(type: "_smb._tcp", domain: "local.")
            let parameters = NWParameters()
            parameters.includePeerToPeer = true
            let browser = NWBrowser(for: descriptor, using: parameters)
            let collector = BonjourCollector()

            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    if case let .service(name, _, _, _) = result.endpoint {
                        collector.add(name: name, endpoint: result.endpoint)
                    }
                }
            }

            browser.start(queue: queue)

            queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) {
                guard let snapshot = collector.finishAndSnapshot() else { return }
                browser.cancel()

                Task {
                    var resolved: [DiscoveredHost] = []
                    for item in snapshot {
                        if let ip = await self.resolveEndpointIPv4(endpoint: item.endpoint) {
                            resolved.append(
                                DiscoveredHost(
                                    host: ip,
                                    displayName: item.name,
                                    port: 445,
                                    source: "bonjour"
                                )
                            )
                        } else {
                            let hostName = item.name.hasSuffix(".local") ? item.name : "\(item.name).local"
                            resolved.append(
                                DiscoveredHost(
                                    host: hostName,
                                    displayName: item.name,
                                    port: 445,
                                    source: "bonjour"
                                )
                            )
                        }
                    }
                    continuation.resume(returning: resolved)
                }
            }
        }
    }

    private func resolveEndpointIPv4(endpoint: NWEndpoint) async -> String? {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.photoview.smb.resolve")
            let conn = NWConnection(to: endpoint, using: .tcp)
            let once = OnceFlag()

            let finish: @Sendable (String?) -> Void = { value in
                guard once.tryAcquire() else { return }
                conn.cancel()
                continuation.resume(returning: value)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let remote = conn.currentPath?.remoteEndpoint,
                       case let .hostPort(host, _) = remote {
                        let raw = "\(host)".components(separatedBy: "%").first ?? "\(host)"
                        finish(raw)
                    } else {
                        finish(nil)
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }

            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .milliseconds(600)) {
                finish(nil)
            }
        }
    }

    // MARK: - 引擎 2：同网段 TCP 445 并发探测（专攻 Windows 共享文件夹）

    private func discoverViaSubnetPort445(timeoutMs: Int) async -> [DiscoveredHost] {
        guard let (localIP, prefix) = detectWifiIPv4Subnet() else {
            return []
        }

        let candidates = (1...254)
            .map { "\(prefix).\($0)" }
            .filter { $0 != localIP }

        let probeTimeoutMs = min(450, max(200, timeoutMs / 4))
        let maxConcurrency = 48
        var discovered: [DiscoveredHost] = []

        await withTaskGroup(of: DiscoveredHost?.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < candidates.count else { return }
                let ip = candidates[nextIndex]
                nextIndex += 1
                group.addTask {
                    let reachable = Self.probeTcpPort(host: ip, port: 445, timeoutMs: probeTimeoutMs)
                    guard reachable else { return nil }
                    let hostName = Self.reverseLookupHostname(ip: ip) ?? ip
                    return DiscoveredHost(
                        host: ip,
                        displayName: hostName,
                        port: 445,
                        source: "lan_scan"
                    )
                }
            }

            for _ in 0..<min(maxConcurrency, candidates.count) {
                enqueueNext()
            }

            for await result in group {
                if let host = result {
                    discovered.append(host)
                }
                enqueueNext()
            }
        }

        return discovered
    }

    /// 获取本机 Wi-Fi (en0) 的 IPv4 地址及前 3 段前缀
    private func detectWifiIPv4Subnet() -> (localIP: String, prefix: String)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return nil
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let result = getnameinfo(
                        interface.ifa_addr,
                        socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    if result == 0 {
                        let ip = String(cString: hostname)
                        let parts = ip.split(separator: ".")
                        if parts.count == 4 {
                            return (ip, "\(parts[0]).\(parts[1]).\(parts[2])")
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return nil
    }

    /// 轻量非阻塞 TCP 445 端口探测
    private static func probeTcpPort(host: String, port: UInt16, timeoutMs: Int) -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }

        let flags = fcntl(sock, F_GETFL, 0)
        _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            return false
        }

        let connectResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connectResult == 0 {
            return true
        }
        guard errno == EINPROGRESS else {
            return false
        }

        var pollFd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
        let pollRes = poll(&pollFd, 1, Int32(timeoutMs))
        guard pollRes > 0, (pollFd.revents & Int16(POLLOUT)) != 0 else {
            return false
        }

        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(sock, SOL_SOCKET, SO_ERROR, &soError, &len)
        return soError == 0
    }

    private static func reverseLookupHostname(ip: String) -> String? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }

        var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo(
                    $0,
                    socklen_t(MemoryLayout<sockaddr_in>.size),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NAMEREQD
                )
            }
        }
        guard res == 0 else { return nil }
        let raw = String(cString: hostBuffer)
        return raw.hasSuffix(".local") ? String(raw.dropLast(6)) : raw
    }
}
