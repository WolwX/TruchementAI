package fr.geekvanlife.truchement_ai

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.service.notification.NotificationListenerService
import android.util.Log

/**
 * Hangs up an assistant call through the "Raccrocher" action of its ongoing notification.
 * Unlike the call screen, that notification stays reachable with the screen off and locked.
 */
class CallNotificationListener : NotificationListenerService() {
    companion object {
        private const val TAG = "TruchementVoice"
        // ChatGPT uses "Raccrocher"; the others cover Gemini Live and English system languages.
        private val HANG_UP_LABELS = listOf("raccrocher", "terminer", "mettre fin", "quitter", "arrêter",
            "hang up", "end", "stop")

        @Volatile
        private var instance: CallNotificationListener? = null

        fun enabled(context: Context): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O_MR1) return false
            return context.getSystemService(NotificationManager::class.java)
                .isNotificationListenerAccessGranted(ComponentName(context, CallNotificationListener::class.java))
        }

        /** Returns false when access is missing or the assistant shows no hang-up action. */
        fun hangUp(packageName: String): Boolean = instance?.sendHangUp(packageName) ?: false
    }

    override fun onListenerConnected() {
        instance = this
    }

    override fun onListenerDisconnected() {
        if (instance === this) instance = null
    }

    private fun sendHangUp(packageName: String): Boolean {
        val ongoing = try {
            activeNotifications.filter { it.packageName == packageName && it.isOngoing }
        } catch (_: SecurityException) {
            return false
        }
        // Prefer the label order above, so "Raccrocher" wins over a mute-style action.
        val actions = ongoing.flatMap { it.notification.actions?.toList().orEmpty() }
        val action = HANG_UP_LABELS.firstNotNullOfOrNull { label ->
            actions.firstOrNull { it.title?.toString()?.trim()?.lowercase() == label }
        } ?: run {
            Log.i(TAG, "hang_up_action_missing package=$packageName actions=${actions.map(Notification.Action::title)}")
            return false
        }
        return try {
            action.actionIntent.send()
            Log.i(TAG, "hang_up_sent package=$packageName action=${action.title}")
            true
        } catch (_: PendingIntent.CanceledException) {
            false
        }
    }
}
