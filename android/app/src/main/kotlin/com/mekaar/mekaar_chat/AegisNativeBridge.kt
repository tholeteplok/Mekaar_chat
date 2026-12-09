package com.mekaar.mekaar_chat

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.util.Log
import org.json.JSONObject
import java.security.MessageDigest
import java.security.SecureRandom

object AegisNativeBridge {
    private const val TAG = "AegisNativeBridge"
    private const val PREFS_VAULT = "mekaar_vault_sync"
    private const val PREFS_NAME_MAP = "mekaar_notif_name_map"
    private const val PREFS_INTENT_AUTH = "mekaar_intent_auth"
    private const val KEY_INTENT_NONCE = "in_v1"
    const val EXTRA_INTENT_NONCE = "com.mekaar.mekaar_chat.EXTRA_INTERNAL_NONCE"
    private const val KEY_HIDDEN_ROOMS = "hidden_rooms_set"
    private const val KEY_HIDDEN_CONTACTS = "hidden_contacts_set"
    private const val KEY_VAULT_UNLOCKED = "vault_unlocked"
    private const val KEY_SESSION_MODE = "session_unlock_mode"
    private const val KEY_SESSION_MODE_V2 = "sm_v2"
    private const val CODE_MODE_MASTER = "0"
    private const val CODE_MODE_DECOY = "1"
    private const val CODE_MODE_DURESS = "2"
    private const val KEY_ROOM_NAMES = "room_names_json"
    private const val KEY_ROOM_IS_GROUP = "room_is_group_json"
    private const val KEY_SENDER_NAMES = "sender_names_json"
    private const val KEY_MUTED_ROOMS = "room_muted_until_json"

    fun isDebugBuild(context: Context): Boolean =
        (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0

    fun debugLog(context: Context, tag: String, message: String) {
        if (isDebugBuild(context)) {
            Log.d(tag, message)
        }
    }

    @Volatile
    var isAppInForeground: Boolean = false
        private set

    /**
     * Memperbarui peta nama lokal (non-vault) dari Flutter untuk resolusi 0ms di background Android.
     */
    fun syncNotificationNameMap(
        context: Context,
        roomNames: Map<String, String>?,
        roomIsGroup: Map<String, Boolean>?,
        senderNames: Map<String, String>?,
        mutedRooms: Map<String, Long>? = null
    ) {
        val prefs = context.getSharedPreferences(PREFS_NAME_MAP, Context.MODE_PRIVATE)
        val editor = prefs.edit()
        if (roomNames != null) {
            editor.putString(KEY_ROOM_NAMES, JSONObject(roomNames).toString())
        }
        if (roomIsGroup != null) {
            editor.putString(KEY_ROOM_IS_GROUP, JSONObject(roomIsGroup).toString())
        }
        if (senderNames != null) {
            editor.putString(KEY_SENDER_NAMES, JSONObject(senderNames).toString())
        }
        if (mutedRooms != null) {
            editor.putString(KEY_MUTED_ROOMS, JSONObject(mutedRooms).toString())
        }
        editor.apply()
    }

    /**
     * Memeriksa apakah ruang dibisukan (permanen: 0L, atau berjangka: > nowMs).
     */
    fun isRoomMuted(
        context: Context,
        roomId: String?,
        nowMs: Long = System.currentTimeMillis()
    ): Boolean {
        if (roomId.isNullOrEmpty()) return false
        return try {
            val raw = context.getSharedPreferences(PREFS_NAME_MAP, Context.MODE_PRIVATE)
                .getString(KEY_MUTED_ROOMS, null) ?: return false
            val json = JSONObject(raw)
            if (!json.has(roomId)) return false
            val untilMs = json.optLong(roomId, -1L)
            untilMs == 0L || (untilMs > 0L && nowMs < untilMs)
        } catch (_: Exception) {
            false
        }
    }

    fun resolveRoomName(context: Context, roomId: String?): String? {
        if (roomId.isNullOrEmpty()) return null
        return try {
            val raw = context.getSharedPreferences(PREFS_NAME_MAP, Context.MODE_PRIVATE)
                .getString(KEY_ROOM_NAMES, null) ?: return null
            val json = JSONObject(raw)
            json.optString(roomId, "").takeIf { it.isNotBlank() }
        } catch (_: Exception) {
            null
        }
    }

    fun isGroupRoom(context: Context, roomId: String?): Boolean {
        if (roomId.isNullOrEmpty()) return false
        return try {
            val raw = context.getSharedPreferences(PREFS_NAME_MAP, Context.MODE_PRIVATE)
                .getString(KEY_ROOM_IS_GROUP, null) ?: return false
            val json = JSONObject(raw)
            json.optBoolean(roomId, false)
        } catch (_: Exception) {
            false
        }
    }

    fun resolveSenderName(context: Context, senderId: String?): String? {
        if (senderId.isNullOrEmpty()) return null
        return try {
            val raw = context.getSharedPreferences(PREFS_NAME_MAP, Context.MODE_PRIVATE)
                .getString(KEY_SENDER_NAMES, null) ?: return null
            val json = JSONObject(raw)
            json.optString(senderId, "").takeIf { it.isNotBlank() }
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Memperbarui status siklus hidup apakah Activity sedang di foreground.
     */
    fun setAppInForeground(inForeground: Boolean) {
        isAppInForeground = inForeground
    }

    /**
     * Menyimpan daftar room dan kontak private vault yang disinkronkan oleh Flutter.
     * Ini memungkinkan Native Receiver mendeteksi status vault tanpa menyalakan Dart Isolate (0ms).
     */
    fun syncVaultState(
        context: Context,
        hiddenRooms: List<String>?,
        hiddenContacts: List<String>?,
        isVaultUnlocked: Boolean
    ) {
        val prefs = context.getSharedPreferences(PREFS_VAULT, Context.MODE_PRIVATE)
        val editor = prefs.edit()
        // Saat mode duress aktif, bersihkan set tersembunyi (shouldSuppressPush duress tidak membutuhkannya)
        if (getSessionMode(context) == "duress") {
            editor.remove(KEY_HIDDEN_ROOMS)
            editor.remove(KEY_HIDDEN_CONTACTS)
            editor.putBoolean(KEY_VAULT_UNLOCKED, false)
            editor.apply()
            debugLog(context, TAG, "Sinkronisasi state native selesai (mode terbatas)")
            return
        }
        if (hiddenRooms != null) {
            editor.putStringSet(KEY_HIDDEN_ROOMS, hiddenRooms.toSet())
        }
        if (hiddenContacts != null) {
            editor.putStringSet(KEY_HIDDEN_CONTACTS, hiddenContacts.toSet())
        }
        editor.putBoolean(KEY_VAULT_UNLOCKED, isVaultUnlocked)
        editor.apply()
        debugLog(context, TAG, "Sinkronisasi state native sukses")
    }

    /**
     * Memeriksa apakah suatu ruang obrolan atau pengirim sedang berstatus Vault Terkunci.
     * Evaluasi dilakukan ketat berdasarkan himpunan room & kontak per-slot yang disinkronkan Dart
     * (tidak lagi menggunakan boolean global yang mematikan penyamaran seluruh slot lain).
     */
    fun isRoomVaultLocked(context: Context, roomId: String?, senderId: String?): Boolean {
        val prefs = context.getSharedPreferences(PREFS_VAULT, Context.MODE_PRIVATE)
        val hiddenRooms = prefs.getStringSet(KEY_HIDDEN_ROOMS, emptySet()) ?: emptySet()
        val hiddenContacts = prefs.getStringSet(KEY_HIDDEN_CONTACTS, emptySet()) ?: emptySet()

        if (!roomId.isNullOrEmpty() && hiddenRooms.contains(roomId)) {
            return true
        }
        if (!senderId.isNullOrEmpty() && hiddenContacts.contains(senderId)) {
            return true
        }
        return false
    }

    /**
     * Menyimpan mode unlock sesi saat ini ('master', 'decoy', atau 'duress')
     * untuk evaluasi kebijakan senyap notifikasi 0ms di background Android.
     */
    fun syncSessionMode(context: Context, mode: String?) {
        val normalized = when (mode) {
            "duress" -> "duress"
            "decoy" -> "decoy"
            else -> "master"
        }
        val opaqueCode = when (normalized) {
            "duress" -> CODE_MODE_DURESS
            "decoy" -> CODE_MODE_DECOY
            else -> CODE_MODE_MASTER
        }
        val editor = context.getSharedPreferences(PREFS_VAULT, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_SESSION_MODE_V2, opaqueCode)
            .remove(KEY_SESSION_MODE)
        if (normalized == "duress") {
            editor.remove(KEY_HIDDEN_ROOMS)
            editor.remove(KEY_HIDDEN_CONTACTS)
            editor.putBoolean(KEY_VAULT_UNLOCKED, false)
        }
        editor.apply()
        debugLog(context, TAG, "Sinkronisasi mode sesi native sukses")
    }

    fun getSessionMode(context: Context): String {
        val prefs = context.getSharedPreferences(PREFS_VAULT, Context.MODE_PRIVATE)
        val v2 = prefs.getString(KEY_SESSION_MODE_V2, null)
        if (v2 != null) {
            return when (v2) {
                CODE_MODE_DURESS -> "duress"
                CODE_MODE_DECOY -> "decoy"
                else -> "master"
            }
        }
        val raw = prefs.getString(KEY_SESSION_MODE, "master")
        return when (raw) {
            "duress" -> "duress"
            "decoy" -> "decoy"
            else -> "master"
        }
    }

    /**
     * Menghapus seluruh state native (vault sync & peta nama notifikasi) saat logout/hapus akun.
     */
    fun clearAllNativeState(context: Context) {
        context.getSharedPreferences(PREFS_VAULT, Context.MODE_PRIVATE)
            .edit()
            .clear()
            .apply()
        context.getSharedPreferences(PREFS_NAME_MAP, Context.MODE_PRIVATE)
            .edit()
            .clear()
            .apply()
        debugLog(context, TAG, "Seluruh state native dibersihkan")
    }

    /**
     * Kebijakan Opsi 2:
     * - duress: senyap total 100% untuk semua notifikasi UI (kecuali device_command).
     * - decoy (Mode Tamu): bungkam panggilan & pesan Vault; pesan non-Vault & SOS tetap normal.
     * - master: izinkan semua.
     */
    fun shouldSuppressPush(
        context: Context,
        type: String,
        roomId: String?,
        senderId: String?
    ): Boolean {
        val mode = getSessionMode(context)
        if (mode == "duress") {
            return type != "device_command"
        }
        if (mode == "decoy") {
            return when (type) {
                "call" -> true
                "message" -> isRoomVaultLocked(context, roomId, senderId)
                else -> false
            }
        }
        return false
    }

    /**
     * Menghasilkan / membaca nonce internal 32-byte per-instalasi untuk mengautentikasi
     * intent aksi kustom PendingIntent notifikasi internal (P-08).
     */
    fun getOrCreateIntentNonce(context: Context): String {
        val prefs = context.getSharedPreferences(PREFS_INTENT_AUTH, Context.MODE_PRIVATE)
        val existing = prefs.getString(KEY_INTENT_NONCE, null)
        if (!existing.isNullOrBlank() && existing.length == 64) {
            return existing
        }
        val bytes = ByteArray(32)
        SecureRandom().nextBytes(bytes)
        val hex = bytes.joinToString("") { "%02x".format(it) }
        prefs.edit().putString(KEY_INTENT_NONCE, hex).apply()
        return hex
    }

    fun attachIntentNonce(context: Context, intent: Intent): Intent {
        intent.putExtra(EXTRA_INTENT_NONCE, getOrCreateIntentNonce(context))
        return intent
    }

    fun verifyIntentNonce(context: Context, intent: Intent?): Boolean {
        val provided = intent?.getStringExtra(EXTRA_INTENT_NONCE) ?: return false
        if (provided.isBlank()) return false
        val expected = getOrCreateIntentNonce(context)
        return MessageDigest.isEqual(
            provided.toByteArray(Charsets.UTF_8),
            expected.toByteArray(Charsets.UTF_8)
        )
    }
}
