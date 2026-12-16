package com.aitalk.ai_talks

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var toggleReceiver: BroadcastReceiver? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "ai_talks/keep_alive",
        )
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    try {
                        KeepAliveService.start(this)
                        result.success(null)
                    } catch (e: Exception) {
                        // e.g. ForegroundServiceStartNotAllowedException
                        result.error("keep_alive_start_failed", e.message, null)
                    }
                }
                "stop" -> {
                    try {
                        KeepAliveService.stop(this)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("keep_alive_stop_failed", e.message, null)
                    }
                }
                "update" -> {
                    val text = call.argument<String>("text") ?: "Simulation running"
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: true
                    KeepAliveService.update(this, text, isPlaying)
                    result.success(null)
                }
                "requestNotificationPermission" -> {
                    requestNotificationPermission()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        registerToggleReceiver(channel)
    }

    /** The notification's Pause/Play action is a broadcast; forward it to Dart. */
    private fun registerToggleReceiver(channel: MethodChannel) {
        unregisterToggleReceiver()
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action == KeepAliveService.ACTION_TOGGLE_PLAY_PAUSE) {
                    channel.invokeMethod("onTogglePlayPause", null)
                }
            }
        }
        val filter = IntentFilter(KeepAliveService.ACTION_TOGGLE_PLAY_PAUSE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.registerReceiver(
                this,
                receiver,
                filter,
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
        } else {
            // Pre-13 ignores that flag: a signature permission guards it.
            registerReceiver(receiver, filter, TOGGLE_PERMISSION, null)
        }
        toggleReceiver = receiver
    }

    private fun unregisterToggleReceiver() {
        toggleReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: IllegalArgumentException) {
                // Already unregistered with the activity.
            }
        }
        toggleReceiver = null
    }

    override fun onDestroy() {
        unregisterToggleReceiver()
        super.onDestroy()
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                NOTIFICATION_PERMISSION_REQUEST,
            )
        }
    }

    companion object {
        private const val NOTIFICATION_PERMISSION_REQUEST = 1001
        private const val TOGGLE_PERMISSION =
            "com.aitalk.ai_talks.KEEP_ALIVE_TOGGLE"
    }
}
