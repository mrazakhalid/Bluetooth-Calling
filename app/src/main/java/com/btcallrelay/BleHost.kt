package com.btcallrelay

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.ParcelUuid
import java.util.UUID
import kotlin.concurrent.thread

/** BLE identifiers an iPhone controller uses to find the SIM phone. */
object BleIds {
    /** Advertised service; iPhones scan for this. */
    val SERVICE: UUID = UUID.fromString("7f3c9a53-4e1b-4d8a-9c6e-2b5f8d1a0e47")
    /** Apple's standard L2CAP PSM characteristic (CBUUIDL2CAPPSMCharacteristicString): uint16, little-endian. */
    val PSM: UUID = UUID.fromString("ABDD3056-28FA-441D-A470-55A75A52553A")
}

/**
 * SIM-phone side of the BLE link for iPhone controllers (iOS apps can't use classic RFCOMM).
 *
 * Advertises [BleIds.SERVICE]; a GATT characteristic returns the PSM of a secure L2CAP channel.
 * Reading it needs an encrypted, MITM-protected link, so the iPhone's first read triggers system
 * Bluetooth pairing. The L2CAP channel is a byte stream, so the same SecureChannel frames, pairing
 * code and HMAC session run on top of it unchanged.
 */
@SuppressLint("MissingPermission") // checked in hasPerms() before any Bluetooth call
class BleHost(private val ctx: Context, private val onSocket: (BluetoothSocket) -> Unit) {
    @Volatile private var running = false
    @Volatile private var server: BluetoothServerSocket? = null
    @Volatile private var gatt: BluetoothGattServer? = null
    @Volatile private var psm = 0
    @Volatile private var advertising = false
    private var warnedAdvertise = false

    private val advCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settingsInEffect: AdvertiseSettings) {
            RelayState.log("BLE: visible to iPhone (PSM $psm)")
        }

        override fun onStartFailure(errorCode: Int) {
            if (errorCode == ADVERTISE_FAILED_ALREADY_STARTED) return
            advertising = false
            RelayState.log("BLE: advertising failed ($errorCode)")
        }
    }

    fun start() {
        if (running) return
        running = true
        thread(name = "ble-accept") { loop() }
    }

    fun stop() {
        running = false
        teardown()
    }

    private fun granted(p: String) = ctx.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    private fun loop() {
        val bm = ctx.getSystemService(BluetoothManager::class.java)
        while (running) {
            try {
                val adapter = bm?.adapter
                if (adapter == null || !adapter.isEnabled || !granted(Manifest.permission.BLUETOOTH_CONNECT)) {
                    teardown()
                    Thread.sleep(5000)
                    continue
                }
                val ss = server ?: adapter.listenUsingL2capChannel().also { server = it; psm = it.psm }
                if (gatt == null) openGatt(bm)
                if (!advertising) startAdvertising(adapter)
                val sock = ss.accept()
                thread(name = "ble-conn") { onSocket(sock) }
            } catch (e: Exception) {
                teardown()
                if (running) runCatching { Thread.sleep(3000) }
            }
        }
    }

    private fun openGatt(bm: BluetoothManager) {
        val service = BluetoothGattService(BleIds.SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        service.addCharacteristic(BluetoothGattCharacteristic(BleIds.PSM,
            BluetoothGattCharacteristic.PROPERTY_READ,
            BluetoothGattCharacteristic.PERMISSION_READ_ENCRYPTED_MITM))
        val cb = object : BluetoothGattServerCallback() {
            override fun onCharacteristicReadRequest(device: BluetoothDevice, requestId: Int, offset: Int,
                                                     ch: BluetoothGattCharacteristic) {
                val g = gatt ?: return
                val v = byteArrayOf((psm and 0xff).toByte(), ((psm shr 8) and 0xff).toByte())
                if (ch.uuid == BleIds.PSM && offset in 0..v.size)
                    g.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, v.copyOfRange(offset, v.size))
                else
                    g.sendResponse(device, requestId, BluetoothGatt.GATT_READ_NOT_PERMITTED, 0, null)
            }
        }
        gatt = bm.openGattServer(ctx, cb)?.also { it.addService(service) }
    }

    private fun startAdvertising(adapter: BluetoothAdapter) {
        if (!granted(Manifest.permission.BLUETOOTH_ADVERTISE)) {
            if (!warnedAdvertise) RelayState.log("BLE: grant 'Nearby devices' again so an iPhone can find this phone")
            warnedAdvertise = true
            return
        }
        val adv = adapter.bluetoothLeAdvertiser ?: return
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .setConnectable(true)
            .setTimeout(0)
            .build()
        val data = AdvertiseData.Builder()
            .addServiceUuid(ParcelUuid(BleIds.SERVICE))
            .setIncludeDeviceName(false)
            .build()
        advertising = true
        adv.startAdvertising(settings, data, advCallback)
    }

    private fun teardown() {
        if (advertising) {
            runCatching {
                if (granted(Manifest.permission.BLUETOOTH_ADVERTISE))
                    ctx.getSystemService(BluetoothManager::class.java)?.adapter?.bluetoothLeAdvertiser?.stopAdvertising(advCallback)
            }
            advertising = false
        }
        runCatching { gatt?.close() }
        gatt = null
        runCatching { server?.close() }
        server = null
    }
}
