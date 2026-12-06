package com.example.linux_container

import java.net.InetSocketAddress
import java.net.Socket
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLSocketFactory

// v2.51.0 Atlas - ficha tecnica ampliada: 16 puertos (incl. TR-069 del
// carrier, SMB/RDP/impresion), Server header HTTP, emisor y validez del
// cert TLS. Solo lectura, timeouts cortos, tope 8s.

object HopInspector {

    private val ports = listOf(
        21, 22, 23, 25, 53, 80, 110, 161,
        443, 445, 554, 3389, 7547, 8080, 8291, 9100
    )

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
                            80 -> httpInfo(s, ip)
                            443 -> tlsInfo(s, ip)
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
        latch.await(8, TimeUnit.SECONDS)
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

    private fun tlsInfo(s: Socket, ip: String): String {
        return try {
            val f = SSLSocketFactory.getDefault() as SSLSocketFactory
            val tls = f.createSocket(s, ip, 443, true) as javax.net.ssl.SSLSocket
            tls.startHandshake()
            val cert = tls.session.peerCertificates[0] as java.security.cert.X509Certificate
            val subj = cert.subjectX500Principal.name
            val iss = cert.issuerX500Principal.name
            tls.close()
            val cn = Regex("CN=([^,]+)").find(subj)?.groupValues?.get(1) ?: subj
            val icn = Regex("CN=([^,]+)").find(iss)?.groupValues?.get(1) ?: iss
            val fmt = SimpleDateFormat("yyyy-MM-dd", Locale.US)
            "TLS: $cn · emisor: $icn · válido hasta ${fmt.format(cert.notAfter)}"
        } catch (_: Exception) {
            ""
        }
    }

    private fun httpInfo(s: Socket, ip: String): String {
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
            val title = Regex("<title>(.*?)</title>", RegexOption.IGNORE_CASE)
                .find(raw)?.groupValues?.get(1)?.trim()?.take(50)
            val server = Regex("(?im)^Server:\\s*(.+)$")
                .find(raw)?.groupValues?.get(1)?.trim()?.take(40)
            val parts = listOfNotNull(
                title?.let { "HTTP: $it" },
                server?.let { "Server: $it" }
            )
            parts.joinToString(" · ").ifEmpty {
                raw.lines().firstOrNull()?.take(40) ?: ""
            }
        } catch (_: Exception) {
            ""
        }
    }

    private fun sshBanner(s: Socket): String {
        // Banner line a linea: los servidores SSH envian el identificador
        // y en el mismo segmento el paquete binario KEX -> hay que parar
        // en el primer salto de linea.
        return try {
            s.soTimeout = 1500
            val ins = s.getInputStream()
            val sb = StringBuilder()
            var n = 0
            while (n < 128) {
                val c = ins.read()
                if (c < 0 || c == 10) break
                if (c != 13) sb.append(c.toChar())
                n++
            }
            if (sb.isNotEmpty()) "SSH: " + sb.toString().take(60) else ""
        } catch (_: Exception) {
            ""
        }
    }
}
