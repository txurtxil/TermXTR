package com.example.linux_container

import android.content.Context
import java.io.File
import java.util.concurrent.TimeUnit

// v2.69.0 Atlas Toolbox - consola del SISTEMA (toybox + mksh). La
// cadena busybox embebida se elimino: ISA incompatible (SIGILL) y
// sin root no hay arreglo. Comandos de red (ip neigh/route) vetados
// por SELinux para apps: fuera del alcance por diseno de Android.

object Toolbox {
    fun engine(): String = "toybox del sistema"

    fun run(context: Context, cmd: String): String {
        return try {
            val pb = ProcessBuilder("/system/bin/sh", "-c", cmd)
                .redirectErrorStream(true)
                .directory(File(context.applicationInfo.nativeLibraryDir))
            pb.environment()["PATH"] =
                "/system/bin:/system/xbin:/product/bin:" +
                        (System.getenv("PATH") ?: "")
            pb.environment()["HOME"] = context.filesDir.absolutePath
            val p = pb.start()
            val out = p.inputStream.readBytes().toString(Charsets.UTF_8)
            val done = p.waitFor(10, TimeUnit.SECONDS)
            val rc = if (done) p.exitValue() else -999
            "rc=$rc\n" + out.ifBlank { "(sin salida)" }
        } catch (e: Exception) {
            "ERR: ${e.message}"
        }
    }
}
