package com.example.linux_container

import android.content.Context
import android.os.ParcelFileDescriptor
import android.system.Os
import java.io.IOException
import java.net.InetAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

// v2.45.0 Atlas - traceroute SIN ROOT via VpnService local.
// La interfaz TUN solo enruta el /32 del destino: escribimos probes UDP
// construidos a mano con TTL creciente; los ICMP time-exceeded vuelven al
// TUN y los parsea un hilo lector con cola bloqueante (timeout por hop).
// LECCION stubs API 37: VpnService.Builder aparece como inner con ctor
// (VpnService) y StructTimeval sin ctor publico -> Builder por REFLEXION
// (en runtime es Builder(Context)) y sin setsockopt (cola + poll).

class TracerouteVpn(private val context: Context) {

    private data class Reply(val dport: Int, val srcIp: String, val type: Int, val code: Int)

    @Throws(Exception::class)
    fun trace(targetHost: String, maxHops: Int, timeoutMs: Int): List<Map<String, Any?>> {
        val target = InetAddress.getByName(targetHost).hostAddress
            ?: throw IOException("DNS fallo para $targetHost")
        val tunIp = "10.45.45.1"
        val tun = buildTun(tunIp, target)
        try {
            val fd = tun.fileDescriptor
            val sport = 40000 + (Math.random() * 20000).toInt()
            val queue = LinkedBlockingQueue<Reply>()
            val reader = Thread {
                val buf = ByteArray(2048)
                while (true) {
                    val n: Int = try { Os.read(fd, buf, 0, buf.size) } catch (_: Throwable) { break }
                    if (n <= 0) break
                    val ihl = (buf[0].toInt() and 0x0F) * 4
                    if (n < ihl + 8 || (buf[9].toInt() and 0xFF) != 1) continue
                    val type = buf[ihl].toInt()
                    val code = buf[ihl + 1].toInt()
                    val srcIp = "%d.%d.%d.%d".format(
                        buf[12].toInt() and 0xFF, buf[13].toInt() and 0xFF,
                        buf[14].toInt() and 0xFF, buf[15].toInt() and 0xFF)
                    var dport = -1
                    if (type == 11 || type == 3) {
                        val e = ihl + 8
                        if (n >= e + 24) {
                            val eIhl = (buf[e].toInt() and 0x0F) * 4
                            val u = e + eIhl
                            if (n >= u + 4) {
                                dport = ((buf[u + 2].toInt() and 0xFF) shl 8) or (buf[u + 3].toInt() and 0xFF)
                            }
                        }
                    }
                    queue.offer(Reply(dport, srcIp, type, code))
                }
            }
            reader.isDaemon = true
            reader.start()

            val out = mutableListOf<Map<String, Any?>>()
            var reached = false
            for (ttl in 1..maxHops) {
                val dport = 33434 + ttl
                val probe = buildUdpProbe(tunIp, target, ttl, sport, dport)
                val start = System.currentTimeMillis()
                var hopIp: String? = null
                try { Os.write(fd, probe, 0, probe.size) } catch (_: Exception) {}
                val deadline = start + timeoutMs
                while (true) {
                    val remaining = deadline - System.currentTimeMillis()
                    if (remaining <= 0) break
                    val r = queue.poll(remaining, TimeUnit.MILLISECONDS) ?: break
                    if (r.dport != dport) continue
                    if (r.type == 11) { hopIp = r.srcIp; break }
                    if (r.type == 3 && r.code == 3) { hopIp = target; reached = true; break }
                }
                val ms = System.currentTimeMillis() - start
                out.add(mapOf(
                    "hop" to ttl,
                    "ip" to hopIp,
                    "ms" to if (hopIp != null) ms else null,
                    "ptr" to hopIp?.let { reversePtr(it) }
                ))
                if (reached) break
            }
            return out
        } finally {
            try { tun.close() } catch (_: Exception) {}
        }
    }

    @Throws(Exception::class)
    private fun buildTun(tunIp: String, target: String): ParcelFileDescriptor {
        val cls = Class.forName("android.net.VpnService\$Builder")
        val b = cls.getConstructor(Context::class.java).newInstance(context)
        cls.getMethod("setSession", String::class.java).invoke(b, "TermXTR Atlas")
        cls.getMethod("setMtu", Int::class.java).invoke(b, 1500)
        cls.getMethod("addAddress", String::class.java, Int::class.java).invoke(b, tunIp, 32)
        cls.getMethod("addRoute", String::class.java, Int::class.java).invoke(b, target, 32)
        return cls.getMethod("establish").invoke(b) as ParcelFileDescriptor
    }

    private fun buildUdpProbe(srcIp: String, dstIp: String, ttl: Int, sport: Int, dport: Int): ByteArray {
        val total = 20 + 8
        val p = ByteBuffer.allocate(total).order(ByteOrder.BIG_ENDIAN)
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
