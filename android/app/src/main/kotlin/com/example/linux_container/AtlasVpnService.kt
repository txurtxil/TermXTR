package com.example.linux_container

import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.IBinder
import android.os.ParcelFileDescriptor
import java.io.IOException
import java.lang.reflect.InvocationTargetException
import java.net.InetAddress

// v2.45.5 Atlas - logging de la causa REAL (unwrapper de
// InvocationTargetException) y paso a paso del Builder.

class AtlasVpnService : VpnService() {

    companion object {
        const val EXTRA_TARGET = "target"
        const val EXTRA_MAXHOPS = "maxHops"
        const val EXTRA_TIMEOUT = "timeoutMs"
        const val EXTRA_REQID = "reqId"
        const val TUN_IP = "10.45.45.1"
        const val DONE = "termxtr.atlas.TRACE_DONE"
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val target = intent?.getStringExtra(EXTRA_TARGET) ?: "1.1.1.1"
        val maxHops = intent?.getIntExtra(EXTRA_MAXHOPS, 24) ?: 24
        val timeoutMs = intent?.getIntExtra(EXTRA_TIMEOUT, 2000) ?: 2000
        val reqId = intent?.getIntExtra(EXTRA_REQID, -1) ?: -1
        AtlasLog.i("onStartCommand target=$target hops=$maxHops timeout=$timeoutMs reqId=$reqId")
        Thread {
            var err: String? = null
            var json = "[]"
            val t0 = System.currentTimeMillis()
            try {
                val targetAddr = InetAddress.getByName(target).hostAddress
                    ?: throw Exception("DNS fallo para $target")
                AtlasLog.i("DNS ok -> $targetAddr")
                val tunIp = deriveTunIp()
                AtlasLog.i("tunIp=$tunIp (fallback=${TUN_IP})")
                val tun = establishTun(tunIp, targetAddr)
                AtlasLog.i("TUN establecido fd=${tun.fd} en ${System.currentTimeMillis() - t0}ms")
                try {
                    json = TracerouteEngine.trace(tun, tunIp, targetAddr, maxHops, timeoutMs)
                    AtlasLog.i("engine devolvio JSON en ${System.currentTimeMillis() - t0}ms")
                } finally {
                    try { tun.close() } catch (_: Exception) {}
                }
            } catch (e: Throwable) {
                val c = if (e is InvocationTargetException) (e.cause ?: e) else e
                err = "${c.javaClass.simpleName}: ${c.message ?: c.toString()}"
                AtlasLog.e("ERROR: $err", c)
            }
            val bi = Intent(DONE).putExtra("reqId", reqId)
            if (err != null) bi.putExtra("error", err) else bi.putExtra("hopsJson", json)
            AtlasLog.i("broadcast DONE reqId=$reqId err=$err")
            sendBroadcast(bi)
            stopSelf(startId)
        }.start()
        return START_NOT_STICKY
    }

    // Plan E: IP del TUN en la SUBRED LAN del telefono para que el
    // router no filtre las sondas por IP "externa" y las respuestas
    // vuelvan por ARP. Fallback: TUN_IP (10.45.45.1).
    private fun deriveTunIp(): String {
        return try {
            val enums = java.net.NetworkInterface.getNetworkInterfaces()
            while (enums.hasMoreElements()) {
                val ni = enums.nextElement()
                if (ni.isLoopback || !ni.isUp) continue
                for (ia in ni.interfaceAddresses) {
                    val ad = ia.address
                    if (ad !is java.net.Inet4Address || ad.isLoopbackAddress) continue
                    val a = ad.hostAddress ?: continue
                    val lan = a.startsWith("192.168.") || a.startsWith("10.") ||
                        (a.startsWith("172.") && a.split(".")[1].toIntOrNull()?.let { it in 16..31 } == true)
                    if (!lan) continue
                    val parts = a.split(".")
                    var last = (parts[3].toInt() + 137) % 250 + 2
                    if (last == parts[3].toInt()) last = (last + 50) % 250 + 2
                    return "${parts[0]}.${parts[1]}.${parts[2]}.$last"
                }
            }
            TUN_IP
        } catch (_: Exception) { TUN_IP }
    }

    @Throws(Exception::class)
    private fun establishTun(tunIp: String, targetAddr: String): ParcelFileDescriptor {
        val cls = Class.forName("android.net.VpnService\$Builder")
        AtlasLog.i("Builder ctors=" + cls.declaredConstructors.joinToString { it.toString() })
        val b = try {
            cls.getConstructor(VpnService::class.java).newInstance(this).also {
                AtlasLog.i("ctor usado: (VpnService)")
            }
        } catch (e: NoSuchMethodException) {
            AtlasLog.i("ctor (VpnService) no existe, pruebo (Context)")
            cls.getConstructor(Context::class.java).newInstance(this)
        }
        try {
            cls.getMethod("setSession", String::class.java).invoke(b, "TermXTR Atlas")
            AtlasLog.i("setSession ok")
            cls.getMethod("addAddress", String::class.java, Int::class.java).invoke(b, tunIp, 32)
            AtlasLog.i("addAddress $tunIp/32 ok")
            // NO enrutar el DESTINO por el TUN: el paquete escrito en el TUN
            // volveria a entrar por el TUN (bucle) en vez de salir por el
            // WiFi. Ruta dummy TEST-NET 192.0.2.1/32 para que la interfaz
            // tenga al menos una ruta.
            cls.getMethod("addRoute", String::class.java, Int::class.java).invoke(b, "192.0.2.1", 32)
            AtlasLog.i("addRoute dummy 192.0.2.1/32 ok (target NO enrutado al TUN)")
            val pfd = cls.getMethod("establish").invoke(b) as ParcelFileDescriptor?
            AtlasLog.i("establish() -> ${if (pfd == null) "NULL" else "ok fd=" + pfd.fd}")
            return pfd ?: throw IOException("establish devolvio null (consentimiento no concedido?)")
        } catch (e: InvocationTargetException) {
            val c = e.cause ?: e
            AtlasLog.e("invoke fallo: ${c.javaClass.name}: ${c.message}", c)
            throw IOException("${c.javaClass.simpleName}: ${c.message}")
        }
    }
}
