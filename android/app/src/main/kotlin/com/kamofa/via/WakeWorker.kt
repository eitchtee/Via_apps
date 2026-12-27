package com.kamofa.via

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkerParameters

/** Runs one inbox sync in a headless Flutter engine (`wakeMain` in Dart). */
class WakeWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        Headless.run(applicationContext, "wakeMain")
        return Result.success()
    }

    // Only used for expedited work before Android 12.
    override suspend fun getForegroundInfo(): ForegroundInfo =
        Headless.foregroundInfo(applicationContext, "Checking for new items")

    companion object {
        /** Blocks for a moment, so not for the main thread. */
        fun enqueue(context: Context) {
            val manager = WorkManager.getInstance(context)
            // A sync that hasn't started yet will fetch this item too.
            val waiting = manager.getWorkInfosForUniqueWork("via-wake").get()
                .any { it.state == WorkInfo.State.ENQUEUED || it.state == WorkInfo.State.BLOCKED }
            if (waiting) return
            val request = OneTimeWorkRequestBuilder<WakeWorker>()
                .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
                // Without it, Android blocks the network for a background app's job.
                .setConstraints(Constraints(requiredNetworkType = NetworkType.CONNECTED))
                .build()
            // APPEND_OR_REPLACE: a wake during a running sync queues exactly one more.
            manager.enqueueUniqueWork("via-wake", ExistingWorkPolicy.APPEND_OR_REPLACE, request)
        }
    }
}
