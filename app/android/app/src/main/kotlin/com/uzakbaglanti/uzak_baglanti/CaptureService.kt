package com.uzakbaglanti.uzak_baglanti

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/** Ekran paylaşımı sürerken Android'in zorunlu tuttuğu ön plan servisi. */
class CaptureService : Service() {
    companion object {
        var onStarted: ((String?) -> Unit)? = null
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val error = try {
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                getSystemService(NotificationManager::class.java).createNotificationChannel(
                    NotificationChannel("capture", "Ekran paylaşımı", NotificationManager.IMPORTANCE_LOW)
                )
                Notification.Builder(this, "capture")
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this)
            }
            val notification = builder
                .setContentTitle("Uzak Bağlantı")
                .setContentText("Ekranınız paylaşılıyor")
                .setSmallIcon(android.R.drawable.ic_menu_share)
                .setOngoing(true)
                .build()
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(1, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
            } else {
                startForeground(1, notification)
            }
            null
        } catch (e: Exception) {
            stopSelf()
            e.message ?: "Servis başlatılamadı"
        }
        onStarted?.invoke(error)
        onStarted = null
        return START_NOT_STICKY
    }
}
