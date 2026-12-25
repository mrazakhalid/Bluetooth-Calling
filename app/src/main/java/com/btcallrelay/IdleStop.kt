package com.btcallrelay

import android.app.AlarmManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.SystemClock

/**
 * Stops a link service (and so its notification) once the phones have been apart for two hours.
 * Uses an alarm because timers stand still while the phone sleeps. Opening Dialer starts the service again.
 */
class IdleStop(private val service: Service) {
    private val alarms = service.getSystemService(AlarmManager::class.java)
    private val pending = PendingIntent.getService(service, 90,
        Intent(service, service.javaClass).setAction(ACTION), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    @Volatile private var since = 0L

    /** The link is down from now on (or the user just did something): start counting. */
    fun disconnected() {
        since = SystemClock.elapsedRealtime()
        arm(LIMIT_MS)
    }

    fun connected() {
        since = 0L
        alarms.cancel(pending)
    }

    /** Called when the alarm fires. True = time to stop; [busy] puts it off for a while. */
    fun due(busy: Boolean): Boolean {
        val from = since
        if (from == 0L) return false
        val left = LIMIT_MS - (SystemClock.elapsedRealtime() - from)
        when {
            left > 0 -> arm(left)
            busy -> arm(RETRY_MS)
            else -> return true
        }
        return false
    }

    private fun arm(inMs: Long) =
        alarms.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + inMs, pending)

    companion object {
        const val ACTION = "idle_check"
        private const val LIMIT_MS = 2 * 60 * 60 * 1000L
        private const val RETRY_MS = 15 * 60 * 1000L
    }
}
