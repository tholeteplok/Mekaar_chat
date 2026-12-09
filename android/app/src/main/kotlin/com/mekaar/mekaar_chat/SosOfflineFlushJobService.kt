package com.mekaar.mekaar_chat

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.core.app.NotificationCompat
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyStore
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * JobService native Android berbasis JobScheduler (tanpa WorkManager/Room) untuk
 * mengirim antrean SOS offline langsung ke server begitu konektivitas pulih —
 * bahkan saat proses aplikasi mati (SG-10).
 *
 * Kredensial sesi disimpan sementara di brankas terenkripsi Android Keystore
 * (AES-256-GCM) dan langsung dihapus setelah sesi SOS berhasil terkirim atau dibatalkan.
 */
class SosOfflineFlushJobService : JobService() {

    companion object {
        const val JOB_ID = 60998
        private const val PREFS_FLUTTER = "FlutterSharedPreferences"
        private const val KEY_PENDING_SOS = "flutter.pending_sos_queue"
        private const val PREFS_VAULT = "mekaar_sos_offline_vault"
        private const val KEY_VAULT_IV = "vault_iv"
        private const val KEY_VAULT_CT = "vault_ct"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "mekaar_sos_offline_aes_key"
        private const val FLUSH_CHANNEL_ID = "mekaar_sos_offline_sync"
        private const val FLUSH_NOTIFICATION_ID = 60999

        private val executor = Executors.newSingleThreadExecutor()

        fun schedule(context: Context, payloadJson: String? = null) {
            if (!payloadJson.isNullOrBlank()) {
                saveEncryptedPayload(context, payloadJson)
            }
            val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler
                ?: return
            val componentName = ComponentName(context, SosOfflineFlushJobService::class.java)
            val jobInfo = JobInfo.Builder(JOB_ID, componentName)
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setBackoffCriteria(15_000L, JobInfo.BACKOFF_POLICY_EXPONENTIAL)
                .build()
            scheduler.schedule(jobInfo)
        }

        fun cancel(context: Context) {
            val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler
            scheduler?.cancel(JOB_ID)
            clearEncryptedPayload(context)
        }

        private fun getOrCreateSecretKey(): SecretKey {
            val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            val existing = keyStore.getKey(KEY_ALIAS, null) as? SecretKey
            if (existing != null) return existing
            val keyGenerator = KeyGenerator.getInstance(
                KeyProperties.KEY_ALGORITHM_AES,
                ANDROID_KEYSTORE
            )
            val spec = KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
            keyGenerator.init(spec)
            return keyGenerator.generateKey()
        }

        private fun saveEncryptedPayload(context: Context, jsonString: String) {
            try {
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.ENCRYPT_MODE, getOrCreateSecretKey())
                val cipherBytes = cipher.doFinal(jsonString.toByteArray(Charsets.UTF_8))
                val ivB64 = Base64.encodeToString(cipher.iv, Base64.NO_WRAP)
                val ctB64 = Base64.encodeToString(cipherBytes, Base64.NO_WRAP)
                context.getSharedPreferences(PREFS_VAULT, Context.MODE_PRIVATE)
                    .edit()
                    .putString(KEY_VAULT_IV, ivB64)
                    .putString(KEY_VAULT_CT, ctB64)
                    .apply()
            } catch (_: Exception) {}
        }

        private fun loadEncryptedPayload(context: Context): JSONObject? {
            return try {
                val prefs = context.getSharedPreferences(PREFS_VAULT, Context.MODE_PRIVATE)
                val ivB64 = prefs.getString(KEY_VAULT_IV, null) ?: return null
                val ctB64 = prefs.getString(KEY_VAULT_CT, null) ?: return null
                val iv = Base64.decode(ivB64, Base64.NO_WRAP)
                val ct = Base64.decode(ctB64, Base64.NO_WRAP)
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.DECRYPT_MODE, getOrCreateSecretKey(), GCMParameterSpec(128, iv))
                val plain = cipher.doFinal(ct)
                JSONObject(String(plain, Charsets.UTF_8))
            } catch (_: Exception) {
                null
            }
        }

        private fun clearEncryptedPayload(context: Context) {
            context.getSharedPreferences(PREFS_VAULT, Context.MODE_PRIVATE)
                .edit()
                .clear()
                .apply()
        }
    }

    override fun onStartJob(params: JobParameters?): Boolean {
        executor.execute {
            val needsReschedule = executeFlush()
            jobFinished(params, needsReschedule)
        }
        return true
    }

    override fun onStopJob(params: JobParameters?): Boolean {
        return true
    }

    private fun executeFlush(): Boolean {
        val prefs = applicationContext.getSharedPreferences(PREFS_FLUTTER, Context.MODE_PRIVATE)
        val rawValue = prefs.all[KEY_PENDING_SOS]
        val hasPending = when (rawValue) {
            is String -> rawValue.isNotBlank() && rawValue != "[]"
            is Set<*> -> rawValue.isNotEmpty()
            else -> false
        }

        if (!hasPending) {
            clearEncryptedPayload(applicationContext)
            return false
        }

        val vault = loadEncryptedPayload(applicationContext)
        if (vault == null) {
            showFallbackReminderNotification()
            return false
        }

        val supabaseUrl = vault.optString("supabaseUrl", "").trimEnd('/')
        val anonKey = vault.optString("anonKey", "")
        val userId = vault.optString("userId", "")
        var accessToken = vault.optString("accessToken", "")
        var refreshToken = vault.optString("refreshToken", "")
        val gps = vault.optBoolean("gps", true)
        val mic = vault.optBoolean("mic", false)
        val video = vault.optBoolean("video", false)
        val sosPublicKey = vault.optString("sosPublicKey", "")

        if (supabaseUrl.isEmpty() || anonKey.isEmpty() || userId.isEmpty() || accessToken.isEmpty()) {
            showFallbackReminderNotification()
            return false
        }

        return try {
            var code = dispatchSosSession(
                supabaseUrl = supabaseUrl,
                anonKey = anonKey,
                accessToken = accessToken,
                userId = userId,
                gps = gps,
                mic = mic,
                video = video,
                sosPublicKey = sosPublicKey
            )

            if (code == 401 && refreshToken.isNotEmpty()) {
                val refreshed = refreshAuthSession(supabaseUrl, anonKey, refreshToken)
                if (refreshed != null) {
                    accessToken = refreshed.first
                    if (refreshed.second.isNotEmpty()) {
                        refreshToken = refreshed.second
                    }
                    vault.put("accessToken", accessToken)
                    vault.put("refreshToken", refreshToken)
                    saveEncryptedPayload(applicationContext, vault.toString())

                    code = dispatchSosSession(
                        supabaseUrl = supabaseUrl,
                        anonKey = anonKey,
                        accessToken = accessToken,
                        userId = userId,
                        gps = gps,
                        mic = mic,
                        video = video,
                        sosPublicKey = sosPublicKey
                    )
                }
            }

            when {
                code in 200..299 -> {
                    prefs.edit().remove(KEY_PENDING_SOS).apply()
                    clearEncryptedPayload(applicationContext)
                    false
                }
                code == 429 || code >= 500 -> true
                else -> {
                    showFallbackReminderNotification()
                    false
                }
            }
        } catch (_: IOException) {
            true
        } catch (_: Exception) {
            true
        }
    }

    private fun dispatchSosSession(
        supabaseUrl: String,
        anonKey: String,
        accessToken: String,
        userId: String,
        gps: Boolean,
        mic: Boolean,
        video: Boolean,
        sosPublicKey: String
    ): Int {
        // Cek apakah sudah ada sesi aktif lebih dulu (idempoten)
        val checkUrl = URL("$supabaseUrl/rest/v1/sos_sessions?select=id&user_id=eq.$userId&status=eq.active&limit=1")
        val checkConn = (checkUrl.openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 10_000
            readTimeout = 10_000
            setRequestProperty("apikey", anonKey)
            setRequestProperty("Authorization", "Bearer $accessToken")
        }
        try {
            val checkCode = checkConn.responseCode
            if (checkCode in 200..299) {
                val body = checkConn.inputStream.bufferedReader().use { it.readText() }
                if (JSONArray(body).length() > 0) {
                    return 200
                }
            } else if (checkCode == 401) {
                return 401
            }
        } finally {
            checkConn.disconnect()
        }

        val nowIso = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }.format(Date())

        val payload = JSONObject().apply {
            put("user_id", userId)
            put("status", "active")
            put("started_at", nowIso)
            put("gps_enabled", gps)
            put("mic_enabled", mic)
            put("video_enabled", video)
            if (sosPublicKey.isNotEmpty()) {
                put("sos_public_key", sosPublicKey)
            }
        }

        val postUrl = URL("$supabaseUrl/rest/v1/sos_sessions")
        val postConn = (postUrl.openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            connectTimeout = 15_000
            readTimeout = 15_000
            setRequestProperty("apikey", anonKey)
            setRequestProperty("Authorization", "Bearer $accessToken")
            setRequestProperty("Content-Type", "application/json")
            setRequestProperty("Prefer", "return=minimal")
        }
        return try {
            postConn.outputStream.use { os ->
                os.write(payload.toString().toByteArray(Charsets.UTF_8))
            }
            postConn.responseCode
        } finally {
            postConn.disconnect()
        }
    }

    private fun refreshAuthSession(
        supabaseUrl: String,
        anonKey: String,
        refreshToken: String
    ): Pair<String, String>? {
        val url = URL("$supabaseUrl/auth/v1/token?grant_type=refresh_token")
        val conn = (url.openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            connectTimeout = 15_000
            readTimeout = 15_000
            setRequestProperty("apikey", anonKey)
            setRequestProperty("Content-Type", "application/json")
        }
        return try {
            val reqBody = JSONObject().put("refresh_token", refreshToken).toString()
            conn.outputStream.use { it.write(reqBody.toByteArray(Charsets.UTF_8)) }
            if (conn.responseCode in 200..299) {
                val resText = conn.inputStream.bufferedReader().use { it.readText() }
                val json = JSONObject(resText)
                val newAccess = json.optString("access_token", "")
                val newRefresh = json.optString("refresh_token", "")
                if (newAccess.isNotEmpty()) Pair(newAccess, newRefresh) else null
            } else {
                null
            }
        } catch (_: Exception) {
            null
        } finally {
            conn.disconnect()
        }
    }

    private fun showFallbackReminderNotification() {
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
    }
}
