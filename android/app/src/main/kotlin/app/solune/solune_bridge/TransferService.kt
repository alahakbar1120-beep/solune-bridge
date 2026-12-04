package app.solune.solune_bridge

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.IBinder

class TransferService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    @Suppress("DEPRECATION")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val open = PendingIntent.getActivity(this, 0, launch, PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel("transfers", "Передача файлов", NotificationManager.IMPORTANCE_LOW)
            )
            Notification.Builder(this, "transfers")
        } else Notification.Builder(this)
        startForeground(742, builder
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("Solune Bridge")
            .setContentText("Идёт передача файлов")
            .setContentIntent(open)
            .setOngoing(true)
            .build())
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        onLimit?.invoke()
        stopSelf(startId)
    }

    companion object {
        var onLimit: (() -> Unit)? = null
    }
}
