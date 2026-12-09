package com.mekaar.mekaar_chat

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters

/**
 * WorkManager Android untuk membangunkan / mengirim ulang antrean SOS offline
 * setelah jaringan pulih meskipun proses Flutter sebelumnya telah mati (SG-10).
 */
class SosOfflineFlushWorker(
    appContext: Context,
    workerParams: WorkerParameters
) : Worker(appContext, workerParams) {

    companion object {
        const val UNIQUE_WORK_NAME = "mekaar_sos_offline_flush"
        private const val PREFS_FLUTTER = "FlutterSharedPreferences"
        private const val KEY_PENDING_SOS = "flutter.pending_sos_queue"
        private const val FLUSH_CHANNEL_ID = "mekaar_sos_offline_sync"
        private const val FLUSH_NOTIFICATION_ID = 60999

        fun schedule(context: Context) {
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()
            val request = OneTimeWorkRequestBuilder<SosOfflineFlushWorker>()
                .setConstraints(constraints)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                UNIQUE_WORK_NAME,
                ExistingWorkPolicy.KEEP,
                request
            )
        }

        fun cancel(context: Context) {
            WorkManager.getInstance(context).cancelUniqueWork(UNIQUE_WORK_NAME)
        }
    }

    override fun doWork(): Result {
        val prefs = applicationContext.getSharedPreferences(PREFS_FLUTTER, Context.MODE_PRIVATE)
        val rawValue = prefs.all[KEY_PENDING_SOS]
        val hasPending = when (rawValue) {
            is String -> rawValue.isNotBlank() && rawValue != "[]"
            is Set<*> -> rawValue.isNotEmpty()
            else -> false
        }

        if (!hasPending) {
            return Result.success()
        }

        val notificationManager =
            applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                FLUSH_CHANNEL_ID,
                "Sinkronisasi Darurat Offline",
                NotificationManager.IMPORTANCE_HIGH
            )
            notificationManager.createNotificationChannel(channel)
        }

        val launchIntent = Intent(applicationContext, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("flushPendingSos", true)
            AegisNativeBridge.attachIntentNonce(applicationContext, this)
        }
        val pendingIntent = PendingIntent.getActivity(
            applicationContext,
            FLUSH_NOTIFICATION_ID,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notification = NotificationCompat.Builder(applicationContext, FLUSH_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_mekaar)
            .setContentTitle("Koneksi Pulih — Antrean SOS Siap Dikirim")
            .setContentText("Ketuk untuk melanjutkan pengiriman sinyal darurat yang tertunda.")
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .build()

        notificationManager.notify(FLUSH_NOTIFICATION_ID, notification)
        return Result.success()
    }
}
