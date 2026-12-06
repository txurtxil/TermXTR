package com.example.linux_container

import android.content.Context
import java.io.File
import java.util.concurrent.TimeUnit

// v2.63.0 Atlas Toolbox - busybox Bionic, despacho correcto de applets:
// argv[0] debe contener "busybox" o el multi-call no encuentra applets
// (rc=127 "applet not found"). Se crea un symlink "busybox" en filesDir
// apuntando al binario de nativeLibraryDir (noexec se evalua en el
// destino del symlink, que si es ejecutable).

object Toolbox {
    @Volatile
    private var ready = false

    private fun dir(context: Context): String =
        context.applicationInfo.nativeLibraryDir

    private fun link(context: Context): File =
        File(context.filesDir, "toolbox/busybox")

    private fun ensure(context: Context): File? {
        if (ready) return link(context)
        return try {
            val real = File(dir(context), "libtbbx.so")
            val l = link(context)
            l.parentFile?.mkdirs()
            if (!l.exists()) {
                java.nio.file.Files.createSymbolicLink(
                    l.toPath(), real.toPath()
                )
            }
            if (l.exists() || l.canonicalFile.exists()) {
                ready = true
                l
            } else {
                null
            }
        } catch (e: Exception) {
            null
        }
    }

    // Devuelve "rc=<codigo>\n<salida>".
    fun run(context: Context, cmd: String): String {
        val l = ensure(context) ?: return "ERR: symlink busybox no creado"
        return try {
            val pb = ProcessBuilder(l.absolutePath, "sh", "-c", cmd)
                .redirectErrorStream(true)
                .directory(File(dir(context)))
            pb.environment()["LD_LIBRARY_PATH"] = dir(context)
            pb.environment()["PATH"] = l.parent + ":" + dir(context)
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
