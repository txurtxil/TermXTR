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
                val tun = establishTun(TUN_IP, targetAddr)
                AtlasLog.i("TUN establecido fd=${tun.fd} en ${System.currentTimeMillis() - t0}ms")
                try {
                    json = TracerouteEngine.trace(tun, TUN_IP, targetAddr, maxHops, timeoutMs)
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
            cls.getMethod("addRoute", String::class.java, Int::class.java).invoke(b, targetAddr, 32)
            AtlasLog.i("addRoute $targetAddr/32 ok")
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
