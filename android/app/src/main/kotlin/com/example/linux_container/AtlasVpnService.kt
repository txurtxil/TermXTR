package com.example.linux_container

import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.IBinder
import android.os.ParcelFileDescriptor
import java.io.IOException
import java.net.InetAddress

// v2.45.1 Atlas - VpnService REAL que ejecuta la traza. Builder se crea
// por REFLEXION con autodeteccion del ctor: API 36+ lo tiene INNER con
// (VpnService); <= 35 es estatico con (Context). Ambos funcionan porque
// this es AtlasVpnService (a la vez VpnService y Context). El servicio
// real recibe mService en onCreate -> establish() funciona.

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
        Thread {
            var err: String? = null
            var json = "[]"
            try {
                val targetAddr = InetAddress.getByName(target).hostAddress
                    ?: throw Exception("DNS fallo para $target")
                val tun = establishTun(TUN_IP, targetAddr)
                try {
                    json = TracerouteEngine.trace(tun, TUN_IP, targetAddr, maxHops, timeoutMs)
                } finally {
                    try { tun.close() } catch (_: Exception) {}
                }
            } catch (e: Exception) {
                err = e.message ?: e.toString()
            }
            val bi = Intent(DONE).putExtra("reqId", reqId)
            if (err != null) bi.putExtra("error", err) else bi.putExtra("hopsJson", json)
            sendBroadcast(bi)
            stopSelf(startId)
        }.start()
        return START_NOT_STICKY
    }

    @Throws(Exception::class)
    private fun establishTun(tunIp: String, targetAddr: String): ParcelFileDescriptor {
        val cls = Class.forName("android.net.VpnService\$Builder")
        val b = try {
            cls.getConstructor(VpnService::class.java).newInstance(this) // API 36+ (inner)
        } catch (e: NoSuchMethodException) {
            cls.getConstructor(Context::class.java).newInstance(this)  // <= 35 (static)
        }
        cls.getMethod("setSession", String::class.java).invoke(b, "TermXTR Atlas")
        cls.getMethod("addAddress", String::class.java, Int::class.java).invoke(b, tunIp, 32)
        cls.getMethod("addRoute", String::class.java, Int::class.java).invoke(b, targetAddr, 32)
        val pfd = cls.getMethod("establish").invoke(b) as ParcelFileDescriptor?
            ?: throw IOException("VPN no establecida (sin consentimiento?)")
        return pfd
    }
}
