package com.example.cointrail

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

internal class EngineChannels(
    private val context: Context,
    engine: FlutterEngine,
    private val headlessSync: HeadlessMailSync? = null,
    activity: Activity? = null,
) {
    private val storage = LocalStorage.get(context)
    private val gmailAuth = GmailAuth(context, activity)
    private val outlookAuth = OutlookAuth(context, activity)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val storageLock = Any()
    private var storageClosed = false
    private var storageCalls = 0
    private var syncClosed = false
    private val messenger = engine.dartExecutor.binaryMessenger
    private val storageChannel = MethodChannel(
        messenger,
        "cointrail/storage",
        StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    )
    private val syncChannel = MethodChannel(messenger, "cointrail/sync")
    private val gmailAuthChannel = MethodChannel(messenger, "cointrail/gmailAuth")
    private val outlookAuthChannel = MethodChannel(messenger, "cointrail/outlookAuth")

    init {
        storageChannel.setMethodCallHandler(::handleStorage)
        syncChannel.setMethodCallHandler(::handleSync)
        gmailAuthChannel.setMethodCallHandler(gmailAuth::handle)
        outlookAuthChannel.setMethodCallHandler(outlookAuth::handle)
        if (headlessSync == null) MailSyncCoordinator.observe(syncChannel)
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean =
        gmailAuth.onActivityResult(requestCode, resultCode, data)

    fun close() {
        syncClosed = true
        MailSyncCoordinator.stopObserving(syncChannel)
        syncChannel.setMethodCallHandler(null)
        storageChannel.setMethodCallHandler(null)
        gmailAuthChannel.setMethodCallHandler(null)
        gmailAuth.close()
        outlookAuthChannel.setMethodCallHandler(null)
        outlookAuth.close()
        MailboxLocks.removeWaiters(this)
        // A storage call that is already running can finish after the Dart engine stops.
        val idle = synchronized(storageLock) {
            storageClosed = true
            storageCalls == 0
        }
        if (idle) MailboxLocks.releaseAll(this)
    }

    private fun handleStorage(call: MethodCall, result: MethodChannel.Result) {
        val open = synchronized(storageLock) {
            if (storageClosed) false else {
                storageCalls++
                true
            }
        }
        if (!open) {
            result.error("storage_closed", "The local storage channel is closed.", null)
            return
        }
        try {
            storage.handle(call, result)
        } finally {
            val drained = synchronized(storageLock) {
                storageCalls--
                storageClosed && storageCalls == 0
            }
            if (drained) mainHandler.post { MailboxLocks.releaseAll(this) }
        }
    }

    private fun handleSync(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "acquireMailbox", "releaseMailbox" -> handleMailboxLock(call, result)
            "schedule" -> {
                if (headlessSync != null) return result.notImplemented()
                val enabled = call.argument<Boolean>("enabled") ?: true
                try {
                    MailSyncWorker.schedule(context, enabled)
                    result.success(null)
                } catch (error: Exception) {
                    Log.e("CointrailSync", "Could not schedule mail sync: ${error.javaClass.simpleName}")
                    result.error("schedule_failed", "Could not schedule mail sync.", null)
                }
            }
            "request" -> {
                if (headlessSync != null) return result.notImplemented()
                val force = call.argument<Boolean>("force") ?: false
                val rulesChanged = call.argument<Boolean>("rulesChanged") ?: false
                val mailboxId = call.argument<String>("mailboxId")
                MailSyncCoordinator.requestFromApp(context, force, rulesChanged, mailboxId) { outcome ->
                    if (!syncClosed) outcome.fold(
                        onSuccess = { result.success(it.toMessage()) },
                        onFailure = { error ->
                            Log.e("CointrailSync", "Could not request mail sync: ${error.javaClass.simpleName}")
                            result.error("request_failed", "Could not start mail sync.", null)
                        },
                    )
                }
            }
            "ready" -> {
                val run = headlessSync ?: return result.notImplemented()
                result.success(
                    mapOf(
                        "force" to run.force,
                        "notifyTransactions" to run.notifyTransactions,
                        "mailboxId" to run.mailboxId,
                    ),
                )
            }
            "notifyTransactionSaved" -> {
                if (headlessSync?.notifyTransactions != true) return result.notImplemented()
                try {
                    val posted = TransactionNotifications.post(
                        context = context,
                        hash = requireNotNull(call.argument<String>("hash")),
                        merchant = requireNotNull(call.argument<String>("merchant")),
                        amount = requireNotNull(call.argument<String>("amount")),
                        direction = requireNotNull(call.argument<String>("direction")),
                    )
                    result.success(posted)
                } catch (error: Exception) {
                    Log.e("CointrailSync", "sync.transaction_notification_failed type=${error.javaClass.simpleName}")
                    result.error("notification_failed", "Could not post transaction notification.", null)
                }
            }
            "notifyMailboxReconnectRequired", "cancelReconnectNotification" ->
                handleReconnectNotification(call, result)
            "finished" -> {
                val run = headlessSync ?: return result.notImplemented()
                val retry = call.argument<Boolean>("retry") ?: false
                val failures = call.argument<List<*>>("failures")?.filterIsInstance<String>().orEmpty()
                result.success(null)
                // Let the platform message return before the coordinator destroys this engine.
                mainHandler.post { run.result.complete(MailSyncResult(retry, failures)) }
            }
            else -> result.notImplemented()
        }
    }

    private fun handleReconnectNotification(call: MethodCall, result: MethodChannel.Result) {
        val post = call.method == "notifyMailboxReconnectRequired"
        if (post && headlessSync?.notifyTransactions != true) return result.notImplemented()
        val mailboxId = call.argument<String>("mailboxId")
        if (mailboxId.isNullOrEmpty()) {
            result.error("invalid_arguments", "A mailbox ID is required.", null)
            return
        }
        try {
            if (post) {
                result.success(MailboxReconnectNotifications.post(context, mailboxId))
            } else {
                MailboxReconnectNotifications.cancel(context, mailboxId)
                result.success(null)
            }
        } catch (error: Exception) {
            Log.e("CointrailSync", "sync.reconnect_notification_failed post=$post type=${error.javaClass.simpleName}")
            result.error("notification_failed", "Could not update the reconnect notification.", null)
        }
    }

    private fun handleMailboxLock(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        if (id.isNullOrEmpty()) {
            result.error("invalid_arguments", "A mailbox ID is required.", null)
        } else if (call.method == "acquireMailbox") {
            MailboxLocks.acquire(id, this, result)
        } else if (MailboxLocks.release(id, this)) {
            result.success(null)
        } else {
            result.error("mailbox_not_locked", "The engine does not hold this mailbox lock.", null)
        }
    }
}

private object MailboxLocks {
    private class Waiter(val owner: EngineChannels, val result: MethodChannel.Result)

    private val owners = mutableMapOf<String, EngineChannels>()
    private val waiting = mutableMapOf<String, ArrayDeque<Waiter>>()

    fun acquire(id: String, owner: EngineChannels, result: MethodChannel.Result) {
        if (id in owners) {
            waiting.getOrPut(id) { ArrayDeque() }.addLast(Waiter(owner, result))
        } else {
            owners[id] = owner
            result.success(null)
        }
    }

    fun release(id: String, owner: EngineChannels): Boolean {
        if (owners[id] != owner) return false
        val queue = waiting[id]
        val next = queue?.removeFirstOrNull()
        if (queue.isNullOrEmpty()) waiting.remove(id)
        if (next == null) {
            owners.remove(id)
        } else {
            owners[id] = next.owner
            next.result.success(null)
        }
        return true
    }

    fun removeWaiters(owner: EngineChannels) {
        waiting.values.forEach { queue -> queue.removeAll { it.owner == owner } }
        waiting.entries.removeAll { it.value.isEmpty() }
    }

    fun releaseAll(owner: EngineChannels) {
        val acquired = owners.filterValues { it == owner }.keys
        acquired.forEach { id -> release(id, owner) }
    }
}
