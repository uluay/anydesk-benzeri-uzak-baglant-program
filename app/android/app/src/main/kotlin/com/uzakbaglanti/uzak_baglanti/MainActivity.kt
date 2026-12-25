package com.uzakbaglanti.uzak_baglanti

import android.Manifest
import android.content.ContentValues
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Ekran paylaşımı bildirimi görünebilsin.
        if (Build.VERSION.SDK_INT >= 33) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "uzak_baglanti/platform")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startCaptureService" -> {
                        CaptureService.onStarted = { error ->
                            if (error == null) result.success(null)
                            else result.error("capture", error, null)
                        }
                        val intent = Intent(this, CaptureService::class.java)
                        if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent)
                        else startService(intent)
                    }
                    "stopCaptureService" -> {
                        stopService(Intent(this, CaptureService::class.java))
                        result.success(null)
                    }
                    "isControlEnabled" -> result.success(ControlService.instance != null)
                    "openControlSettings" -> {
                        startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                        result.success(null)
                    }
                    "input" -> {
                        @Suppress("UNCHECKED_CAST")
                        ControlService.instance?.handle(call.arguments as Map<String, Any?>)
                        result.success(null)
                    }
                    "saveToDownloads" -> {
                        val source = File(call.argument<String>("path")!!)
                        val name = call.argument<String>("name")!!
                        thread {
                            try {
                                val saved = saveToDownloads(source, name)
                                runOnUiThread { result.success(saved) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("save", e.message, null) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun saveToDownloads(source: File, name: String): String {
        if (Build.VERSION.SDK_INT >= 29) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(
                    MediaStore.Downloads.MIME_TYPE,
                    MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', ""))
                        ?: "application/octet-stream"
                )
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/UzakBaglanti")
            }
            val uri: Uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: error("İndirilenler klasörüne yazılamadı")
            try {
                contentResolver.openOutputStream(uri)!!.use { out -> source.inputStream().use { it.copyTo(out) } }
            } catch (e: Exception) {
                contentResolver.delete(uri, null, null)
                throw e
            }
            source.delete()
            return "İndirilenler/UzakBaglanti/$name"
        }
        // Android 9 ve altı: uygulamanın kendi harici klasörü (izin gerektirmez).
        val target = File(getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), name)
        source.copyTo(target, overwrite = true)
        source.delete()
        MediaScannerConnection.scanFile(this, arrayOf(target.path), null, null)
        return target.path
    }
}
