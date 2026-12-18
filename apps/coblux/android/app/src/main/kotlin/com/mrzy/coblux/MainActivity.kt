package com.mrzy.coblux

import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address

class MainActivity : FlutterActivity() {
    private var discoveryChannel: MethodChannel? = null
    private var scan: MeshScan? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        discoveryChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "coblux/mesh-discovery")
        discoveryChannel?.setMethodCallHandler { call, result ->
            if (call.method != "discover") {
                result.notImplemented()
            } else if (scan != null) {
                result.error("busy", "Discovery already running", null)
            } else {
                val browser = MeshScan(result)
                scan = browser
                browser.start()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        discoveryChannel?.setMethodCallHandler(null)
        discoveryChannel = null
        scan?.finish()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Suppress("DEPRECATION")
    private inner class MeshScan(private val result: MethodChannel.Result) : NsdManager.DiscoveryListener {
        private val manager: NsdManager by lazy { requireNotNull(getSystemService(NsdManager::class.java)) }
        private val mainHandler = Handler(Looper.getMainLooper())
        private val discovered = linkedMapOf<String, Map<String, Any>>()
        private val seen = mutableSetOf<String>()
        private val pending = ArrayDeque<NsdServiceInfo>()
        private val callbacks = mutableMapOf<String, NsdManager.ServiceInfoCallback>()
        private var resolving = false
        private var done = false
        private val stop = Runnable { finish() }

        fun start() {
            try {
                manager.discoverServices("_coblux-mesh._tcp.", NsdManager.PROTOCOL_DNS_SD, this)
                mainHandler.postDelayed(stop, 3500)
            } catch (_: RuntimeException) {
                finish("discovery_failed")
            }
        }

        fun finish(error: String? = null) {
            if (done) return
            done = true
            mainHandler.removeCallbacks(stop)
            runCatching { manager.stopServiceDiscovery(this) }
            if (Build.VERSION.SDK_INT >= 34) {
                callbacks.values.forEach { callback -> runCatching { manager.unregisterServiceInfoCallback(callback) } }
            }
            scan = null
            if (error != null) result.error(error, "Mesh discovery unavailable", null)
            else result.success(discovered.values.toList())
        }

        private fun record(service: NsdServiceInfo, address: Inet4Address?) {
            if (done || address == null || service.port < 1) return
            val id = service.attributes["id"]?.toString(Charsets.UTF_8) ?: return
            val group = service.attributes["group"]?.toString(Charsets.UTF_8)?.toIntOrNull() ?: return
            discovered[service.serviceName] = mapOf(
                "name" to service.serviceName,
                "id" to id,
                "group" to group,
                "address" to (address.hostAddress ?: return),
                "port" to service.port,
            )
        }

        override fun onServiceFound(service: NsdServiceInfo) {
            mainHandler.post {
                if (done || seen.size >= 16 || !seen.add(service.serviceName)) return@post
                if (Build.VERSION.SDK_INT >= 34) {
                    val callback = object : NsdManager.ServiceInfoCallback {
                        override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                            callbacks.remove(service.serviceName)
                            if (!done) {
                                pending.addLast(service)
                                resolveNext()
                            }
                        }
                        override fun onServiceUpdated(info: NsdServiceInfo) {
                            record(info, info.hostAddresses.filterIsInstance<Inet4Address>().firstOrNull())
                        }
                        override fun onServiceLost() { discovered.remove(service.serviceName) }
                        override fun onServiceInfoCallbackUnregistered() = Unit
                    }
                    try {
                        manager.registerServiceInfoCallback(service, mainExecutor, callback)
                        callbacks[service.serviceName] = callback
                    } catch (_: RuntimeException) {
                        pending.addLast(service)
                        resolveNext()
                    }
                } else {
                    pending.addLast(service)
                    resolveNext()
                }
            }
        }

        private fun resolveNext() {
            if (resolving || done) return
            val service = pending.removeFirstOrNull() ?: return
            resolving = true
            try {
                manager.resolveService(service, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                        mainHandler.post { resolving = false; resolveNext() }
                    }
                    override fun onServiceResolved(info: NsdServiceInfo) {
                        mainHandler.post {
                            val address = if (Build.VERSION.SDK_INT >= 34) {
                                info.hostAddresses.filterIsInstance<Inet4Address>().firstOrNull()
                            } else {
                                info.host as? Inet4Address
                            }
                            record(info, address)
                            resolving = false
                            resolveNext()
                        }
                    }
                })
            } catch (_: RuntimeException) {
                resolving = false
                resolveNext()
            }
        }

        override fun onServiceLost(service: NsdServiceInfo) {
            mainHandler.post { discovered.remove(service.serviceName) }
        }
        override fun onStartDiscoveryFailed(type: String, errorCode: Int) {
            mainHandler.post { finish("discovery_failed") }
        }
        override fun onDiscoveryStarted(type: String) = Unit
        override fun onDiscoveryStopped(type: String) = Unit
        override fun onStopDiscoveryFailed(type: String, errorCode: Int) = Unit
    }
}
