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
            arr.put(o)
        }
        return arr.toString()
    }

    private fun reversePtr(ip: String): String {
        return try {
            val name = InetAddress.getByName(ip).hostName
            if (name == ip || name.endsWith(".in-addr.arpa")) "" else name
        } catch (_: Exception) {
            ""
        }
    }
}
