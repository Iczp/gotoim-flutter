package com.example.gotoim_flutter

import android.app.PictureInPictureParams
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log
import android.util.Rational
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.example.gotoim_flutter.native.NativeDevicePlugin
import com.example.gotoim_flutter.task.MiniAppActivity

class MainActivity : FlutterActivity() {

    override fun getRenderMode(): RenderMode = RenderMode.surface

    companion object {
        private const val TAG = "MainActivity"
        private const val CHANNEL_NAME = "com.gotoim.task_manager"
        private const val CALL_PIP_CHANNEL = "com.gotoim.call_pip"
    }

    private var nativeDevicePlugin: NativeDevicePlugin? = null
    private var taskManagerChannel: MethodChannel? = null
    private var callPipChannel: MethodChannel? = null
    private var callPipActive = false
    private var callPipVideo = false
    private var incomingRingtone: Ringtone? = null
    private var incomingVibrator: Vibrator? = null

    private fun stopIncomingAlert() {
        incomingRingtone?.stop()
        incomingRingtone = null
        incomingVibrator?.cancel()
        incomingVibrator = null
    }

    private fun startIncomingAlert() {
        stopIncomingAlert()
        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val notifications = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            notifications.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL) return
        if (audio.ringerMode == AudioManager.RINGER_MODE_NORMAL) {
            incomingRingtone = RingtoneManager.getRingtone(this, RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) incomingRingtone?.isLooping = true
            incomingRingtone?.play()
        }
        if (audio.ringerMode != AudioManager.RINGER_MODE_SILENT) {
            val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
                getSystemService(VibratorManager::class.java)?.defaultVibrator
            else @Suppress("DEPRECATION") (getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator)
            if (vibrator?.hasVibrator() == true) {
                incomingVibrator = vibrator
                val pattern = longArrayOf(0, 500, 1000)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                    vibrator.vibrate(VibrationEffect.createWaveform(pattern, 0))
                else @Suppress("DEPRECATION") vibrator.vibrate(pattern, 0)
            }
        }
    }

    private fun canUseCallPip(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun callPipParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational(16, if (callPipVideo) 9 else 7))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(callPipActive)
                .setSeamlessResizeEnabled(callPipVideo)
        }
        return builder.build()
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (callPipActive && canUseCallPip() &&
            Build.VERSION.SDK_INT < Build.VERSION_CODES.S && !isInPictureInPictureMode
        ) {
            enterPictureInPictureMode(callPipParams())
        }
    }

    override fun onPictureInPictureModeChanged(inPip: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(inPip, newConfig)
        callPipChannel?.invokeMethod("modeChanged", inPip)
    }

    private val taskReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                MiniAppActivity.ACTION_MINI_APP_MINIMIZED -> {
                    val payload = mapOf(
                        "appId" to intent.getStringExtra("appId"),
                        "title" to intent.getStringExtra("title"),
                        "url" to intent.getStringExtra("url"),
                        "iconUrl" to intent.getStringExtra("iconUrl")
                    )
                    Log.d(TAG, "[AppTask] onReceive ACTION_MINI_APP_MINIMIZED $payload")
                    taskManagerChannel?.invokeMethod("onMiniAppMinimized", payload)
                }
                MiniAppActivity.ACTION_MINI_APP_CLOSED -> {
                    val payload = mapOf(
                        "appId" to intent.getStringExtra("appId")
                    )
                    Log.d(TAG, "[AppTask] onReceive ACTION_MINI_APP_CLOSED $payload")
                    taskManagerChannel?.invokeMethod("onMiniAppClosed", payload)
                }
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        callPipChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CALL_PIP_CHANNEL)
        callPipChannel?.setMethodCallHandler { call, result ->
            if (call.method == "startIncomingAlert") {
                try { startIncomingAlert(); result.success(null) }
                catch (error: RuntimeException) { stopIncomingAlert(); result.error("ALERT_FAILED", "Unable to start incoming alert", null) }
                return@setMethodCallHandler
            }
            if (call.method == "stopIncomingAlert") {
                stopIncomingAlert()
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method == "startScreenShareService") {
                // Android 14+ requires the projection consent before starting this service.
                if (call.argument<Boolean>("beforeConsent") == true &&
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                val ready = object : ResultReceiver(Handler(Looper.getMainLooper())) {
                    override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
                        if (resultCode == 0) result.success(true)
                        else result.error("PROJECTION_SERVICE_FAILED", "Unable to start screen sharing", null)
                    }
                }
                val service = Intent(this, CallScreenShareService::class.java)
                    .putExtra(CallScreenShareService.EXTRA_READY, ready)
                try {
                    val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(service)
                    else startService(service)
                    if (started == null) {
                        result.error("PROJECTION_SERVICE_FAILED", "Unable to start screen sharing", null)
                    }
                } catch (error: RuntimeException) {
                    Log.w(TAG, "Unable to request media projection service", error)
                    result.error("PROJECTION_SERVICE_FAILED", "Unable to start screen sharing", null)
                }
                return@setMethodCallHandler
            }
            if (call.method == "stopScreenShareService") {
                stopService(Intent(this, CallScreenShareService::class.java))
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method != "setActive") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (canUseCallPip()) {
                callPipActive = call.argument<Boolean>("active") == true
                callPipVideo = call.argument<Boolean>("video") == true
                setPictureInPictureParams(callPipParams())
            }
            result.success(null)
        }

        // Register Native / Device capabilities plugin
        nativeDevicePlugin = NativeDevicePlugin.register(flutterEngine, applicationContext, this)

        // Register Task Manager Channel
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        taskManagerChannel = channel

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "openMiniApp" -> {
                    val appId = call.argument<String>("appId")
                    val title = call.argument<String>("title")
                    val url = call.argument<String>("url")
                    val iconUrl = call.argument<String>("iconUrl")
                    val reuseExisting = call.argument<Boolean>("reuseExisting") ?: true

                    if (appId == null || url == null) {
                        result.error("INVALID_ARGUMENT", "appId and url are required", null)
                        return@setMethodCallHandler
                    }

                    Log.d(TAG, "[AppTask] openMiniApp appId=$appId url=$url reuse=$reuseExisting")

                    val intent = Intent(this, MiniAppActivity::class.java).apply {
                        // Task identity: gotoim://miniapp/{appId}
                        data = Uri.parse("gotoim://miniapp/$appId")

                        // Create a new document task or bring existing one to front.
                        addFlags(Intent.FLAG_ACTIVITY_NEW_DOCUMENT)
                        if (!reuseExisting) {
                            addFlags(Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
                        }

                        putExtra("appId", appId)
                        putExtra("title", title ?: appId)
                        putExtra("url", url)
                        putExtra("iconUrl", iconUrl)
                        putExtra("reuseExisting", reuseExisting)
                    }

                    startActivity(intent)
                    result.success(null)
                }
                "closeCurrentTask" -> {
                    Log.d(TAG, "[AppTask] closeCurrentTask (main activity)")
                    // The main activity should not be removed from recents.
                    // This is a no-op from the main activity's perspective.
                    result.success(null)
                }
                "closeTaskByAppId" -> {
                    val appId = call.argument<String>("appId")
                    Log.d(TAG, "[AppTask] closeTaskByAppId appId=$appId")
                    if (appId != null) {
                        val am = getSystemService(Context.ACTIVITY_SERVICE) as android.app.ActivityManager
                        for (appTask in am.appTasks) {
                            val taskInfo = appTask.taskInfo
                            if (taskInfo?.baseIntent?.data?.toString() == "gotoim://miniapp/$appId") {
                                appTask.finishAndRemoveTask()
                                break
                            }
                        }

                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // Register broadcast receiver for mini app events
        val filter = IntentFilter().apply {
            addAction(MiniAppActivity.ACTION_MINI_APP_MINIMIZED)
            addAction(MiniAppActivity.ACTION_MINI_APP_CLOSED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(taskReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(taskReceiver, filter)
        }
    }

    override fun onDestroy() {
        stopIncomingAlert()
        stopService(Intent(this, CallScreenShareService::class.java))
        callPipChannel?.setMethodCallHandler(null)
        callPipChannel = null
        try {
            unregisterReceiver(taskReceiver)
        } catch (_: Exception) {}
        taskManagerChannel?.setMethodCallHandler(null)
        taskManagerChannel = null
        nativeDevicePlugin?.onDestroy()
        nativeDevicePlugin = null
        super.onDestroy()
    }
}

