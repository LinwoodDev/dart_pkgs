package dev.linwood.lw_sysapi

import android.content.ClipDescription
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
import android.webkit.MimeTypeMap
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.util.UUID

class LwSysapiClipboardProvider : ContentProvider() {

    data class ClipboardItemFormat(val mimeType: String, val data: ByteArray) {
        override fun equals(other: Any?): Boolean =
            this === other || (other is ClipboardItemFormat &&
                    mimeType == other.mimeType && data.contentEquals(other.data))

        override fun hashCode(): Int = 31 * mimeType.hashCode() + data.contentHashCode()
    }

    private class Entry(val dir: File, val mimeTypes: List<String>) {
        val id: String get() = dir.name
        val primaryMimeType: String get() = mimeTypes.first()

        fun dataFile(index: Int): File = File(dir, index.toString())

        fun indexOfMatching(mimeTypeFilter: String): Int =
            mimeTypes.indexOfFirst { ClipDescription.compareMimeTypes(it, mimeTypeFilter) }
    }

    companion object {
        private const val CLIP_DIR_NAME = "lw_sysapi_clipboard"
        private const val METADATA_NAME = "meta.json"
        private const val MIMETYPES_JSON_KEY = "mimeTypes"
        private const val TEMP_PREFIX = "."
        private const val CLIPBOARD_ENTRY_LIMIT = 20

        private val DEFAULT_PROJECTION =
            arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)

        private val ID_REGEX =
            Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

        private val writeLock = Any()

        fun add(context: Context, formats: List<ClipboardItemFormat>): String {
            val unique = formats.distinctBy { it.mimeType }
            require(unique.isNotEmpty())

            val id = UUID.randomUUID().toString()
            synchronized(writeLock) {
                val clipDir = clipDir(context).apply { mkdirs() }
                val tmpDir = File(clipDir, TEMP_PREFIX + id)
                try {
                    if (!tmpDir.mkdir()) throw IOException(id)
                    unique.forEachIndexed { index, format ->
                        File(tmpDir, index.toString()).writeBytes(format.data)
                    }
                    val meta = JSONObject()
                        .put(MIMETYPES_JSON_KEY, JSONArray(unique.map { it.mimeType }))
                    File(tmpDir, METADATA_NAME).writeText(meta.toString())
                    val published = File(clipDir, id)
                    if (!tmpDir.renameTo(published))
                        throw IOException(id)
                    published.setLastModified(System.currentTimeMillis())
                    trim(clipDir)
                } catch (e: Exception) {
                    tmpDir.deleteRecursively()
                    throw e
                }
            }
            return id
        }

        private fun trim(clipDir: File) {
            val children = clipDir.listFiles() ?: return
            val (temp, entries) = children.partition { it.name.startsWith(TEMP_PREFIX) }
            temp.forEach { it.deleteRecursively() }
            entries
                .sortedByDescending { it.lastModified() }
                .drop(CLIPBOARD_ENTRY_LIMIT)
                .forEach { it.deleteRecursively() }

        }

        private fun clipDir(context: Context): File = File(context.cacheDir, CLIP_DIR_NAME)
    }

    override fun getStreamTypes(uri: Uri, mimeTypeFilter: String): Array<String>? =
        findEntry(uri)?.mimeTypes
            ?.filter { ClipDescription.compareMimeTypes(it, mimeTypeFilter) }
            ?.takeIf { it.isNotEmpty() }
            ?.toTypedArray()

    override fun openTypedAssetFile(
        uri: Uri,
        mimeTypeFilter: String,
        opts: Bundle?,
    ): AssetFileDescriptor {
        val entry = findEntry(uri) ?: throw FileNotFoundException(uri.toString())
        val index = entry.indexOfMatching(mimeTypeFilter)
        if (index < 0)
            throw FileNotFoundException(uri.toString())

        val pfd = ParcelFileDescriptor.open(
            entry.dataFile(index),
            ParcelFileDescriptor.MODE_READ_ONLY
        )
        return try {
            AssetFileDescriptor(pfd, 0, AssetFileDescriptor.UNKNOWN_LENGTH)
        } catch (_: Exception) {
            pfd.close()
            throw FileNotFoundException(uri.toString())
        }
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (!mode.contains("r")) throw FileNotFoundException(uri.toString())
        val entry = findEntry(uri) ?: throw FileNotFoundException(uri.toString())
        return ParcelFileDescriptor.open(
            entry.dataFile(0),
            ParcelFileDescriptor.MODE_READ_ONLY
        )
    }

    override fun query(
        uri: Uri,
        projection: Array<out String?>?,
        queryArgs: Bundle?,
        cancellationSignal: CancellationSignal?
    ): Cursor? {
        val entry = findEntry(uri) ?: return null
        val columns = projection ?: DEFAULT_PROJECTION
        return MatrixCursor(columns).apply {
            newRow().apply {
                for (column in columns) {
                    when (column) {
                        OpenableColumns.DISPLAY_NAME -> add(displayName(entry))
                        OpenableColumns.SIZE -> {
                            val primaryDataFile = entry.dataFile(0)
                            if (primaryDataFile.exists()) add(primaryDataFile.length())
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

    override fun getType(uri: Uri): String? = findEntry(uri)?.primaryMimeType

    override fun onCreate(): Boolean = true

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0

    private fun findEntry(uri: Uri): Entry? {
        val id = uri.lastPathSegment?.takeIf { ID_REGEX.matches(it) } ?: return null
        val ctx = context ?: return null
        val entryDir = File(clipDir(ctx), id)
        return try {
            val array = JSONObject(File(entryDir, METADATA_NAME).readText())
                .getJSONArray(MIMETYPES_JSON_KEY)
            val mimeTypes = List(array.length()) { array.getString(it) }
            if (mimeTypes.isEmpty()) null else Entry(entryDir, mimeTypes)
        } catch (_: Exception) {
            null
        }
    }

    private fun displayName(entry: Entry): String {
        val ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(entry.primaryMimeType)
        return if (ext != null) "${entry.id}.$ext" else entry.id
    }
}