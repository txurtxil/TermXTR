package com.example.linux_container

import android.content.Context
import java.io.File
import java.util.concurrent.TimeUnit

// v2.65.0 Atlas Toolbox - lanzador nativo: libxtrlauncher.so hace
// execve del shim con argv[0]="busybox" (el multi-call de busybox
// exige prefijo "busybox" en argv[0]; ProcessBuilder no lo permite).

object Toolbox {
    @Volatile
    private var ready = false

    private fun dir(context: Context): String =
        context.applicationInfo.nativeLibraryDir

    private fun busybox(context: Context): File =
        File(dir(context), "libbusybox.so")

    private fun launcher(context: Context): File =
        File(dir(context), "libxtrlauncher.so")

    private fun ensure(context: Context): Boolean {
        if (ready) return true
        return try {
            val ok = busybox(context).exists() && launcher(context).exists()
            if (ok) {
                busybox(context).setExecutable(true)
                launcher(context).setExecutable(true)
                File(dir(context), "libbusyboxapplets.so").setExecutable(true)
                File(dir(context), "libandroid-selinux.so").setExecutable(true)
                File(dir(context), "libpcre2-8.so").setExecutable(true)
                ready = true
            }
            ok
        } catch (e: Exception) {
            false
        }
    }

    fun run(context: Context, cmd: String): String {
        if (!ensure(context)) return "ERR: launcher o busybox no instalados"
        return try {
            val pb = ProcessBuilder(
                launcher(context).absolutePath,
                busybox(context).absolutePath,
                cmd
            )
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
