package fr.geekvanlife.truchement_ai

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.app.KeyguardManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.Uri
import android.os.Binder
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.speech.RecognizerIntent
import android.util.Log
import android.view.KeyEvent

/** User-armed media session whose lifetime is independent of the Flutter screen. */
class VoiceTriggerService : Service() {
    companion object {
        private const val CHANNEL_ID = "glasses_tap"
        private const val NOTIFICATION_ID = 41
        private const val ACTION_ARM = "fr.geekvanlife.truchement.ARM"
        private const val ACTION_STOP = "fr.geekvanlife.truchement.STOP"
        const val ACTION_UNLOCK_RESULT = "fr.geekvanlife.truchement.UNLOCK_RESULT"
        const val EXTRA_ERROR = "error"
        private const val CHATGPT_PACKAGE = "com.openai.chatgpt"
        private const val GOOGLE_PACKAGE = "com.google.android.googlequicksearchbox"
        // Confirmed in the installed ChatGPT manifest and by the unlocked hardware test.
        private const val VOICE_URL = "https://chatgpt.com/voice"
        private const val TAG = "TruchementVoice"
        private const val WATCH_PERIOD_MS = 1_000L
        // Silence needed after a conversation, and grace period when the assistant never opened the mic.
        // Long enough for the glasses' Bluetooth link to switch back from call to media audio,
        // so the re-arm beep only plays once taps are delivered again.
        private const val END_QUIET_MS = 2_500L
        private const val NO_START_MS = 30_000L
        // MediaRecorder.AudioSource.HOTWORD (hidden): always-on "Hey Google" listening is not a conversation.
        private const val HOTWORD_SOURCE = 1999

        const val TARGET_CHATGPT = "chatgpt"
        const val TARGET_GEMINI = "gemini"
        // Gemini candidates, in test order. Hands-free is what Android itself sends on a
        // headset long-press while locked; EXTRA_SECURE asks for a lock-screen-safe session.
        const val GEMINI_HANDS_FREE = "hands_free"
        const val GEMINI_VOICE_COMMAND = "voice_command"
        const val GEMINI_ASSIST = "assist"
        // Hands-free overlay, then the accessibility service presses its "Open Gemini Live" button.
        const val GEMINI_LIVE = "live"
        private val GEMINI_INTENTS = setOf(GEMINI_LIVE, GEMINI_HANDS_FREE, GEMINI_VOICE_COMMAND, GEMINI_ASSIST)

        fun chatGptVoiceIntent() = Intent(Intent.ACTION_VIEW, Uri.parse(VOICE_URL)).apply {
            setPackage(CHATGPT_PACKAGE)
            addCategory(Intent.CATEGORY_BROWSABLE)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        fun geminiIntent(mode: String, secure: Boolean) = when (mode) {
            GEMINI_VOICE_COMMAND -> Intent(Intent.ACTION_VOICE_COMMAND)
            GEMINI_ASSIST -> Intent(Intent.ACTION_ASSIST)
            else -> Intent(RecognizerIntent.ACTION_VOICE_SEARCH_HANDS_FREE)
                .putExtra(RecognizerIntent.EXTRA_SECURE, secure)
        }.apply {
            setPackage(GOOGLE_PACKAGE)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
    }

    inner class LocalBinder : Binder() {
        val service: VoiceTriggerService get() = this@VoiceTriggerService
    }

    private val binder = LocalBinder()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val listeners = mutableSetOf<(Map<String, Any?>) -> Unit>()
    private val armCallbacks = mutableListOf<(Map<String, Any?>) -> Unit>()
    private var mediaSession: MediaSession? = null
    private var mediaButtonAudio: MediaButtonAudio? = null
    private var foregroundService = false
    var isArmed = false
        private set
    private var receivedPresses = 0
    private var lastCommand: String? = null
    private var lastError: String? = null
    private var launchRequested = false
    private var launchNeedsUnlock = false
    private var lastLaunchTime: Long? = null
    private var lastTapLocked: Boolean? = null
    private var lastTapScreenOff: Boolean? = null
    private var lastTapDeviceLocked: Boolean? = null
    private var assistantTarget = TARGET_CHATGPT
    private var geminiMode = GEMINI_LIVE

    override fun onCreate() {
        super.onCreate()
        val saved = getSharedPreferences("voice_trial", MODE_PRIVATE)
        assistantTarget = saved.getString("assistant_target", TARGET_CHATGPT) ?: TARGET_CHATGPT
        geminiMode = saved.getString("gemini_mode", GEMINI_LIVE) ?: GEMINI_LIVE
        receivedPresses = saved.getInt("presses", 0)
        lastCommand = saved.getString("last_command", null)
        lastError = saved.getString("error", null)
        launchRequested = saved.getBoolean("launch_requested", false)
        launchNeedsUnlock = saved.getBoolean("launch_needs_unlock", false)
        if (saved.contains("tap_locked")) lastTapLocked = saved.getBoolean("tap_locked", false)
        if (saved.contains("tap_screen_off")) lastTapScreenOff = saved.getBoolean("tap_screen_off", false)
        if (saved.contains("tap_device_locked")) lastTapDeviceLocked = saved.getBoolean("tap_device_locked", false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(CHANNEL_ID, "Tap des lunettes", NotificationManager.IMPORTANCE_LOW)
            channel.description = "Écoute du tap Bluetooth, y compris écran verrouillé"
            channel.setSound(null, null)
            channel.enableVibration(false)
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    override fun onBind(intent: Intent): IBinder = binder

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_ARM -> arm()
            ACTION_STOP -> disarm()
            ACTION_UNLOCK_RESULT -> {
                // Sent by the trampoline; a bound screen keeps the service alive past stopSelf().
                lastError = intent.getStringExtra(EXTRA_ERROR)
                if (lastError == null) launchNeedsUnlock = false
                publish()
                if (!isArmed && !waitingForEnd) stopSelf()
            }
            else -> if (!isArmed && !waitingForEnd) stopSelf()
        }
        // Only an explicit user action starts a new armed gesture session.
        return START_NOT_STICKY
    }

    fun addListener(listener: (Map<String, Any?>) -> Unit) {
        listeners.add(listener)
        listener(snapshot())
    }

    fun removeListener(listener: (Map<String, Any?>) -> Unit) {
        listeners.remove(listener)
    }

    private fun voiceIntent() = if (assistantTarget == TARGET_GEMINI) geminiIntent(geminiMode, deviceLocked())
        else chatGptVoiceIntent()

    private fun available(intent: Intent) = intent.resolveActivity(packageManager) != null

    private fun keyguard() = getSystemService(KEYGUARD_SERVICE) as KeyguardManager
    private fun locked() = keyguard().isKeyguardLocked
    // False while a trust agent (e.g. Extend Unlock trusted device) holds the phone unlocked.
    private fun deviceLocked() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP_MR1) keyguard().isDeviceLocked
        else locked()
    private fun screenOff() = !(getSystemService(POWER_SERVICE) as PowerManager).isInteractive

    fun setTarget(target: String?, mode: String?): Map<String, Any?> {
        if (!isArmed && !waitingForEnd) {
            if (target == TARGET_CHATGPT || target == TARGET_GEMINI) assistantTarget = target
            if (mode in GEMINI_INTENTS) geminiMode = mode!!
            lastError = null
            publish()
        }
        return snapshot()
    }

    fun snapshot(): Map<String, Any?> = mapOf(
        "armed" to isArmed,
        "waitingForEnd" to waitingForEnd,
        "assistantTarget" to assistantTarget,
        "geminiMode" to geminiMode,
        "targetAvailable" to available(voiceIntent()),
        "chatGptAvailable" to available(chatGptVoiceIntent()),
        "geminiAvailable" to available(geminiIntent(geminiMode, false)),
        "liveAccessibilityEnabled" to GeminiLiveAccessibilityService.enabled(this),
        "hangUpAccessEnabled" to CallNotificationListener.enabled(this),
        "deviceLocked" to deviceLocked(),
        "lastTapDeviceLocked" to lastTapDeviceLocked,
        "receivedPresses" to receivedPresses,
        "lastCommand" to lastCommand,
        "error" to lastError,
        "launchRequested" to launchRequested,
        "launchNeedsUnlock" to launchNeedsUnlock,
        "lastTapLocked" to lastTapLocked,
        "lastTapScreenOff" to lastTapScreenOff,
        "companionSupported" to GlassesAssociation.supported(this),
        "companionAssociated" to GlassesAssociation.associated(this),
    )

    private fun publish() {
        val saved = getSharedPreferences("voice_trial", MODE_PRIVATE).edit()
            .putString("assistant_target", assistantTarget)
            .putString("gemini_mode", geminiMode)
            .putInt("presses", receivedPresses)
            .putString("last_command", lastCommand)
            .putString("error", lastError)
            .putBoolean("launch_requested", launchRequested)
            .putBoolean("launch_needs_unlock", launchNeedsUnlock)
        lastTapLocked?.let { saved.putBoolean("tap_locked", it) }
        lastTapScreenOff?.let { saved.putBoolean("tap_screen_off", it) }
        lastTapDeviceLocked?.let { saved.putBoolean("tap_device_locked", it) }
        saved.apply()
        val state = snapshot()
        listeners.toList().forEach { it(state) }
    }

    fun reportError(message: String?): Map<String, Any?> {
        lastError = message
        publish()
        return snapshot()
    }

    fun requestArm(callback: (Map<String, Any?>) -> Unit) {
        if (isArmed) {
            callback(snapshot())
            return
        }
        armCallbacks.add(callback)
        if (armCallbacks.size > 1) return
        try {
            val request = Intent(this, VoiceTriggerService::class.java).setAction(ACTION_ARM)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(request)
            else startService(request)
        } catch (error: RuntimeException) {
            Log.w(TAG, "foreground_service_start_failed", error)
            lastError = "Android n’a pas autorisé l’écoute en arrière-plan. Réessaie depuis Truchement ouvert."
            publish()
            finishArmCallbacks()
        }
    }

    private fun finishArmCallbacks() {
        val waiting = armCallbacks.toList()
        armCallbacks.clear()
        val state = snapshot()
        waiting.forEach { it(state) }
    }

    private fun arm() {
        stopWaitingForEnd()
        if (isArmed) {
            finishArmCallbacks()
            return
        }
        lastError = null
        launchRequested = false
        launchNeedsUnlock = false
        try {
            check(available(voiceIntent())) { "assistant_unavailable" }
            createMediaSession()
            val notification = armedNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            foregroundService = true
            startTapPlayback()
            Log.i(TAG, "armed foreground_service=true")
        } catch (error: RuntimeException) {
            Log.w(TAG, "arming_failed", error)
            val message = if (error.message == "assistant_unavailable") {
                unavailableMessage()
            } else {
                error.message?.takeIf { it.contains("priorité audio") }
                    ?: "L’armement a échoué. Termine les autres lectures ou appels, puis réessaie."
            }
            disarm(message)
        }
        publish()
        finishArmCallbacks()
    }

    /** Beep then silence: makes this session the one that receives the glasses' media buttons. */
    private fun startTapPlayback() {
        isArmed = true
        val audio = MediaButtonAudio(this) {
            mainHandler.post {
                if (isArmed) disarm("Un autre son a pris la priorité. Reviens dans Truchement pour réarmer.")
            }
        }
        mediaButtonAudio = audio
        audio.start()
    }

    // A ChatGPT voice call holds the microphone and the communication audio mode until it hangs up;
    // Gemini Live holds the microphone. The conversation is over once both have been released.
    private val endWatcher = object : Runnable {
        override fun run() {
            if (!waitingForEnd) return
            val now = SystemClock.elapsedRealtime()
            if (someoneRecording() || inCallAudioMode()) {
                if (!sawRecording) {
                    sawRecording = true
                    startCallListening()
                } else if (callListening) {
                    reclaimMediaButtons()
                }
                quietSince = now
            } else if (now - quietSince >= (if (sawRecording) END_QUIET_MS else NO_START_MS)) {
                rearm()
                return
            }
            mainHandler.postDelayed(this, WATCH_PERIOD_MS)
        }
    }
    private var waitingForEnd = false
    private var sawRecording = false
    private var quietSince = 0L
    // True while the silent session listens for the hang-up double tap during a conversation.
    private var callListening = false

    private fun audioManager() = getSystemService(AUDIO_SERVICE) as AudioManager

    private fun someoneRecording() = audioManager().activeRecordingConfigurations
        .any { it.clientAudioSource != HOTWORD_SOURCE }

    private fun inCallAudioMode() = audioManager().mode.let {
        it == AudioManager.MODE_IN_COMMUNICATION || it == AudioManager.MODE_IN_CALL
    }

    private fun startCallListening() {
        try {
            createMediaSession()
            mediaButtonAudio = MediaButtonAudio(this) {}.also { it.start(silent = true) }
            callListening = true
            Log.i(TAG, "call_listening_started")
        } catch (error: RuntimeException) {
            // Hang-up by tap is a bonus; the conversation and the automatic re-arm go on without it.
            Log.w(TAG, "call_listening_failed", error)
            releasePlayback()
        }
    }

    private fun reclaimMediaButtons() {
        mediaButtonAudio?.reclaim()
        // A fresh "playing" state also makes Android re-evaluate which session gets the buttons.
        mediaSession?.setPlaybackState(PlaybackState.Builder(mediaSession?.controller?.playbackState ?: return)
            .setState(PlaybackState.STATE_PLAYING, 0L, 1f)
            .build())
    }

    private fun assistantPackage() = if (assistantTarget == TARGET_GEMINI) GOOGLE_PACKAGE else CHATGPT_PACKAGE

    private fun hangUp() {
        lastCommand = "Double tap : raccrocher"
        lastError = when {
            assistantTarget == TARGET_GEMINI -> if (GeminiLiveAccessibilityService.stopLive()) null
                else "Le bouton « Arrêter le mode Live » n’est pas visible. Dis « stop » à Gemini."
            CallNotificationListener.hangUp(assistantPackage()) -> null
            !CallNotificationListener.enabled(this) ->
                "Pour raccrocher par double tap, autorise l’accès aux notifications de Truchement."
            else -> "${assistantName()} n’affiche pas de bouton « Raccrocher » dans sa notification."
        }
        publish()
    }

    private fun beginWaitingForEnd() {
        waitingForEnd = true
        sawRecording = false
        quietSince = SystemClock.elapsedRealtime()
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, waitingNotification())
        mainHandler.postDelayed(endWatcher, WATCH_PERIOD_MS)
    }

    private fun stopWaitingForEnd() {
        waitingForEnd = false
        mainHandler.removeCallbacks(endWatcher)
        if (callListening) {
            callListening = false
            releasePlayback()
        }
    }

    private fun rearm() {
        stopWaitingForEnd()
        try {
            createMediaSession()
            getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, armedNotification())
            startTapPlayback()
            Log.i(TAG, "rearmed after_conversation=$sawRecording")
        } catch (error: RuntimeException) {
            Log.w(TAG, "rearm_failed", error)
            disarm("Le réarmement automatique a échoué. Reviens dans Truchement pour réarmer.")
            return
        }
        publish()
    }

    private fun notificationBuilder(): Notification.Builder {
        val open = PendingIntent.getActivity(this, 1, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val stop = PendingIntent.getService(this, 2, Intent(this, VoiceTriggerService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(this, CHANNEL_ID)
            else Notification.Builder(this)
        return builder
            .setSmallIcon(R.drawable.ic_voice_trigger)
            .setContentIntent(open)
            .setOngoing(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .addAction(Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(this, android.R.drawable.ic_media_pause), "Désarmer", stop).build())
    }

    private fun armedNotification(): Notification = notificationBuilder()
        .setContentTitle("Tap des lunettes armé")
        .setContentText(if (assistantTarget == TARGET_GEMINI) "Un tap ouvre Gemini en mode vocal."
            else "Un tap ouvre ChatGPT vocal. Verrouillé, Android demande d’abord le déverrouillage.")
        .setStyle(Notification.MediaStyle().setMediaSession(mediaSession!!.sessionToken).setShowActionsInCompactView(0))
        .build()

    private fun waitingNotification(): Notification = notificationBuilder()
        .setContentTitle("Conversation ${assistantName()} en cours")
        .setContentText("Le tap se réarme tout seul à la fin de la conversation (bip dans les lunettes).")
        .setStyle(Notification.BigTextStyle())
        .build()

    private fun createMediaSession() {
        mediaSession = MediaSession(this, "TruchementVoiceTrial").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onMediaButtonEvent(event: Intent): Boolean {
                    val key = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        event.getParcelableExtra(Intent.EXTRA_KEY_EVENT, KeyEvent::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        event.getParcelableExtra<KeyEvent>(Intent.EXTRA_KEY_EVENT)
                    }
                    if (key != null && handlesMediaKey(key.keyCode)) {
                        if (key.action == KeyEvent.ACTION_DOWN && key.repeatCount == 0) receivePress(key.keyCode)
                        return true
                    }
                    return super.onMediaButtonEvent(event)
                }

                override fun onPlay() = receivePress(KeyEvent.KEYCODE_MEDIA_PLAY)
                override fun onPause() = receivePress(KeyEvent.KEYCODE_MEDIA_PAUSE)
                override fun onSkipToNext() = receivePress(KeyEvent.KEYCODE_MEDIA_NEXT)
                override fun onSkipToPrevious() = receivePress(KeyEvent.KEYCODE_MEDIA_PREVIOUS)
                override fun onStop() = disarm()
                override fun onCustomAction(action: String, extras: android.os.Bundle?) {
                    if (action == ACTION_STOP) disarm()
                }
            }, mainHandler)
            setPlaybackToLocal(MediaButtonAudio.attributes)
            setMetadata(MediaMetadata.Builder().putString(MediaMetadata.METADATA_KEY_TITLE, "Tap des lunettes armé").build())
            setPlaybackState(PlaybackState.Builder()
                .addCustomAction(ACTION_STOP, "Désarmer", R.drawable.ic_voice_trigger)
                .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
                    PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_STOP)
                .setState(PlaybackState.STATE_PLAYING, 0L, 1f)
                .build())
            isActive = true
        }
    }

    private fun isLaunchKey(code: Int) = code == KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE ||
        code == KeyEvent.KEYCODE_HEADSETHOOK || code == KeyEvent.KEYCODE_MEDIA_PLAY || code == KeyEvent.KEYCODE_MEDIA_PAUSE

    fun handlesMediaKey(code: Int) = isLaunchKey(code) || code == KeyEvent.KEYCODE_MEDIA_NEXT || code == KeyEvent.KEYCODE_MEDIA_PREVIOUS

    fun receivePress(code: Int) {
        if (callListening) {
            // During a conversation only the double tap (next track) acts: it hangs up.
            Log.i(TAG, "call_press code=$code")
            if (code == KeyEvent.KEYCODE_MEDIA_NEXT) hangUp()
            return
        }
        if (!isArmed) return
        receivedPresses++
        lastTapLocked = locked()
        lastTapScreenOff = screenOff()
        lastTapDeviceLocked = deviceLocked()
        lastCommand = when (code) {
            KeyEvent.KEYCODE_MEDIA_NEXT -> "Piste suivante (double tap)"
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> "Piste précédente (triple tap)"
            else -> "Lecture / pause"
        }
        Log.i(TAG, "media_press code=$code locked=$lastTapLocked deviceLocked=$lastTapDeviceLocked screenOff=$lastTapScreenOff")
        if (isLaunchKey(code)) launchVoice() else publish()
    }

    private fun assistantName() = if (assistantTarget == TARGET_GEMINI) "Gemini" else "ChatGPT"

    private fun unavailableMessage() = if (assistantTarget == TARGET_GEMINI) {
        "Cette entrée vocale Gemini est indisponible sur ce téléphone."
    } else {
        "Le lien vocal ChatGPT est indisponible sur ce téléphone."
    }

    fun launchVoice() {
        lastError = null
        launchRequested = false
        launchNeedsUnlock = false
        val target = voiceIntent()
        if (!available(target)) {
            disarm(unavailableMessage())
            return
        }
        val now = SystemClock.elapsedRealtime()
        if (lastLaunchTime?.let { now - it < 1200 } == true) return
        isArmed = false
        releasePlayback()
        // ChatGPT checks the lock itself before starting its voice, so a locked tap first
        // asks Android to dismiss the keyguard. A trusted device dismisses it without a code.
        val viaUnlock = assistantTarget == TARGET_CHATGPT && locked()
        try {
            if (assistantTarget == TARGET_GEMINI && geminiMode == GEMINI_LIVE) GeminiLiveAccessibilityService.requestLive()
            // A real media-button event, plus the companion association, allows this background start.
            startActivity(if (viaUnlock) Intent(this, UnlockTrampolineActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) else target)
            lastLaunchTime = now
            launchRequested = true
            launchNeedsUnlock = viaUnlock && deviceLocked()
            Log.i(TAG, "voice_launch_requested target=$assistantTarget mode=$geminiMode viaUnlock=$viaUnlock " +
                "locked=${locked()} deviceLocked=${deviceLocked()} screenOff=${screenOff()}")
        } catch (_: ActivityNotFoundException) {
            lastError = "${assistantName()} n’a pas pu être ouvert sur ce téléphone."
        } catch (_: SecurityException) {
            lastError = "Android a refusé l’ouverture. Déverrouille le téléphone pour reprendre l’essai."
        }
        // Stay in the foreground, silent, so the tap can come back once the conversation ends.
        if (launchRequested && foregroundService) beginWaitingForEnd() else stopForegroundService()
        publish()
    }

    fun disarm(error: String? = null) {
        stopWaitingForEnd()
        isArmed = false
        lastError = error
        releasePlayback()
        stopForegroundService()
        publish()
    }

    private fun releasePlayback() {
        mediaButtonAudio?.stop()
        mediaButtonAudio = null
        mediaSession?.release()
        mediaSession = null
    }

    private fun stopForegroundService() {
        if (foregroundService) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            foregroundService = false
        }
        stopSelf()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        disarm()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        stopWaitingForEnd()
        isArmed = false
        releasePlayback()
        foregroundService = false
        publish()
        finishArmCallbacks()
        listeners.clear()
        super.onDestroy()
    }
}
