package com.pckt.pckt

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.ArrayDeque
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Hands a freshly received bank SMS to Pckt's real Dart pipeline (parse ->
 * dedup -> categorise -> store -> "Expense added" notification), even when the
 * app is closed.
 *
 * * App process alive (Activity engine exists): the running Dart side is told
 *   to pick the message up (`pckt/live` -> `drain`), so the open UI updates at
 *   once and shows a snackbar instead of a notification.
 * * Otherwise: a short-lived headless FlutterEngine runs `smsBackgroundMain`
 *   (lib/main.dart), which does the same work and posts the notification.
 *
 * Jobs run one at a time so two engines never write the database together.
 * If anything fails or takes too long the message is simply left for the
 * regular pickup on the next app open (SmsAlertReceiver records a marker).
 */
object SmsBackgroundIngest {
    /** A broadcast receiver may run for ~10 s; stay below that. */
    private const val TIMEOUT_MS = 9_000L

    private val main = Handler(Looper.getMainLooper())

    /** Set by MainActivity while its Flutter engine is alive. */
    @Volatile
    var liveChannel: MethodChannel? = null

    private class Job(val hints: List<Map<String, Any?>>, val finish: () -> Unit) {
        @Volatile
        var cleanup: (() -> Unit)? = null
    }

    private val queue = ArrayDeque<Job>()
    private var running = false

    fun submit(context: Context, hints: List<Map<String, Any?>>, finish: () -> Unit) {
        val app = context.applicationContext
        main.post {
            queue.add(Job(hints, finish))
            if (!running) next(app)
        }
    }

    private fun next(app: Context) {
        val job = queue.poll()
        if (job == null) {
            running = false
            return
        }
        running = true
        val finished = AtomicBoolean(false)
        val complete: () -> Unit = {
            if (finished.compareAndSet(false, true)) {
                try {
                    job.cleanup?.invoke()
                } catch (e: Throwable) {
                    // Nothing useful to do.
                }
                try {
                    job.finish()
                } catch (e: Throwable) {
                    // The receiver's PendingResult was already finished.
                }
                main.post { next(app) }
            }
        }
        main.postDelayed({ complete() }, TIMEOUT_MS)

        val live = liveChannel
        if (live == null) {
            runHeadless(app, job, complete)
            return
        }
        try {
            live.invokeMethod(
                "drain",
                mapOf("messages" to job.hints),
                object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        complete()
                    }

                    // The app is up but its Dart side isn't listening yet
                    // (cold start in progress, onboarding): use the headless path.
                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                        runHeadless(app, job, complete)
                    }

                    override fun notImplemented() {
                        runHeadless(app, job, complete)
                    }
                },
            )
        } catch (e: Throwable) {
            runHeadless(app, job, complete)
        }
    }

    private fun runHeadless(app: Context, job: Job, complete: () -> Unit) {
        if (job.cleanup != null) return // already started
        val engine = try {
            FlutterEngine(app)
        } catch (e: Throwable) {
            complete()
            return
        }
        val destroyed = AtomicBoolean(false)
        job.cleanup = {
            if (destroyed.compareAndSet(false, true)) {
                try {
                    engine.destroy()
                } catch (e: Throwable) {
                    // Already gone.
                }
            }
        }
        val messenger = engine.dartExecutor.binaryMessenger
        SmsInbox.registerReadOnlyChannel(messenger, app)
        MethodChannel(messenger, "pckt/bg").setMethodCallHandler { call, result ->
            when (call.method) {
                "takePending" -> result.success(job.hints)
                "done" -> {
                    result.success(null)
                    main.post { complete() }
                }
                else -> result.notImplemented()
            }
        }
        try {
            val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
            engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(bundle, "smsBackgroundMain"))
        } catch (e: Throwable) {
            complete()
        }
    }
}
