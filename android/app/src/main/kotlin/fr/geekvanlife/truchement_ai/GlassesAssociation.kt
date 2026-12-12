package fr.geekvanlife.truchement_ai

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.bluetooth.BluetoothManager
import android.companion.AssociationInfo
import android.companion.AssociationRequest
import android.companion.BluetoothDeviceFilter
import android.companion.CompanionDeviceManager
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper

/** User-approved companion association with an already paired Bluetooth device. */
internal class GlassesAssociation(
    private val activity: Activity,
    private val onFinished: (String?) -> Unit,
) {
    companion object {
        private const val PERMISSION_REQUEST = 6101
        private const val ASSOCIATION_REQUEST = 6102

        fun supported(context: Context) = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_COMPANION_DEVICE_SETUP)

        fun associated(context: Context): Boolean {
            if (!supported(context)) return false
            val manager = context.getSystemService(CompanionDeviceManager::class.java)
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) manager.myAssociations.isNotEmpty()
                else {
                    @Suppress("DEPRECATION")
                    manager.associations.isNotEmpty()
                }
            } catch (_: RuntimeException) {
                false
            }
        }
    }

    var inProgress = false
        private set
    private var disposed = false
    private var picker: AlertDialog? = null

    fun begin() {
        if (inProgress || disposed) return
        inProgress = true
        if (!supported(activity)) {
            finish("L’association d’appareil compagnon n’est pas disponible sur ce téléphone.")
            return
        }
        if (associated(activity)) {
            finish(null)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            activity.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) {
            activity.requestPermissions(arrayOf(Manifest.permission.BLUETOOTH_CONNECT), PERMISSION_REQUEST)
        } else {
            chooseBondedDevice()
        }
    }

    fun onPermissionsResult(requestCode: Int, results: IntArray) {
        if (requestCode != PERMISSION_REQUEST || !inProgress || disposed) return
        if (results.firstOrNull() == PackageManager.PERMISSION_GRANTED) chooseBondedDevice()
        else finish("L’accès aux appareils à proximité est nécessaire pour choisir tes lunettes déjà appairées.")
    }

    private fun chooseBondedDevice() {
        if (disposed) return
        try {
            val adapter = activity.getSystemService(BluetoothManager::class.java)?.adapter
            if (adapter == null || !adapter.isEnabled) {
                finish("Active le Bluetooth, puis recommence l’association.")
                return
            }
            val devices = adapter.bondedDevices.sortedBy { it.name ?: "" }
            if (devices.isEmpty()) {
                finish("Aucun appareil Bluetooth appairé n’a été trouvé. Connecte tes lunettes au téléphone.")
                return
            }
            val labels = devices.map { it.name ?: "Appareil Bluetooth" }.toTypedArray()
            picker = AlertDialog.Builder(activity)
                .setTitle("Choisir tes lunettes")
                .setItems(labels) { _, index -> requestAssociation(devices[index].address) }
                .setNegativeButton("Annuler") { _, _ -> finish(null) }
                .setOnCancelListener { finish(null) }
                .show()
        } catch (_: RuntimeException) {
            finish("La liste Bluetooth est indisponible. Vérifie l’autorisation des appareils à proximité.")
        }
    }

    private fun requestAssociation(address: String) {
        if (disposed) return
        val manager = activity.getSystemService(CompanionDeviceManager::class.java)
        // A specific address plus singleDevice also searches already bonded devices.
        // No createBond(), removeBond() or connection changes are performed here.
        val request = AssociationRequest.Builder()
            .addDeviceFilter(BluetoothDeviceFilter.Builder().setAddress(address).build())
            .setSingleDevice(true)
            .build()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                manager.associate(request, activity.mainExecutor, object : CompanionDeviceManager.Callback() {
                    override fun onAssociationPending(launcher: IntentSender) = showConsent(launcher)
                    override fun onAssociationCreated(info: AssociationInfo) = finish(null)
                    override fun onFailure(error: CharSequence?) = associationFailed()
                })
            } else {
                @Suppress("DEPRECATION")
                manager.associate(request, object : CompanionDeviceManager.Callback() {
                    @Deprecated("Compatibility with Android 8 to 12L")
                    override fun onDeviceFound(launcher: IntentSender) = showConsent(launcher)
                    override fun onFailure(error: CharSequence?) = associationFailed()
                }, Handler(Looper.getMainLooper()))
            }
        } catch (_: RuntimeException) {
            finish("Android n’a pas pu demander l’association avec ces lunettes.")
        }
    }

    private fun showConsent(launcher: IntentSender) {
        if (disposed || !inProgress) return
        if (activity.isFinishing || activity.isDestroyed) {
            finish(null)
            return
        }
        try {
            @Suppress("DEPRECATION")
            activity.startIntentSenderForResult(launcher, ASSOCIATION_REQUEST, null, 0, 0, 0)
        } catch (_: IntentSender.SendIntentException) {
            finish("La confirmation Android n’a pas pu être ouverte.")
        }
    }

    private fun associationFailed() {
        finish("L’association n’a pas abouti. Vérifie que Bluetooth et localisation sont activés, puis réessaie.")
    }

    fun onActivityResult(requestCode: Int, resultCode: Int) {
        if (requestCode != ASSOCIATION_REQUEST || !inProgress || disposed) return
        if (resultCode != Activity.RESULT_OK) {
            finish(null)
        } else if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            finish(null)
        }
        // Android 13+ completes through onAssociationCreated after the association is stored.
    }

    private fun finish(error: String?) {
        if (!inProgress || disposed) return
        inProgress = false
        onFinished(error)
    }

    fun dispose() {
        disposed = true
        inProgress = false
        picker?.dismiss()
        picker = null
    }
}
