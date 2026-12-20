package dev.linwood.lw_sysapi

import android.content.ClipDescription.compareMimeTypes
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.res.AssetFileDescriptor
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Bundle
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.util.UUID


class LwSysapiClipboardProvider : ContentProvider() {

    data class ClipboardItemFormat(val mimeType: String, val data: ByteArray)

    companion object {
        private const val CLIP_DIR_NAME = "lw_sysapi_clipboard"

        private const val METADATA_NAME = "meta.json"

        private const val MIMETYPES_JSON_KEY = "mimeTypes"

        @Volatile
        private var clipboardDir: File? = null

        @Synchronized
        fun add(context: Context, formats: List<ClipboardItemFormat>): String {
            val clipboardDir = getOrCreateClipboardDir(context)
            val id = UUID.randomUUID().toString()
            val entryDir = File(clipboardDir, id).apply { mkdir() }
            val mimes = mutableListOf<String>()
            for (format in formats) {
                File(entryDir, encodeMimeType(format.mimeType)).writeBytes(format.data)
                mimes.add(format.mimeType)
            }
            val obj = JSONObject()
                .put(MIMETYPES_JSON_KEY, JSONArray(mimes))
            entryDir.resolve(METADATA_NAME)
                .writeText(obj.toString())
            return id
        }

        @Synchronized
        private fun getOrCreateClipboardDir(context: Context): File =
            clipboardDir ?: File(context.cacheDir, CLIP_DIR_NAME)
                .apply { mkdirs() }.also { clipboardDir = it }

        @Synchronized
        private fun getEntryDir(uri: Uri): File? {
            if (clipboardDir == null) return null
            val id = uri.lastPathSegment ?: return null
            if (id.contains("..")) return null
            return File(clipboardDir, id).takeIf {
                it.isDirectory
            }
        }

        @Synchronized
        private fun getPrimaryMime(entryDir: File): String? {
            return try {
                JSONObject(File(entryDir, METADATA_NAME).readText())
                    .getJSONArray(MIMETYPES_JSON_KEY).getString(0)
            } catch (_: Exception) {
                null
            }
        }

        private fun encodeMimeType(mimeType: String): String {
            return mimeType.replace("/", "%2F")
        }
    }

    override fun onCreate(): Boolean {
        if (context != null) {
            getOrCreateClipboardDir(context!!)
            return true
        }
        return false
    }

    override fun getStreamTypes(uri: Uri, mimeTypeFilter: String): Array<String>? {
        try {
            val entryDir = getEntryDir(uri) ?: return null
            val mimes = JSONObject(File(entryDir, METADATA_NAME).readText())
                .getJSONArray(MIMETYPES_JSON_KEY)
            val mimeList = mutableListOf<String>()
            for (i in 0 until mimes.length()) {
                val mime = mimes.getString(i)
                if (compareMimeTypes(mime, mimeTypeFilter))
                    mimeList.add(mime)
            }
            if (mimeList.isEmpty()) return null
            return mimeList.toTypedArray()
        } catch (_: Exception) {
            return null
        }
    }


    override fun openTypedAssetFile(
        uri: Uri,
        mimeTypeFilter: String,
        opts: Bundle?,
    ): AssetFileDescriptor {
        val entryDir = getEntryDir(uri) ?: throw FileNotFoundException(uri.toString())
        try {
            val mimes = JSONObject(File(entryDir, METADATA_NAME).readText())
                .getJSONArray(MIMETYPES_JSON_KEY)
            for (i in 0 until mimes.length()) {
                val mime = mimes.getString(i)
                if (compareMimeTypes(mime, mimeTypeFilter))
                    return AssetFileDescriptor(
                        ParcelFileDescriptor.open(
                            File(entryDir, encodeMimeType(mime)),
                            ParcelFileDescriptor.MODE_READ_ONLY
                        ),
                        0,
                        AssetFileDescriptor.UNKNOWN_LENGTH
                    )
            }
        } catch (_: Exception) {
            throw FileNotFoundException(uri.toString())
        }
        throw FileNotFoundException(uri.toString())
    }

    override fun getType(uri: Uri): String? {
        val entryDir = getEntryDir(uri) ?: return null
        return getPrimaryMime(entryDir)
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (!mode.contains("r")) throw FileNotFoundException(uri.toString())
        val entryDir = getEntryDir(uri) ?: throw FileNotFoundException(uri.toString())
        val mime = getPrimaryMime(entryDir) ?: throw FileNotFoundException(uri.toString())
        return ParcelFileDescriptor.open(
            File(entryDir, encodeMimeType(mime)),
            ParcelFileDescriptor.MODE_READ_ONLY
        )
    }

    override fun query(
        uri: Uri,
        projection: Array<out String?>?,
        queryArgs: Bundle?,
        cancellationSignal: CancellationSignal?
    ): Cursor? {
        val entryDir = getEntryDir(uri) ?: return null
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        return MatrixCursor(columns).apply {
            newRow().apply {
                for (column in columns) {
                    when (column) {
                        OpenableColumns.DISPLAY_NAME -> add(uri.lastPathSegment)
                        OpenableColumns.SIZE -> {
                            val mime = getPrimaryMime(entryDir)
                            if (mime != null)
                                add(File(entryDir, encodeMimeType(mime)).length())
                            else add(null)
                        }

                        else -> add(null)
                    }
                }
            }
        }
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? {
        return query(uri, projection, Bundle.EMPTY, null)
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0
}