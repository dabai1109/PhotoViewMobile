import Foundation
import Network
import Darwin

/// 局域网 SMB 主机双引擎发现服务：
/// 1) Bonjour (_smb._tcp) 发现 macOS / NAS / 开启 mDNS 的主机
/// 2) 独立后台 GCD 线程 + POSIX poll() 多路复用扫描同网段 TCP 445 端口
///    - 绝不在 Swift Concurrency 协作线程池里执行同步阻塞调用，彻底根治线程池饥饿与二次启动 30 秒假死
///    - 绝不执行同步阻塞的反向 DNS (getnameinfo NI_NAMEREQD)，避免无 PTR 记录时单主机卡死 5~15 秒
final class SmbDiscoveryService: Sendable {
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
        let clampedMs = max(1000, min(4000, timeoutMs))

        async let bonjourHosts = discoverViaBonjour(timeoutMs: min(clampedMs, 2200))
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
            let queue = DispatchQueue(label: "com.photoview.smb.bonjour", qos: .utility)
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
            let queue = DispatchQueue(label: "com.photoview.smb.resolve", qos: .utility)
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
            queue.asyncAfter(deadline: .now() + .milliseconds(450)) {
                finish(nil)
            }
        }
    }

    // MARK: - 引擎 2：独立后台线程 POSIX poll() 批量多路复用探测同网段 445 端口

    private func discoverViaSubnetPort445(timeoutMs: Int) async -> [DiscoveredHost] {
        guard let (localIP, prefix) = detectWifiIPv4Subnet() else {
            return []
        }

        let candidates = (1...254)
            .map { "\(prefix).\($0)" }
            .filter { $0 != localIP }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let reachableIPs = Self.probeSubnetBatch(
                    ips: candidates,
                    port: 445,
                    totalTimeoutMs: timeoutMs
                )
                let hosts = reachableIPs.map { ip in
                    DiscoveredHost(
                        host: ip,
                        displayName: ip,
                        port: 445,
                        source: "lan_scan"
                    )
                }
                continuation.resume(returning: hosts)
            }
        }
    }

    /// 单线程 POSIX poll() 批量非阻塞探测（每批 64 个 socket，总耗时严格控制在 1.2s 内，绝不阻塞协作线程池）
    private static func probeSubnetBatch(
        ips: [String],
        port: UInt16,
        totalTimeoutMs: Int
    ) -> [String] {
        var reachable: [String] = []
        let batchSize = 64
        let perBatchTimeoutMs = 300
        let deadline = CFAbsoluteTimeGetCurrent() + Double(totalTimeoutMs) / 1000.0

        var startIdx = 0
        while startIdx < ips.count {
            let remainingMs = Int((deadline - CFAbsoluteTimeGetCurrent()) * 1000.0)
            if remainingMs <= 30 {
                break
            }

            let endIdx = min(startIdx + batchSize, ips.count)
            let batch = Array(ips[startIdx..<endIdx])
            startIdx = endIdx

            var pendingFds: [pollfd] = []
            var pendingIps: [String] = []
            pendingFds.reserveCapacity(batch.count)
            pendingIps.reserveCapacity(batch.count)

            for ip in batch {
                let sock = socket(AF_INET, SOCK_STREAM, 0)
                if sock < 0 { continue }

                var noSigPipe: Int32 = 1
                setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

                let flags = fcntl(sock, F_GETFL, 0)
                _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)

                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else {
                    close(sock)
                    continue
                }

                let res = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if res == 0 {
                    reachable.append(ip)
                    close(sock)
                } else if errno == EINPROGRESS {
                    pendingFds.append(pollfd(fd: sock, events: Int16(POLLOUT), revents: 0))
                    pendingIps.append(ip)
                } else {
                    close(sock)
                }
            }

            defer {
                for item in pendingFds where item.fd >= 0 {
                    close(item.fd)
                }
            }

            if pendingFds.isEmpty { continue }

            let batchDeadline = min(
                deadline,
                CFAbsoluteTimeGetCurrent() + Double(min(perBatchTimeoutMs, remainingMs)) / 1000.0
            )
            var activeCount = pendingFds.count

            while activeCount > 0 {
                let waitMs = Int32((batchDeadline - CFAbsoluteTimeGetCurrent()) * 1000.0)
                if waitMs <= 0 { break }

                let ready = pendingFds.withUnsafeMutableBufferPointer { buf in
                    poll(buf.baseAddress, nfds_t(buf.count), waitMs)
                }
                if ready <= 0 { break }

                for i in 0..<pendingFds.count {
                    let fd = pendingFds[i].fd
                    if fd < 0 { continue }
                    let revents = pendingFds[i].revents
                    if revents == 0 { continue }

                    if (revents & Int16(POLLOUT)) != 0 {
                        var soError: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 && soError == 0 {
                            reachable.append(pendingIps[i])
                        }
                    }
                    close(fd)
                    pendingFds[i].fd = -1
                    pendingFds[i].events = 0
                    pendingFds[i].revents = 0
                    activeCount -= 1
                }
            }
        }

        return reachable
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
}
