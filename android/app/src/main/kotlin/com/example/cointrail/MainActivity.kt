package com.example.cointrail

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var channels: EngineChannels? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channels = EngineChannels(applicationContext, flutterEngine, activity = this)
    }

    @Deprecated("Overrides FlutterActivity's activity result callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (channels?.onActivityResult(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onPostResume() {
        super.onPostResume()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return

        val settings = getSharedPreferences("cointrail_notifications", Context.MODE_PRIVATE)
        if (settings.getBoolean("permission_prompt_handled", false)) return

        val permission = Manifest.permission.POST_NOTIFICATIONS
        try {
            if (checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) {
                Log.d("CointrailNotifications", "notifications.permission_already_granted")
            } else {
                requestPermissions(arrayOf(permission), NOTIFICATION_PERMISSION_REQUEST)
                Log.i("CointrailNotifications", "notifications.permission_requested")
            }
            settings.edit().putBoolean("permission_prompt_handled", true).apply()
        } catch (error: Exception) {
            Log.e("CointrailNotifications", "notifications.permission_request_failed type=${error.javaClass.simpleName}")
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channels?.close()
        channels = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private companion object {
        const val NOTIFICATION_PERMISSION_REQUEST = 1
    }
}
