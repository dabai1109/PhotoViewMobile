package com.photoview.smbnativebridge

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket

/**
 * Android 局域网同网段 445 端口并发探测发现 Windows SMB 主机
 */
object SmbDiscoveryService {
    suspend fun discover(timeoutMs: Int): List<Map<String, Any>> = coroutineScope {
        val (localIp, prefix) = detectLanIpv4Subnet() ?: return@coroutineScope emptyList()
        val probeTimeout = (timeoutMs / 4).coerceIn(200, 450)
        val semaphore = Semaphore(48)

        val tasks = (1..254)
            .map { "$prefix.$it" }
            .filter { it != localIp }
            .map { ip ->
                async(Dispatchers.IO) {
                    semaphore.withPermit {
                        if (probePort445(ip, probeTimeout)) {
                            val name = runCatching {
                                val addr = InetAddress.getByName(ip)
                                val canonical = addr.canonicalHostName
                                if (canonical.isNotBlank() && canonical != ip) canonical else ip
                            }.getOrDefault(ip)
                            mapOf(
                                "host" to ip,
                                "displayName" to name,
                                "port" to 445,
                                "source" to "lan_scan"
                            )
                        } else {
                            null
                        }
                    }
                }
            }

        tasks.awaitAll().filterNotNull().sortedBy { (it["displayName"] as String).lowercase() }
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
