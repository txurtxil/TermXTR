package com.example.linux_container

import android.content.Context
import java.io.File
import java.util.concurrent.TimeUnit

// v2.67.0 Atlas Toolbox - doble motor: 1) busybox Bionic embebido;
// 2) fallback a toybox/sh del SISTEMA (binarios compilados por el OEM
// para este dispositivo: ISA/BTI/alineacion siempre correctas).
// La sonda decide una sola vez; si el busybox SIGILLea -> toybox.

object Toolbox {
    @Volatile
    private var probed = false

    @Volatile
    private var busyboxOk = false

    private fun dir(context: Context): String =
        context.applicationInfo.nativeLibraryDir

    fun engine(): String =
        if (busyboxOk) "busybox embebido" else "toybox del sistema"

    private fun runRaw(
        context: Context,
        prog: String,
        args: List<String>,
        env: Map<String, String>
    ): String {
        return try {
            val pb = ProcessBuilder(prog, *args.toTypedArray())
                .redirectErrorStream(true)
                .directory(File(dir(context)))
            pb.environment().putAll(env)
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

    private fun runBusybox(context: Context, cmd: String): String {
        val d = dir(context)
        File(d, "libbusybox.so").setExecutable(true)
        File(d, "libxtrlauncher.so").setExecutable(true)
        return runRaw(
            context,
            File(d, "libxtrlauncher.so").absolutePath,
            listOf(File(d, "libbusybox.so").absolutePath, cmd),
            mapOf(
                "LD_LIBRARY_PATH" to d,
                "PATH" to d
            )
        )
    }

    private fun runSh(context: Context, cmd: String): String {
        return runRaw(
            context,
            "/system/bin/sh",
            listOf("-c", cmd),
            mapOf(
                "PATH" to "/system/bin:/system/xbin:/product/bin:" +
                        (System.getenv("PATH") ?: "")
            )
        )
    }

    fun run(context: Context, cmd: String): String {
        if (!probed) {
            probed = true
            val t = runBusybox(context, "echo OK")
            busyboxOk = t.startsWith("rc=0") && "OK" in t
        }
        return if (busyboxOk) runBusybox(context, cmd)
        else runSh(context, cmd)
    }
}
