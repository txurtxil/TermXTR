package com.example.linux_container

import android.content.Context
import java.io.File
import java.util.concurrent.TimeUnit

// v2.64.0 Atlas Toolbox - sin symlinks: el SHIM se llama libbusybox.so
// (argv[0] contiene "busybox" -> multi-call correcto) y la libreria de
// applets viaja como libbusyboxapplets.so (DT_NEEDED parcheado, 20
// bytes). Todo en nativeLibraryDir (ejecutable); files/ es noexec y
// bloquea tambien a sus symlinks.

object Toolbox {
    @Volatile
    private var ready = false

    private fun dir(context: Context): String =
        context.applicationInfo.nativeLibraryDir

    private fun bin(context: Context): File =
        File(dir(context), "libbusybox.so")

    private fun ensure(context: Context): File? {
        if (ready) return bin(context)
        return try {
            val b = bin(context)
            if (b.exists()) {
                b.setExecutable(true)
                File(dir(context), "libbusyboxapplets.so").setExecutable(true)
                File(dir(context), "libandroid-selinux.so").setExecutable(true)
                File(dir(context), "libpcre2-8.so").setExecutable(true)
                ready = true
                b
            } else {
                null
            }
        } catch (e: Exception) {
            null
        }
    }

    fun run(context: Context, cmd: String): String {
        val b = ensure(context) ?: return "ERR: libbusybox.so no instalado"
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
