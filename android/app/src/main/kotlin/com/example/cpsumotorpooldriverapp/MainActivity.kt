package com.example.cpsumotorpooldriverapp

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "cpsumotorpooldriverapp/notification_sounds"
    private val alertsChannel = "motorpool_trip_updates"
    private val audioAsset = "assets/audio/mixkit-elevator-tone-2863.wav"
    private var player: MediaPlayer? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        createAlertsChannel()
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                val volume = call.argument<Double>("volume")?.coerceIn(0.0, 1.0)?.toFloat() ?: 0.6f
                try {
                    when (call.method) {
                        "enable" -> {
                            enableAlerts()
                            result.success(null)
                        }
                        "play" -> {
                            play(volume)
                            result.success(null)
                        }
                        "post" -> {
                            val posted = postAlert()
                            if (posted && volume > 0f) play(volume)
                            result.success(posted)
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    result.error("ALERT_UNAVAILABLE", "Unable to deliver the notification alert.", null)
                }
            }
    }

    private fun createAlertsChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                alertsChannel, "Trip updates", NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "CPSU Motorpool driver inbox updates"
                setSound(null, null)
            }
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    private fun enableAlerts() {
        val asked = getPreferences(MODE_PRIVATE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
            (!asked.getBoolean("notification_permission_requested", false) ||
                shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS))
        ) {
            asked.edit().putBoolean("notification_permission_requested", true).apply()
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 100)
            return
        }
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
        }
        startActivity(intent)
    }

    @Suppress("DEPRECATION")
    private fun postAlert(): Boolean {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && !manager.areNotificationsEnabled()) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            manager.getNotificationChannel(alertsChannel)?.importance == NotificationManager.IMPORTANCE_NONE
        ) return false

        val launch = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val pending = PendingIntent.getActivity(this, 0, launch, PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            Notification.Builder(this, alertsChannel) else Notification.Builder(this)
        manager.notify(1, builder.setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("CPSU Motorpool")
            .setContentText("New driver inbox updates")
            .setAutoCancel(true)
            .setContentIntent(pending)
            .build())
        return true
    }

    private fun play(volume: Float) {
        if (volume <= 0f || player != null) return
        val media = MediaPlayer()
        player = media
        try {
            media.setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build())
            val assetKey = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(audioAsset)
            assets.openFd(assetKey).use { media.setDataSource(it.fileDescriptor, it.startOffset, it.length) }
            media.setVolume(volume, volume)
            media.setOnPreparedListener { it.start() }
            media.setOnCompletionListener { releasePlayer() }
            media.setOnErrorListener { _, _, _ -> releasePlayer(); true }
            media.prepareAsync()
        } catch (error: Exception) {
            releasePlayer()
            throw error
        }
    }

    private fun releasePlayer() {
        player?.release()
        player = null
    }

    override fun onDestroy() {
        releasePlayer()
        super.onDestroy()
    }
}
