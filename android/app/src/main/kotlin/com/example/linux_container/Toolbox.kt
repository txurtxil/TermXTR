package com.example.linux_container

import android.content.Context
import java.io.File
import java.util.concurrent.TimeUnit

// v2.57.0 Atlas Toolbox - Linux ARM embebido: busybox estatico en
// assets/toolbox, extraido a filesDir a primer uso y ejecutado como
// proceso propio (sin root). Diagnostico de red real: ip neigh,
// ip route, ip addr.

object Toolbox {
    @Volatile
    private var ready = false

    private fun ensure(context: Context): File? {
        if (ready) return File(context.filesDir, "toolbox/busybox")
        return try {
            val dir = File(context.filesDir, "toolbox")
            dir.mkdirs()
            val bin = File(dir, "busybox")
            if (!bin.exists() || bin.length() < 100000) {
                context.assets.open("toolbox/busybox").use { inp ->
                    bin.outputStream().use { out -> inp.copyTo(out) }
                }
            }
            bin.setExecutable(true)
            ready = true
            bin
        } catch (e: Exception) {
            null
        }
    }

    fun run(context: Context, cmd: String): String {
        val bin = ensure(context) ?: return "ERR: toolbox no disponible"
        return try {
            val p = ProcessBuilder(bin.absolutePath, "sh", "-c", cmd)
                .redirectErrorStream(true)
                .start()
            val out = p.inputStream.readBytes().toString(Charsets.UTF_8)
            p.waitFor(8, TimeUnit.SECONDS)
            out.ifBlank { "(sin salida)" }
        } catch (e: Exception) {
            "ERR: ${e.message}"
        }
    }
}
