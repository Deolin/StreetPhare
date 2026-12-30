// ============================================================================
// WifiDirectPlugin.kt — StreetPhare v3.3
// ============================================================================
//
// Plugin natif « Wi-Fi Direct » (WifiP2pManager) — vrai maillage P2P
// **sans point d'accès** (l'ancien transport « Wi-Fi » n'était qu'un
// multicast UDP sur un LAN existant).
//
// Rôles :
//   1. Découverte des pairs : discoverPeers() / requestPeers().
//   2. Formation du groupe : connect(deviceAddress) → Android négocie le rôle
//      (group owner ou client).
//   3. Exposition de l'état au Dart : rôle, IP du group owner
//      (192.168.49.1 en général), IP locale de l'interface `p2p*`, adresse
//      du périphérique local (pour la règle de « dial » déterministe).
//
// Le transport de données (sockets TCP) est géré côté Dart
// (`lib/network/transports/wifi_p2p_transport.dart`) : le group owner écoute
// sur le port 42424, les clients s'y connectent en étoile.
//
// Canaux :
//   - MethodChannel "streetphare/wifi_direct"        (Dart → natif)
//   - EventChannel  "streetphare/wifi_direct_events" (natif → Dart)
//
// Permissions (demandées côté Dart via permission_handler) :
//   - Android 13+ (API 33) : NEARBY_WIFI_DEVICES
//   - Android ≤ 12         : ACCESS_FINE_LOCATION
//
// Toutes les API WifiP2pManager peuvent lever SecurityException quand la
// permission runtime a été révoquée : chaque appel est protégé et renvoie
// une erreur exploitable au Dart au lieu de faire crasher le process.
// ============================================================================
package com.example.flutter_streetphare

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.wifi.WpsInfo
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pDevice
import android.net.wifi.p2p.WifiP2pManager
import android.net.wifi.p2p.nsd.WifiP2pDnsSdServiceInfo
import android.net.wifi.p2p.nsd.WifiP2pDnsSdServiceRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.Collections

/**
 * Plugin Flutter exposant le Wi-Fi Direct Android (`WifiP2pManager`).
 *
 * @param context contexte applicatif (aucune Activity requise).
 */
class WifiDirectPlugin(private val context: Context) :
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    companion object {
        private const val TAG = "StreetPhare.WifiP2p"

        const val METHOD_CHANNEL = "streetphare/wifi_direct"
        const val EVENT_CHANNEL = "streetphare/wifi_direct_events"

        /// Intervalle entre deux campagnes de découverte (ré-armement).
        private const val DISCOVERY_INTERVAL_MS = 8_000L

        /// `WifiP2pManager.BUSY` : découverte déjà en cours.
        private const val FAILURE_BUSY = 2

        /// Service DNS-SD annoncé/écouté : **signature applicative** StreetPhare.
        /// La découverte Wi-Fi Direct remonte tous les appareils à proximité
        /// (TV, imprimantes…) : seul un appareil qui annonce ce service est un
        /// téléphone StreetPhare, et donc un pair à appairer.
        private const val SERVICE_INSTANCE = "streetphare"
        private const val SERVICE_TYPE = "_streetphare._tcp"
    }

    // ── État ─────────────────────────────────────────────────────────────────

    private val manager: WifiP2pManager? =
        context.getSystemService(Context.WIFI_P2P_SERVICE) as? WifiP2pManager

    private val channel: WifiP2pManager.Channel? =
        manager?.initialize(context, Looper.getMainLooper()) { }

    private val mainHandler = Handler(Looper.getMainLooper())

    private var eventSink: EventChannel.EventSink? = null
    private var receiverRegistered = false
    private var discoveryLoopActive = false

    private var wifiP2pEnabled = false
    private var groupFormed = false
    private var isGroupOwner = false
    private var groupOwnerAddress: String? = null
    private var thisDeviceAddress: String? = null
    private var thisDeviceName: String? = null
    private var clientCount = 0

    /// Adresses des pairs ayant répondu au service DNS-SD StreetPhare.
    private val streetPharePeers: MutableSet<String> =
        Collections.synchronizedSet(mutableSetOf())
    private var serviceDiscoveryReady = false
    private var dnsSdRequest: WifiP2pDnsSdServiceRequest? = null

    // ── Cycle de vie ─────────────────────────────────────────────────────────

    /** Libère le récepteur et la boucle de découverte (appelé par onDestroy). */
    fun dispose() {
        discoveryLoopActive = false
        mainHandler.removeCallbacksAndMessages(null)
        teardownServiceDiscovery()
        unregisterReceiver()
        eventSink = null
    }

    // ── EventChannel ─────────────────────────────────────────────────────────

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        if (!isSupported()) {
            emit(mapOf("type" to "state", "supported" to false))
            return
        }
        registerReceiver()
        requestDeviceInfo()
        refreshConnectionInfo()
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
        discoveryLoopActive = false
        mainHandler.removeCallbacksAndMessages(null)
        teardownServiceDiscovery()
        unregisterReceiver()
    }

    // ── MethodChannel ────────────────────────────────────────────────────────

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(isSupported())

            "startDiscovery" -> {
                if (!isSupported()) {
                    result.success(false)
                    return
                }
                registerReceiver()
                setupServiceDiscovery()
                discoveryLoopActive = true
                mainHandler.removeCallbacks(discoveryRunnable)
                discoveryRunnable.run()
                result.success(true)
            }

            "stopDiscovery" -> {
                discoveryLoopActive = false
                mainHandler.removeCallbacks(discoveryRunnable)
                result.success(true)
            }

            "connect" -> {
                val address = call.argument<String>("deviceAddress")
                if (address.isNullOrEmpty()) {
                    result.success(false)
                    return
                }
                connectToDevice(address, result)
            }

            "disconnect" -> disconnectGroup(result)

            "getState" -> result.success(stateSnapshot())

            else -> result.notImplemented()
        }
    }

    // ── Vérifications ────────────────────────────────────────────────────────

    private fun isSupported(): Boolean {
        if (manager == null) return false
        return try {
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT)
        } catch (e: Exception) {
            Log.w(TAG, "Vérification FEATURE_WIFI_DIRECT impossible : ${e.message}")
            false
        }
    }


    // ── Découverte ───────────────────────────────────────────────────────────

    /**
     * Une campagne de découverte, ré-armée toutes les
     * [DISCOVERY_INTERVAL_MS] tant que [discoveryLoopActive] est vrai.
     * `onSuccess` déclenche `requestPeers()` : la liste des pairs est ensuite
     * poussée vers Dart (événement `peers`).
     */
    private val discoveryRunnable = object : Runnable {
        override fun run() {
            if (!discoveryLoopActive) return
            val m = manager
            val c = channel
            if (m == null || c == null) return

            // 1) Toujours rafraîchir la liste de pairs connue d'Android : un
            //    `discoverPeers` renvoie BUSY tant qu'une campagne est en
            //    cours, donc sans ce `requestPeers()` préalable la liste ne
            //    serait jamais poussée vers Dart.
            requestPeers()

            // 2) Puis (re)lancer une campagne de découverte.
            try {
                @Suppress("DEPRECATION")
                m.discoverPeers(c, object : WifiP2pManager.ActionListener {
                    override fun onSuccess() {
                        requestPeers()
                    }

                    override fun onFailure(reason: Int) {
                        Log.i(TAG, "discoverPeers: pas de nouvelle campagne (reason=$reason)")
                        if (reason == FAILURE_BUSY) requestPeers()
                    }
                })
            } catch (e: SecurityException) {
                emitError("PERMISSION_DENIED", e.message)
            } catch (e: Exception) {
                Log.w(TAG, "discoverPeers: ${e.message}")
            }

            // 3) Recherche du service DNS-SD StreetPhare chez les pairs connus.
            try {
                m.discoverServices(c, object : WifiP2pManager.ActionListener {
                    override fun onSuccess() {}

                    override fun onFailure(reason: Int) {
                        if (reason != FAILURE_BUSY) {
                            Log.i(TAG, "discoverServices: reason=$reason")
                        }
                    }
                })
            } catch (e: Exception) {
                Log.w(TAG, "discoverServices: ${e.message}")
            }

            mainHandler.postDelayed(this, DISCOVERY_INTERVAL_MS)
        }
    }

    private fun requestPeers() {
        val m = manager ?: return
        val c = channel ?: return
        try {
            @Suppress("DEPRECATION")
            m.requestPeers(c) { deviceList ->
                val peers = deviceList.deviceList
                    .map { device ->
                        mapOf(
                            "name" to (device.deviceName ?: ""),
                            "address" to (device.deviceAddress ?: ""),
                            "status" to device.status,
                            "deviceType" to (device.primaryDeviceType ?: ""),
                            "streetphare" to streetPharePeers.contains(device.deviceAddress),
                        )
                    }
                    .filter { (it["address"] as String).isNotEmpty() }
                Log.i(
                    TAG,
                    "requestPeers → ${peers.size} pair(s) : " +
                        peers.joinToString(", ") {
                            "${it["name"]}@${it["address"]}(st=${it["status"]}," +
                                "type=${it["deviceType"]},sp=${it["streetphare"]})"
                        }
                )
                emit(mapOf("type" to "peers", "peers" to peers))
            }
        } catch (e: SecurityException) {
            emitError("PERMISSION_DENIED", e.message)
        } catch (e: Exception) {
            Log.w(TAG, "requestPeers: ${e.message}")
        }
    }

    // ── Service DNS-SD StreetPhare (signature applicative) ───────────────────

    /**
     * Annonce le service Bonjour `_streetphare._tcp` et écoute celui des
     * autres appareils. `onDnsSdServiceAvailable` donne l'adresse du pair :
     * c'est la seule identification fiable d'un téléphone StreetPhare (le nom
     * Wi-Fi Direct d'un appareil est celui du constructeur, non modifiable
     * sans permission système).
     */
    private fun setupServiceDiscovery() {
        if (serviceDiscoveryReady) return
        val m = manager ?: return
        val c = channel ?: return
        try {
            m.setDnsSdResponseListeners(
                c,
                WifiP2pManager.DnsSdServiceResponseListener { instanceName, _, srcDevice ->
                    val address = srcDevice?.deviceAddress
                    if (!address.isNullOrEmpty()) {
                        streetPharePeers.add(address)
                        Log.i(
                            TAG,
                            "service StreetPhare découvert : $instanceName sur $address"
                        )
                        requestPeers()
                    }
                },
                WifiP2pManager.DnsSdTxtRecordListener { _, _, _ -> }
            )

            val txt = mapOf("app" to "streetphare")
            val local = WifiP2pDnsSdServiceInfo.newInstance(SERVICE_INSTANCE, SERVICE_TYPE, txt)
            @Suppress("DEPRECATION")
            m.addLocalService(c, local, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    Log.i(TAG, "addLocalService($SERVICE_TYPE) : OK")
                }

                override fun onFailure(reason: Int) {
                    Log.w(TAG, "addLocalService($SERVICE_TYPE) : échec reason=$reason")
                }
            })

            val request = WifiP2pDnsSdServiceRequest.newInstance(SERVICE_INSTANCE, SERVICE_TYPE)
            dnsSdRequest = request
            @Suppress("DEPRECATION")
            m.addServiceRequest(c, request, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    Log.i(TAG, "addServiceRequest($SERVICE_TYPE) : OK")
                }

                override fun onFailure(reason: Int) {
                    Log.w(TAG, "addServiceRequest($SERVICE_TYPE) : échec reason=$reason")
                }
            })
            serviceDiscoveryReady = true
        } catch (e: SecurityException) {
            emitError("PERMISSION_DENIED", e.message)
        } catch (e: Exception) {
            Log.w(TAG, "setupServiceDiscovery: ${e.message}")
        }
    }

    private fun teardownServiceDiscovery() {
        if (!serviceDiscoveryReady) return
        serviceDiscoveryReady = false
        val m = manager ?: return
        val c = channel ?: return
        try {
            val request = dnsSdRequest
            dnsSdRequest = null
            if (request != null) {
                @Suppress("DEPRECATION")
                m.removeServiceRequest(c, request, null)
            }
            @Suppress("DEPRECATION")
            m.clearServiceRequests(c, null)
            @Suppress("DEPRECATION")
            m.clearLocalServices(c, null)
            streetPharePeers.clear()
        } catch (e: Exception) {
            Log.w(TAG, "teardownServiceDiscovery: ${e.message}")
        }
    }

    // ── Formation du groupe ──────────────────────────────────────────────────

    /**
     * Demande la formation d'un groupe Wi-Fi Direct avec [address].
     * Android choisit le rôle (group owner ou client) : `groupOwnerIntent`
     * est volontairement neutre (7) pour laisser le négociateur P2P décider.
     */
    private fun connectToDevice(address: String, result: MethodChannel.Result) {
        val m = manager
        val c = channel
        if (m == null || c == null) {
            result.success(false)
            return
        }
        try {
            val config = WifiP2pConfig().apply {
                deviceAddress = address
                groupOwnerIntent = 7
                @Suppress("DEPRECATION")
                wps.setup = WpsInfo.PBC
            }
            @Suppress("DEPRECATION")
            m.connect(c, config, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    Log.i(TAG, "connect($address) : négociation lancée")
                    result.success(true)
                }

                override fun onFailure(reason: Int) {
                    Log.w(TAG, "connect($address) : échec reason=$reason")
                    emitError("CONNECT_FAILED", "reason=$reason")
                    result.success(false)
                }
            })
        } catch (e: SecurityException) {
            emitError("PERMISSION_DENIED", e.message)
            result.success(false)
        } catch (e: Exception) {
            Log.w(TAG, "connect($address): ${e.message}")
            result.success(false)
        }
    }


    /** Ferme le groupe Wi-Fi Direct courant (dissocie tous les clients). */
    private fun disconnectGroup(result: MethodChannel.Result) {
        val m = manager
        val c = channel
        if (m == null || c == null) {
            result.success(false)
            return
        }
        try {
            @Suppress("DEPRECATION")
            m.removeGroup(c, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    groupFormed = false
                    isGroupOwner = false
                    groupOwnerAddress = null
                    clientCount = 0
                    emitState()
                    result.success(true)
                }

                override fun onFailure(reason: Int) {
                    Log.w(TAG, "removeGroup: échec reason=$reason")
                    result.success(false)
                }
            })
        } catch (e: SecurityException) {
            emitError("PERMISSION_DENIED", e.message)
            result.success(false)
        } catch (e: Exception) {
            Log.w(TAG, "removeGroup: ${e.message}")
            result.success(false)
        }
    }

    // ── Recette de l'état ────────────────────────────────────────────────────

    private fun requestDeviceInfo() {
        val m = manager ?: return
        val c = channel ?: return
        try {
            @Suppress("DEPRECATION")
            m.requestDeviceInfo(c) { device: WifiP2pDevice? ->
                thisDeviceAddress = device?.deviceAddress
                thisDeviceName = device?.deviceName
                emitState()
            }
        } catch (e: SecurityException) {
            emitError("PERMISSION_DENIED", e.message)
        } catch (e: Exception) {
            Log.w(TAG, "requestDeviceInfo: ${e.message}")
        }
    }

    private fun refreshConnectionInfo() {
        val m = manager ?: return
        val c = channel ?: return
        try {
            @Suppress("DEPRECATION")
            m.requestConnectionInfo(c) { info ->
                groupFormed = info.groupFormed
                isGroupOwner = info.isGroupOwner
                groupOwnerAddress = info.groupOwnerAddress?.hostAddress
                refreshGroupInfo()
            }
        } catch (e: SecurityException) {
            emitError("PERMISSION_DENIED", e.message)
        } catch (e: Exception) {
            Log.w(TAG, "requestConnectionInfo: ${e.message}")
        }
    }

    private fun refreshGroupInfo() {
        val m = manager ?: return
        val c = channel ?: return
        try {
            @Suppress("DEPRECATION")
            m.requestGroupInfo(c) { group ->
                clientCount = group?.clientList?.size ?: 0
                emitState()
            }
        } catch (e: SecurityException) {
            emitError("PERMISSION_DENIED", e.message)
        } catch (e: Exception) {
            // Groupe pas encore prêt : on émet tout de même l'état connu.
            emitState()
        }
    }


    /** Instantané de l'état courant (méthode `getState` + événements). */
    private fun stateSnapshot(): Map<String, Any?> = mapOf(
        "type" to "state",
        "supported" to isSupported(),
        "enabled" to wifiP2pEnabled,
        "groupFormed" to groupFormed,
        "isGroupOwner" to isGroupOwner,
        "groupOwnerAddress" to groupOwnerAddress,
        "localAddress" to findP2pLocalAddress(),
        "thisDeviceAddress" to thisDeviceAddress,
        "thisDeviceName" to thisDeviceName,
        "clientCount" to clientCount,
    )

    private fun emitState() {
        emit(stateSnapshot())
    }

    private fun emitError(code: String, message: String?) {
        emit(mapOf("type" to "error", "code" to code, "message" to message))
    }

    /**
     * `EventSink.success()` doit être appelé sur le thread principal : les
     * callbacks WifiP2pManager et certains broadcasts arrivent sur d'autres
     * threads selon les ROMs.
     */
    private fun emit(payload: Map<String, Any?>) {
        mainHandler.post { eventSink?.success(payload) }
    }

    /**
     * IP locale (IPv4) de l'interface Wi-Fi Direct (`p2p0`, `p2p-wlan0-0`…).
     * Permet au Dart de lier les sockets TCP à l'interface P2P pour que le
     * trafic ne parte pas par les données mobiles.
     */
    private fun findP2pLocalAddress(): String? {
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return null
            for (iface in interfaces) {
                val name = iface.name ?: continue
                if (!name.startsWith("p2p")) continue
                if (!iface.isUp) continue
                for (address in iface.inetAddresses) {
                    if (address is Inet4Address && !address.isLoopbackAddress) {
                        return address.hostAddress
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "findP2pLocalAddress: ${e.message}")
        }
        return null
    }

    // ── BroadcastReceiver système Wi-Fi Direct ───────────────────────────────

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            when (intent?.action) {
                WifiP2pManager.WIFI_P2P_STATE_CHANGED_ACTION -> {
                    val state = intent.getIntExtra(WifiP2pManager.EXTRA_WIFI_STATE, -1)
                    wifiP2pEnabled = state == WifiP2pManager.WIFI_P2P_STATE_ENABLED
                    if (!wifiP2pEnabled) {
                        groupFormed = false
                        isGroupOwner = false
                        groupOwnerAddress = null
                        clientCount = 0
                    }
                    emitState()
                }

                WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION -> requestPeers()

                WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION ->
                    refreshConnectionInfo()

                WifiP2pManager.WIFI_P2P_THIS_DEVICE_CHANGED_ACTION -> {
                    @Suppress("DEPRECATION")
                    val device: WifiP2pDevice? =
                        intent.getParcelableExtra(WifiP2pManager.EXTRA_WIFI_P2P_DEVICE)
                    thisDeviceAddress = device?.deviceAddress
                    thisDeviceName = device?.deviceName
                    emitState()
                }
            }
        }
    }

    private fun registerReceiver() {
        if (receiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(WifiP2pManager.WIFI_P2P_STATE_CHANGED_ACTION)
            addAction(WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION)
            addAction(WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION)
            addAction(WifiP2pManager.WIFI_P2P_THIS_DEVICE_CHANGED_ACTION)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(receiver, filter)
            }
            receiverRegistered = true
        } catch (e: Exception) {
            Log.w(TAG, "registerReceiver: ${e.message}")
        }
    }

    private fun unregisterReceiver() {
        if (!receiverRegistered) return
        try {
            context.unregisterReceiver(receiver)
        } catch (e: Exception) {
            Log.w(TAG, "unregisterReceiver: ${e.message}")
        }
        receiverRegistered = false
    }
}

