package com.example.cointrail

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build

internal object MailboxReconnectNotifications {
    private const val CHANNEL_ID = "mailbox_connection"
    private const val NOTIFICATION_ID = 2

    fun post(context: Context, mailboxId: String): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return false
        }

        val manager = context.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && !manager.areNotificationsEnabled()) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    context.getString(R.string.mailbox_reconnect_notification_channel),
                    NotificationManager.IMPORTANCE_DEFAULT,
                ).apply { lockscreenVisibility = Notification.VISIBILITY_PRIVATE },
            )
            val channel = manager.getNotificationChannel(CHANNEL_ID) ?: return false
            if (channel.importance == NotificationManager.IMPORTANCE_NONE) return false
        }

        val openApp = PendingIntent.getActivity(
            context,
            NOTIFICATION_ID,
            Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = builder(context)
            .setSmallIcon(R.drawable.ic_transaction_notification)
            .setContentTitle(context.getString(R.string.mailbox_reconnect_notification_title))
            .setContentText(context.getString(R.string.mailbox_reconnect_notification_body))
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(openApp)
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
            .build()

        manager.notify(tag(mailboxId), NOTIFICATION_ID, notification)
        return true
    }

    fun cancel(context: Context, mailboxId: String) {
        context.getSystemService(NotificationManager::class.java).cancel(tag(mailboxId), NOTIFICATION_ID)
    }

    private fun tag(mailboxId: String): String = "$CHANNEL_ID:$mailboxId"

    @Suppress("DEPRECATION")
    private fun builder(context: Context): Notification.Builder =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            Notification.Builder(context)
        }
}
