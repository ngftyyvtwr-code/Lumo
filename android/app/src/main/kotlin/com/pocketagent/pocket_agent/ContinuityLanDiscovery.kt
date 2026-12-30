package com.pocketagent.pocket_agent

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address

/** Advertise a temporary rendezvous name only while a paired receiver is open.
 * Discovery is a hint. The Dart transport authenticates both endpoints. */
internal class ContinuityLanDiscovery(private val context: Context) : MethodChannel.MethodCallHandler {
    private val nsd by lazy { context.getSystemService(NsdManager::class.java) }
    private val connectivity by lazy { context.getSystemService(ConnectivityManager::class.java) }
    private val main = Handler(Looper.getMainLooper())
    private val type = "_lumo-xfer._tcp"
    private val pattern = Regex("Lumo-[a-f0-9]{32}")
    private val operations = mutableMapOf<String, Operation>()

    private fun wifi(): Network {
        val network = requireNotNull(connectivity.activeNetwork)
        val caps = requireNotNull(connectivity.getNetworkCapabilities(network))
        require(caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN))
        return network
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id") ?: return result.error("id", null, null)
        try {
            when (call.method) {
                "wifi" -> {
                    val link = requireNotNull(connectivity.getLinkProperties(wifi()))
                    val address = link.linkAddresses.first {
                        it.address is Inet4Address && it.address.isSiteLocalAddress
                    }
                    result.success(mapOf("ip" to address.address.hostAddress, "prefix" to address.prefixLength))
                }
                "advertise", "find" -> {
                    require(id !in operations && operations.size < 2)
                    val network = wifi()
                    val op = Operation(id, network, result)
                    operations[id] = op
                    if (call.method == "advertise") {
                        op.advertise(requireNotNull(call.argument("name")), requireNotNull(call.argument("port")))
                    } else {
                        op.find(requireNotNull(call.argument<List<String>>("names")).toSet())
                    }
                }
                "close" -> {
                    operations[id]?.close()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            val op = operations[id]
            if (op != null && op.reply === result) op.close()
            else result.error("wifi_unavailable", null, null)
        }
    }

    fun stopAll() = operations.values.toList().forEach { it.close() }

    private inner class Operation(
        val id: String, val network: Network, var reply: MethodChannel.Result?
    ) {
        private var registration: NsdManager.RegistrationListener? = null
        private var discovery: NsdManager.DiscoveryListener? = null
        private var resolving = false
        private val timeout = Runnable { close() }

        private fun complete(value: Any) {
            if (operations[id] !== this) return
            reply?.success(value)
            reply = null
        }

        fun close() {
            if (operations[id] !== this) return
            operations.remove(id)
            main.removeCallbacks(timeout)
            reply?.error("discovery_ended", null, null)
            reply = null
            registration?.let { runCatching { nsd.unregisterService(it) } }
            discovery?.let { runCatching { nsd.stopServiceDiscovery(it) } }
        }

        fun advertise(name: String, port: Int) {
            require(pattern.matches(name) && port in 1024..65535)
            val info = NsdServiceInfo().apply {
                serviceName = name
                serviceType = type
                this.port = port
                if (Build.VERSION.SDK_INT >= 33) this.network = this@Operation.network
            }
            val listener = object : NsdManager.RegistrationListener {
                override fun onServiceRegistered(info: NsdServiceInfo) {
                    main.post {
                        if (operations[id] !== this@Operation) runCatching { nsd.unregisterService(this) }
                        else if (info.serviceName != name) close()
                        else complete(true)
                    }
                }
                override fun onRegistrationFailed(info: NsdServiceInfo, error: Int) { main.post { close() } }
                override fun onServiceUnregistered(info: NsdServiceInfo) {}
                override fun onUnregistrationFailed(info: NsdServiceInfo, error: Int) {}
            }
            registration = listener
            main.postDelayed(timeout, 65000)
            nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, listener)
        }

        @Suppress("DEPRECATION")
        fun find(names: Set<String>) {
            require(names.size in 1..3 && names.all { pattern.matches(it) })
            val listener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(serviceType: String) {}
                override fun onServiceFound(info: NsdServiceInfo) {
                    if (info.serviceName !in names) return
                    main.post {
                        if (operations[id] !== this@Operation || resolving) return@post
                        resolving = true
                        try {
                            nsd.resolveService(info, object : NsdManager.ResolveListener {
                                override fun onResolveFailed(s: NsdServiceInfo, error: Int) { main.post { close() } }
                                override fun onServiceResolved(s: NsdServiceInfo) {
                                    main.post {
                                        val ip = if (Build.VERSION.SDK_INT >= 34) {
                                            s.hostAddresses.firstOrNull { it is Inet4Address }
                                        } else s.host
                                        if (s.serviceName !in names || ip !is Inet4Address || !ip.isSiteLocalAddress ||
                                            connectivity.activeNetwork != network) {
                                            close()
                                        } else {
                                            complete(mapOf("ip" to ip.hostAddress, "port" to s.port))
                                            close()
                                        }
                                    }
                                }
                            })
                        } catch (_: Exception) { close() }
                    }
                }
                override fun onServiceLost(info: NsdServiceInfo) {}
                override fun onDiscoveryStopped(type: String) {}
                override fun onStartDiscoveryFailed(type: String, error: Int) { main.post { close() } }
                override fun onStopDiscoveryFailed(type: String, error: Int) { main.post { close() } }
            }
            discovery = listener
            main.postDelayed(timeout, 15000)
            if (Build.VERSION.SDK_INT >= 33) {
                nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, network, context.mainExecutor, listener)
            } else {
                nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, listener)
            }
        }
    }
}
