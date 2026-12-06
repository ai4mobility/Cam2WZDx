package edu.usf.cam2wzdx

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder

/**
 * Keeps the process in the foreground while the phone is monitoring a drive.
 * The Dart side still owns GPS, geofences, and uploads. This service does not
 * read the camera and does not control the vehicle.
 */
class MonitorService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: "Advisory work-zone monitoring"
        ensureChannel()
        val notification = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("Cam2WZDx")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setOngoing(true)
            .build()
        startForeground(
            NOTIFICATION_ID,
            notification,
            ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION or ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
        )
        return START_STICKY
    }

    override fun onDestroy() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    private fun ensureChannel() {
        val manager = getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(CHANNEL_ID, "Work zone monitoring", NotificationManager.IMPORTANCE_LOW)
        channel.description = "Shows while Cam2WZDx is watching for work zones. Advisory only."
        manager.createNotificationChannel(channel)
    }

    companion object {
        const val CHANNEL_ID = "cam2wzdx.monitor"
        const val NOTIFICATION_ID = 42
        const val EXTRA_TEXT = "text"
        const val ACTION_UPDATE = "edu.usf.cam2wzdx.UPDATE"
    }
}
