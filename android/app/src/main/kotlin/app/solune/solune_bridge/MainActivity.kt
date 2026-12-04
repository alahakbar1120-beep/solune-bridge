package app.solune.solune_bridge

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Process
import android.os.ext.SdkExtensions
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val io = Executors.newSingleThreadExecutor()
    private val incoming = mutableListOf<Map<String, String>>()
    private var channel: MethodChannel? = null
    private var pendingSave: Pair<File, MethodChannel.Result>? = null
    private var pendingPhotos: MethodChannel.Result? = null
    private var pendingInstall: File? = null
    private data class PublicSave(
        val file: File, val kind: String, val gallery: Boolean, val result: MethodChannel.Result
    )
    private var pendingPublicSave: PublicSave? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) acceptShare(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        acceptShare(intent)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "app.solune.bridge/files")
        TransferService.onLimit = { channel?.invokeMethod("transferLimit", null) }
        channel?.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "pickPhotos" -> pickPhotos(result)
                    "takeShared" -> result.success(incoming.toList().also { incoming.clear() })
                    "keepTransfer" -> {
                        val intent = Intent(this, TransferService::class.java)
                        if (call.arguments == true) {
                            if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent)
                            else startService(intent)
                        } else stopService(intent)
                        result.success(null)
                    }
                    "open", "share", "export", "downloads", "gallery" -> {
                        val file = File(call.argument<String>("path")!!)
                        val kind = call.argument<String>("mime") ?: mime(file.name)
                        when (call.method) {
                            "export" -> chooseDestination(file, kind, result)
                            "downloads", "gallery" ->
                                savePublic(PublicSave(file, kind, call.method == "gallery", result))
                            "open" if file.extension.equals("apk", ignoreCase = true) -> {
                                requestInstall(file)
                                result.success(null)
                            }
                            else -> {
                                val uri = FileProvider.getUriForFile(this, "$packageName.files", file)
                                val outgoing = if (call.method == "open") {
                                    Intent(Intent.ACTION_VIEW).setDataAndType(uri, kind)
                                } else {
                                    Intent(Intent.ACTION_SEND).setType(kind).putExtra(Intent.EXTRA_STREAM, uri)
                                }
                                outgoing.clipData = ClipData.newRawUri(file.name, uri)
                                outgoing.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                startActivity(Intent.createChooser(outgoing, null))
                                result.success(null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("files", "Не удалось выполнить действие с файлом.", null)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun pickPhotos(result: MethodChannel.Result) {
        if (pendingPhotos != null) {
            result.error("busy", "Завершите выбор фото.", null)
            return
        }
        val hasPhotoPicker = Build.VERSION.SDK_INT >= 33 ||
            (Build.VERSION.SDK_INT >= 30 && SdkExtensions.getExtensionVersion(30) >= 2)
        if (hasPhotoPicker) {
            val picker = Intent(MediaStore.ACTION_PICK_IMAGES)
                .setType("image/*")
                .putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, MediaStore.getPickImagesMaxLimit())
            try {
                startActivityForResult(picker, PHOTO_REQUEST)
                pendingPhotos = result
                return
            } catch (_: ActivityNotFoundException) {
                // The system file picker also supports selecting multiple images.
            }
        }
        val files = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("image/*")
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        startActivityForResult(files, PHOTO_REQUEST)
        pendingPhotos = result
    }

    private fun receivePhotos(resultCode: Int, data: Intent?) {
        val result = pendingPhotos ?: return
        pendingPhotos = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(emptyList<Map<String, String>>())
            return
        }
        val uris = linkedSetOf<Uri>()
        data.clipData?.let { clip ->
            repeat(clip.itemCount) { clip.getItemAt(it).uri?.let(uris::add) }
        }
        data.data?.let(uris::add)
        io.execute {
            val copied = mutableListOf<Map<String, String>>()
            try {
                for (uri in uris) {
                    val extension = MimeTypeMap.getSingleton()
                        .getExtensionFromMimeType(contentResolver.getType(uri)) ?: "jpg"
                    copied.add(cacheIncoming(uri, "Фото.$extension"))
                }
                runOnUiThread { result.success(copied) }
            } catch (_: Exception) {
                for (item in copied) {
                    val file = File(item.getValue("path"))
                    file.delete()
                    file.parentFile?.delete()
                }
                runOnUiThread { result.error("photos", "Не удалось прочитать выбранные фото.", null) }
            }
        }
    }

    private fun cacheIncoming(uri: Uri, fallbackName: String): Map<String, String> {
        val folder = File(cacheDir, "incoming/${UUID.randomUUID()}")
        val copy = File(folder, "source")
        try {
            folder.mkdirs()
            val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME),
                null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
                ?: fallbackName
            contentResolver.openInputStream(uri)?.use { input ->
                copy.outputStream().use { input.copyTo(it) }
            } ?: throw IllegalStateException()
            return mapOf("path" to copy.path, "name" to name)
        } catch (error: Exception) {
            copy.delete()
            folder.delete()
            throw error
        }
    }

    override fun cleanUpFlutterEngine(engine: FlutterEngine) {
        TransferService.onLimit = null
        channel?.setMethodCallHandler(null)
        channel = null
        super.cleanUpFlutterEngine(engine)
    }

    @Suppress("DEPRECATION")
    private fun acceptShare(intent: Intent) {
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) return
        val uris = linkedSetOf<Uri>()
        if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let(uris::addAll)
        } else intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let(uris::add)
        intent.clipData?.let { clip ->
            repeat(clip.itemCount) { clip.getItemAt(it).uri?.let(uris::add) }
        }
        io.execute {
            for (uri in uris.filter {
                it.scheme == "content" && it.authority != "$packageName.files" &&
                    checkUriPermission(it, Process.myPid(), Process.myUid(),
                        Intent.FLAG_GRANT_READ_URI_PERMISSION) == PackageManager.PERMISSION_GRANTED
            }) {
                try {
                    val cached = cacheIncoming(uri, "Файл")
                    runOnUiThread {
                        incoming.add(cached)
                        channel?.invokeMethod("sharedAvailable", null)
                    }
                } catch (_: Exception) {
                    runOnUiThread { channel?.invokeMethod("sharedError", null) }
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun chooseDestination(file: File, kind: String, result: MethodChannel.Result) {
        if (pendingSave != null) {
            result.error("busy", "Завершите выбор места для предыдущего файла.", null)
            return
        }
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(kind)
            .putExtra(Intent.EXTRA_TITLE, file.name)
        startActivityForResult(intent, SAVE_REQUEST)
        pendingSave = file to result
    }

    @Deprecated("Activity result callback used by FlutterActivity.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PHOTO_REQUEST) {
            receivePhotos(resultCode, data)
            return
        }
        if (requestCode == INSTALL_REQUEST) {
            val file = pendingInstall ?: return
            pendingInstall = null
            if (Build.VERSION.SDK_INT >= 26 && packageManager.canRequestPackageInstalls()) {
                runCatching { openInstaller(file) }.onFailure {
                    channel?.invokeMethod("installError", null)
                }
            }
            return
        }
        if (requestCode != SAVE_REQUEST) return
        val (file, result) = pendingSave ?: return
        pendingSave = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(false)
            return
        }
        io.execute {
            try {
                copyTo(file, uri)
                runOnUiThread { result.success(true) }
            } catch (_: Exception) {
                runOnUiThread { result.error("files", "Не удалось сохранить файл.", null) }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun requestInstall(file: File) {
        if (!file.isFile) throw IllegalArgumentException()
        if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
            val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
            startActivityForResult(intent, INSTALL_REQUEST)
            pendingInstall = file
        } else {
            openInstaller(file)
        }
    }

    private fun openInstaller(file: File) {
        val uri = FileProvider.getUriForFile(this, "$packageName.files", file)
        startActivity(Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
    }

    private fun savePublic(save: PublicSave) {
        if (Build.VERSION.SDK_INT < 29 &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
            if (pendingPublicSave != null) {
                save.result.error("busy", "Завершите запрос доступа к файлам.", null)
                return
            }
            pendingPublicSave = save
            requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), STORAGE_REQUEST)
            return
        }
        val (file, kind, gallery, result) = save
        val parent = if (gallery) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_DOWNLOADS
        val error = if (gallery) "Не удалось сохранить фото в галерею." else "Не удалось сохранить файл в загрузки."
        io.execute {
            var uri: Uri? = null
            var legacyFile: File? = null
            try {
                if (Build.VERSION.SDK_INT >= 29) {
                    val collection = if (gallery) MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                        else MediaStore.Downloads.EXTERNAL_CONTENT_URI
                    val values = ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
                        put(MediaStore.MediaColumns.MIME_TYPE, kind)
                        put(MediaStore.MediaColumns.RELATIVE_PATH, "$parent/Solune Bridge")
                        put(MediaStore.MediaColumns.IS_PENDING, 1)
                    }
                    uri = contentResolver.insert(collection, values) ?: throw IllegalStateException()
                    copyTo(file, uri)
                    if (contentResolver.update(uri,
                            ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
                            null, null) != 1) throw IllegalStateException()
                } else {
                    @Suppress("DEPRECATION")
                    val folder = File(Environment.getExternalStoragePublicDirectory(parent), "Solune Bridge")
                    folder.mkdirs()
                    val suffix = if (file.extension.isEmpty()) "" else ".${file.extension}"
                    var output = File(folder, file.name)
                    var index = 1
                    while (!output.createNewFile()) {
                        output = File(folder, "${file.nameWithoutExtension} (${index++})$suffix")
                    }
                    legacyFile = output
                    file.copyTo(output, overwrite = true)
                    if (gallery) MediaScannerConnection.scanFile(this, arrayOf(output.path), arrayOf(kind), null)
                }
                runOnUiThread { result.success(true) }
            } catch (_: Exception) {
                uri?.let { runCatching { contentResolver.delete(it, null, null) } }
                legacyFile?.delete()
                runOnUiThread { result.error("files", error, null) }
            }
        }
    }

    @Deprecated("Permission callback used for Android 8 and 9.")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != STORAGE_REQUEST) return
        val save = pendingPublicSave ?: return
        pendingPublicSave = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            savePublic(save)
        } else {
            save.result.error("files", "Разрешите доступ к файлам для сохранения.", null)
        }
    }

    private fun copyTo(file: File, uri: Uri) {
        contentResolver.openOutputStream(uri, "wt")?.use { output ->
            file.inputStream().use { it.copyTo(output) }
        } ?: throw IllegalStateException()
    }

    private fun mime(name: String): String =
        MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.').lowercase())
            ?: "application/octet-stream"

    companion object {
        private const val SAVE_REQUEST = 812
        private const val INSTALL_REQUEST = 813
        private const val STORAGE_REQUEST = 814
        private const val PHOTO_REQUEST = 815
    }
}
