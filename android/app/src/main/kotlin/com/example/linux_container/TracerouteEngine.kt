package com.example.linux_container

import android.os.ParcelFileDescriptor
import android.system.Os
import java.net.InetAddress
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import org.json.JSONArray
import org.json.JSONObject

// v2.45.3 Atlas - engine con logging por fase (tag XTRATLAS).

object TracerouteEngine {

    private const val TAG = "XTRATLAS"

    private data class Reply(val dport: Int, val srcIp: String, val type: Int, val code: Int)

    fun trace(tun: ParcelFileDescriptor, tunIp: String, target: String,
              maxHops: Int, timeoutMs: Int): String {
        val fd = tun.fileDescriptor
        val sport = 40000 + (Math.random() * 20000).toInt()
        AtlasLog.i("engine start target=$target sport=$sport hops=$maxHops")
        val queue = LinkedBlockingQueue<Reply>()
        val reader = Thread {
            val buf = ByteArray(2048)
            var nRead = 0
            while (true) {
                val n: Int = try {
                    Os.read(fd, buf, 0, buf.size)
                } catch (e: android.system.ErrnoException) {
                    // fd no bloqueante: EAGAIN = sin datos todavia; SEGUIR leyendo.
                    if (e.errno == android.system.OsConstants.EAGAIN) {
                        try { Thread.sleep(1) } catch (_: InterruptedException) {}
                        continue
                    }
                    break
                } catch (_: Throwable) { break }
                if (n < 0) break
                if (n == 0) {
                    try { Thread.sleep(1) } catch (_: InterruptedException) {}
                    continue
                }
                nRead++
                // Algunos TUN entregan PI de 4 bytes (flags+proto) delante.
                var off = 0
                if ((buf[0].toInt() and 0xF0) != 0x40) {
                    if (n >= 24 && (buf[4].toInt() and 0xF0) == 0x40) {
                        off = 4
                    } else {
                        AtlasLog.i("pkt descartado (no IPv4) n=$n head=" +
                            (0 until minOf(n, 16)).joinToString(" ") { "%02x".format(buf[it].toInt() and 0xFF) })
                        continue
                    }
                }
                val ihl = (buf[off].toInt() and 0x0F) * 4
                if (n < off + ihl + 8 || (buf[off + 9].toInt() and 0xFF) != 1) {
                    AtlasLog.i("pkt descartado (proto=" + (if (n > off + 9) (buf[off + 9].toInt() and 0xFF) else -1) +
                        " ihl=$ihl off=$off n=$n) src=%d.%d.%d.%d".format(
                        buf[off + 12].toInt() and 0xFF, buf[off + 13].toInt() and 0xFF,
                        buf[off + 14].toInt() and 0xFF, buf[off + 15].toInt() and 0xFF))
                    continue
                }
                val type = buf[off + ihl].toInt()
                val code = buf[off + ihl + 1].toInt()
                val srcIp = "%d.%d.%d.%d".format(
                    buf[off + 12].toInt() and 0xFF, buf[off + 13].toInt() and 0xFF,
                    buf[off + 14].toInt() and 0xFF, buf[off + 15].toInt() and 0xFF)
                var dport = -1
                if (type == 11 || type == 3) {
                    val e = off + ihl + 8
                    if (n >= e + 24) {
                        val eIhl = (buf[e].toInt() and 0x0F) * 4
                        val u = e + eIhl
                        if (n >= u + 4) {
                            dport = ((buf[u + 2].toInt() and 0xFF) shl 8) or (buf[u + 3].toInt() and 0xFF)
                        }
                    }
                }
                queue.offer(Reply(dport, srcIp, type, code))
                AtlasLog.i("icmp <- src=$srcIp type=$type code=$code dport=$dport off=$off (leidos=$nRead)")
            }
            AtlasLog.i("reader termino (leidos=$nRead)")
        }
        reader.isDaemon = true
        reader.start()

        val hopIps = mutableListOf<Pair<Int, String?>>()
        var reached = false
        for (ttl in 1..maxHops) {
            val dport = 33434 + ttl
            val probe = buildUdpProbe(tunIp, target, ttl, sport, dport)
            val start = System.currentTimeMillis()
            var hopIp: String? = null
            try { Os.write(fd, probe, 0, probe.size) } catch (e: Exception) {
                AtlasLog.e("hop $ttl Os.write fallo: ${e.message}")
            }
            val deadline = start + timeoutMs
            while (true) {
                val remaining = deadline - System.currentTimeMillis()
                if (remaining <= 0) break
                val r = queue.poll(remaining, TimeUnit.MILLISECONDS) ?: break
                if (r.dport != dport) continue
                if (r.type == 11) { hopIp = r.srcIp; break }
                if (r.type == 3 && r.code == 3) { hopIp = target; reached = true; break }
            }
            AtlasLog.i("hop $ttl -> ${hopIp ?: "TIMEOUT"} (${System.currentTimeMillis() - start}ms)")
            hopIps.add(ttl to hopIp)
            if (reached) break
        }
        AtlasLog.i("loop fin: ${hopIps.size} saltos, reached=$reached")

        val ips = hopIps.mapNotNull { it.second }.distinct()
        val ptrs = ConcurrentHashMap<String, String>()
        val latch = CountDownLatch(ips.size)
        AtlasLog.i("ptr start ips=${ips.size}")
        for (ip in ips) {
            val t = Thread {
                try { reversePtr(ip)?.let { ptrs[ip] = it } } catch (_: Throwable) {}
                latch.countDown()
            }
            t.isDaemon = true
            t.start()
        }
        latch.await(8, TimeUnit.SECONDS)
        AtlasLog.i("ptr fin: ${ptrs.size}/${ips.size}")

        val arr = JSONArray()
        for ((ttl, ip) in hopIps) {
            val o = JSONObject()
            o.put("hop", ttl)
            o.put("ip", ip)
            o.put("ms", JSONObject.NULL)
            o.put("ptr", if (ip == null) JSONObject.NULL else (ptrs[ip]?.let { JSONObject(it) } ?: JSONObject.NULL))
            arr.put(o)
        }
        AtlasLog.i("engine fin, ${arr.length()} objetos")
        return arr.toString()
    }

    private fun buildUdpProbe(srcIp: String, dstIp: String, ttl: Int, sport: Int, dport: Int): ByteArray {
        val total = 20 + 8
        val p = java.nio.ByteBuffer.allocate(total).order(java.nio.ByteOrder.BIG_ENDIAN)
        val src = srcIp.split(".").map { it.toInt() }
        val dst = dstIp.split(".").map { it.toInt() }
        p.put(0x45.toByte()); p.put(0)
        p.putShort(total.toShort())
        p.putShort((sport and 0xFFFF).toShort())
        p.putShort(0)
        p.put(ttl.toByte()); p.put(17.toByte())
        p.putShort(0)
        src.forEach { p.put(it.toByte()) }
        dst.forEach { p.put(it.toByte()) }
        val arr = p.array()
        val csum = ipChecksum(arr, 0, 20)
        arr[10] = (csum shr 8).toByte(); arr[11] = csum.toByte()
        p.position(20)
        p.putShort(sport.toShort()); p.putShort(dport.toShort())
        p.putShort(8.toShort()); p.putShort(0)
        return arr
    }

    private fun ipChecksum(data: ByteArray, off: Int, len: Int): Int {
        var sum = 0
        var i = off
        while (i < off + len) {
            val word = ((data[i].toInt() and 0xFF) shl 8) or (data[i + 1].toInt() and 0xFF)
            sum += word
            if (sum and -0x10000 != 0) sum = (sum and 0xFFFF) + 1
            i += 2
        }
        return sum.inv() and 0xFFFF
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
