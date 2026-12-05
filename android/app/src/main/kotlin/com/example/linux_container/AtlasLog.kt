package com.example.linux_container

import android.util.Log
import java.text.SimpleDateFormat
import java.util.ArrayDeque
import java.util.Date
import java.util.Locale

// v2.45.4 Atlas - log en anillo (200 lineas) consultable desde la app
// (canal xtr/atlas "getLog"). Diagnóstico sin adb.

object AtlasLog {
    private const val TAG = "XTRATLAS"
    private const val MAX = 200
    private val ring = ArrayDeque<String>()
    private val fmt = SimpleDateFormat("HH:mm:ss.SSS", Locale.US)

    @Synchronized
    private fun add(level: String, msg: String) {
        ring.addLast("${fmt.format(Date())} $level $msg")
        while (ring.size > MAX) ring.removeFirst()
    }

    fun i(msg: String) {
        Log.i(TAG, msg)
        add("I", msg)
    }

    fun e(msg: String, t: Throwable? = null) {
        Log.e(TAG, msg, t)
        add("E", msg)
    }

    @Synchronized
    fun dump(): String = ring.joinToString("\n")
}
