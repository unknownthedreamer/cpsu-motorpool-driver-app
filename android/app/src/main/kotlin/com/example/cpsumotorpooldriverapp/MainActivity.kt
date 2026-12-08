package com.example.cpsumotorpooldriverapp

import android.media.AudioAttributes
import android.media.MediaPlayer
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "cpsumotorpooldriverapp/notification_sounds"
    private var notificationPlayer: MediaPlayer? = null
    private var playbackResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val assetKey = FlutterInjector.instance().flutterLoader()
            .getLookupKeyForAsset("assets/audio/mixkit-elevator-tone-2863.wav")

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method != "play") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }

                val volume = call.argument<Double>("volume")?.coerceIn(0.0, 1.0) ?: 0.6
                if (notificationPlayer != null) {
                    result.error("SOUND_BUSY", "A notification is already playing.", null)
                    return@setMethodCallHandler
                }
                playbackResult = result
                val player = MediaPlayer()
                notificationPlayer = player

                try {
                    player.setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                    )
                    assets.openFd(assetKey).use { asset ->
                        player.setDataSource(asset.fileDescriptor, asset.startOffset, asset.length)
                    }
                    player.setVolume(volume.toFloat(), volume.toFloat())
                    player.setOnCompletionListener {
                        if (notificationPlayer === it) finishNotificationPlayback(success = true)
                    }
                    player.setOnErrorListener { failedPlayer, _, _ ->
                        if (notificationPlayer === failedPlayer) finishNotificationPlayback(success = false)
                        true
                    }
                    player.prepare()
                    player.start()
                } catch (_: Exception) {
                    finishNotificationPlayback(success = false)
                }
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler(null)
        finishNotificationPlayback(success = false)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun finishNotificationPlayback(success: Boolean) {
        val result = playbackResult
        playbackResult = null
        val player = notificationPlayer
        notificationPlayer = null
        player?.release()
        if (success) {
            result?.success(null)
        } else {
            result?.error("SOUND_UNAVAILABLE", "Unable to play the notification sound.", null)
        }
    }
}
