package dev.linwood.lw_sysapi

import android.text.Html
import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry.ActivityResultListener
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch


/** LwSysapiPlugin */
class LwSysapiPlugin : FlutterPlugin, MethodCallHandler, ActivityResultListener, ActivityAware {
    /// The MethodChannel that will the communication between Flutter and native Android
    ///
    /// This local reference serves to register the plugin with the Flutter Engine and unregister it
    /// when the Flutter Engine is detached from the Activity
    private lateinit var channel: MethodChannel

    private var ioScope: CoroutineScope? = null
    private var fileDialogs: LwSysapiFileDialogs? = null
    private var act: Activity? = null
    private var context: Context? = null
    private var dropTarget: LwSysapiDropTarget? = null

    private val DEFAULT_TYPES = listOf(
        "image/png",
        "image/jpeg",
        "image/gif",
        "image/webp",
        "image/tiff",
        "image/bmp",
        "application/pdf",
        "image/svg+xml",
        "text/plain",
        "text/html",
        "application/json",
        "text/csv",
        "application/rtf",
        "application/zip",
        "application/gzip",
        "application/x-tar",
        "application/x-7z-compressed",
        "image/x-icon",
        "image/heic",
        "image/heif",
        "image/avif",
        "audio/mpeg",
        "audio/wav",
        "video/mp4",
        "video/webm",
    )

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        context = flutterPluginBinding.applicationContext
        ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        fileDialogs = LwSysapiFileDialogs(flutterPluginBinding.applicationContext)
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "linwood.dev/lw_sysapi")
        channel.setMethodCallHandler(this)
        dropTarget = LwSysapiDropTarget(
            flutterPluginBinding.applicationContext,
            MethodChannel(flutterPluginBinding.binaryMessenger, "linwood.dev/lw_sysapi/drop")
        )
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        act = binding.activity
        fileDialogs?.activity = binding.activity
        binding.addActivityResultListener(this)
        dropTarget?.attach(binding.activity)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        act = null
        fileDialogs?.activity = null
        dropTarget?.attach(null)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        act = binding.activity
        fileDialogs?.activity = binding.activity
        binding.addActivityResultListener(this)
        dropTarget?.attach(binding.activity)
    }

    override fun onDetachedFromActivity() {
        fileDialogs?.detach()
        act = null
        fileDialogs?.activity = null
        dropTarget?.attach(null)
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        if (fileDialogs?.handle(call, result) == true) return
        if (call.method == "getDisplayMetrics") {
            result.success(getDisplayMetrics())
        } else if (call.method == "writeClipboard") {
            ioScope?.launch {
                val contentsRaw = call.argument<List<Map<String, Any?>>>("contents")
                val contents = mutableMapOf<String, ByteArray>()
                for (entry in contentsRaw.orEmpty()) {
                    val type = entry["type"] as? String ?: continue
                    val data = entry["data"] as? ByteArray ?: continue
                    contents.putIfAbsent(type, data)
                }
                result.success(writeClipboard(contents))
            }
        } else if (call.method == "readClipboard") {
            ioScope?.launch {
                val types = call.argument<List<String>>("types")
                result.success(readClipboard(types))
            }
        } else {
            result.notImplemented()
        }
    }

    @Suppress("DEPRECATION")
    private fun getDisplayMetrics(): Map<String, Any>? {
        val activity = act ?: return null
        val metrics = activity.resources.displayMetrics
        if (!metrics.xdpi.isFinite() || !metrics.ydpi.isFinite() ||
            metrics.xdpi <= 0 || metrics.ydpi <= 0
        ) return null
        val display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            activity.display
        } else {
            activity.windowManager.defaultDisplay
        }
        val result = mutableMapOf<String, Any>(
            "dpiX" to metrics.xdpi.toDouble(),
            "dpiY" to metrics.ydpi.toDouble(),
        )
        display?.let {
            result["displayId"] = it.displayId.toString()
            result["name"] = it.name
        }
        return result
    }


    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean =
        fileDialogs?.onActivityResult(requestCode, resultCode, data) ?: false

    private fun writeClipboard(contents: Map<String, ByteArray>): List<String> {
        if (contents.isEmpty()) return emptyList()
        val currentContext = context ?: return emptyList()
        val manager = currentContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val written = mutableListOf<String>()

        val html = contents["text/html"]?.let { String(it, Charsets.UTF_8) }
        var text = contents["text/plain"]?.let { String(it, Charsets.UTF_8) }
        if (text != null) written.add("text/plain")
        if (html != null) written.add("text/html")

        if (text == null && html != null) {
            text = Html.fromHtml(
                html,
                Html.FROM_HTML_MODE_LEGACY
            ).toString()
        }

        // All non-text formats become one multi-format provider entry
        val binaries = contents.entries
            .filter { it.key != "text/plain" && it.key != "text/html" }
            .map { LwSysapiClipboardProvider.ClipboardItemFormat(it.key, it.value) }
        val entryUri = if (binaries.isNotEmpty()) {
            try {
                val id = LwSysapiClipboardProvider.add(
                    currentContext,
                    binaries
                )
                Uri.Builder()
                    .scheme("content")
                    .authority("${currentContext.packageName}.lw_sysapi_clipboard")
                    .appendPath(id)
                    .build()
            } catch (_: Exception) {
                null
            }
        } else null
        if (entryUri != null) written.addAll(binaries.map { it.mimeType })
        if (written.isEmpty()) return emptyList()

        val item = ClipData.Item(text, html, null, entryUri)
        // deliberately hides custom MIME-types in advertisement, as the Samsung-Keyboard clipboard history invalidates the clip
        // if any MIME-Type is advertised that the app being served to does not unrecognized. No external app will recognize "application/x-",
        // therefore those formats are hidden from Samsung-Keyboard.
        // ClipDescription#filterMimeTypes and ClipDescription will NOT show any "application/x-" MIME-Types.
        // They can be discovered via ContentResolver#getStreamTypes and used via ContentResolver#openTypedAssetFileDescriptor.
        val advertisedMimes =
            contents.keys.filter { !it.startsWith("application/x-") }.ifEmpty { contents.keys }
                .toTypedArray()
        val clip = ClipData(
            ClipDescription(
                "lw_sysapi",
                advertisedMimes
            ), item
        )
        manager.setPrimaryClip(clip)
        return written
    }

    private fun readClipboard(types: List<String>?): Map<String, Any>? {
        val currentContext = context ?: return null
        val manager = currentContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = manager.primaryClip ?: return null

        val requestedTypes = types ?: DEFAULT_TYPES
        val advertisedTypes = (0 until clip.description.mimeTypeCount)
            .map { clip.description.getMimeType(it) }
        val availableTypesPerUri = mutableMapOf<Uri, List<String>>()

        for (requestedType in requestedTypes) {
            val matchesAdvertised =
                advertisedTypes.any { ClipDescription.compareMimeTypes(it, requestedType) }
            if (!matchesAdvertised && !isCustomClipboardType(requestedType)) continue

            for (i in 0 until clip.itemCount) {
                try {
                    val item = clip.getItemAt(i)

                    if (requestedType == "text/plain") {
                        item.text?.let {
                            return mapOf(
                                "type" to requestedType,
                                "data" to it.toString().toByteArray()
                            )
                        }
                    }

                    if (requestedType == "text/html") {
                        item.htmlText?.let {
                            return mapOf("type" to requestedType, "data" to it.toByteArray())
                        }
                    }

                    val uri = item.uri ?: continue
                    if (!matchesAdvertised) {
                        // cache available types per item as it's expensive
                        val available = availableTypesPerUri.getOrPut(uri) {
                            runCatching {
                                currentContext.contentResolver.getStreamTypes(uri, "*/*")
                            }.getOrNull().orEmpty().toList()
                        }
                        if (available.none {
                                ClipDescription.compareMimeTypes(
                                    it,
                                    requestedType
                                )
                            }) continue
                    }
                    val pfd =
                        currentContext.contentResolver.openTypedAssetFileDescriptor(
                            uri,
                            requestedType,
                            null
                        )
                            ?: continue
                    pfd.use {
                        val data = it.createInputStream().use { s -> s.readBytes() }
                        return mapOf("type" to requestedType, "data" to data)
                    }
                } catch (_: Exception) {
                    continue
                }
            }
        }
        return null
    }

    private fun isCustomClipboardType(mimeType: String): Boolean {
        return mimeType.startsWith("application/x-")
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        fileDialogs?.close()
        fileDialogs = null
        dropTarget?.dispose()
        dropTarget = null
        channel.setMethodCallHandler(null)
        ioScope?.cancel()
        context = null
    }
}
