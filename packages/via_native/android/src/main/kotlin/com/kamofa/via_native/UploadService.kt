package com.kamofa.via_native

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Keeps the app running while it sends files that the user started, so leaving the app doesn't
 * end the upload. The upload itself runs in the activity's Flutter engine.
 */
class UploadService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val open = uploads.values.firstOrNull()?.let { openIntent(it) }
        if (open == null || Build.VERSION.SDK_INT < 29) {
            stopSelf()
            return START_NOT_STICKY
        }
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Sending files", NotificationManager.IMPORTANCE_LOW),
        )
        val notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(resources.getIdentifier("ic_notification", "drawable", packageName))
            .setContentTitle("Sending files")
            .setProgress(0, 0, true)
            .setOngoing(true)
            .setContentIntent(open)
            .build()
        try {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } catch (_: IllegalStateException) {
            // The user left before this ran. The upload goes on for as long as Android lets it.
            stopSelf()
            return START_NOT_STICKY
        }
        if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "via:upload")
                .apply { acquire(6 * 60 * 60 * 1000L) }
        }
        return START_NOT_STICKY
    }

    // Android 15+ limits these services to a few hours a day, and crashes apps that go on.
    override fun onTimeout(startId: Int, fgsType: Int) = stopSelf()

    override fun onDestroy() {
        wakeLock?.let { if (it.isHeld) it.release() }
    }

    private fun openIntent(activity: Activity): PendingIntent {
        val launch = packageManager.getLaunchIntentForPackage(packageName)
            ?.takeIf { it.component == activity.componentName }
        val intent = launch ?: Intent(this, activity.javaClass).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return PendingIntent.getActivity(
            this, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    companion object {
        private const val CHANNEL = "uploads"
        private const val NOTIFICATION_ID = 7002

        // By Flutter engine. Only used on the main thread.
        private val uploads = HashMap<Any, Activity>()

        fun isUploading(activity: Activity): Boolean = uploads.containsValue(activity)

        fun start(owner: Any, activity: Activity) {
            uploads[owner] = activity
            // Not startForegroundService: that crashes when a small upload ends before it runs.
            runCatching { activity.startService(Intent(activity, UploadService::class.java)) }
        }

        fun stop(owner: Any) {
            val activity = uploads.remove(owner) ?: return
            if (uploads.isEmpty()) activity.stopService(Intent(activity, UploadService::class.java))
        }
    }
}
