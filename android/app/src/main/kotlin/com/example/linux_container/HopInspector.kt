package com.example.linux_container

import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLSocketFactory

// v2.50.0 Atlas - ficha tecnica del salto: conexiones TCP de solo lectura
// a puertos comunes + banner SSH + titulo HTTP + sujeto TLS. Timeouts
// cortos, hilos paralelos, solo sobre IPs de la propia traza.

object HopInspector {

    private val ports =
        listOf(22, 23, 53, 80, 161, 443, 8080, 8291, 8728)

    fun inspect(ip: String): String {
        val open = ConcurrentHashMap<Int, String>()
        val latch = CountDownLatch(ports.size)
        for (p in ports) {
            val t = Thread {
                try {
                    val s = Socket()
                    s.connect(InetSocketAddress(ip, p), 900)
                    try {
                        val detail = when (p) {
                            22 -> sshBanner(s)
                            80 -> httpTitle(s, ip)
                            443 -> tlsSubject(s, ip)
                            else -> ""
                        }
                        open[p] = detail
                    } finally {
                        try { s.close() } catch (_: Exception) {}
                    }
                } catch (_: Exception) {}
                latch.countDown()
            }
            t.isDaemon = true
            t.start()
        }
        latch.await(6, TimeUnit.SECONDS)
        val sb = StringBuilder("[")
        var first = true
        for ((p, d) in open.toSortedMap()) {
            if (!first) sb.append(",")
            first = false
            sb.append("{\"port\":" ).append(p).append(",\"detail\":")
            sb.append(org.json.JSONObject.quote(d))
            sb.append("}")
        }
        sb.append("]")
        return sb.toString()
    }

    private fun tlsSubject(s: Socket, ip: String): String {
        return try {
            val f = SSLSocketFactory.getDefault() as SSLSocketFactory
            val tls = f.createSocket(s, ip, 443, true) as javax.net.ssl.SSLSocket
            tls.startHandshake()
            val cert = tls.session.peerCertificates[0] as java.security.cert.X509Certificate
            val subj = cert.subjectX500Principal.name
            tls.close()
            val m = Regex("CN=([^,]+)").find(subj)
            "TLS: " + (m?.groupValues?.get(1) ?: subj)
        } catch (_: Exception) {
            ""
        }
    }

    private fun httpTitle(s: Socket, ip: String): String {
        return try {
            s.soTimeout = 1500
            val w = s.getOutputStream()
            w.write(
                ("GET / HTTP/1.0\r\nHost: $ip\r\n" +
                        "User-Agent: TermXTR-Atlas\r\n\r\n").toByteArray()
            )
            w.flush()
            val raw = s.getInputStream().readBytes().take(4096)
                .toByteArray().toString(Charsets.ISO_8859_1)
            val m = Regex("<title>(.*?)</title>", RegexOption.IGNORE_CASE).find(raw)
            "HTTP: " + (m?.groupValues?.get(1)?.trim()?.take(60)
                ?: raw.lines().firstOrNull()?.take(40) ?: "")
        } catch (_: Exception) {
            ""
        }
    }

    private fun sshBanner(s: Socket): String {
        return try {
            s.soTimeout = 1500
            val buf = ByteArray(128)
            val n = s.getInputStream().read(buf)
            if (n > 0) "SSH: " + String(buf, 0, n).trim().take(60) else ""
        } catch (_: Exception) {
            ""
        }
    }
}
