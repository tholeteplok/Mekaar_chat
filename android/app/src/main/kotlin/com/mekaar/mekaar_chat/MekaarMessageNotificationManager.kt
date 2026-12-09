package com.mekaar.mekaar_chat

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

object MekaarMessageNotificationManager {
    private const val TAG = "MekaarMsgNotif"
    const val MESSAGE_CHANNEL_ID = "mekaar_message_channel_v3"
    const val GROUP_MESSAGE_CHANNEL_ID = "mekaar_group_message_channel_v1"

    fun createChannel(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val notificationManager =
                context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

            try {
                notificationManager.deleteNotificationChannel("mekaar_message_channel_v2")
                notificationManager.deleteNotificationChannel("mekaar_message_channel")
            } catch (_: Exception) {}

            val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            val audioAttributes = AudioAttributes.Builder()
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .setUsage(AudioAttributes.USAGE_NOTIFICATION_COMMUNICATION_INSTANT)
                .build()

            val personalChannel = NotificationChannel(
                MESSAGE_CHANNEL_ID,
                "Pesan Mekaar",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Saluran notifikasi pesan masuk pribadi"
                setSound(soundUri, audioAttributes)
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 250, 250, 250)
                enableLights(true)
                lightColor = 0xFF136CFC.toInt()
                lockscreenVisibility = NotificationCompat.VISIBILITY_PRIVATE
            }
            notificationManager.createNotificationChannel(personalChannel)

            val groupChannel = NotificationChannel(
                GROUP_MESSAGE_CHANNEL_ID,
                "Pesan Grup Mekaar",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Saluran notifikasi obrolan grup"
                setSound(soundUri, audioAttributes)
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 250, 250, 250)
                enableLights(true)
                lightColor = 0xFF136CFC.toInt()
                lockscreenVisibility = NotificationCompat.VISIBILITY_PRIVATE
            }
            notificationManager.createNotificationChannel(groupChannel)
        }
    }

    private fun getMessageNotificationId(roomId: String?): Int {
        val effectiveKey = if (!roomId.isNullOrEmpty()) "room_$roomId" else "mekaar_msg"
        val rawId = Math.abs(effectiveKey.hashCode()) % (1 shl 31)
        return if (rawId == 0) 1 else rawId
    }

    private fun composeBodyFromMsgType(msgType: String?): String {
        return when (msgType?.lowercase()) {
            "image" -> "📷 Gambar"
            "video" -> "🎥 Video"
            "audio", "voice" -> "🎵 Pesan Suara"
            "file", "document" -> "📄 Dokumen"
            "location" -> "📍 Lokasi"
            else -> "Pesan baru masuk"
        }
    }

    fun showMessageNotification(context: Context, data: Map<String, String>) {
        if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) {
            AegisNativeBridge.debugLog(context, TAG, "Notifikasi dinonaktifkan di setelan sistem.")
            return
        }

        createChannel(context)

        val roomId = data["roomId"] ?: data["room_id"]
        val senderId = data["senderId"] ?: data["sender_id"]
        val msgType = data["msgType"] ?: data["msg_type"]

        // Gerbang Bisu Per-Ruang (NU-01): hormati bisu permanen maupun berjangka (muted_until)
        if (AegisNativeBridge.isRoomMuted(context, roomId)) {
            AegisNativeBridge.debugLog(context, TAG, "Ruang dibisukan oleh pengguna. Lewati notifikasi pesan.")
            return
        }

        // Gerbang 1 (Prioritas Tertinggi): Cek penyamaran Vault Terkunci (tidak boleh dilewati peta nama)
        val isVaultLocked = AegisNativeBridge.isRoomVaultLocked(context, roomId, senderId)

        // Tentukan status grup & nama murni dari peta lokal (mengabaikan field nama payload)
        val isGroup = !isVaultLocked && AegisNativeBridge.isGroupRoom(context, roomId)

        // Jika notifikasi grup, periksa preferensi pengguna apakah notifikasi grup aktif
        if (isGroup) {
            val sharedPrefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val groupEnabled = sharedPrefs.getBoolean("flutter.group_notifications_enabled", true)
            if (!groupEnabled) {
                AegisNativeBridge.debugLog(context, TAG, "Notifikasi grup dinonaktifkan di setelan aplikasi.")
                return
            }
        }

        val targetChannelId = if (isGroup) GROUP_MESSAGE_CHANNEL_ID else MESSAGE_CHANNEL_ID

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val notificationManager =
                context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = notificationManager.getNotificationChannel(targetChannelId)
            if (channel != null && channel.importance == NotificationManager.IMPORTANCE_NONE) {
                AegisNativeBridge.debugLog(context, TAG, "Saluran pesan dimatikan oleh pengguna di setelan OS.")
                return
            }
        }

        val bodySnippet = composeBodyFromMsgType(msgType)
        val localRoomName = if (isVaultLocked) null else AegisNativeBridge.resolveRoomName(context, roomId)
        val localSenderName = if (isVaultLocked) null else AegisNativeBridge.resolveSenderName(context, senderId)

        val displayTitle: String
        val displayBody: String
        val summaryText: String

        if (isVaultLocked) {
            AegisNativeBridge.debugLog(context, TAG, "Menyajikan notifikasi pesan dengan judul netral")
            displayTitle = "Mekaar"
            displayBody = "Pesan baru masuk"
            summaryText = "Mekaar"
        } else if (isGroup && !localRoomName.isNullOrBlank()) {
            displayTitle = localRoomName
            displayBody = if (!localSenderName.isNullOrBlank()) {
                "$localSenderName: $bodySnippet"
            } else {
                bodySnippet
            }
            summaryText = localRoomName
        } else if (!localRoomName.isNullOrBlank() || !localSenderName.isNullOrBlank()) {
            displayTitle = localRoomName?.takeIf { it.isNotBlank() } ?: localSenderName!!
            displayBody = bodySnippet
            summaryText = "Mekaar"
        } else {
            // Fallback unmapped saat ruang/kontak belum ada di peta lokal
            displayTitle = "Mekaar"
            displayBody = "Pesan baru masuk"
            summaryText = "Mekaar"
        }

        val notificationId = getMessageNotificationId(roomId)

        val contentIntent = Intent(context, MainActivity::class.java).apply {
            action = "com.mekaar.mekaar_chat.ACTION_VIEW_ROOM"
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("roomId", roomId)
            putExtra("senderId", senderId)
            putExtra("senderName", if (isVaultLocked) null else localSenderName)
            putExtra("isGroup", isGroup)
            putExtra("groupName", if (isVaultLocked || !isGroup) null else localRoomName)
            AegisNativeBridge.attachIntentNonce(context, this)
        }

        val pendingIntent = PendingIntent.getActivity(
            context,
            notificationId,
            contentIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        val builder = NotificationCompat.Builder(context, targetChannelId)
            .setSmallIcon(R.drawable.ic_stat_mekaar)
            .setContentTitle(displayTitle)
            .setContentText(displayBody)
            .setStyle(NotificationCompat.BigTextStyle().bigText(displayBody).setSummaryText(summaryText))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setVisibility(if (isVaultLocked) NotificationCompat.VISIBILITY_SECRET else NotificationCompat.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .setColor(0xFF136CFC.toInt())
            .setSound(soundUri)
            .setVibrate(longArrayOf(0, 250, 250, 250))
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .setGroup(if (!roomId.isNullOrEmpty()) "room_$roomId" else "mekaar_group")
            .setContentIntent(pendingIntent)

        // NU-04: Aksi cepat "Tandai dibaca" khusus ruang non-Vault agar privasi tetap terjaga
        if (!isVaultLocked && !roomId.isNullOrEmpty()) {
            val markReadIntent = Intent(context, MekaarMessageActionReceiver::class.java).apply {
                action = MekaarMessageActionReceiver.ACTION_MARK_READ
                putExtra("roomId", roomId)
                AegisNativeBridge.attachIntentNonce(context, this)
            }
            val markReadPendingIntent = PendingIntent.getBroadcast(
                context,
                notificationId + 1,
                markReadIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.addAction(
                R.drawable.ic_notif_check,
                "Tandai dibaca",
                markReadPendingIntent
            )
        }

        val notificationManager =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        notificationManager.notify(notificationId, builder.build())
    }

    fun cancelMessageNotification(context: Context, roomId: String?) {
        val notificationId = getMessageNotificationId(roomId)
        val notificationManager =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        // 1. Batalkan notifikasi berbasis integer ID tanpa tag (dari MekaarMessageNotificationManager & FlutterLocalNotifications)
        notificationManager.cancel(notificationId)

        // 2. Batalkan notifikasi bertag FCM (Google Play Services default tag: "msg_$roomId")
        if (!roomId.isNullOrEmpty()) {
            notificationManager.cancel("msg_$roomId", 0)
            notificationManager.cancel("msg_$roomId", notificationId)
            notificationManager.cancel("room_$roomId", 0)
            notificationManager.cancel("room_$roomId", notificationId)
        }
    }

    fun cancelAllMessageNotifications(context: Context) {
        val notificationManager =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                for (sbn in notificationManager.activeNotifications) {
                    val notif = sbn.notification ?: continue
                    val isMessageChannel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        notif.channelId == MESSAGE_CHANNEL_ID ||
                            notif.channelId == GROUP_MESSAGE_CHANNEL_ID ||
                            notif.category == NotificationCompat.CATEGORY_MESSAGE
                    } else {
                        notif.category == NotificationCompat.CATEGORY_MESSAGE
                    }
                    if (isMessageChannel) {
                        if (sbn.tag != null) {
                            notificationManager.cancel(sbn.tag, sbn.id)
                        } else {
                            notificationManager.cancel(sbn.id)
                        }
                    }
                }
            }
        } catch (_: Exception) {}
    }
}
