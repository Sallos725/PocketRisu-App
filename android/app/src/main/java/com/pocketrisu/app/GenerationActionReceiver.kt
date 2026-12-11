package com.pocketrisu.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationManagerCompat

/**
 * Handles notification action taps that may arrive after [GenerationService]
 * has already stopped (e.g. Reroll / Retry on completion or failure alerts).
 */
class GenerationActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        val notifId = intent.getIntExtra(EXTRA_NOTIFICATION_ID, -1)
        if (notifId != -1) {
            NotificationManagerCompat.from(context).cancel(notifId)
        }
        val jobId = intent.getStringExtra(GenerationService.EXTRA_JOB_ID).orEmpty()
        if (jobId.isEmpty()) return
        when (action) {
            GenerationService.ACTION_REROLL_JOB -> GenerationTracker.requestReroll(jobId)
            GenerationService.ACTION_STOP_JOB -> GenerationTracker.requestStop(jobId)
        }
    }

    companion object {
        const val EXTRA_NOTIFICATION_ID = "notification_id"
    }
}
