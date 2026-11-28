package com.photoview.smbnativebridge

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withTimeoutOrNull
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Android 局域网同网段 445 端口并发探测发现 Windows SMB 主机
 * - 严格总超时上限，避免扫描长时间挂起
 * - 不执行阻塞式反向 DNS (canonicalHostName)，避免家庭路由器无 PTR 记录时单主机卡顿 5~10 秒
 */
object SmbDiscoveryService {
    suspend fun discover(timeoutMs: Int): List<Map<String, Any>> {
        val clampedMs = timeoutMs.coerceIn(1000, 4000)
        val (localIp, prefix) = detectLanIpv4Subnet() ?: return emptyList()
        val probeTimeout = 280
        val semaphore = Semaphore(64)
        val found = CopyOnWriteArrayList<Map<String, Any>>()

        withTimeoutOrNull(clampedMs.toLong()) {
            coroutineScope {
                val tasks = (1..254)
                    .map { "$prefix.$it" }
                    .filter { it != localIp }
                    .map { ip ->
                        async(Dispatchers.IO) {
                            semaphore.withPermit {
                                if (probePort445(ip, probeTimeout)) {
                                    found.add(
                                        mapOf(
                                            "host" to ip,
                                            "displayName" to ip,
                                            "port" to 445,
                                            "source" to "lan_scan"
                                        )
                                    )
                                }
                            }
                        }
                    }
                tasks.awaitAll()
            }
        }

        return found.sortedBy { (it["displayName"] as String).lowercase() }
    }

    private fun detectLanIpv4Subnet(): Pair<String, String>? {
        val interfaces = NetworkInterface.getNetworkInterfaces() ?: return null
        for (intf in interfaces) {
            if (!intf.isUp || intf.isLoopback) continue
            for (addr in intf.inetAddresses) {
                if (addr is Inet4Address && !addr.isLoopbackAddress) {
                    val ip = addr.hostAddress ?: continue
                    val parts = ip.split('.')
                    if (parts.size == 4) {
                        return ip to "${parts[0]}.${parts[1]}.${parts[2]}"
                    }
                }
            }
        }
        return null
    }

    private fun probePort445(ip: String, timeoutMs: Int): Boolean {
        return try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress(ip, 445), timeoutMs)
                true
            }
        } catch (_: Exception) {
            false
        }
    }
}
