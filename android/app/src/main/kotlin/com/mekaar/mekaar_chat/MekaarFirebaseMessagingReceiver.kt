package com.mekaar.mekaar_chat

import android.content.Context
import android.content.Intent
import android.os.Parcelable
import android.util.Log
import com.google.firebase.messaging.RemoteMessage
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingReceiver

/**
 * Custom BroadcastReceiver yang memotong sinyal push FCM sebelum menyalakan Dart VM.
 *
 * Mendukung dekripsi Zero-Trust E2EE via Rust Core (AegisNativeBridge):
 * - Jika payload push dienkripsi oleh server (encrypted_payload + nonce), didekripsi secara
 *   lokal oleh Rust Core (ChaCha20-Poly1305) sebelum dieksekusi.
 *
 * Untuk sinyal berprioritas kritis seperti 'call' dan 'sos':
 * - Langsung dieksekusi oleh native notification manager (<10ms).
 * - Tidak memicu inisialisasi Dart Isolate / Flutter Engine di background saat panggilan berdering,
 *   sehingga kebal dari pemutusan paksa (LMK kill) oleh OS Android vendor tertentu (Xiaomi/Oppo/Vivo).
 *
 * Untuk tipe pesan teks / obrolan umum ('message'):
 * - Diteruskan secara transparan ke super class (FlutterFirebaseMessagingReceiver)
 *   untuk diproses oleh background worker Flutter standar.
 */
class MekaarFirebaseMessagingReceiver : FlutterFirebaseMessagingReceiver() {
    companion object {
        private const val TAG = "MekaarFCMReceiver"
        private val recentMessageIds = object : java.util.LinkedHashMap<String, Long>(32, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Long>?): Boolean {
                return size > 50
            }
        }

        private val recentSosIds = object : java.util.LinkedHashMap<String, Long>(16, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Long>?): Boolean {
                return size > 32
            }
        }

        @Synchronized
        fun isDuplicateMessage(messageId: String?): Boolean {
            if (messageId.isNullOrEmpty()) return false
            val now = System.currentTimeMillis()
            val lastSeen = recentMessageIds[messageId]
            if (lastSeen != null && now - lastSeen < 10000) {
                return true
            }
            recentMessageIds[messageId] = now
            return false
        }

        @Synchronized
        fun isDuplicateSos(sessionId: String?): Boolean {
            if (sessionId.isNullOrEmpty()) return false
            val now = System.currentTimeMillis()
            val lastSeen = recentSosIds[sessionId]
            if (lastSeen != null && now - lastSeen < 30000) {
                return true
            }
            recentSosIds[sessionId] = now
            return false
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        val extras = intent.extras
        if (extras == null) {
            super.onReceive(context, intent)
            return
        }

        // Guard v17+: abaikan event sistem non-pesan (mis. NOTIFICATION_DISMISS pada wrapped_intent
        // atau message_type selain "gcm" seperti deleted_messages / send_event).
        @Suppress("DEPRECATION")
        val wrappedIntent: Parcelable? = intent.getParcelableExtra("wrapped_intent")
        if (wrappedIntent is Intent) {
            Log.d(TAG, "Broadcast event notifikasi (${wrappedIntent.action}) diabaikan.")
            super.onReceive(context, intent)
            return
        }
        val messageType = intent.getStringExtra("message_type")
        if (messageType != null && messageType != "gcm") {
            Log.d(TAG, "Broadcast message_type '$messageType' bukan pesan FCM. Diabaikan.")
            super.onReceive(context, intent)
            return
        }

        val remoteMessage = try {
            RemoteMessage(extras)
        } catch (e: Exception) {
            Log.e(TAG, "Gagal mengurai RemoteMessage dari intent extras", e)
            super.onReceive(context, intent)
            return
        }

        if (remoteMessage.notification == null && remoteMessage.data.isEmpty()) {
            Log.d(TAG, "RemoteMessage kosong (tanpa notification & data). Diabaikan.")
            return
        }

        var data = remoteMessage.data

        // 1. Deteksi & Dekripsi Zero-Trust E2EE (ChaCha20-Poly1305 via Rust Aegis Core)
        val encryptedPayload = data["encrypted_payload"] ?: data["ciphertext"]
        val nonce = data["nonce"] ?: data["iv"]

        if (!encryptedPayload.isNullOrEmpty() && !nonce.isNullOrEmpty()) {
            Log.d(TAG, "Payload push terenkripsi terdeteksi, mendekripsi via Rust Core JNI...")
            val pushKey = AegisNativeBridge.getOrCreatePushKey(context)
            val decryptedData = AegisNativeBridge.decryptPushPayload(encryptedPayload, nonce, pushKey)

            if (decryptedData != null) {
                Log.i(TAG, "Payload push E2EE berhasil didekripsi via Rust Aegis Core")
                val mergedData = data.toMutableMap()
                mergedData.putAll(decryptedData)
                data = mergedData
            } else {
                Log.w(TAG, "Gagal mendekripsi payload push E2EE (Integritas MAC gagal atau kunci tidak cocok)")
            }
        }

        val type = data["type"] ?: "message"
        Log.d(TAG, "MekaarFCMReceiver memproses push bertipe: $type")

        when (type) {
            "call" -> {
                val status = data["status"] ?: "calling"
                val callId = data["callId"] ?: data["call_id"]

                when (status) {
                    "calling", "ringing" -> {
                        Log.d(TAG, "Menampilkan notifikasi panggilan masuk native 0ms (CallId: $callId, Status: $status)")
                        MekaarCallNotificationManager.showIncomingCall(context, data)
                    }
                    "ended", "declined", "failed" -> {
                        Log.d(TAG, "Membatalkan notifikasi panggilan native (CallId: $callId, Status: $status)")
                        MekaarCallNotificationManager.cancelIncomingCall(context, callId)
                    }
                    "missed" -> {
                        Log.d(TAG, "Menampilkan notifikasi missed call native (CallId: $callId)")
                        MekaarCallNotificationManager.cancelIncomingCall(context, callId)
                        MekaarCallNotificationManager.showMissedCall(context, data)
                    }
                }

                // PENTING: Jangan panggil super.onReceive untuk 'call' agar Dart VM Isolate
                // tidak dibangunkan secara sia-sia di background saat panggilan sedang berdering.
                return
            }

            "sos" -> {
                val sessionId = data["sessionId"] ?: data["session_id"] ?: data["alertId"] ?: data["alert_id"]
                if (AegisNativeBridge.isAppInForeground) {
                    // Saat di foreground, biarkan pipeline Flutter (SosAlertListener + AlarmService)
                    // yang menangani agar tidak memunculkan notifikasi & alarm ganda.
                    Log.d(TAG, "SOS diterima saat foreground, delegasikan ke Flutter (sessionId: $sessionId)")
                    super.onReceive(context, intent)
                } else {
                    if (isDuplicateSos(sessionId)) {
                        Log.d(TAG, "Push SOS terdeteksi duplikat (sessionId: $sessionId). Drop push.")
                        return
                    }
                    Log.d(TAG, "Menampilkan notifikasi darurat SOS native headless 0ms (sessionId: $sessionId)")
                    MekaarSosNotificationManager.showSosAlert(context, data)
                    return
                }
            }

            "message" -> {
                val messageId = data["messageId"] ?: data["id"]
                if (isDuplicateMessage(messageId)) {
                    Log.d(TAG, "Pesan push FCM terdeteksi duplikat (messageId: $messageId). Drop push.")
                    return
                }
                if (remoteMessage.notification != null) {
                    Log.d(TAG, "Push FCM memiliki blok display notification dari server. Lewati pembuatan notifikasi manual.")
                    return
                }

                if (AegisNativeBridge.isAppInForeground) {
                    // Jika aplikasi sedang aktif di foreground, delegasikan ke pipeline Flutter
                    // di mana MessageNotificationListener / UI room controller menanganinya secara realtime.
                    Log.d(TAG, "Aplikasi sedang di foreground, delegasikan pesan ke Flutter")
                    super.onReceive(context, intent)
                } else {
                    // Headless Native Execution (<10ms): Tampilkan notifikasi langsung via Android OS
                    // tanpa memicu inisialisasi Dart VM Isolate di background.
                    // Kebal LMK, hemat baterai, dan langsung menerapkan privacy vault masking.
                    Log.d(TAG, "Menampilkan notifikasi pesan native 0ms headless (RoomId: ${data["roomId"] ?: data["room_id"]})")
                    MekaarMessageNotificationManager.showMessageNotification(context, data)
                    return
                }
            }

            else -> {
                // Delegasikan ke pipeline Flutter standar untuk perintah perangkat & notifikasi umum
                super.onReceive(context, intent)
            }
        }
    }
}
