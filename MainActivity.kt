package com.cimenerji.cim_robot

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.ToneGenerator
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val main = Handler(Looper.getMainLooper())
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var pendingPerm: MethodChannel.Result? = null
    private var tone: ToneGenerator? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cim/wifi")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "permission" -> askPermission(result)
                    "scan" -> scan(result)
                    "connect" -> connect(
                        call.argument<String>("ssid") ?: "",
                        call.argument<String>("pass") ?: "",
                        result
                    )
                    "disconnect" -> {
                        disconnect()
                        result.success(true)
                    }
                    "beep" -> {
                        beep()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun askPermission(result: MethodChannel.Result) {
        if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION)
            == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        pendingPerm = result
        requestPermissions(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION), 77)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 77) {
            val ok = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPerm?.success(ok)
            pendingPerm = null
        }
    }

    @Suppress("DEPRECATION")
    private fun scan(result: MethodChannel.Result) {
        val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        try {
            wm.startScan()
        } catch (e: Exception) {
        }
        main.postDelayed({
            try {
                val list = wm.scanResults.map { r ->
                    val cap = r.capabilities ?: ""
                    mapOf(
                        "ssid" to (r.SSID ?: ""),
                        "level" to r.level,
                        "secured" to (cap.contains("WPA") || cap.contains("WEP") || cap.contains("SAE"))
                    )
                }
                result.success(list)
            } catch (e: SecurityException) {
                result.error("PERM", "Konum izni yok", null)
            }
        }, 2500)
    }

    private fun connect(ssid: String, pass: String, result: MethodChannel.Result) {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        disconnect()
        val b = WifiNetworkSpecifier.Builder().setSsid(ssid)
        if (pass.isNotEmpty()) b.setWpa2Passphrase(pass)
        val req = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(b.build())
            .build()
        var replied = false
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                cm.bindProcessToNetwork(network)
                main.post {
                    if (!replied) {
                        replied = true
                        result.success(true)
                    }
                }
            }

            override fun onUnavailable() {
                main.post {
                    if (!replied) {
                        replied = true
                        result.success(false)
                    }
                }
            }
        }
        callback = cb
        cm.requestNetwork(req, cb, 30000)
    }

    private fun disconnect() {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        try {
            cm.bindProcessToNetwork(null)
        } catch (e: Exception) {
        }
        callback?.let {
            try {
                cm.unregisterNetworkCallback(it)
            } catch (e: Exception) {
            }
        }
        callback = null
    }

    private fun beep() {
        try {
            if (tone == null) tone = ToneGenerator(AudioManager.STREAM_ALARM, 100)
            tone?.startTone(ToneGenerator.TONE_PROP_BEEP, 180)
        } catch (e: Exception) {
        }
    }

    override fun onDestroy() {
        tone?.release()
        tone = null
        super.onDestroy()
    }
}
