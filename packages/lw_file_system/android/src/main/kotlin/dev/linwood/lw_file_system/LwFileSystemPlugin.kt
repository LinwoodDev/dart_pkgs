package dev.linwood.lw_file_system

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.provider.DocumentsContract
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry.ActivityResultListener
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

class LwFileSystemPlugin : FlutterPlugin, MethodCallHandler, ActivityAware, ActivityResultListener {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    @Volatile private var activity: Activity? = null
    @Volatile private var pendingDirectoryResult: Result? = null
    private val nextSessionId = AtomicLong()
    private val openReads = ConcurrentHashMap<Long, InputStream>()
    private val openWrites = ConcurrentHashMap<Long, SafWrite>()

    private data class SafWrite(val uri: Uri, val output: OutputStream, val created: Boolean)

    private val contentResolver: ContentResolver
        get() = context.contentResolver

    private data class SafRoot(
        val treeUri: Uri,
        val basePath: String
    )

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(
            binding.binaryMessenger,
            CHANNEL,
            StandardMethodCodec.INSTANCE,
            binding.binaryMessenger.makeBackgroundTaskQueue()
        )
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        openReads.values.forEach { runCatching { it.close() } }
        openReads.clear()
        openWrites.values.forEach { runCatching { closeWrite(it, commit = false) } }
        openWrites.clear()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_DIRECTORY_REQUEST) return false

        val result = pendingDirectoryResult ?: return true
        pendingDirectoryResult = null

        val uri = data?.data

        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return true
        }

        val flags = data.flags and (
            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )

        try {
            contentResolver.takePersistableUriPermission(uri, flags)
        } catch (_: SecurityException) {
        }

        result.success(uri.toString())
        return true
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        try {
            when (call.method) {
                "pickDirectory" -> activity?.runOnUiThread { pickDirectory(result) }
                    ?: result.error("no_activity", "No activity attached.", null)

                "releasePersistableUriPermission" -> {
                    val uri = Uri.parse(
                        call.argument<String>("uri")
                            ?: throw IllegalArgumentException("Missing uri")
                    )

                    releasePersistableUriPermission(uri)
                    result.success(null)
                }

                "safCanRead" -> {
                    val root = call.safRoot()
                    result.success(resolveDocument(root.treeUri, root.basePath) != null)
                }

                "safExists" -> {
                    val root = call.safRoot()
                    result.success(resolveDocument(root.treeUri, call.fullPath()) != null)
                }

                "safCreateDirectory" -> {
                    val root = call.safRoot()
                    ensureDirectory(root.treeUri, call.fullPath())
                    result.success(null)
                }

                "safReadAsset" -> {
                    val root = call.safRoot()
                    val path = call.fullPath()
                    val uri = resolveDocument(root.treeUri, path)

                    result.success(
                        uri?.let {
                            entityMap(
                                treeUri = root.treeUri,
                                uri = it,
                                path = path,
                                readData = call.argument<Boolean>("readData") == true,
                                includeChildren = true,
                                virtualBasePath = root.basePath
                            )
                        }
                    )
                }

                "safOpenRead" -> {
                    val root = call.safRoot()
                    val uri = resolveDocument(root.treeUri, call.fullPath())
                        ?: throw IOException("Could not resolve document: ${call.fullPath()}")
                    val input = contentResolver.openInputStream(uri)
                        ?: throw IOException("Could not open document: ${call.fullPath()}")
                    val id = nextSessionId.incrementAndGet()
                    openReads[id] = input
                    result.success(id)
                }

                "safReadChunk" -> {
                    val id = call.argument<Number>("id")?.toLong()
                        ?: throw IllegalArgumentException("Missing id")
                    val input = openReads[id]
                        ?: throw IllegalArgumentException("Unknown read session")
                    val buffer = ByteArray(SAF_READ_CHUNK_SIZE)
                    val count = input.read(buffer)
                    result.success(
                        when {
                            count < 0 -> ByteArray(0)
                            count == buffer.size -> buffer
                            else -> buffer.copyOf(count)
                        }
                    )
                }

                "safCloseRead" -> {
                    call.argument<Number>("id")?.toLong()?.let { id ->
                        openReads.remove(id)?.close()
                    }
                    result.success(null)
                }

                "safListDirectory" -> {
                    val root = call.safRoot()

                    result.success(
                        listDirectory(
                            treeUri = root.treeUri,
                            path = call.fullPath(),
                            readData = call.argument<Boolean>("readData") == true,
                            virtualBasePath = root.basePath
                        )
                    )
                }

                "safOpenWrite" -> {
                    val root = call.safRoot()
                    val write = openWrite(root.treeUri, call.fullPath())
                    val id = nextSessionId.incrementAndGet()
                    openWrites[id] = write
                    result.success(id)
                }

                "safWriteChunk" -> {
                    val id = call.argument<Number>("id")?.toLong()
                        ?: throw IllegalArgumentException("Missing id")
                    val write = openWrites[id]
                        ?: throw IllegalArgumentException("Unknown write session")
                    val data = call.argument<ByteArray>("data")
                        ?: throw IllegalArgumentException("Missing data")
                    write.output.write(data)
                    result.success(null)
                }

                "safCloseWrite" -> {
                    call.argument<Number>("id")?.toLong()?.let { id ->
                        openWrites.remove(id)?.let {
                            closeWrite(it, commit = call.argument<Boolean>("commit") == true)
                        }
                    }
                    result.success(null)
                }

                "safWriteFile" -> {
                    val root = call.safRoot()
                    writeFile(
                        treeUri = root.treeUri,
                        path = call.fullPath(),
                        data = call.argument<ByteArray>("data") ?: ByteArray(0)
                    )
                    result.success(null)
                }

                "safDeleteAsset" -> {
                    val root = call.safRoot()

                    resolveDocument(root.treeUri, call.fullPath())?.let {
                        DocumentsContract.deleteDocument(contentResolver, it)
                    }

                    result.success(null)
                }

                "safMoveAsset" -> {
                    val root = call.safRoot()

                    result.success(
                        moveAsset(
                            treeUri = root.treeUri,
                            sourcePath = call.fullPath(),
                            targetPath = joinPaths(
                                root.basePath,
                                call.argument<String>("newPath")
                                    ?: throw IllegalArgumentException("Missing newPath")
                            )
                        )
                    )
                }

                "safReadAbsolute" -> {
                    val rawUri = Uri.parse(
                        call.argument<String>("uri")
                            ?: throw IllegalArgumentException("Missing uri")
                    )

                    val root = parseSafRoot(rawUri)
                    val relativePath = call.argument<String>("path")

                    val inputUri = if (relativePath != null) {
                        resolveDocument(root.treeUri, joinPaths(root.basePath, relativePath))
                            ?: throw IOException("Could not resolve document: $relativePath")
                    } else if (root.basePath.isNotEmpty()) {
                        resolveDocument(root.treeUri, root.basePath)
                            ?: throw IOException("Could not resolve document: ${root.basePath}")
                    } else {
                        rawUri
                    }

                    contentResolver.openInputStream(inputUri).use { inputStream ->
                        result.success(inputStream?.readBytes())
                    }
                }

                "safResolveUri" -> {
                    val root = call.safRoot()
                    val uri = resolveDocument(root.treeUri, call.fullPath())
                    result.success(uri?.toString())
                }

                "importPathToSaf" -> {
                    val source = File(
                        call.argument<String>("sourcePath")
                            ?: throw IllegalArgumentException("Missing sourcePath")
                    )

                    if (!source.exists()) {
                        result.success(false)
                        return
                    }

                    val root = call.safRoot()
                    val copied = mutableListOf<File>()
                    copyPathToSaf(source, root.treeUri, root.basePath, copied)
                    // Never re-enumerate and delete entries that appeared after the copy.
                    for (file in copied) {
                        if (!file.delete() && (file != source || !file.isDirectory ||
                                file.listFiles()?.isEmpty() != true)) {
                            throw IOException("Could not remove source: $file")
                        }
                    }

                    result.success(true)
                }

                "exportSafToPath" -> {
                    val root = call.safRoot()

                    copySafToPath(
                        treeUri = root.treeUri,
                        sourcePath = root.basePath,
                        target = File(
                            call.argument<String>("targetPath")
                                ?: throw IllegalArgumentException("Missing targetPath")
                        )
                    )

                    result.success(true)
                }

                "copySafToSaf" -> {
                    val sourceRoot = parseSafRoot(
                        Uri.parse(
                            call.argument<String>("sourceRootUri")
                                ?: throw IllegalArgumentException("Missing sourceRootUri")
                        )
                    )

                    val targetRoot = parseSafRoot(
                        Uri.parse(
                            call.argument<String>("targetRootUri")
                                ?: throw IllegalArgumentException("Missing targetRootUri")
                        )
                    )

                    copySafToSaf(
                        sourceTreeUri = sourceRoot.treeUri,
                        sourcePath = sourceRoot.basePath,
                        targetTreeUri = targetRoot.treeUri,
                        targetPath = targetRoot.basePath
                    )

                    result.success(true)
                }

                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            result.error("saf_error", error.message, null)
        }
    }

    private fun MethodCall.safRoot(): SafRoot {
        val rawUri = Uri.parse(
            argument<String>("rootUri")
                ?: throw IllegalArgumentException("Missing rootUri")
        )

        return parseSafRoot(rawUri)
    }

    private fun MethodCall.fullPath(): String {
        val root = safRoot()
        val requestedPath = normalizePath(argument<String>("path"))
        return joinPaths(root.basePath, requestedPath)
    }

    private fun pickDirectory(result: Result) {
        val currentActivity = activity

        if (currentActivity == null) {
            result.error("no_activity", "An activity is required to pick a directory.", null)
            return
        }

        if (pendingDirectoryResult != null) {
            result.error("already_active", "A directory picker is already active.", null)
            return
        }

        pendingDirectoryResult = result

        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
            )
        }

        currentActivity.startActivityForResult(intent, PICK_DIRECTORY_REQUEST)
    }

    private fun releasePersistableUriPermission(uri: Uri) {
        val root = parseSafRoot(uri)
        val readFlag = Intent.FLAG_GRANT_READ_URI_PERMISSION
        val writeFlag = Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        val flags = readFlag or writeFlag

        try {
            contentResolver.releasePersistableUriPermission(root.treeUri, flags)
        } catch (_: SecurityException) {
            releasePersistableUriPermission(root.treeUri, readFlag)
            releasePersistableUriPermission(root.treeUri, writeFlag)
        }
    }

    private fun releasePersistableUriPermission(uri: Uri, flags: Int) {
        try {
            contentResolver.releasePersistableUriPermission(uri, flags)
        } catch (_: SecurityException) {
        }
    }

    private fun parseSafRoot(uri: Uri): SafRoot {
        val encodedPath = uri.encodedPath ?: return SafRoot(uri, "")

        val encodedSegments = encodedPath
            .split("/")
            .filter { it.isNotEmpty() }

        val treeIndex = encodedSegments.indexOf("tree")

        if (treeIndex < 0 || treeIndex + 1 >= encodedSegments.size) {
            return SafRoot(uri, "")
        }

        val encodedTreeId = encodedSegments[treeIndex + 1]

        val realTreeUri = uri.buildUpon()
            .encodedPath("/tree/$encodedTreeId")
            .encodedQuery(null)
            .fragment(null)
            .build()

        val extraPath = encodedSegments
            .drop(treeIndex + 2)
            .joinToString("/") { Uri.decode(it) }

        return SafRoot(
            treeUri = realTreeUri,
            basePath = normalizePath(extraPath)
        )
    }

    private fun normalizePath(path: String?): String {
        if (path == null || path == "/" || path == ".") return ""

        var normalized = path.replace('\\', '/')

        while (normalized.startsWith("/")) {
            normalized = normalized.substring(1)
        }

        return normalized
            .split("/")
            .filter { it.isNotEmpty() && it != "." }
            .joinToString("/")
    }

    private fun joinPaths(first: String, second: String): String {
        val a = normalizePath(first)
        val b = normalizePath(second)

        return when {
            a.isEmpty() -> b
            b.isEmpty() -> a
            else -> "$a/$b"
        }
    }

    private fun stripBasePath(basePath: String, fullPath: String): String {
        val base = normalizePath(basePath)
        val path = normalizePath(fullPath)

        if (base.isEmpty()) return path
        if (path == base) return ""
        if (path.startsWith("$base/")) return path.substring(base.length + 1)

        return path
    }

    private fun treeDocumentUri(treeUri: Uri): Uri =
        DocumentsContract.buildDocumentUriUsingTree(
            treeUri,
            DocumentsContract.getTreeDocumentId(treeUri)
        )

    private inline fun <T> readChildren(parentUri: Uri, read: (Cursor) -> T): T {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            parentUri,
            DocumentsContract.getDocumentId(parentUri)
        )
        val cursor = query(
            childrenUri,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME
            )
        ) ?: throw IOException("Could not list directory: $parentUri")
        return cursor.use {
            // Incomplete provider results cannot establish absence or a complete copy.
            val extras = it.extras
            if (extras?.getBoolean(DocumentsContract.EXTRA_LOADING) == true ||
                extras?.getString(DocumentsContract.EXTRA_ERROR) != null
            ) {
                throw IOException("Incomplete directory listing: $parentUri")
            }
            read(it)
        }
    }

    private fun findChild(parentUri: Uri, name: String): Uri? {
        readChildren(parentUri) { cursor ->
            while (cursor.moveToNext()) {
                if (name == cursor.getString(1)) {
                    return DocumentsContract.buildDocumentUriUsingTree(
                        parentUri,
                        cursor.getString(0)
                    )
                }
            }
        }

        return null
    }

    private fun resolveDocument(treeUri: Uri, path: String): Uri? {
        var current: Uri? = treeDocumentUri(treeUri)
        val normalized = normalizePath(path)

        if (normalized.isEmpty()) return current

        for (part in normalized.split("/")) {
            if (part.isEmpty()) continue

            current = current?.let { findChild(it, part) } ?: return null
        }

        return current
    }

    private fun ensureDirectory(treeUri: Uri, path: String, createOnly: Boolean = false): Uri {
        var current = treeDocumentUri(treeUri)
        val normalized = normalizePath(path)

        if (normalized.isEmpty()) return current

        val parts = normalized.split("/")
        for ((index, part) in parts.withIndex()) {
            val existing = findChild(current, part)
            if (createOnly && index == parts.lastIndex && existing != null) {
                throw IOException("Destination already exists: $path")
            }
            val child = existing ?: DocumentsContract.createDocument(
                contentResolver,
                current,
                DocumentsContract.Document.MIME_TYPE_DIR,
                part
            ) ?: throw IOException("Could not create directory: $part")
            if (existing == null && findChild(current, part) != child) {
                throw IOException("Could not verify directory: $part")
            }

            if (!isDirectory(child)) {
                throw IOException("Path segment is not a directory: $part")
            }

            current = child
        }

        return current
    }

    private fun parentPath(path: String): String {
        val normalized = normalizePath(path)
        val index = normalized.lastIndexOf("/")
        return if (index < 0) "" else normalized.substring(0, index)
    }

    private fun fileName(path: String): String {
        val normalized = normalizePath(path)
        val index = normalized.lastIndexOf("/")
        return if (index < 0) normalized else normalized.substring(index + 1)
    }

    private fun entityMap(
        treeUri: Uri,
        uri: Uri,
        path: String,
        readData: Boolean,
        includeChildren: Boolean,
        virtualBasePath: String = ""
    ): Map<String, Any?> {
        val map = HashMap<String, Any?>()

        map["path"] = stripBasePath(virtualBasePath, path)
        map["isDirectory"] = false

        query(
            uri,
            arrayOf(
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_SIZE,
                DocumentsContract.Document.COLUMN_LAST_MODIFIED
            )
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val mime = cursor.getString(0)

                map["isDirectory"] = DocumentsContract.Document.MIME_TYPE_DIR == mime

                if (!cursor.isNull(1)) {
                    map["size"] = cursor.getLong(1)
                }

                if (!cursor.isNull(2)) {
                    map["lastModified"] = cursor.getLong(2)
                }
            }
        }

        if (map["isDirectory"] == true) {
            if (includeChildren) {
                map["assets"] = listDirectory(
                    treeUri = treeUri,
                    path = path,
                    readData = readData,
                    virtualBasePath = virtualBasePath
                )
            }
        } else if (readData) {
            contentResolver.openInputStream(uri).use { inputStream ->
                if (inputStream != null) {
                    map["data"] = inputStream.readBytes()
                }
            }
        }

        return map
    }

    private fun listDirectory(
        treeUri: Uri,
        path: String,
        readData: Boolean,
        virtualBasePath: String = "",
        directoryUri: Uri? = null
    ): List<Map<String, Any?>> {
        val directory = directoryUri ?: resolveDocument(treeUri, path) ?: return emptyList()
        val normalizedPath = normalizePath(path)
        val files = ArrayList<Map<String, Any?>>()

        readChildren(directory) { cursor ->
            while (cursor.moveToNext()) {
                val docId = cursor.getString(0)
                val name = cursor.getString(1)

                val childUri = DocumentsContract.buildDocumentUriUsingTree(
                    treeUri,
                    docId
                )

                val childPath = if (normalizedPath.isEmpty()) {
                    name
                } else {
                    "$normalizedPath/$name"
                }

                files.add(
                    entityMap(
                        treeUri = treeUri,
                        uri = childUri,
                        path = childPath,
                        readData = readData,
                        includeChildren = false,
                        virtualBasePath = virtualBasePath
                    )
                )
            }
        }

        return files
    }

    private fun writeFile(treeUri: Uri, path: String, data: ByteArray) {
        data.inputStream().use {
            writeStreamToFile(treeUri, path, it, overwrite = true)
        }
    }

    private fun writeStreamToFile(
        treeUri: Uri, path: String, inputStream: InputStream, overwrite: Boolean = false
    ) {
        val write = openWrite(treeUri, path, overwrite)
        var completed = false
        try {
            inputStream.copyTo(write.output)
            completed = true
        } finally {
            closeWrite(write, commit = completed)
        }
        // Providers can choose a different name if another writer wins the race.
        if (!overwrite && resolveDocument(treeUri, path) != write.uri) {
            throw IOException("Could not verify destination: $path")
        }
    }

    private fun openWrite(treeUri: Uri, path: String, overwrite: Boolean = true): SafWrite {
        val parent = ensureDirectory(treeUri, parentPath(path))
        val name = fileName(path)

        if (name.isEmpty()) {
            throw IOException("Missing file name")
        }

        val existing = findChild(parent, name)
        if (!overwrite && existing != null) {
            throw IOException("Destination already exists: $path")
        }
        val file = existing ?: DocumentsContract.createDocument(
            contentResolver,
            parent,
            "application/octet-stream",
            name
        ) ?: throw IOException("Could not create file: $name")

        if (isDirectory(file)) {
            throw IOException("Target is a directory: $name")
        }

        try {
            val output = contentResolver.openOutputStream(file, "wt")
                ?: throw IOException("Could not open output stream")
            return SafWrite(file, output, created = existing == null)
        } catch (error: Exception) {
            if (existing == null) {
                runCatching { DocumentsContract.deleteDocument(contentResolver, file) }
            }
            throw error
        }
    }

    private fun closeWrite(write: SafWrite, commit: Boolean) {
        var completed = false
        try {
            write.output.close()
            completed = commit
        } finally {
            if (!completed && write.created) {
                runCatching { DocumentsContract.deleteDocument(contentResolver, write.uri) }
            }
        }
    }

    private fun moveAsset(treeUri: Uri, sourcePath: String, targetPath: String): Boolean {
        val source = resolveDocument(treeUri, sourcePath) ?: return false
        val from = normalizePath(sourcePath)
        val to = normalizePath(targetPath)
        if (from == to) return true
        if (from.isEmpty() || to.isEmpty() || to.startsWith("$from/")) {
            throw IOException("Invalid move destination: $targetPath")
        }

        val sourceParent = resolveDocument(treeUri, parentPath(sourcePath)) ?: return false
        val targetParent = ensureDirectory(treeUri, parentPath(targetPath))
        val targetName = fileName(targetPath)
        if (findChild(targetParent, targetName) != null) {
            throw IOException("Destination already exists: $targetPath")
        }

        val moved = when {
            DocumentsContract.getDocumentId(sourceParent) == DocumentsContract.getDocumentId(targetParent) ->
                DocumentsContract.renameDocument(contentResolver, source, targetName)
            fileName(sourcePath) == targetName ->
                DocumentsContract.moveDocument(contentResolver, source, sourceParent, targetParent)
            // A two-step move then rename could replace a sibling with the source name.
            else -> null
        }
        if (moved != null) {
            val movedName = displayName(moved)
            if (movedName != null && movedName != targetName) {
                throw IOException("Provider moved document to an unexpected name: $moved")
            }
            return true
        }

        val copiedDirectories = mutableMapOf<Uri, Map<String, String>>()
        copySafToSaf(
            sourceTreeUri = treeUri,
            sourcePath = sourcePath,
            targetTreeUri = treeUri,
            targetPath = targetPath,
            copiedDirectories = copiedDirectories
        )
        // Deleting a directory also deletes children created while we were copying it.
        for ((directory, children) in copiedDirectories) {
            if (childIds(directory) != children) {
                throw IOException("Source changed during copy: $sourcePath")
            }
        }
        val copied = resolveDocument(treeUri, targetPath)
            ?: throw IOException("Could not verify destination: $targetPath")
        if (copied == source || !DocumentsContract.deleteDocument(contentResolver, source)) {
            throw IOException("Could not remove source: $sourcePath")
        }
        return true
    }

    private fun copyPathToSaf(
        source: File, treeUri: Uri, targetPath: String, copied: MutableList<File>
    ) {
        if (source.isDirectory) {
            ensureDirectory(treeUri, targetPath)

            val children = source.listFiles() ?: throw IOException("Could not list directory: $source")
            children.forEach { child ->
                val childPath = if (normalizePath(targetPath).isEmpty()) {
                    child.name
                } else {
                    "${normalizePath(targetPath)}/${child.name}"
                }

                copyPathToSaf(child, treeUri, childPath, copied)
            }
        } else {
            FileInputStream(source).use {
                writeStreamToFile(treeUri, targetPath, it)
            }
        }
        copied.add(source)
    }

    private fun copySafToPath(treeUri: Uri, sourcePath: String, target: File) {
        val source = resolveDocument(treeUri, sourcePath)
            ?: throw IOException("Could not resolve source: $sourcePath")

        if (isDirectory(source)) {
            if (!target.exists() && !target.mkdirs()) {
                throw IOException("Could not create directory: $target")
            }

            listDirectory(
                treeUri = treeUri,
                path = sourcePath,
                directoryUri = source,
                readData = false
            ).forEach { child ->
                val childPath = child["path"] as String

                copySafToPath(
                    treeUri = treeUri,
                    sourcePath = if (sourcePath.isEmpty()) {
                        childPath
                    } else {
                        joinPaths(sourcePath, fileName(childPath))
                    },
                    target = File(target, fileName(childPath))
                )
            }
        } else {
            val parent = target.parentFile

            if (parent != null && !parent.exists() && !parent.mkdirs()) {
                throw IOException("Could not create directory: $parent")
            }

            contentResolver.openInputStream(source).use { inputStream ->
                if (inputStream == null) throw IOException("Could not open input stream")
                if (!target.createNewFile()) throw IOException("Destination already exists: $target")
                try {
                    FileOutputStream(target).use { outputStream -> inputStream.copyTo(outputStream) }
                } catch (error: Exception) {
                    target.delete()
                    throw error
                }
            }
        }
    }

    private fun childIds(directory: Uri): Map<String, String> = readChildren(directory) { cursor ->
        val children = mutableMapOf<String, String>()
        while (cursor.moveToNext()) {
            val name = cursor.getString(1)
            if (name.isNullOrEmpty() || name == ".." || fileName(name) != name ||
                children.put(name, cursor.getString(0)) != null
            ) {
                throw IOException("Ambiguous child name: $name")
            }
        }
        children
    }

    private fun copySafToSaf(
        sourceTreeUri: Uri,
        sourcePath: String,
        targetTreeUri: Uri,
        targetPath: String,
        copiedDirectories: MutableMap<Uri, Map<String, String>>? = null
    ) {
        val source = resolveDocument(sourceTreeUri, sourcePath)
            ?: throw IOException("Could not resolve source: $sourcePath")

        if (isDirectory(source)) {
            val children = childIds(source)
            copiedDirectories?.put(source, children)
            ensureDirectory(targetTreeUri, targetPath, createOnly = copiedDirectories != null)
            for (name in children.keys) {
                copySafToSaf(
                    sourceTreeUri = sourceTreeUri,
                    sourcePath = joinPaths(sourcePath, name),
                    targetTreeUri = targetTreeUri,
                    targetPath = joinPaths(targetPath, name),
                    copiedDirectories = copiedDirectories
                )
            }
        } else {
            contentResolver.openInputStream(source).use { inputStream ->
                if (inputStream == null) {
                    throw IOException("Could not open input stream")
                }

                writeStreamToFile(targetTreeUri, targetPath, inputStream)
            }
        }
    }

    private fun isDirectory(uri: Uri): Boolean {
        query(
            uri,
            arrayOf(DocumentsContract.Document.COLUMN_MIME_TYPE)
        )?.use { cursor ->
            return cursor.moveToFirst() &&
                cursor.getString(0) == DocumentsContract.Document.MIME_TYPE_DIR
        }

        return false
    }

    private fun displayName(uri: Uri): String? {
        query(
            uri,
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                return cursor.getString(0)
            }
        }

        return null
    }

    private fun query(uri: Uri, projection: Array<String>): Cursor? =
        contentResolver.query(uri, projection, null, null, null)

    companion object {
        private const val SAF_READ_CHUNK_SIZE = 1024 * 1024
        private const val CHANNEL = "linwood.dev/lw_file_system/saf"
        private const val PICK_DIRECTORY_REQUEST = 4204
    }
}
