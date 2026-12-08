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
    fun get(context: Context, kind: String, host: String = ""): String = when (kind) {
        "batt" -> batt(context)
        "wifi" -> wifi(context)
        "mem" -> mem(context)
        "ping8" -> ping8()
        "storage" -> storage(context)
        "uptime" -> uptime()
        "props" -> props()
        "net" -> net()
        "dns" -> dns(host)
        "http" -> http(host)
        "cert" -> cert(host)
        else -> "comando nativo desconocido: $kind (batt|wifi|mem|storage|ping8|uptime|props|net|dns|http|cert)"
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
            val r = "subject: ${x.subjectX500Principal}\nissuer: ${x.issuerX500Principal}\nvalidez: ${x.notBefore} -> ${x.notAfter}"
            sk.close()
            r
        } catch (e: Exception) {
            "ERR: ${e.message}"
        }
    }
}
