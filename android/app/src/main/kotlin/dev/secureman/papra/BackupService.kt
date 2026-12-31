package dev.secureman.papra

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Keeps the process (and the CPU) awake while the Dart side backs up or
 * restores, and shows the progress notification.
 */
class BackupService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = build(this, intent?.getStringExtra("text") ?: "Working…", -1, true)
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(ID, notification)
        }
        if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "papra:backup")
                .apply { acquire(6 * 60 * 60 * 1000L) }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        wakeLock?.takeIf { it.isHeld }?.release()
        wakeLock = null
        super.onDestroy()
    }

    // The work lives in the activity's engine, so it ends with the task.
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
    }

    companion object {
        private const val ID = 1
        private const val DONE_ID = 2
        private const val CHANNEL = "backup"

        private fun build(context: Context, text: String, percent: Int, ongoing: Boolean): Notification {
            val manager = context.getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "Backup and restore", NotificationManager.IMPORTANCE_LOW)
            )
            val open = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE,
            )
            val builder = Notification.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle("Papra")
                .setContentText(text)
                .setContentIntent(open)
                .setOnlyAlertOnce(true)
                .setOngoing(ongoing)
                .setAutoCancel(!ongoing)
            if (ongoing) builder.setProgress(100, percent.coerceAtLeast(0), percent < 0)
            return builder.build()
        }

        fun update(context: Context, text: String, percent: Int) {
            context.getSystemService(NotificationManager::class.java)
                .notify(ID, build(context, text, percent, true))
        }

        fun finish(context: Context, text: String) {
            context.stopService(Intent(context, BackupService::class.java))
            if (text.isEmpty()) return
            context.getSystemService(NotificationManager::class.java)
                .notify(DONE_ID, build(context, text, -1, false))
        }
    }
}
