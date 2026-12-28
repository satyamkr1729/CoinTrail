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
import android.widget.RemoteViews

internal object TransactionNotifications {
    private const val CHANNEL_ID = "automatic_transactions"
    private const val NOTIFICATION_ID = 1

    fun post(
        context: Context,
        hash: String,
        merchant: String,
        amount: String,
        direction: String,
    ): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return false
        }

        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    context.getString(R.string.transaction_notification_channel),
                    NotificationManager.IMPORTANCE_DEFAULT,
                ).apply { lockscreenVisibility = Notification.VISIBILITY_PRIVATE },
            )
            val channel = manager.getNotificationChannel(CHANNEL_ID) ?: return false
            if (channel.importance == NotificationManager.IMPORTANCE_NONE) return false
        }

        val (amountColor, amountDescription) = when (direction) {
            "debit" -> R.color.transaction_notification_debit to R.string.transaction_notification_debit_amount
            "credit" -> R.color.transaction_notification_credit to R.string.transaction_notification_credit_amount
            else -> throw IllegalArgumentException("Invalid transaction direction.")
        }
        // Keep the notification payload small even if a rule captures a very long name.
        val merchantText = merchant.take(512)
        val card = RemoteViews(context.packageName, R.layout.transaction_notification).apply {
            setTextViewText(R.id.transaction_notification_merchant, merchantText)
            setTextViewText(R.id.transaction_notification_amount, amount)
            setContentDescription(R.id.transaction_notification_amount, context.getString(amountDescription, amount))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                setColorStateList(R.id.transaction_notification_amount, "setTextColor", amountColor)
            } else {
                setTextColor(R.id.transaction_notification_amount, context.getColor(amountColor))
            }
        }
        val openApp = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val publicVersion = builder(context)
            .setSmallIcon(R.drawable.ic_transaction_notification)
            .setContentTitle(context.getString(R.string.transaction_notification_title))
            .setContentIntent(openApp)
            .build()
        val notification = builder(context)
            .setSmallIcon(R.drawable.ic_transaction_notification)
            .setContentTitle(merchantText)
            .setContentText(amount)
            .setStyle(Notification.DecoratedCustomViewStyle())
            .setCustomContentView(card)
            .setCustomBigContentView(card)
            .setCustomHeadsUpContentView(card)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .setContentIntent(openApp)
            .setAutoCancel(true)
            .build()
        manager.notify(hash, NOTIFICATION_ID, notification)
        return true
    }

    @Suppress("DEPRECATION")
    private fun builder(context: Context): Notification.Builder =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            Notification.Builder(context)
        }
}
