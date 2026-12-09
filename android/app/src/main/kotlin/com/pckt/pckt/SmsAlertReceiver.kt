package com.pckt.pckt

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import java.util.Locale

/**
 * Wakes up when an SMS arrives and, if it could be a bank transaction, hands it
 * to Pckt's Dart pipeline (see [SmsBackgroundIngest]) so the transaction is
 * added automatically, even with the app closed. The "Expense added" /
 * "Income added" notification is then posted by Dart once the transaction
 * really exists. There is deliberately NO "tap to add it" notification: nothing
 * needs a tap.
 *
 * The check here is only a cheap pre-filter (so OTPs and chats don't start a
 * Flutter engine); the real decision is made by the Dart parser.
 */
class SmsAlertReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        if (!enabled(context)) return
        val parts = try {
            Telephony.Sms.Intents.getMessagesFromIntent(intent)
        } catch (e: Exception) {
            return
        } ?: return
        val now = System.currentTimeMillis()
        // Multipart messages arrive as several PDUs from one sender.
        val hints = parts.filterNotNull()
            .groupBy { it.displayOriginatingAddress ?: it.originatingAddress ?: "" }
            .mapNotNull { (sender, msgs) ->
                val body = msgs.joinToString("") { it.displayMessageBody ?: it.messageBody ?: "" }
                if (!mightBeTransaction(body)) {
                    null
                } else {
                    mapOf<String, Any?>("sender" to sender, "body" to body, "at" to now)
                }
            }
        if (hints.isEmpty()) return
        // Safety net: if the background run can't finish, the next app open
        // reads the inbox from this moment (SmsSyncController.pickupIncomingSms).
        recordPendingRealtime(context, now)
        val pending: PendingResult? = goAsync()
        SmsBackgroundIngest.submit(context, hints) { pending?.finish() }
    }

    companion object {
        /** Flutter's shared_preferences (legacy API) file; keys get a "flutter." prefix. */
        private const val PREFS = "FlutterSharedPreferences"

        /** "Add transactions instantly" (Settings → SMS). Missing = on. */
        private const val PREF_INSTANT = "flutter.sms.alerts"
        private const val PREF_SMS = "flutter.sms.enabled"
        private const val PREF_PENDING_REALTIME = "flutter.sms.pendingRealtimeMillis"

        private val amount = Regex(
            "(rs\\.?|inr|₹|\\$|€|£|¥|" +
                "(?<![a-z])(?:usd|eur|gbp|aed|sar|qar|kwd|omr|bhd|sgd|myr|cad|aud|jpy|nzd|chf|thb|idr|php|pkr|lkr|npr|bdt)(?![a-z]))" +
                "\\s*[0-9]"
        )
        private val verb = Regex(
            "\\b(debited|debit|credited|credit|spent|withdrawn|sent|paid|deducted|purchase|received|deposited|" +
                "refunded|refund|reversed|transferred|txn|transaction|upi|dr|cr)\\b"
        )
        private val otpOnly = Regex("\\b(otp|one[- ]time password|verification code|login code)\\b")

        private fun enabled(context: Context): Boolean {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            return prefs.getBoolean(PREF_SMS, false) && prefs.getBoolean(PREF_INSTANT, true)
        }

        private fun recordPendingRealtime(context: Context, now: Long) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val existing = prefs.getLong(PREF_PENDING_REALTIME, 0L)
            if (existing <= 0L || now < existing) {
                prefs.edit().putLong(PREF_PENDING_REALTIME, now).apply()
            }
        }

        /** Loose on purpose: an amount or a money verb, and not just an OTP. */
        fun mightBeTransaction(body: String): Boolean {
            if (body.isBlank()) return false
            val lower = body.lowercase(Locale.ROOT)
            if (!lower.any { it.isDigit() }) return false
            if (otpOnly.containsMatchIn(lower) && !amount.containsMatchIn(lower)) return false
            return amount.containsMatchIn(lower) || verb.containsMatchIn(lower)
        }
    }
}
