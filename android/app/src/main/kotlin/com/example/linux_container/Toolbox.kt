package com.example.linux_container

import android.content.Context
import java.io.File
import java.util.concurrent.TimeUnit

// v2.60.0 Atlas Toolbox - busybox BIONIC (Termux/NDK r29, Android 24+).
// jniLibs: libtbbx.so (binario) + libbusybox.so.1.38.0 (libreria de
// applets). libc.so la provee el sistema (/system/lib64).
// files/ es noexec; nativeLibraryDir si ejecuta.

object Toolbox {
    @Volatile
    private var ready = false

    private fun dir(context: Context): String =
        context.applicationInfo.nativeLibraryDir

    private fun bin(context: Context): File =
        File(dir(context), "libtbbx.so")

    private fun ensure(context: Context): File? {
        if (ready) return bin(context)
        return try {
            val b = bin(context)
            if (b.exists()) {
                b.setExecutable(true)
                File(dir(context), "libbusybox.so.1.38.0").setExecutable(true)
                ready = true
                b
            } else {
                null
            }
        } catch (e: Exception) {
            null
        }
    }

    // Devuelve "rc=<codigo>\n<salida>" para diagnostico visible.
    fun run(context: Context, cmd: String): String {
        val b = ensure(context) ?: return "ERR: libtbbx.so no instalado"
        return try {
            val pb = ProcessBuilder(b.absolutePath, "sh", "-c", cmd)
                .redirectErrorStream(true)
                .directory(File(dir(context)))
            pb.environment()["LD_LIBRARY_PATH"] = dir(context)
            pb.environment()["PATH"] = dir(context)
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
