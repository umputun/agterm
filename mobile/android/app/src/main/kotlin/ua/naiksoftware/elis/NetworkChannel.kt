package ua.naiksoftware.elis

import android.app.Activity
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

// Reports default-network switches and address changes so Dart probes Wi-Fi immediately when a link moves back onto LAN.
class NetworkChannel(private val activity: Activity, messenger: BinaryMessenger) : EventChannel.StreamHandler {
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var seenNet: Network? = null
    private var seenAddrs: Set<String>? = null

    init {
        EventChannel(messenger, "elis/network").setStreamHandler(this)
    }

    private fun addrsOf(lp: LinkProperties?): Set<String> =
        lp?.linkAddresses?.mapNotNull { it.address?.hostAddress }?.toSet() ?: emptySet()

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        close()
        sink = events
        val cm = activity.getSystemService(ConnectivityManager::class.java) ?: return
        seenNet = cm.activeNetwork
        seenAddrs = seenNet?.let { addrsOf(cm.getLinkProperties(it)) }
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                main.post {
                    if (sink == null) return@post
                    if (network != seenNet) {
                        seenNet = network
                        seenAddrs = addrsOf(cm.getLinkProperties(network))
                        sink?.success(null)
                    }
                }
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                val addrs = addrsOf(linkProperties)
                main.post {
                    if (sink == null) return@post
                    if (network != seenNet || addrs != seenAddrs) {
                        seenNet = network
                        seenAddrs = addrs
                        sink?.success(null)
                    }
                }
            }

            override fun onLost(network: Network) {
                main.post {
                    if (network == seenNet) {
                        seenNet = null
                        seenAddrs = null
                    }
                }
            }
        }
        runCatching { cm.registerDefaultNetworkCallback(cb) }.onSuccess { callback = cb }
    }

    override fun onCancel(arguments: Any?) = close()

    fun close() {
        sink = null
        val cb = callback
        callback = null
        if (cb != null) {
            val cm = activity.getSystemService(ConnectivityManager::class.java)
            if (cm != null) runCatching { cm.unregisterNetworkCallback(cb) }
        }
        seenNet = null
        seenAddrs = null
    }
}
