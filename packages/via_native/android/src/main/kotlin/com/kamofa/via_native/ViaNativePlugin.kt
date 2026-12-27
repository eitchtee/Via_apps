package com.kamofa.via_native

import android.Manifest
import android.app.Activity
import android.app.DownloadManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.io.File
import java.util.concurrent.Executors
import kotlin.random.Random

/**
 * Native helpers that must also work from background isolates (FCM, WorkManager), where
 * there is no Activity: clipboard, saving to Downloads, opening files. Reading a share
 * intent needs the Activity, so it only works in the foreground.
 */
class ViaNativePlugin : FlutterPlugin, MethodCallHandler, ActivityAware {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private var activity: Activity? = null
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "via_native")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        UploadService.stop(this)
        for (lock in locks.values) {
            lock.waiting.removeAll { it.first === this }
            if (lock.owner === this) release(lock)
        }
    }

    /** Engines share one process, but Dart has no lock that works between their isolates. */
    private class Lock {
        var owner: ViaNativePlugin? = null
        val waiting = ArrayDeque<Pair<ViaNativePlugin, Result>>()
    }

    // Only used on the main thread.
    private fun acquire(lock: Lock, result: Result) {
        if (lock.owner == null) {
            lock.owner = this
            result.success(null)
        } else {
            lock.waiting.addLast(this to result)
        }
    }

    private fun release(lock: Lock) {
        val next = lock.waiting.removeFirstOrNull()
        lock.owner = next?.first
        next?.second?.success(null)
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "lock" -> acquire(locks.getOrPut(call.argument<String>("name")!!) { Lock() }, result)
            "unlock" -> {
                release(locks.getValue(call.argument<String>("name")!!))
                result.success(null)
            }
            "copyText" -> {
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                cm.setPrimaryClip(ClipData.newPlainText("Via", call.argument<String>("text")))
                result.success(null)
            }
            "saveToDownloads" -> background(result) {
                saveToDownloads(
                    call.argument<String>("path")!!,
                    call.argument<String>("name")!!,
                    call.argument<String>("mime") ?: "application/octet-stream",
                )
            }
            "openFile" -> {
                val intent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(Uri.parse(call.argument<String>("uri")), call.argument<String>("mime"))
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                try {
                    context.startActivity(intent)
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            "showDownloadsFolder" -> result.success(showDownloadsFolder())
            "deviceName" -> {
                val name = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
                result.success(name?.takeIf { it.isNotBlank() } ?: Build.MODEL)
            }
            "requestTaskerQuery" -> {
                requestTaskerQuery(call.argument<String>("activity")!!, call.argument<Map<String, Any?>>("data")!!)
                result.success(null)
            }
            "setUploading" -> {
                // No activity: a background worker, which has its own way to keep running.
                val activity = activity
                if (call.argument<Boolean>("on")!!) {
                    if (activity != null) UploadService.start(this, activity)
                } else {
                    UploadService.stop(this)
                }
                result.success(null)
            }
            "hasAllFilesAccess" -> result.success(hasAllFilesAccess())
            "canRequestAllFilesAccess" -> result.success(canRequestAllFilesAccess())
            "requestAllFilesAccess" -> {
                requestAllFilesAccess()
                result.success(null)
            }
            "setShareTargets" -> {
                setShareTargets(call.argument<List<Map<String, String>>>("targets")!!)
                result.success(null)
            }
            "reportShareTargetUsed" -> {
                if (Build.VERSION.SDK_INT >= 29) {
                    val sm = context.getSystemService(ShortcutManager::class.java)
                    call.argument<List<String>>("ids")!!.forEach { sm.reportShortcutUsed(shortcutId(it)) }
                }
                result.success(null)
            }
            "getSharedData" -> {
                val intent = activity?.intent
                if (intent == null) {
                    result.success(null)
                } else {
                    background(result) { readShareIntent(intent) }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun background(result: Result, work: () -> Any?) {
        io.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error("failed", e.message, null) }
            }
        }
    }

    /**
     * Tasker's REQUEST_QUERY for an event plugin: Tasker then queries the plugin's receiver
     * once per profile, handing it [data] as the "pass-through" bundle.
     */
    private fun requestTaskerQuery(activity: String, data: Map<String, Any?>) {
        val passThrough = Bundle().apply {
            for ((key, value) in data) {
                when (value) {
                    is String -> putString(key, value)
                    is List<*> -> putStringArrayList(key, ArrayList(value.map { it.toString() }))
                }
            }
            putString(
                "signature",
                CommandSignature.sign(
                    context, getString("command"), getString("from"), getString("raw"),
                    getStringArrayList("params").orEmpty(),
                ),
            )
            putInt("net.dinglisch.android.tasker.MESSAGE_ID", Random.nextInt())
        }
        context.sendBroadcast(
            Intent("com.twofortyfouram.locale.intent.action.REQUEST_QUERY")
                .putExtra("com.twofortyfouram.locale.intent.extra.ACTIVITY", activity)
                .putExtra("net.dinglisch.android.tasker.extras.PASS_THROUGH_DATA", passThrough),
        )
    }

    private fun hasAllFilesAccess(): Boolean =
        if (Build.VERSION.SDK_INT >= 30) {
            Environment.isExternalStorageManager()
        } else {
            context.checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        }

    /** The Google Play build doesn't ask for it (src/play/AndroidManifest.xml in the app). */
    private fun canRequestAllFilesAccess(): Boolean =
        Build.VERSION.SDK_INT < 30 ||
            context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
                .requestedPermissions.orEmpty().contains(Manifest.permission.MANAGE_EXTERNAL_STORAGE)

    private fun requestAllFilesAccess() {
        if (Build.VERSION.SDK_INT >= 30) {
            val intent = Intent(
                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                Uri.parse("package:${context.packageName}"),
            )
            (activity ?: context.also { intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }).startActivity(intent)
        } else {
            activity?.requestPermissions(arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE), 0)
        }
    }

    /**
     * Publishes [targets] (id, label, type; most relevant first) as the share sheet's direct
     * targets, replacing the previous ones. Sharing Shortcuts need Android 10.
     */
    private fun setShareTargets(targets: List<Map<String, String>>) {
        if (Build.VERSION.SDK_INT < 29) return
        val sm = context.getSystemService(ShortcutManager::class.java)
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName)!!
        val shortcuts = targets.take(sm.maxShortcutCountPerActivity).mapIndexed { i, t ->
            ShortcutInfo.Builder(context, shortcutId(t["id"]!!))
                .setShortLabel(t["label"]!!)
                .setIcon(targetIcon(t["type"]))
                .setCategories(setOf(SHARE_CATEGORY))
                .setLongLived(true)
                .setRank(i)
                .setExtras(PersistableBundle().apply {
                    putString("target", t["id"])
                    putString("type", t["type"])
                })
                .setIntent(open) // required, though shares go to ShareActivity
                .build()
        }
        if (Build.VERSION.SDK_INT >= 30) {
            // The share sheet caches long-lived shortcuts: drop the ones no longer listed.
            val keep = shortcuts.map { it.id }.toSet()
            val stale = sm.getShortcuts(ShortcutManager.FLAG_MATCH_DYNAMIC or ShortcutManager.FLAG_MATCH_CACHED)
                .map { it.id }
                .filter { it !in keep }
            if (stale.isNotEmpty()) sm.removeLongLivedShortcuts(stale)
        }
        sm.dynamicShortcuts = shortcuts
    }

    /**
     * The device type's glyph on Via's green. A resource icon, as long-lived shortcuts
     * don't accept bitmaps.
     */
    private fun targetIcon(type: String?): Icon = Icon.createWithResource(
        context,
        when (type) {
            "android" -> R.drawable.via_target_icon_android
            "ios" -> R.drawable.via_target_icon_ios
            "desktop" -> R.drawable.via_target_icon_desktop
            "browser" -> R.drawable.via_target_icon_browser
            "cli" -> R.drawable.via_target_icon_cli
            "contact" -> R.drawable.via_target_icon_contact
            else -> R.drawable.via_target_icon_other
        },
    )

    /** Copies [path] into Download/Via through MediaStore and returns the content URI. */
    private fun saveToDownloads(path: String, name: String, mime: String): String {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, mime)
            put(MediaStore.Downloads.RELATIVE_PATH, "Download/Via")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        fun insert(): Uri? = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
        // MediaStore only makes about 30 variations of a name, then fails.
        val uri = runCatching { insert() }.getOrNull() ?: run {
            val file = File(name)
            val ext = if (file.extension.isEmpty()) "" else ".${file.extension}"
            values.put(MediaStore.Downloads.DISPLAY_NAME, "${file.nameWithoutExtension}-${System.currentTimeMillis()}$ext")
            insert()
        } ?: throw IllegalStateException("MediaStore insert failed")
        try {
            resolver.openOutputStream(uri)!!.use { out -> File(path).inputStream().use { it.copyTo(out) } }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
        return uri.toString()
    }

    /**
     * Opens Download/Via in the system file manager. Android can't highlight a file, and
     * not every file manager takes a folder URI, so this falls back to the Downloads view.
     */
    private fun showDownloadsFolder(): Boolean {
        val folder = DocumentsContract.buildDocumentUri(
            "com.android.externalstorage.documents", "primary:Download/Via",
        )
        val intents = listOf(
            Intent(Intent.ACTION_VIEW).setDataAndType(folder, DocumentsContract.Document.MIME_TYPE_DIR),
            Intent(DownloadManager.ACTION_VIEW_DOWNLOADS),
        )
        for (intent in intents) {
            try {
                context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return true
            } catch (e: Exception) {
                // Try the next one.
            }
        }
        return false
    }

    /** Text and files of an ACTION_SEND(_MULTIPLE) intent. Files are copied to the cache. */
    private fun readShareIntent(intent: Intent): Map<String, Any?>? {
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) {
            return null
        }
        val uris = mutableListOf<Uri>()
        if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            intent.getParcelableArrayListExtraCompat(Intent.EXTRA_STREAM)?.let { uris.addAll(it) }
        } else {
            intent.getParcelableExtraCompat(Intent.EXTRA_STREAM)?.let { uris.add(it) }
        }
        val dir = File(context.cacheDir, "share").apply { deleteRecursively(); mkdirs() }
        val files = uris.mapIndexedNotNull { i, uri -> copyToCache(uri, File(dir, i.toString())) }
        val shortcut = intent.getStringExtra(Intent.EXTRA_SHORTCUT_ID)?.let { findShareTarget(it) }
        return mapOf(
            "text" to intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString(),
            "subject" to intent.getStringExtra(Intent.EXTRA_SUBJECT),
            "files" to files,
            // Set when the user picked one of the share sheet's direct targets. Never taken from
            // the intent itself: any app can start ShareActivity.
            "target" to shortcut?.extras?.getString("target"),
            "targetLabel" to shortcut?.shortLabel?.toString(),
            "targetType" to shortcut?.extras?.getString("type"),
        )
    }

    /** Targets are sent to without asking, so other apps must not be able to guess their ids. */
    private fun shortcutId(target: String): String = CommandSignature.hmac(context, "shortcut:$target")

    /** One of the share targets published by [setShareTargets], if still there. */
    private fun findShareTarget(id: String): ShortcutInfo? {
        if (Build.VERSION.SDK_INT < 29) return null
        val sm = context.getSystemService(ShortcutManager::class.java)
        val shortcuts = if (Build.VERSION.SDK_INT >= 30) {
            sm.getShortcuts(ShortcutManager.FLAG_MATCH_DYNAMIC or ShortcutManager.FLAG_MATCH_CACHED)
        } else {
            sm.dynamicShortcuts
        }
        return shortcuts.find { it.id == id }
    }

    private fun copyToCache(uri: Uri, dir: File): Map<String, Any>? {
        // Opened with Via's own access: a file: URI, or one of Via's providers, could point at
        // Via's private files.
        val own = uri.authority?.substringAfterLast('@')?.startsWith(context.packageName) == true
        if (uri.scheme != "content" || own) return null
        val resolver = context.contentResolver
        var name: String? = null
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) name = it.getString(0)
        }
        val fileName = (name ?: uri.lastPathSegment ?: "file").substringAfterLast('/')
        dir.mkdirs()
        val target = File(dir, fileName)
        val input = resolver.openInputStream(uri) ?: return null
        input.use { inp -> target.outputStream().use { inp.copyTo(it) } }
        return mapOf(
            "path" to target.absolutePath,
            "name" to fileName,
            "mime" to (resolver.getType(uri) ?: "application/octet-stream"),
            "size" to target.length(),
        )
    }

    @Suppress("DEPRECATION")
    private fun Intent.getParcelableExtraCompat(key: String): Uri? =
        if (Build.VERSION.SDK_INT >= 33) getParcelableExtra(key, Uri::class.java) else getParcelableExtra(key)

    @Suppress("DEPRECATION")
    private fun Intent.getParcelableArrayListExtraCompat(key: String): ArrayList<Uri>? =
        if (Build.VERSION.SDK_INT >= 33) getParcelableArrayListExtra(key, Uri::class.java)
        else getParcelableArrayListExtra(key)

    companion object {
        private val locks = HashMap<String, Lock>()

        /** Matches the share-target category in the app's res/xml/shortcuts.xml. */
        private const val SHARE_CATEGORY = "com.kamofa.via.category.SHARE_TARGET"
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }
}
