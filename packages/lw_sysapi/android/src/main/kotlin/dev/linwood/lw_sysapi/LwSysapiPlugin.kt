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


/** LwSysapiPlugin */
class LwSysapiPlugin : FlutterPlugin, MethodCallHandler, ActivityResultListener, ActivityAware {
    /// The MethodChannel that will the communication between Flutter and native Android
    ///
    /// This local reference serves to register the plugin with the Flutter Engine and unregister it
    /// when the Flutter Engine is detached from the Activity
    private lateinit var channel: MethodChannel
    private var fileDialogs: LwSysapiFileDialogs? = null
    private var act: Activity? = null
    private var context: Context? = null
    private var dropTarget: LwSysapiDropTarget? = null

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        context = flutterPluginBinding.applicationContext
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
            val contentsRaw = call.argument<List<Map<String, Any?>>>("contents")
            val contents = mutableMapOf<String, ByteArray>()
            for (entry in contentsRaw.orEmpty()) {
                val type = entry["type"] as? String ?: continue
                val data = entry["data"] as? ByteArray ?: continue
                contents.putIfAbsent(type, data)
            }
            result.success(writeClipboard(contents))
        } else if (call.method == "readClipboard") {
            val types = call.argument<List<String>>("types")
            result.success(readClipboard(types))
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

    private fun writeClipboard(contents: Map<String, ByteArray>): Boolean {
        if (contents.isEmpty()) return false
        val currentContext = context ?: return false
        val manager = currentContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val mimeToItem = mutableMapOf<String, ClipData.Item>()
        for ((type, data) in contents) {
            mimeToItem[type] = when (type) {
                "text/plain" -> {
                    val text = String(data, Charsets.UTF_8)
                    ClipData.Item(text)
                }

                "text/html" -> {
                    val htmlText = String(data, Charsets.UTF_8)
                    val plainText =
                        Html.fromHtml(htmlText, Html.FROM_HTML_MODE_LEGACY).toString()
                    ClipData.Item(plainText, htmlText)
                }

                else -> {
                    val id = LwSysapiClipboardProvider.add(type, data)
                    val uri = Uri.Builder()
                        .scheme("content")
                        .authority("${currentContext.packageName}.lw_sysapi_clipboard")
                        .appendPath(id)
                        .build()
                    ClipData.Item(uri)
                }
            }
        }
        if (mimeToItem.isEmpty()) return false
        val items = mimeToItem.values
        val clip = ClipData(
            ClipDescription("lw_sysapi", mimeToItem.keys.toTypedArray()),
            items.first(),
        )
        for (item in items.drop(1)) {
            clip.addItem(item)
        }
        manager.setPrimaryClip(clip)
        return true
    }

    private fun readClipboard(types: List<String>?): Map<String, Any>? {
        val currentContext = context ?: return null
        val manager = currentContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = manager.primaryClip ?: return null
        val description = manager.primaryClipDescription ?: return null
        val requestedTypes = types ?: listOf(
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
        for (type in requestedTypes) {
            if (!hasClipboardMimeType(description, type)) continue
            for (i in 0 until clip.itemCount) {
                val item = clip.getItemAt(i)
                if (type == "text/plain") {
                    item.coerceToText(currentContext)?.let {
                        return mapOf(
                            "type" to type,
                            "data" to it.toString().toByteArray(Charsets.UTF_8)
                        )
                    }
                }
                if (type == "text/html") {
                    item.htmlText?.let {
                        return mapOf("type" to type, "data" to it.toByteArray(Charsets.UTF_8))
                    }
                }
                val uri = item.uri ?: continue
                val uriType = currentContext.contentResolver.getType(uri)
                if (uriType != null && !ClipDescription.compareMimeTypes(uriType, type)) continue
                val data = currentContext.contentResolver.openInputStream(uri)?.use {
                    it.readBytes()
                } ?: continue
                return mapOf("type" to type, "data" to data)
            }
        }
        return null
    }

    private fun hasClipboardMimeType(description: ClipDescription, mimeType: String): Boolean {
        if (description.hasMimeType(mimeType)) return true
        val slashIndex = mimeType.indexOf("/")
        if (slashIndex <= 0) return false
        return description.hasMimeType("${mimeType.substring(0, slashIndex)}/*")
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        fileDialogs?.close()
        fileDialogs = null
        dropTarget?.dispose()
        dropTarget = null
        channel.setMethodCallHandler(null)
        context = null
    }
}
