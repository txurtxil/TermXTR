package com.example.linux_container

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Build

// v2.76.0 consola Sistema - comandos nativos para vigilar. Via API, no dumpsys:
// SELinux/OneUI oculta servicios del servicemanager a untrusted_app
// (p.ej. 'battery' -> dumpsys falla con "Can't find service").
object NativeInfo {
    fun get(context: Context, kind: String, host: String = "", port: String = ""): String = when (kind) {
        "batt" -> batt(context)
        "wifi" -> wifi(context)
        "mem" -> mem(context)
        "ping8" -> ping8()
        "storage" -> storage(context)
        "uptime" -> uptime()
        "props" -> props()
        "net" -> net()
        "ping" -> ping(host, port.toIntOrNull() ?: 443)
        "dns" -> dns(host)
        "http" -> http(host)
        "cert" -> cert(host)
        "port" -> port(host, port.toIntOrNull() ?: 0)
        "ports" -> ports(host)
        "banner" -> banner(host, port.toIntOrNull() ?: 0)
        "whois" -> whois(host)
        "ipinfo" -> ipinfo(host)
        else -> "comando nativo desconocido: $kind (batt|wifi|mem|storage|ping8|uptime|props|net|dns|http|cert|port|ports|banner|whois|ipinfo|ping)"
    }

    private fun batt(context: Context): String {
        val i = context.registerReceiver(
            null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)
        ) ?: return "batt: sin datos"
        val lvl = i.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val sc = i.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        val pct = if (sc > 0) 100 * lvl / sc else -1
        val plugged = i.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0)
        val v = i.getIntExtra(BatteryManager.EXTRA_VOLTAGE, -1)
        val t = i.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, -999)
        val st = i.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        val hl = i.getIntExtra(BatteryManager.EXTRA_HEALTH, -1)
        val src = when (plugged) {
            BatteryManager.BATTERY_PLUGGED_USB -> "usb"
            BatteryManager.BATTERY_PLUGGED_AC -> "ac"
            BatteryManager.BATTERY_PLUGGED_WIRELESS -> "wireless"
            else -> "bateria"
        }
        return "bateria: %$pct\nfuente: $src\nvoltaje: ${v / 1000.0} V\ntemperatura: ${t / 10.0} C\nstatus: $st (1=cargando 2=descargando 4=llena)\nhealth: $hl (2=buena)"
    }

    private fun wifi(context: Context): String {
        val wm = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        val ci = wm.connectionInfo
        val ssid = ci?.ssid?.replace("\"", "") ?: "n/d"
        val rssi = ci?.rssi ?: -999
        val spd = ci?.linkSpeed ?: -1
        val fq = if (android.os.Build.VERSION.SDK_INT >= 21) ci?.frequency ?: -1 else -1
        return "ssid: $ssid\nrssi: $rssi dBm\nlink: $spd Mbps\nfreq: $fq MHz\nip: " + TracerouteEngine.myIp()
    }

    private fun mem(context: Context): String {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val mi = ActivityManager.MemoryInfo()
        am.getMemoryInfo(mi)
        val total = mi.totalMem / 1048576
        val avail = mi.availMem / 1048576
        return "mem total: $total MB\nmem disponible: $avail MB\nlow memory: ${mi.lowMemory}"
    }

    private fun ping8(): String {
        val t0 = System.currentTimeMillis()
        return try {
            val s = java.net.Socket()
            s.connect(java.net.InetSocketAddress("8.8.8.8", 53), 1500)
            val ms = System.currentTimeMillis() - t0
            s.close()
            "$ms"
        } catch (e: Exception) {
            "-1"
        }
    }

    private fun storage(context: Context): String {
        val dirs = listOf(
            "interno" to context.filesDir,
            "cache" to context.cacheDir,
            "externo" to context.getExternalFilesDir(null)
        )
        return dirs.joinToString("\n") { (n, d) ->
            if (d == null) {
                "$n: n/d"
            } else {
                val t = d.totalSpace / 1048576
                val libre = d.usableSpace / 1048576
                "$n: libre $libre / $t MB"
            }
        }
    }

    private fun uptime(): String {
        val ms = android.os.SystemClock.elapsedRealtime()
        val m = ms / 60000
        return "encendido hace: ${m / 1440} d ${(m % 1440) / 60} h ${m % 60} min"
    }

    private fun props(): String {
        return listOf(
            "marca: ${Build.MANUFACTURER}",
            "modelo: ${Build.MODEL}",
            "device: ${Build.DEVICE}",
            "android: ${Build.VERSION.RELEASE}",
            "parche: ${Build.VERSION.SECURITY_PATCH}",
            "soc: ${if (Build.VERSION.SDK_INT >= 31) Build.SOC_MODEL else "n/d"}",
            "kernel: ${System.getProperty("os.version")}"
        ).joinToString("\n")
    }

    private fun net(): String {
        return try {
            val sb = StringBuilder()
            val ifs = java.net.NetworkInterface.getNetworkInterfaces()
            while (ifs.hasMoreElements()) {
                val i = ifs.nextElement()
                val addrs = i.interfaceAddresses
                    .map { it.address.hostAddress }
                    .filterNotNull()
                sb.append("${i.name}: up=${i.isUp}  ${addrs.joinToString(", ")}\n")
            }
            sb.toString().trim()
        } catch (e: Exception) {
            "ERR: ${e.message}"
        }
    }

    private fun dns(host: String): String {
        return try {
            val ips = java.net.InetAddress.getAllByName(host).map { it.hostAddress }
            "$host -> ${ips.joinToString(", ")}"
        } catch (e: Exception) {
            "ERR: ${e.message}"
        }
    }

    private fun http(host: String): String {
        return try {
            val u = if (host.startsWith("http")) host else "http://$host"
            val c = java.net.URL(u).openConnection() as java.net.HttpURLConnection
            c.connectTimeout = 5000
            c.readTimeout = 5000
            c.instanceFollowRedirects = false
            c.requestMethod = "HEAD"
            val sb = StringBuilder("HTTP ${c.responseCode} ${c.responseMessage}\n")
            for (k in listOf("server", "content-type", "location", "x-powered-by")) {
                val v = c.getHeaderField(k)
                if (v != null) sb.append("$k: $v\n")
            }
            sb.toString().trim()
        } catch (e: Exception) {
            "ERR: ${e.message}"
        }
    }

    private fun cert(host: String): String {
        return try {
            val f = javax.net.ssl.SSLSocketFactory.getDefault() as javax.net.ssl.SSLSocketFactory
            val sk = f.createSocket(host, 443) as javax.net.ssl.SSLSocket
            sk.soTimeout = 5000
            sk.startHandshake()
            val x = sk.session.peerCertificates[0] as java.security.cert.X509Certificate
            val sans = x.subjectAlternativeNames?.size ?: 0
            val r = "subject: ${x.subjectX500Principal}\nissuer: ${x.issuerX500Principal}\nvalidez: ${x.notBefore} -> ${x.notAfter}\nsan: $sans nombres\nsig: ${x.sigAlgName}\ncipher: ${sk.session.cipherSuite}"
            sk.close()
            r
        } catch (e: Exception) {
            "ERR: ${e.message}"
        }
    }

    private fun port(host: String, p: Int): String {
        if (p <= 0) return "uso: port <host> <puerto>"
        return try {
            val s = java.net.Socket()
            s.connect(java.net.InetSocketAddress(host, p), 1500)
            s.close()
            "$host:$p ABIERTO"
        } catch (e: Exception) {
            "$host:$p cerrado o timeout"
        }
    }

    private fun ports(host: String): String {
        val comunes = listOf(21, 22, 23, 25, 53, 80, 110, 143, 443, 445, 587, 993, 995, 1723, 1883, 3000, 3306, 3389, 5432, 5900, 6379, 8000, 8080, 8443, 8888, 9100)
        val abiertos = mutableListOf<Int>()
        for (p in comunes) {
            try {
                val s = java.net.Socket()
                s.connect(java.net.InetSocketAddress(host, p), 400)
                s.close()
                abiertos.add(p)
            } catch (_: Exception) {
            }
        }
        return if (abiertos.isEmpty()) "$host: ninguno de los ${comunes.size} puertos comunes abierto"
        else "$host ABIERTOS: ${abiertos.joinToString(", ")}"
    }

    private fun banner(host: String, p: Int): String {
        if (p <= 0) return "uso: banner <host> <puerto>"
        return try {
            val s = java.net.Socket()
            s.connect(java.net.InetSocketAddress(host, p), 1500)
            s.soTimeout = 2500
            val inp = s.getInputStream()
            val buf = ByteArray(256)
            var n = inp.read(buf)
            if (n < 0) n = 0
            val txt = String(buf, 0, n).replace(Regex("[\\u0000-\\u0008\\u000b-\\u001f]"), ".")
            s.close()
            if (n == 0) "$host:$p conectado sin banner (el servicio espera primero)"
            else "$host:$p banner: $txt"
        } catch (e: Exception) {
            "ERR: ${e.message}"
        }
    }

    private fun whois(dom: String): String {
        fun query(server: String, d: String): String {
            val s = java.net.Socket(server, 43)
            s.soTimeout = 6000
            s.getOutputStream().write(("$d\r\n").toByteArray())
            s.getOutputStream().flush()
            val r = s.getInputStream().bufferedReader()
            val sb = StringBuilder()
            var l: String? = r.readLine()
            while (l != null && sb.length < 4000) {
                sb.append(l).append('\n')
                l = r.readLine()
            }
            s.close()
            return sb.toString()
        }
        return try {
            var res = query("whois.iana.org", dom)
            val m = Regex("refer:\\s*(\\S+)", RegexOption.IGNORE_CASE).find(res)
            if (m != null) res = query(m.groupValues[1], dom)
            res.lines().filter { it.isNotBlank() }.take(24).joinToString("\n").ifBlank { "sin datos whois" }
        } catch (e: Exception) {
            "ERR: ${e.message}"
        }
    }

    private fun ipinfo(host: String): String {
        return try {
            val ip = if (Regex("^\\d+\\.\\d+\\.\\d+\\.\\d+$").matches(host)) host else java.net.InetAddress.getByName(host).hostAddress
            val c = java.net.URL("http://ip-api.com/json/$ip?fields=status,country,regionName,city,isp,org,as,query,reverse").openConnection() as java.net.HttpURLConnection
            c.connectTimeout = 5000
            c.readTimeout = 5000
            val body = c.inputStream.bufferedReader().readText()
            val st = Regex("\"status\":\"(\\w+)\"").find(body)?.groupValues?.get(1)
            if (st != "success") "sin datos ip-api para $ip"
            else body.replace(Regex("[{}\"]"), "").replace(",", "\n")
        } catch (e: Exception) {
            "ERR: ${e.message}"
        }
    }

    private fun ping(host: String, p: Int): String {
        val t0 = System.currentTimeMillis()
        return try {
            val s = java.net.Socket()
            s.connect(java.net.InetSocketAddress(host, p), 2000)
            val ms = System.currentTimeMillis() - t0
            s.close()
            "$host:$p -> ${ms} ms"
        } catch (e: Exception) {
            "$host:$p -> timeout o perdida"
        }
    }
}
