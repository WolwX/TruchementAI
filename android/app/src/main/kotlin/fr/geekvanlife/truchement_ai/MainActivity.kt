package fr.geekvanlife.truchement_ai

import android.app.KeyguardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.IBinder
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** The screen controls the service; closing or locking it does not disarm the tap. */
class MainActivity : FlutterActivity() {
    private companion object {
        const val CHANNEL = "fr.geekvanlife.truchement/media_button"
    }

    private var channel: MethodChannel? = null
    private var trigger: VoiceTriggerService? = null
    private var bound = false
    private var foreground = false
    private val pendingCalls = mutableListOf<Pair<MethodCall, MethodChannel.Result>>()
    private val glassesAssociation: GlassesAssociation by lazy {
        GlassesAssociation(this) { error ->
            trigger?.reportError(error)
        }
    }
    private val stateListener: (Map<String, Any?>) -> Unit = { state ->
        channel?.invokeMethod("trialStateChanged", decorateState(state))
    }

    private fun decorateState(state: Map<String, Any?>) = state +
        ("associationInProgress" to glassesAssociation.inProgress)
    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, binder: IBinder) {
            trigger = (binder as VoiceTriggerService.LocalBinder).service
            trigger?.addListener(stateListener)
            val waiting = pendingCalls.toList()
            pendingCalls.clear()
            waiting.forEach { (call, result) -> handleCall(call, result) }
        }

        override fun onServiceDisconnected(name: ComponentName) {
            trigger = null
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        bound = bindService(Intent(this, VoiceTriggerService::class.java), connection, Context.BIND_AUTO_CREATE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result ->
                if (trigger == null) pendingCalls.add(call to result)
                else handleCall(call, result)
            }
        }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        val service = trigger ?: run {
            result.error("service_unavailable", "L’écoute Android est indisponible. Rouvre Truchement.", null)
            return
        }
        when (call.method) {
            "getTrialState" -> result.success(decorateState(service.snapshot()))
            "associateGlasses" -> {
                if (!foreground) {
                    result.success(service.reportError("Ouvre Truchement pour associer tes lunettes."))
                } else {
                    glassesAssociation.begin()
                    result.success(decorateState(service.snapshot()))
                }
            }
            "setTrialArmed" -> {
                val requested = call.argument<Boolean>("armed") ?: false
                when {
                    requested && !foreground -> result.success(service.reportError("Ouvre Truchement pour armer l’écoute."))
                    requested && (getSystemService(KEYGUARD_SERVICE) as KeyguardManager).isKeyguardLocked ->
                        result.success(service.reportError("Déverrouille le téléphone pour armer l’écoute."))
                    requested -> service.requestArm { result.success(it) }
                    else -> {
                        service.disarm()
                        result.success(service.snapshot())
                    }
                }
            }
            "setAssistantTarget" -> result.success(decorateState(
                service.setTarget(call.argument<String>("target"), call.argument<String>("geminiMode"))))
            "openAccessibilitySettings" -> {
                startActivity(Intent(android.provider.Settings.ACTION_ACCESSIBILITY_SETTINGS))
                result.success(decorateState(service.snapshot()))
            }
            "openNotificationAccessSettings" -> {
                startActivity(Intent(android.provider.Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                result.success(decorateState(service.snapshot()))
            }
            "startAssistantVoice" -> {
                if (!foreground) {
                    result.success(service.reportError("Ouvre Truchement pour ce test manuel."))
                } else {
                    service.launchVoice()
                    result.success(service.snapshot())
                }
            }
            else -> result.notImplemented()
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        val service = trigger
        if (service != null && service.isArmed && service.handlesMediaKey(keyCode)) {
            if (event?.repeatCount == 0) service.receivePress(keyCode)
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onResume() {
        super.onResume()
        foreground = true
        trigger?.let { stateListener(it.snapshot()) }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        glassesAssociation.onPermissionsResult(requestCode, grantResults)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        glassesAssociation.onActivityResult(requestCode, resultCode)
    }

    override fun onPause() {
        foreground = false
        super.onPause()
    }

    override fun onDestroy() {
        glassesAssociation.dispose()
        trigger?.removeListener(stateListener)
        trigger = null
        if (bound) unbindService(connection)
        bound = false
        pendingCalls.forEach { (_, result) ->
            result.error("activity_closed", "L’écran a été fermé avant la connexion au service.", null)
        }
        pendingCalls.clear()
        channel?.setMethodCallHandler(null)
        channel = null
        super.onDestroy()
    }
}
