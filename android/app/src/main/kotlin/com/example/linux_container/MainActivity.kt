package com.example.linux_container

import android.content.Intent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.IntentFilter
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {

    private val WIDGET_CH    = "xtr/widget"
    private val KEEPALIVE_CH = "xtr/keepalive"
    private val ATLAS_CH     = "xtr/atlas"
    private var pendingAtlasResult: MethodChannel.Result? = null
    private val REQ_VPN = 4501

    companion object {
        private val pendingTraces = mutableMapOf<Int, MethodChannel.Result>()
        private var traceSeq = 0
        private val traceResults = mutableMapOf<Int, String>()
        private val traceErrors = mutableMapOf<Int, String>()
        private var atlasReceiverRegistered = false
        private val atlasReceiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context, i: Intent) {
                val id = i.getIntExtra("reqId", -1)
                android.util.Log.i("XTRATLAS", "receiver reqId=$id")
                val err = i.getStringExtra("error")
                val hopsJson0 = i.getStringExtra("hopsJson") ?: "[]"
                if (err != null) traceErrors[id] = err else traceResults[id] = hopsJson0
                val r = pendingTraces.remove(id) ?: return
                if (err != null) { r.error("TRACE_ERROR", err, null); return }
                val hopsJson = i.getStringExtra("hopsJson") ?: "[]"
                val list = mutableListOf<Map<String, Any?>>()
                val arr = org.json.JSONArray(hopsJson)
                for (k in 0 until arr.length()) {
                    val o = arr.getJSONObject(k)
                    list.add(mapOf(
                        "hop" to o.getInt("hop"),
                        "ip" to (if (o.isNull("ip")) null else o.getString("ip")),
                        "ms" to (if (o.isNull("ms")) null else o.getInt("ms")),
                        "ptr" to (if (o.isNull("ptr")) null else o.getString("ptr"))
                    ))
                }
                r.success(list)
            }
        }
    }

    // Accion pendiente procedente del widget de escritorio (click en una
    // fila SSH/SFTP). Se guarda aqui y Flutter la recoge con
    // "getPendingAction" (fetch+clear atomico: sin duplicados ni perdidas).
    private var widgetChannel: MethodChannel? = null
    private var pendingWidgetAction: Map<String, Any?>? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // ── Widget de escritorio (hosts SSH / favoritos SFTP) ──
        val wch = MethodChannel(messenger, WIDGET_CH)
        widgetChannel = wch
        wch.setMethodCallHandler { call, result ->
            when (call.method) {
                // WidgetSync.dart acaba de escribir el espejo JSON en prefs:
                // refrescar la lista del widget.
                "refresh" -> {
                    HostsWidgetProvider.requestRefresh(applicationContext)
                    result.success(true)
                }
                // Flutter recoge (y limpia) la accion pendiente del widget.
                "getPendingAction" -> {
                    val a = pendingWidgetAction
                    pendingWidgetAction = null
                    result.success(a)
                }
                else -> result.notImplemented()
            }
        }

        // ── KeepAlive: foreground service para sesiones en 2o plano ──
        // Lo controla Dart (Ajustes -> "Mantener sesiones en 2o plano",
        // por defecto ON). Protege las sesiones SSH/SFTP mientras la app
        // esta abierta.
        MethodChannel(messenger, KEEPALIVE_CH)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val i = Intent(this, KeepAliveService::class.java)
                        i.action = KeepAliveService.ACTION_START
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(i)
                        else startService(i)
                        result.success(true)
                    }
                    "stop" -> {
                        val i = Intent(this, KeepAliveService::class.java)
                        i.action = KeepAliveService.ACTION_STOP
                        startService(i)
                        result.success(true)
                    }
                    "isRunning" -> result.success(KeepAliveService.isRunning)
                    // Ajustes del sistema para excluir la app de la
                    // optimizacion de bateria (Samsung la aplica con dureza).
                    "batterySettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("SETTINGS", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // Atlas: traceroute sin root via VpnService local
        MethodChannel(messenger, ATLAS_CH).setMethodCallHandler { call, result ->
            when (call.method) {
                "prepareVpn" -> {
                    val i = VpnService.prepare(this)
                    if (i == null) result.success(true)
                    else {
                        pendingAtlasResult = result
                        startActivityForResult(i, REQ_VPN)
                    }
                }
                "inspectHop" -> {
                    val ip = call.argument<String>("ip") ?: ""
                    Thread {
                        try {
                            val json = HopInspector.inspect(ip)
                            runOnUiThread { result.success(json) }
                        } catch (e: Throwable) {
                            runOnUiThread { result.error("INSPECT_ERROR", e.message, null) }
                        }
                    }.start()
                }
                "scanLan" -> {
                    val base = call.argument<String>("base") ?: "192.168.10"
                    Thread {
                        try {
                            val json = LanScanner.scan(base)
                            runOnUiThread { result.success(json) }
                        } catch (e: Throwable) {
                            runOnUiThread { result.error("SCAN_ERROR", e.message, null) }
                        }
                    }.start()
                }
                "myIp" -> {
                    result.success(TracerouteEngine.myIp())
                }
                "cellAudit" -> {
                    Thread {
                        try {
                            val json = CellAudit.audit(this)
                            runOnUiThread { result.success(json) }
                        } catch (e: Throwable) {
                            runOnUiThread { result.error("CELL_ERROR", e.message, null) }
                        }
                    }.start()
                }
                "toolbox" -> {
                    val cmd = call.argument<String>("cmd") ?: ""
                    Thread {
                        try {
                            val out = Toolbox.run(this, cmd)
                            runOnUiThread { result.success(out) }
                        } catch (e: Throwable) {
                            runOnUiThread { result.error("TB_ERROR", e.message, null) }
                        }
                    }.start()
                }
                "nativeInfo" -> {
                    val kind = call.argument<String>("kind") ?: ""
                    Thread {
                        try {
                            val out = NativeInfo.get(this, kind, call.argument<String>("host") ?: "", call.argument<String>("port") ?: "")
                            runOnUiThread { result.success(out) }
                        } catch (e: Throwable) {
                            runOnUiThread { result.error("NI_ERROR", e.message, null) }
                        }
                    }.start()
                }
                "netInfo" -> {
                    Thread {
                        try {
                            val json = CellAudit.netInfo(this)
                            runOnUiThread { result.success(json) }
                        } catch (e: Throwable) {
                            runOnUiThread { result.error("NET_ERROR", e.message, null) }
                        }
                    }.start()
                }
                "getLog" -> {
                    result.success(AtlasLog.dump())
                }
                "traceRoute" -> {
                    val target = call.argument<String>("target") ?: "1.1.1.1"
                    val maxHops = call.argument<Int>("maxHops") ?: 24
                    val timeoutMs = call.argument<Int>("timeoutMs") ?: 2000
                    Thread {
                        try {
                            val json = TracerouteEngine.trace(target, maxHops, timeoutMs)
                            runOnUiThread { result.success(json) }
                        } catch (e: Throwable) {
                            val c = if (e is java.lang.reflect.InvocationTargetException) (e.cause ?: e) else e
                            runOnUiThread {
                                result.error("TRACE_ERROR", "${c.javaClass.simpleName}: ${c.message}", null)
                            }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
        if (!atlasReceiverRegistered) {
            applicationContext.registerReceiver(atlasReceiver,
                IntentFilter(AtlasVpnService.DONE), Context.RECEIVER_NOT_EXPORTED)
            atlasReceiverRegistered = true
        }
    }

    // ── Widget: captura del intent con extras xtr_widget_* ────
    private fun handleWidgetIntent(intent: Intent?) {
        val type = intent?.getStringExtra("xtr_widget_type") ?: return
        val action = mutableMapOf<String, Any?>("type" to type)
        intent.getStringExtra("xtr_widget_host_id")?.let { action["hostId"] = it }
        intent.getStringExtra("xtr_widget_path")?.let { action["path"] = it }
        pendingWidgetAction = action
        // Aviso ligero: si Flutter ya esta escuchando, pide la accion y la
        // procesa al momento (app en caliente). Si no, la recogera en el
        // arranque con getPendingAction (app en frio).
        widgetChannel?.invokeMethod("onWidgetAction", null)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleWidgetIntent(intent)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_VPN) {
            pendingAtlasResult?.success(resultCode == RESULT_OK)
            pendingAtlasResult = null
        }
    }

    // ── onCreate: dialogo de primer arranque ──────────────────
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            !Environment.isExternalStorageManager()) {
            try {
                startActivity(Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:$packageName")))
            } catch (e: Exception) {
                Log.w("XTR", "No se pudo abrir ajustes de almacenamiento", e)
            }
        }
        // Click del widget en frio (la app se abre por el PendingIntent).
        handleWidgetIntent(intent)
    }

}
