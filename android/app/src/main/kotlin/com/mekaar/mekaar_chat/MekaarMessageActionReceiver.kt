package com.mekaar.mekaar_chat

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * Receiver internal untuk menangani aksi cepat notifikasi pesan (mis. "Tandai dibaca")
 * tanpa membangunkan UI aplikasi (NU-04).
 */
class MekaarMessageActionReceiver : BroadcastReceiver() {
    companion object {
        private const val TAG = "MekaarMessageAction"
        const val PREFS_NAME = "mekaar_message_actions"
        const val ACTION_MARK_READ = "com.mekaar.mekaar_chat.ACTION_MARK_READ"
    }

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action != ACTION_MARK_READ) return

        if (!AegisNativeBridge.verifyIntentNonce(context, intent)) {
            AegisNativeBridge.debugLog(context, TAG, "Intent aksi pesan tanpa nonce valid ditolak")
            return
        }

        val roomId = intent.getStringExtra("roomId") ?: return
        if (roomId.isBlank()) return

        AegisNativeBridge.debugLog(context, TAG, "Aksi tandai dibaca notifikasi pesan diproses")

        // 1. Tutup notifikasi ruang segera agar badge/shade bersih
        MekaarMessageNotificationManager.cancelMessageNotification(context, roomId)

        // 2. Simpan roomId tertunda ke SharedPreferences agar disinkronkan Flutter saat aktif/resume
        try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            prefs.edit()
                .putString("mark_read_$roomId", System.currentTimeMillis().toString())
                .apply()
        } catch (e: Exception) {
            Log.e(TAG, "Gagal menyimpan status mark_read native", e)
        }
    }
}
