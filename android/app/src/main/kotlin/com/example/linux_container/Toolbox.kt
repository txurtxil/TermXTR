package com.example.linux_container

import android.content.Context
import java.io.File
import java.util.concurrent.TimeUnit

// v2.59.0 Atlas Toolbox - Linux ARM embebido v2: el binario viaja como
// libbusybox.so en jniLibs (AGP lo instala en nativeLibraryDir, que SI
// es ejecutable; files/ es noexec en Android moderno -> error=13).
// extractNativeLibs=true ya esta en el manifest.

object Toolbox {
    @Volatile
    private var ready = false

    private fun bin(context: Context): File =
        File(context.applicationInfo.nativeLibraryDir, "libbusybox.so")

    private fun ensure(context: Context): File? {
        if (ready) return bin(context)
        return try {
            val b = bin(context)
            if (b.exists()) {
                b.setExecutable(true)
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
            val p = ProcessBuilder(b.absolutePath, "sh", "-c", cmd)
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
