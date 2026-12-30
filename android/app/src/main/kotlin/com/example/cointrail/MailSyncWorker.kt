package com.example.cointrail

import android.content.Context
import android.util.Log
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

class MailSyncWorker(context: Context, parameters: WorkerParameters) :
    CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val attempt = runAttemptCount + 1
        Log.i(TAG, "sync.periodic_dispatched attempt=$attempt")
        val sync = MailSyncCoordinator.request(applicationContext, source = PERIODIC_SOURCE)
        // After the initial attempt and two retries, resume the regular schedule.
        val retry = sync.retry && runAttemptCount < MAX_RETRIES
        if (sync.retry) {
            Log.w(TAG, "sync.periodic_attempt_finished attempt=$attempt retry=$retry")
        }
        return if (retry) Result.retry() else Result.success()
    }

    companion object {
        private const val PERIODIC_WORK = "cointrail.mail.sync"
        private const val MAX_RETRIES = 2
        private const val INTERVAL_MINUTES = 15L

        internal fun schedule(context: Context, enabled: Boolean) {
            val manager = WorkManager.getInstance(context)
            if (!enabled) {
                manager.cancelUniqueWork(PERIODIC_WORK)
                Log.i(TAG, "sync.periodic_cancel_requested")
                return
            }
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()
            val request = PeriodicWorkRequestBuilder<MailSyncWorker>(INTERVAL_MINUTES, TimeUnit.MINUTES)
                .setConstraints(constraints)
                .build()
            manager.enqueueUniquePeriodicWork(PERIODIC_WORK, ExistingPeriodicWorkPolicy.KEEP, request)
            Log.i(TAG, "sync.periodic_schedule_requested intervalMinutes=$INTERVAL_MINUTES")
        }
    }
}

private const val TAG = "CointrailSync"
private const val PERIODIC_SOURCE = "periodic"

internal data class MailSyncResult(
    val retry: Boolean,
    val failures: List<String>,
) {
    fun toMessage(): Map<String, Any> = mapOf("retry" to retry, "failures" to failures)
}

internal class HeadlessMailSync(
    val force: Boolean,
    val notifyTransactions: Boolean,
    val mailboxId: String?,
) {
    val result = CompletableDeferred<MailSyncResult>()
}

/** Both WorkManager and the app use this coordinator on Android's main thread. */
internal object MailSyncCoordinator {
    private class Run(val result: Deferred<MailSyncResult>, val targeted: Boolean) {
        var callers = 0
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val observers = mutableSetOf<MethodChannel>()
    private var active: Run? = null

    fun observe(channel: MethodChannel) {
        observers.add(channel)
    }

    fun stopObserving(channel: MethodChannel) {
        observers.remove(channel)
    }

    fun requestFromApp(
        context: Context,
        force: Boolean,
        rulesChanged: Boolean,
        mailboxId: String?,
        callback: (Result<MailSyncResult>) -> Unit,
    ) {
        // Once requested by the app, the import can finish after its Activity closes.
        scope.launch {
            val source = when {
                mailboxId != null -> "mailbox_reload"
                rulesChanged -> "rules_changed"
                force -> "manual"
                else -> "app"
            }
            val result = try {
                Result.success(request(context, source, force, rulesChanged, mailboxId))
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                Result.failure(error)
            }
            callback(result)
        }
    }

    suspend fun request(
        context: Context,
        source: String,
        force: Boolean = false,
        rulesChanged: Boolean = false,
        mailboxId: String? = null,
    ): MailSyncResult = withContext(Dispatchers.Main.immediate) {
        val targeted = mailboxId != null
        var needsFreshRules = rulesChanged
        while (true) {
            val current = active ?: break
            // A rule edit needs a run that reads updated storage. A targeted
            // run must process its account even when another run was active.
            if (targeted || current.targeted || needsFreshRules) {
                Log.d(TAG, "sync.run_waiting source=$source activeTargeted=${current.targeted}")
                awaitRun(current)
                needsFreshRules = false
            } else {
                Log.i(TAG, "sync.run_joined source=$source")
                awaitRun(current)?.let { return@withContext it }
            }
        }
        val started = scope.async {
            try {
                Log.i(TAG, "sync.run_started source=$source")
                val result = runHeadless(
                    context.applicationContext,
                    HeadlessMailSync(
                        force,
                        notifyTransactions = source == PERIODIC_SOURCE,
                        mailboxId = mailboxId,
                    ),
                )
                Log.i(
                    TAG,
                    "sync.run_finished source=$source failures=${result.failures.size} retry=${result.retry}",
                )
                for (channel in observers.toList()) {
                    channel.invokeMethod("completed", result.toMessage())
                }
                result
            } catch (error: CancellationException) {
                Log.i(TAG, "sync.run_cancelled source=$source")
                throw error
            } finally {
                active = null
            }
        }
        val run = Run(started, targeted)
        if (!started.isCompleted) active = run
        awaitRun(run) ?: error("A newly started mail sync was cancelled.")
    }

    private suspend fun awaitRun(run: Run): MailSyncResult? {
        run.callers++
        try {
            return run.result.await()
        } catch (error: CancellationException) {
            currentCoroutineContext().ensureActive()
            return null
        } finally {
            run.callers--
            if (run.callers == 0 && !run.result.isCompleted) {
                run.result.cancel()
            }
        }
    }

    private suspend fun runHeadless(context: Context, sync: HeadlessMailSync): MailSyncResult {
        try {
            val engine = FlutterEngine(context)
            try {
                val channels = EngineChannels(context, engine, sync)
                try {
                    val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
                    engine.dartExecutor.executeDartEntrypoint(
                        DartExecutor.DartEntrypoint(bundle, "cointrailBackgroundSync"),
                    )
                    val result = withTimeoutOrNull(TimeUnit.MINUTES.toMillis(9)) { sync.result.await() }
                    if (result != null) return result
                    Log.w(TAG, "sync.run_timed_out")
                    return MailSyncResult(true, listOf("Mail sync timed out."))
                } finally {
                    channels.close()
                }
            } finally {
                engine.destroy()
            }
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            Log.e(TAG, "sync.run_failed type=${error.javaClass.simpleName}")
            return MailSyncResult(true, listOf("Mail sync could not start."))
        }
    }
}
