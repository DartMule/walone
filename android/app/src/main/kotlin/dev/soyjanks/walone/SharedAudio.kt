package dev.soyjanks.walone

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

object SharedAudio {
    private val worker = Executors.newSingleThreadExecutor()

    fun directory(context: Context) = File(context.noBackupFilesDir, "Incoming")

    @Suppress("DEPRECATION")
    fun receive(context: Context, intent: Intent, finished: (Boolean) -> Unit) {
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) return
        worker.execute {
            val result = runCatching {
                require(intent.type?.startsWith("audio/") == true)
                val sources = if (intent.action == Intent.ACTION_SEND) {
                    listOfNotNull(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
                } else {
                    intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
                }
                val uris = sources.ifEmpty {
                    val clip = requireNotNull(intent.clipData)
                    require(clip.itemCount in 1..50)
                    List(clip.itemCount) { requireNotNull(clip.getItemAt(it).uri) }
                }
                require(uris.size in 1..50)
                copy(context, uris)
            }
            finished(result.isSuccess)
        }
    }

    private fun copy(context: Context, sources: List<Uri>) {
        val inbox = directory(context)
        val id = UUID.randomUUID().toString()
        val staging = File(inbox, ".$id.partial")
        check(staging.mkdirs())
        try {
            val resolver = context.contentResolver
            var remaining = 2_147_483_648L
            val buffer = ByteArray(65536)
            sources.forEachIndexed { index, uri ->
                require(uri.scheme == "content")
                val authority = requireNotNull(uri.authority)
                require('@' !in authority)
                @Suppress("DEPRECATION")
                val provider = context.packageManager.resolveContentProvider(authority, 0)
                require(provider?.applicationInfo?.uid != context.applicationInfo.uid)
                val column = OpenableColumns.DISPLAY_NAME
                val display = resolver.query(uri, arrayOf(column), null, null, null)?.use {
                    if (it.moveToFirst()) it.getString(it.getColumnIndexOrThrow(column)) else null
                }
                var name = display?.substringAfterLast('/')?.substringAfterLast('\\')
                    ?.takeUnless { it.isBlank() || it == "." || it == ".." } ?: "Audio"
                if (!name.contains('.')) {
                    val ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(resolver.getType(uri))
                    name += "." + requireNotNull(ext)
                }
                val folder = File(staging, index.toString())
                check(folder.mkdir())
                val target = File(folder, name)
                requireNotNull(resolver.openInputStream(uri)).use { input ->
                    target.outputStream().use { output ->
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            remaining -= count
                            require(remaining >= 0)
                            output.write(buffer, 0, count)
                        }
                    }
                }
                check(target.length() > 0)
            }
            check(staging.renameTo(File(inbox, id)))
        } finally {
            staging.deleteRecursively()
        }
    }
}
