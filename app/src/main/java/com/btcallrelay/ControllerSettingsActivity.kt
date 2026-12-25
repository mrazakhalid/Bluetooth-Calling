package com.btcallrelay

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.app.NotificationManager
import android.bluetooth.BluetoothManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast

/** Connection and setup options for the controller (Samsung). */
@SuppressLint("MissingPermission", "SetTextI18n")
class ControllerSettingsActivity : Activity() {
    private lateinit var prefs: Prefs
    private lateinit var status: TextView
    private lateinit var phoneStatus: LinearLayout
    private lateinit var firstPairBtn: Button
    private lateinit var reconnectBtn: Button
    private lateinit var forgetBtn: Button
    private lateinit var pal: Pal
    private lateinit var hostBtn: Button
    private lateinit var pairBtn: Button
    private lateinit var batteryBtn: Button
    private lateinit var fullScreenBtn: Button
    private lateinit var autoReplyBtn: Button
    private var dialog: AlertDialog? = null
    private val listener: () -> Unit = { render() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = Prefs(this)
        pal = Pal(this)
        val col = Ui.page(this)
        if (intent.getBooleanExtra(EXTRA_MORE, false)) buildMore(col) else buildMain(col)
    }

    /** The everyday screen: the connection, and nothing else. */
    private fun buildMain(col: LinearLayout) {
        col.addView(Ui.title(this, "Settings"))
        val card = Ui.card(this)
        status = Ui.label(this, sizeSp = 16f)
        card.addView(status)
        phoneStatus = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, Ui.dp(context, 8), 0, Ui.dp(context, 4))
        }
        card.addView(phoneStatus)
        col.addView(card, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = Ui.dp(this@ControllerSettingsActivity, 10) })

        // Only until it's paired; after that pairing lives under Additional settings.
        firstPairBtn = Ui.button(this, "Pair with SIM phone") { startPairing() }
        col.addView(firstPairBtn)
        reconnectBtn = Ui.button(this, "Reconnect now") { ControllerService.start(this, ControllerService.ACTION_RECONNECT) }
        col.addView(reconnectBtn)
        forgetBtn = Ui.button(this, "Forget pairing") {
            AlertDialog.Builder(this).setTitle("Forget pairing?")
                .setMessage("You will have to pair the two phones again to use Dialer.")
                .setPositiveButton("Forget") { _, _ ->
                    prefs.forgetPairing()
                    ControllerService.start(this, ControllerService.ACTION_RECONNECT)
                    render()
                }.setNegativeButton("Cancel", null).show()
        }
        col.addView(forgetBtn)
        col.addView(Ui.button(this, "Additional settings  ›") {
            startActivity(Intent(this, ControllerSettingsActivity::class.java).putExtra(EXTRA_MORE, true))
        }.apply { (layoutParams as LinearLayout.LayoutParams).topMargin = Ui.dp(context, 28) })
    }

    private fun buildMore(col: LinearLayout) {
        col.addView(Ui.title(this, "Additional settings"))
        col.addView(Ui.section(this, "SIM phone"))
        hostBtn = Ui.button(this, "Choose SIM phone") { chooseHost() }
        col.addView(hostBtn)
        pairBtn = Ui.button(this, "Pair with SIM phone") { startPairing() }
        col.addView(pairBtn)

        col.addView(Ui.section(this, "Messages"))
        autoReplyBtn = Ui.button(this, "Auto-reply") { AutoReplyUi.show(this) { render() } }
        col.addView(autoReplyBtn)
        col.addView(Ui.button(this, "Import old texts from the SIM phone") {
            ControllerService.start(this, ControllerService.ACTION_IMPORT_SMS)
            Toast.makeText(this, "Importing old texts…", Toast.LENGTH_SHORT).show()
        })

        col.addView(Ui.section(this, "This phone"))
        batteryBtn = Ui.button(this, "Battery: allow running in background") { askBattery() }
        col.addView(batteryBtn)
        fullScreenBtn = Ui.button(this, "Calls light up the screen") {
            if (Build.VERSION.SDK_INT >= 34) startActivity(Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT,
                Uri.parse("package:$packageName")))
        }
        // Before Android 14 the permission can't be switched off.
        if (Build.VERSION.SDK_INT >= 34) col.addView(fullScreenBtn)
        col.addView(Ui.button(this, "App permissions") { Ui.openAppSettings(this) })
        col.addView(Ui.button(this, "Stop Dialer on this phone") { ControllerService.stop(this) })
        col.addView(Ui.button(this, "Change phone role") {
            ControllerService.stop(this)
            prefs.mode = null
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK or Intent.FLAG_ACTIVITY_NEW_TASK))
            finish()
        })
        col.addView(Ui.label(this, "\nVoice stays on the SIM phone. Use earbuds connected to both phones to talk hands-free.\n\n" +
            "Dialer stops by itself after 2 hours without a connection. Open it on both phones to connect again.", 13f))
    }

    override fun onResume() {
        super.onResume()
        RelayState.addListener(listener)
        render()
    }

    override fun onPause() {
        RelayState.removeListener(listener)
        super.onPause()
    }

    private fun chooseHost() {
        if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED)
            return requestPermissions(arrayOf(Manifest.permission.BLUETOOTH_CONNECT), 1)
        val bonded = getSystemService(BluetoothManager::class.java).adapter?.bondedDevices?.toList().orEmpty()
        if (bonded.isEmpty()) {
            AlertDialog.Builder(this).setTitle("No paired phones")
                .setMessage("First pair the SIM phone in Settings > Connections > Bluetooth, then come back.")
                .setPositiveButton("Open Bluetooth settings") { _, _ -> startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS)) }
                .setNegativeButton("Cancel", null).show()
            return
        }
        val names = bonded.map { "${it.name ?: "Unknown"}  (${it.address})" }.toTypedArray()
        AlertDialog.Builder(this).setTitle("Which phone has the SIM?")
            .setItems(names) { _, w ->
                val d = bonded[w]
                if (d.address != prefs.peerAddress) prefs.forgetPairing()
                prefs.peerAddress = d.address
                prefs.peerName = d.name ?: d.address
                ControllerService.start(this, ControllerService.ACTION_RECONNECT)
                render()
            }.show()
    }

    private fun startPairing() {
        if (prefs.peerAddress == null) return chooseHost()
        if (!prefs.isPaired) return pairNow()
        AlertDialog.Builder(this).setTitle("Pair again?")
            .setMessage("The phones are already paired. If they are only disconnected, use \"Reconnect now\" instead.\n\n" +
                "To pair again, first tap \"Allow new controller\" on the SIM phone. Your current pairing is kept if this doesn't work.")
            .setPositiveButton("Pair again") { _, _ -> pairNow() }
            .setNegativeButton("Cancel", null).show()
    }

    private fun pairNow() {
        RelayState.enablePairing()
        ControllerService.start(this, ControllerService.ACTION_PAIR)
        Toast.makeText(this, "Make sure \"Allow new controller\" is on, on the SIM phone", Toast.LENGTH_LONG).show()
    }

    @SuppressLint("BatteryLife")
    private fun askBattery() {
        val pm = getSystemService(PowerManager::class.java)
        if (pm.isIgnoringBatteryOptimizations(packageName)) Ui.openAppSettings(this)
        else startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
    }

    private fun renderMain() {
        status.text = (if (RelayState.connected) "🟢 " else "🟡 ") + RelayState.status
        if (RelayState.connected) fillPhoneStatus(phoneStatus, pal, prefs) else phoneStatus.removeAllViews()
        Ui.showIf(phoneStatus, phoneStatus.childCount > 0)
        Ui.showIf(firstPairBtn, !prefs.isPaired)
        firstPairBtn.text = if (RelayState.pairingMode) "Pairing…" else "Pair with SIM phone"
        Ui.showIf(reconnectBtn, prefs.isPaired)
        Ui.showIf(forgetBtn, prefs.isPaired)
    }

    private fun renderMore() {
        hostBtn.text = "SIM phone: " + (prefs.peerName ?: "not chosen (tap to choose)")
        pairBtn.text = when {
            RelayState.pairingMode -> "Pairing…"
            prefs.isPaired -> "✅ Paired (tap to pair again)"
            else -> "⚠️ Pair with SIM phone"
        }
        val ignoring = getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)
        batteryBtn.text = if (ignoring) "✅ Battery: unrestricted" else "⚠️ Battery: allow running in background"
        if (Build.VERSION.SDK_INT >= 34) {
            fullScreenBtn.text = if (getSystemService(NotificationManager::class.java).canUseFullScreenIntent())
                "✅ Calls light up the screen" else "⚠️ Let calls light up the screen"
        }
        autoReplyBtn.text = AutoReplyUi.summary(this)
    }

    private fun render() {
        if (::status.isInitialized) renderMain() else renderMore()

        val p = RelayState.pendingConfirm
        if (p != null && dialog == null) {
            dialog = Ui.confirmDialog(this, p, "controller").also { it.setOnDismissListener { dialog = null } }
        } else if (p == null) {
            dialog?.dismiss()
        }
    }

    companion object {
        private const val EXTRA_MORE = "more"
    }
}
