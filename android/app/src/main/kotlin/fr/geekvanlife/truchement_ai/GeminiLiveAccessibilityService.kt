package fr.geekvanlife.truchement_ai

import android.accessibilityservice.AccessibilityService
import android.content.ComponentName
import android.content.Context
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * Presses "Open Gemini Live" in the Gemini overlay, only right after a glasses tap asked for it.
 * Gemini exposes no public Live intent; the overlay button is the one stable entry point.
 */
class GeminiLiveAccessibilityService : AccessibilityService() {
    companion object {
        private const val TAG = "TruchementVoice"
        private const val GOOGLE_PACKAGE = "com.google.android.googlequicksearchbox"
        private const val LIVE_BUTTON_ID = "$GOOGLE_PACKAGE:id/assistant_robin_input_voice_chat_button"
        private const val LIVE_BUTTON_LABEL = "Open Gemini Live"
        private const val REQUEST_WINDOW_MS = 10_000L
        // Gemini Live shows no notification action; its own screen has this stop button.
        private val STOP_LIVE_LABELS = setOf("Arrêter le mode Live", "Stop Live", "End Live")

        // Set by VoiceTriggerService in the same process; 0 means no pending request.
        @Volatile
        private var liveRequestedAt = 0L

        @Volatile
        private var instance: GeminiLiveAccessibilityService? = null

        fun requestLive() {
            liveRequestedAt = SystemClock.elapsedRealtime()
        }

        /** Presses "Arrêter le mode Live" now; false when the service is off or the button is not shown. */
        fun stopLive(): Boolean = instance?.clickStopLive() ?: false

        fun enabled(context: Context): Boolean {
            val ours = ComponentName(context, GeminiLiveAccessibilityService::class.java).flattenToString()
            val list = Settings.Secure.getString(context.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: return false
            return list.split(':').any { it.equals(ours, ignoreCase = true) }
        }
    }

    override fun onServiceConnected() {
        instance = this
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        if (instance === this) instance = null
        return super.onUnbind(intent)
    }

    private fun googleRoots() = windows.mapNotNull { it.root }.ifEmpty { listOfNotNull(rootInActiveWindow) }
        .filter { it.packageName == GOOGLE_PACKAGE }

    private fun clickStopLive(): Boolean {
        val roots = googleRoots()
        val button = roots.firstNotNullOfOrNull { root -> find(root) { it.contentDescription?.toString() in STOP_LIVE_LABELS } }
        if (button != null && clickable(button)?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true) {
            Log.i(TAG, "gemini_live_stop_clicked")
            return true
        }
        // Lets the next adjustment target whatever Gemini actually shows (e.g. the minimized bubble).
        val seen = mutableListOf<String>()
        roots.forEach { root -> find(root) { node -> node.contentDescription?.let { seen += it.toString() }; false } }
        Log.i(TAG, "gemini_live_stop_missing windows=${roots.size} labels=$seen")
        return false
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent) {
        val requested = liveRequestedAt
        if (requested == 0L) return
        if (SystemClock.elapsedRealtime() - requested > REQUEST_WINDOW_MS) {
            liveRequestedAt = 0L
            Log.i(TAG, "gemini_live_button_not_found")
            return
        }
        // The overlay can sit above the keyguard, so search every window, not only the active one.
        val roots = windows.mapNotNull { it.root }.ifEmpty { listOfNotNull(rootInActiveWindow) }
        val button = roots.firstNotNullOfOrNull(::findLiveButton) ?: return
        if (clickable(button)?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true) {
            liveRequestedAt = 0L
            Log.i(TAG, "gemini_live_button_clicked")
        }
    }

    private fun findLiveButton(root: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (root.packageName != GOOGLE_PACKAGE) return null
        root.findAccessibilityNodeInfosByViewId(LIVE_BUTTON_ID).firstOrNull()?.let { return it }
        return find(root) { it.contentDescription?.toString() == LIVE_BUTTON_LABEL }
    }

    private fun find(node: AccessibilityNodeInfo, match: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        if (match(node)) return node
        for (i in 0 until node.childCount) {
            node.getChild(i)?.let { child -> find(child, match)?.let { return it } }
        }
        return null
    }

    private fun clickable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        var current: AccessibilityNodeInfo? = node
        while (current != null && !current.isClickable) current = current.parent
        return current
    }

    override fun onInterrupt() = Unit
}
