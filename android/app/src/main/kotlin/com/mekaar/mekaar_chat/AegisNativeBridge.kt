package com.mekaar.mekaar_chat

import android.content.Context
import android.util.Log
import org.json.JSONObject

object AegisNativeBridge {
    private const val TAG = "AegisNativeBridge"
    private const val PREFS_VAULT = "mekaar_vault_sync"
    private const val PREFS_NAME_MAP = "mekaar_notif_name_map"
    private const val KEY_HIDDEN_ROOMS = "hidden_rooms_set"
    private const val KEY_HIDDEN_CONTACTS = "hidden_contacts_set"
    private const val KEY_VAULT_UNLOCKED = "vault_unlocked"
    private const val KEY_SESSION_MODE = "session_unlock_mode"
    private const val KEY_ROOM_NAMES = "room_names_json"
    private const val KEY_ROOM_IS_GROUP = "room_is_group_json"
    private const val KEY_SENDER_NAMES = "sender_names_json"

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
        senderNames: Map<String, String>?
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
        editor.apply()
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
        if (hiddenRooms != null) {
            editor.putStringSet(KEY_HIDDEN_ROOMS, hiddenRooms.toSet())
        }
        if (hiddenContacts != null) {
            editor.putStringSet(KEY_HIDDEN_CONTACTS, hiddenContacts.toSet())
        }
        editor.putBoolean(KEY_VAULT_UNLOCKED, isVaultUnlocked)
        editor.apply()
        Log.d(TAG, "Sinkronisasi vault state native sukses (Rooms: ${hiddenRooms?.size ?: 0}, Contacts: ${hiddenContacts?.size ?: 0}, Unlocked: $isVaultUnlocked)")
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
        context.getSharedPreferences(PREFS_VAULT, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_SESSION_MODE, normalized)
            .apply()
        Log.d(TAG, "Sinkronisasi session mode native sukses: $normalized")
    }

    fun getSessionMode(context: Context): String {
        val raw = context.getSharedPreferences(PREFS_VAULT, Context.MODE_PRIVATE)
            .getString(KEY_SESSION_MODE, "master")
        return when (raw) {
            "duress" -> "duress"
            "decoy" -> "decoy"
            else -> "master"
        }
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
}
