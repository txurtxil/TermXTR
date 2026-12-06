package com.example.linux_container

import java.net.Inet4Address
import java.net.InetAddress
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.json.JSONArray
import org.json.JSONObject

// v2.47.0 Atlas - traceroute por socket UDP + IP_RECVERR (JNI, tecnica
// canonica sin root): IP real del telefono, el kernel entrega cada ICMP
// time-exceeded con la IP del router (SO_EE_OFFENDER). PTR en paralelo.

object TracerouteEngine {

    init {
        try { System.loadLibrary("traceroute") }
        catch (t: Throwable) { AtlasLog.e("loadLibrary traceroute fallo: ${t.message}") }
    }

    private external fun nativeTrace(targetIpN: Int, sport: Int, maxHops: Int, timeoutMs: Int): String

    fun trace(targetHost: String, maxHops: Int, timeoutMs: Int): String {
        val addr = InetAddress.getByName(targetHost)
        if (addr !is Inet4Address) throw Exception("El destino no es IPv4: $targetHost")
        val b = addr.address
        val ipN = ((b[0].toInt() and 0xFF) shl 24) or ((b[1].toInt() and 0xFF) shl 16) or
                  ((b[2].toInt() and 0xFF) shl 8) or (b[3].toInt() and 0xFF)
        val sport = 40000 + (Math.random() * 20000).toInt()
        AtlasLog.i("JNI trace target=$targetHost sport=$sport hops=$maxHops")
        val raw = nativeTrace(ipN, sport, maxHops, timeoutMs)
        AtlasLog.i("JNI raw (primeros 200): ${raw.take(200)}")

        val arr0 = JSONArray(raw)
        val hopIps = mutableListOf<Pair<Int, String?>>()
        for (k in 0 until arr0.length()) {
            val o = arr0.getJSONObject(k)
            hopIps.add(o.getInt("hop") to (if (o.isNull("ip")) null else o.getString("ip")))
        }
        val ips = hopIps.mapNotNull { it.second }.distinct()
        val ptrs = ConcurrentHashMap<String, String>()
        val latch = CountDownLatch(ips.size)
        for (ip in ips) {
            val t = Thread {
                try { reversePtr(ip)?.let { ptrs[ip] = it } } catch (_: Throwable) {}
                latch.countDown()
            }
            t.isDaemon = true
            t.start()
        }
        latch.await(8, TimeUnit.SECONDS)
        val arr = JSONArray()
        for (idx in hopIps.indices) {
            val (ttl, ip) = hopIps[idx]
            val src = arr0.getJSONObject(idx)
            val o = JSONObject()
            o.put("hop", ttl)
            o.put("ip", ip)
            o.put("ms", if (src.isNull("ms")) JSONObject.NULL else src.getLong("ms"))
            o.put("ptr", if (ip == null) JSONObject.NULL else (ptrs[ip]?.let { JSONObject(it) } ?: JSONObject.NULL))
            arr.put(o)
        }
        return arr.toString()
    }

    fun myIp(): String {
        return try {
            java.net.DatagramSocket().use { d ->
                d.connect(InetAddress.getByName("1.1.1.1"), 53)
                d.localAddress.hostAddress ?: ""
            }
        } catch (_: Exception) {
            ""
        }
    }

    private fun reversePtr(ip: String): String? {
        return try {
            val parts = ip.split(".")
            if (parts.size != 4) return null
            val name = InetAddress.getByName(
                "${parts[3]}.${parts[2]}.${parts[1]}.${parts[0]}.in-addr.arpa").hostName
            if (name.endsWith(".in-addr.arpa")) null else name
        } catch (_: Exception) { null }
    }
}
