package com.example.linux_container

import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.util.Log
import java.io.IOException
import java.net.InetAddress

// v2.45.3 Atlas - logging completo (tag XTRATLAS) para diagnosticar donde
// se para la traza. Misma logica que v2.45.1/2.

class AtlasVpnService : VpnService() {

    companion object {
        const val EXTRA_TARGET = "target"
        const val EXTRA_MAXHOPS = "maxHops"
        const val EXTRA_TIMEOUT = "timeoutMs"
        const val EXTRA_REQID = "reqId"
        const val TUN_IP = "10.45.45.1"
        const val DONE = "termxtr.atlas.TRACE_DONE"
        const val TAG = "XTRATLAS"
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val target = intent?.getStringExtra(EXTRA_TARGET) ?: "1.1.1.1"
        val maxHops = intent?.getIntExtra(EXTRA_MAXHOPS, 24) ?: 24
        val timeoutMs = intent?.getIntExtra(EXTRA_TIMEOUT, 2000) ?: 2000
        val reqId = intent?.getIntExtra(EXTRA_REQID, -1) ?: -1
        Log.i(TAG, "onStartCommand target=$target hops=$maxHops timeout=$timeoutMs reqId=$reqId")
        Thread {
            var err: String? = null
            var json = "[]"
            val t0 = System.currentTimeMillis()
            try {
                val targetAddr = InetAddress.getByName(target).hostAddress
                    ?: throw Exception("DNS fallo para $target")
                Log.i(TAG, "DNS ok -> $targetAddr")
                val tun = establishTun(TUN_IP, targetAddr)
                Log.i(TAG, "TUN establecido fd=${tun.fd} en ${System.currentTimeMillis() - t0}ms")
                try {
                    json = TracerouteEngine.trace(tun, TUN_IP, targetAddr, maxHops, timeoutMs)
                    Log.i(TAG, "engine devolvio JSON en ${System.currentTimeMillis() - t0}ms")
                } finally {
                    try { tun.close() } catch (_: Exception) {}
                }
            } catch (e: Throwable) {
                err = e.message ?: e.toString()
                Log.e(TAG, "ERROR: $err", e)
            }
            val bi = Intent(DONE).putExtra("reqId", reqId)
            if (err != null) bi.putExtra("error", err) else bi.putExtra("hopsJson", json)
            Log.i(TAG, "broadcast DONE reqId=$reqId err=$err")
            sendBroadcast(bi)
            stopSelf(startId)
        }.start()
        return START_NOT_STICKY
    }

    @Throws(Exception::class)
    private fun establishTun(tunIp: String, targetAddr: String): ParcelFileDescriptor {
        val cls = Class.forName("android.net.VpnService\$Builder")
        Log.i(TAG, "Builder class: ${cls.name} ctors=${cls.declaredConstructors.joinToString { it.toString() }}")
        val b = try {
            cls.getConstructor(VpnService::class.java).newInstance(this).also {
                Log.i(TAG, "ctor usado: (VpnService)")
            }
        } catch (e: NoSuchMethodException) {
            Log.i(TAG, "ctor (VpnService) no existe, pruebo (Context)")
            cls.getConstructor(Context::class.java).newInstance(this)
        }
        cls.getMethod("setSession", String::class.java).invoke(b, "TermXTR Atlas")
        cls.getMethod("addAddress", String::class.java, Int::class.java).invoke(b, tunIp, 32)
        cls.getMethod("addRoute", String::class.java, Int::class.java).invoke(b, targetAddr, 32)
        val pfd = cls.getMethod("establish").invoke(b) as ParcelFileDescriptor?
        Log.i(TAG, "establish() -> ${if (pfd == null) "NULL" else "ok fd=" + pfd.fd}")
        return pfd ?: throw IOException("VPN no establecida (sin consentimiento?)")
    }
}
