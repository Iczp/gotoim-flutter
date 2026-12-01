package com.example.gotoim_flutter

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.ResultReceiver
import android.util.Log

class CallScreenShareService : Service() {
    companion object {
        const val EXTRA_READY = "callScreenShareReady"
        private const val CHANNEL_ID = "call_screen_share"
        private const val NOTIFICATION_ID = 5310
    }

    override fun onBind(intent: Intent?): IBinder? = null

    @Suppress("DEPRECATION")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val ready = intent?.getParcelableExtra<ResultReceiver>(EXTRA_READY)
        try {
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                getSystemService(NotificationManager::class.java).createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "通话屏幕共享", NotificationManager.IMPORTANCE_LOW)
                )
                Notification.Builder(this, CHANNEL_ID)
            } else {
                Notification.Builder(this)
            }
            val notification = builder
                .setSmallIcon(android.R.drawable.ic_menu_camera)
                .setContentTitle("正在共享屏幕")
                .setContentText("GotoIM 通话正在共享屏幕")
                .setOngoing(true)
                .build()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            ready?.send(0, null)
        } catch (error: RuntimeException) {
            Log.w("CallScreenShareService", "Unable to start media projection service", error)
            stopSelf(startId)
            ready?.send(1, null)
        }
        return START_NOT_STICKY
    }
}
