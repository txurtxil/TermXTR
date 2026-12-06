package com.example.linux_container

import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.json.JSONArray
import org.json.JSONObject

// v2.52.0 Atlas - barrido de la LAN local: que equipos hay, su PTR y
// puertos TCP comunes. Diagnostico de aislamiento de clientes del AP y
// mapa de la red propia.

object LanScanner {

    private val ports = listOf(22, 80, 445, 9100, 5000)

    fun scan(base: String): String {
        val found = ConcurrentHashMap<String, MutableList<Int>>()
        val arp = arpTable()
        val latch = CountDownLatch(254)
        val pool = Executors.newFixedThreadPool(48)
        for (h in 1..254) {
            val ip = "$base.$h"
            pool.execute {
                for (p in ports) {
                    try {
                        Socket().use { s ->
                            s.connect(InetSocketAddress(ip, p), 350)
                            found.computeIfAbsent(ip) { mutableListOf() }.add(p)
                        }
                    } catch (_: Exception) {
                    }
                }
                latch.countDown()
            }
        }
        latch.await(30, TimeUnit.SECONDS)
        pool.shutdownNow()
        val arr = JSONArray()
        for ((ip, ps) in found.toSortedMap()) {
            val o = JSONObject()
            o.put("ip", ip)
            o.put("ptr", reversePtr(ip))
            o.put("ports", JSONArray(ps.sorted()))
            val mac = arp[ip] ?: ""
            o.put("mac", mac)
            o.put("vendor", if (mac.length >= 8) (oui[mac.substring(0, 8).uppercase()] ?: "") else "")
            arr.put(o)
        }
        return arr.toString()
    }

    // Tabla ARP del kernel (puede estar vetada por SELinux -> vacio).
    private fun arpTable(): Map<String, String> {
        val map = HashMap<String, String>()
        try {
            val f = java.io.File("/proc/net/arp")
            if (f.exists()) {
                for (line in f.readLines().drop(1)) {
                    val p = line.trim().split(Regex("\\s+"))
                    if (p.size >= 4) map[p[0]] = p[3]
                }
            }
        } catch (_: Exception) {
        }
        return map
    }

    private val oui = mapOf(
        "00:50:56" to "VMware", "00:0C:29" to "VMware", "00:05:69" to "VMware",
        "52:54:00" to "QEMU/KVM", "08:00:27" to "VirtualBox", "00:15:5D" to "Hyper-V",
        "B8:27:EB" to "Raspberry Pi", "DC:A6:32" to "Raspberry Pi",
        "E4:5F:01" to "Raspberry Pi", "D8:3A:DD" to "Raspberry Pi",
        "84:F3:EB" to "Espressif", "3C:71:BF" to "Espressif", "8C:AA:B5" to "Espressif",
        "24:6F:28" to "Espressif", "A4:CF:12" to "Espressif",
        "64:09:80" to "Xiaomi", "78:02:F8" to "Xiaomi", "9C:99:A0" to "Xiaomi",
        "50:8F:4C" to "Xiaomi", "28:E3:1F" to "Xiaomi",
        "50:C7:BF" to "TP-Link", "84:16:F9" to "TP-Link", "5C:63:BF" to "TP-Link",
        "9C:A6:15" to "TP-Link",
        "20:E5:2A" to "Netgear", "A0:04:60" to "Netgear",
        "84:1B:5E" to "Netgear", "28:C6:8E" to "Netgear",
        "00:E0:4C" to "Realtek"
    )

    private fun reversePtr(ip: String): String {
        return try {
            val name = InetAddress.getByName(ip).hostName
            if (name == ip || name.endsWith(".in-addr.arpa")) "" else name
        } catch (_: Exception) {
            ""
        }
    }
}
