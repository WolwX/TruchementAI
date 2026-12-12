package fr.geekvanlife.truchement_ai

import android.app.Activity
import android.app.KeyguardManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.WindowManager

/**
 * Invisible screen shown over the lock screen: asks Android to dismiss the keyguard, then opens
 * ChatGPT voice. A trusted device dismisses it silently; otherwise the PIN/fingerprint prompt shows.
 */
class UnlockTrampolineActivity : Activity() {
    private companion object {
        const val TAG = "TruchementVoice"
    }

    private var done = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        }
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (!keyguard.isKeyguardLocked) {
            openVoice()
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            keyguard.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
                override fun onDismissSucceeded() = openVoice()
                override fun onDismissCancelled() = finishWith("Déverrouillage annulé : ChatGPT n’a pas été ouvert.")
                override fun onDismissError() = finishWith("Android n’a pas pu afficher le déverrouillage.")
            })
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(WindowManager.LayoutParams.FLAG_DISMISS_KEYGUARD)
            openVoice()
        }
    }

    private fun openVoice() {
        if (done) return
        try {
            startActivity(VoiceTriggerService.chatGptVoiceIntent())
            Log.i(TAG, "trampoline_voice_started")
            finishWith(null)
        } catch (_: ActivityNotFoundException) {
            finishWith("ChatGPT n’a pas pu être ouvert sur ce téléphone.")
        } catch (_: SecurityException) {
            finishWith("Android a refusé l’ouverture de ChatGPT après le déverrouillage.")
        }
    }

    private fun finishWith(error: String?) {
        if (done) return
        done = true
        Log.i(TAG, "trampoline_result error=$error")
        try {
            startService(Intent(this, VoiceTriggerService::class.java)
                .setAction(VoiceTriggerService.ACTION_UNLOCK_RESULT)
                .putExtra(VoiceTriggerService.EXTRA_ERROR, error))
        } catch (_: RuntimeException) {
            // Reporting is best effort; the launch outcome is already decided.
        }
        finish()
    }
}
