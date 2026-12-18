package dev.ensemble.ensemble_client

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log

/** Lightweight immutable representation of an audio output device. */
internal data class RouteDevice(
    val id: Int,
    val type: Int,
)

/** Abstraction over [AudioManager] so routing logic is unit-testable on the JVM. */
internal interface AudioRouteBackend {
    var mode: Int
    var isSpeakerphoneOn: Boolean
    var isBluetoothScoOn: Boolean
    fun startBluetoothSco()
    fun stopBluetoothSco()
    fun getCommunicationDevice(): RouteDevice?
    fun getAvailableCommunicationDevices(): List<RouteDevice>
    fun getOutputDevices(): List<RouteDevice>
    fun setCommunicationDevice(device: RouteDevice): Boolean
    fun clearCommunicationDevice()
    fun warn(message: String, error: Throwable? = null)
}

/**
 * Pure routing state machine shared by [AudioRouteManager] and JVM unit tests.
 *
 * - API 31+ (`sdkInt >= 31`): uses `availableCommunicationDevices`,
 *   `setCommunicationDevice`, and `clearCommunicationDevice`.
 * - API 26–30 (`sdkInt < 31`): uses `getOutputDevices`, `isSpeakerphoneOn`, and
 *   Bluetooth SCO APIs. Does NOT treat `TYPE_BLUETOOTH_A2DP` as a call-capable
 *   Bluetooth route so calls never silently fall back to the earpiece.
 */
internal class AudioRouteCore(
    private val backend: AudioRouteBackend,
    private val sdkInt: Int,
    private val onStateChanged: (Map<String, Any>) -> Unit = {},
) {
    private val lock = Any()

    private var inCallSession = false
    private var previousMode: Int = AudioManager.MODE_NORMAL
    private var previousSpeakerphoneOn: Boolean = false
    private var previousBluetoothScoOn: Boolean = false
    private var previousCommunicationDeviceId: Int? = null
    private var startedBluetoothSco: Boolean = false

    private var activeRoute: String = ROUTE_SPEAKER
    private var userSelectedRoute: String? = null
    private val knownHeadsetIds = mutableSetOf<Int>()
    private var lastEmittedState: Map<String, Any>? = null

    fun enterCall(): Map<String, Any> {
        val state: Map<String, Any>
        synchronized(lock) {
            if (!inCallSession) {
                savePreviousStateLocked()
                inCallSession = true
                userSelectedRoute = null
                lastEmittedState = null
                try {
                    backend.mode = AudioManager.MODE_IN_COMMUNICATION
                } catch (t: Throwable) {
                    backend.warn("Failed to enter MODE_IN_COMMUNICATION", t)
                }
                val devices = queryDevicesLocked()
                knownHeadsetIds.clear()
                for (d in devices) {
                    if (isHeadsetDevice(d)) {
                        knownHeadsetIds.add(d.id)
                    }
                }
                val defaultRoute = pickDefaultRoute(devices)
                applyRouteLocked(defaultRoute, devices)
            }
            state = buildStateMapLocked()
            lastEmittedState = state
        }
        return state
    }

    fun setRoute(requestedRoute: String): Map<String, Any> {
        val normalized = normalizeRoute(requestedRoute)
        val result: Map<String, Any>
        val stateToEmit: Map<String, Any>?
        synchronized(lock) {
            if (!inCallSession) {
                val snapshot = buildStateMapLocked()
                return snapshot + mapOf(
                    "routeApplied" to false,
                    "error" to "No active call audio session",
                )
            }
            val devices = queryDevicesLocked()
            val available = computeAvailableRoutes(devices)
            val resolved: String
            val errorReason: String?
            val applied: Boolean
            if (!available.contains(normalized)) {
                applied = false
                errorReason = "Requested route '$normalized' is not available"
                // Sync activeRoute from the actual hardware state.
                syncActiveRouteFromBackendLocked(devices, available)
                resolved = activeRoute
            } else {
                applied = applyRouteLocked(normalized, devices)
                if (applied) {
                    userSelectedRoute = normalized
                    errorReason = null
                    resolved = normalized
                } else {
                    errorReason = "Failed to switch audio route to '$normalized'"
                    syncActiveRouteFromBackendLocked(devices, available)
                    resolved = activeRoute
                }
            }
            val snapshot = buildStateMapLocked(devices)
            stateToEmit = if (applied && snapshot != lastEmittedState) {
                lastEmittedState = snapshot
                snapshot
            } else if (!applied && snapshot != lastEmittedState) {
                // Record actual state without emitting a misleading rejected route.
                lastEmittedState = snapshot
                null
            } else {
                null
            }
            result = buildMap {
                putAll(snapshot)
                put("activeRoute", snapshot["activeRoute"] ?: resolved)
                put("routeApplied", applied)
                if (errorReason != null) put("error", errorReason)
            }
        }
        if (stateToEmit != null) {
            onStateChanged(stateToEmit)
        }
        return result
    }

    fun getState(): Map<String, Any> {
        synchronized(lock) {
            return buildStateMapLocked()
        }
    }

    fun exitCall() {
        val stateToEmit: Map<String, Any>
        synchronized(lock) {
            if (!inCallSession) {
                knownHeadsetIds.clear()
                return
            }
            restorePreviousStateLocked()
            inCallSession = false
            userSelectedRoute = null
            knownHeadsetIds.clear()
            activeRoute = ROUTE_SPEAKER
            stateToEmit = buildStateMapLocked()
            lastEmittedState = stateToEmit
        }
        onStateChanged(stateToEmit)
    }

    fun onDevicesAdded(addedDevices: List<RouteDevice>) {
        val stateToEmit: Map<String, Any>?
        synchronized(lock) {
            if (!inCallSession) return

            val newHeadsets = addedDevices.filter {
                isHeadsetDevice(it) && knownHeadsetIds.add(it.id)
            }
            val devices = queryDevicesLocked()
            if (newHeadsets.isNotEmpty()) {
                val targetRoute = if (newHeadsets.any { isBluetoothDevice(it) }) {
                    ROUTE_BLUETOOTH
                } else {
                    ROUTE_HEADSET
                }
                if (computeAvailableRoutes(devices).contains(targetRoute)) {
                    if (applyRouteLocked(targetRoute, devices)) {
                        userSelectedRoute = null
                    }
                }
            }
            val state = buildStateMapLocked(devices)
            stateToEmit = if (state != lastEmittedState) {
                lastEmittedState = state
                state
            } else {
                null
            }
        }
        if (stateToEmit != null) {
            onStateChanged(stateToEmit)
        }
    }

    fun onDevicesRemoved(removedDevices: List<RouteDevice>) {
        val stateToEmit: Map<String, Any>?
        synchronized(lock) {
            if (!inCallSession) return

            var removedHeadset = false
            for (d in removedDevices) {
                if (knownHeadsetIds.remove(d.id) || isHeadsetDevice(d)) {
                    removedHeadset = true
                }
            }
            val devices = queryDevicesLocked()
            val available = computeAvailableRoutes(devices)
            if (!available.contains(activeRoute)) {
                if (userSelectedRoute == activeRoute) {
                    userSelectedRoute = null
                }
                applyRouteLocked(pickDefaultRoute(devices), devices)
            } else if (
                removedHeadset &&
                activeRoute == ROUTE_EARPIECE &&
                userSelectedRoute != ROUTE_EARPIECE
            ) {
                // Handles API 31+ teardown race where OnCommunicationDeviceChangedListener
                // reports earpiece before onAudioDevicesRemoved fires for the BT/wired headset.
                applyRouteLocked(pickDefaultRoute(devices), devices)
            }
            val state = buildStateMapLocked(devices)
            stateToEmit = if (state != lastEmittedState) {
                lastEmittedState = state
                state
            } else {
                null
            }
        }
        if (stateToEmit != null) {
            onStateChanged(stateToEmit)
        }
    }

    fun onCommunicationDeviceChanged(device: RouteDevice?) {
        val stateToEmit: Map<String, Any>?
        synchronized(lock) {
            if (!inCallSession) return
            val mapped = device?.let { routeForDevice(it) }
            if (mapped != null) {
                activeRoute = mapped
            }
            val state = buildStateMapLocked()
            stateToEmit = if (state != lastEmittedState) {
                lastEmittedState = state
                state
            } else {
                null
            }
        }
        if (stateToEmit != null) {
            onStateChanged(stateToEmit)
        }
    }

    private fun savePreviousStateLocked() {
        previousMode = try {
            backend.mode
        } catch (_: Throwable) {
            AudioManager.MODE_NORMAL
        }
        previousSpeakerphoneOn = try {
            backend.isSpeakerphoneOn
        } catch (_: Throwable) {
            false
        }
        previousBluetoothScoOn = try {
            backend.isBluetoothScoOn
        } catch (_: Throwable) {
            false
        }
        previousCommunicationDeviceId = if (sdkInt >= Build.VERSION_CODES.S) {
            try {
                backend.getCommunicationDevice()?.id
            } catch (_: Throwable) {
                null
            }
        } else {
            null
        }
        startedBluetoothSco = false
    }

    private fun restorePreviousStateLocked() {
        if (sdkInt >= Build.VERSION_CODES.S) {
            try {
                val prevId = previousCommunicationDeviceId
                val prevDevice = if (prevId != null) {
                    backend.getAvailableCommunicationDevices().firstOrNull { it.id == prevId }
                } else {
                    null
                }
                if (prevDevice != null) {
                    backend.setCommunicationDevice(prevDevice)
                } else {
                    backend.clearCommunicationDevice()
                }
            } catch (t: Throwable) {
                backend.warn("Failed to restore communication device", t)
            }
        } else {
            try {
                if (startedBluetoothSco) {
                    backend.stopBluetoothSco()
                    backend.isBluetoothScoOn = previousBluetoothScoOn
                    startedBluetoothSco = false
                }
            } catch (t: Throwable) {
                backend.warn("Failed to restore Bluetooth SCO", t)
            }
            try {
                backend.isSpeakerphoneOn = previousSpeakerphoneOn
            } catch (t: Throwable) {
                backend.warn("Failed to restore speakerphone state", t)
            }
        }

        try {
            backend.mode = previousMode
        } catch (t: Throwable) {
            backend.warn("Failed to restore audio mode", t)
        }
        previousCommunicationDeviceId = null
    }

    private fun queryDevicesLocked(): List<RouteDevice> {
        return try {
            if (sdkInt >= Build.VERSION_CODES.S) {
                backend.getAvailableCommunicationDevices()
            } else {
                backend.getOutputDevices()
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    private fun applyRouteLocked(route: String, devices: List<RouteDevice>): Boolean {
        val applied = if (sdkInt >= Build.VERSION_CODES.S) {
            applyRouteApi31Locked(route, devices)
        } else {
            applyRouteLegacyLocked(route, devices)
        }
        if (applied) {
            activeRoute = route
        }
        return applied
    }

    private fun applyRouteApi31Locked(route: String, devices: List<RouteDevice>): Boolean {
        val target = findDeviceForRoute(devices, route)
        if (target == null) {
            backend.warn("No communication device found for route=$route")
            return false
        }
        return try {
            val ok = backend.setCommunicationDevice(target)
            if (!ok) {
                backend.warn("setCommunicationDevice returned false for route=$route type=${target.type}")
            }
            ok
        } catch (t: Throwable) {
            backend.warn("Failed to set communication device for route=$route", t)
            false
        }
    }

    private fun applyRouteLegacyLocked(route: String, devices: List<RouteDevice>): Boolean {
        return try {
            when (route) {
                ROUTE_BLUETOOTH -> {
                    val hasSco = devices.any { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
                    val hasHearingAid = sdkInt >= Build.VERSION_CODES.P &&
                        devices.any { it.type == AudioDeviceInfo.TYPE_HEARING_AID }
                    if (!hasSco && !hasHearingAid) {
                        backend.warn("No call-capable Bluetooth device found for legacy route=$route")
                        return false
                    }
                    backend.isSpeakerphoneOn = false
                    if (hasSco && !startedBluetoothSco) {
                        backend.startBluetoothSco()
                        backend.isBluetoothScoOn = true
                        startedBluetoothSco = true
                    }
                    true
                }

                ROUTE_SPEAKER -> {
                    if (startedBluetoothSco) {
                        backend.stopBluetoothSco()
                        backend.isBluetoothScoOn = false
                        startedBluetoothSco = false
                    }
                    backend.isSpeakerphoneOn = true
                    true
                }

                ROUTE_HEADSET, ROUTE_EARPIECE -> {
                    if (startedBluetoothSco) {
                        backend.stopBluetoothSco()
                        backend.isBluetoothScoOn = false
                        startedBluetoothSco = false
                    }
                    backend.isSpeakerphoneOn = false
                    true
                }

                else -> false
            }
        } catch (t: Throwable) {
            backend.warn("Failed to apply legacy route=$route", t)
            false
        }
    }

    private fun syncActiveRouteFromBackendLocked(
        devices: List<RouteDevice>,
        available: List<String>,
    ) {
        val detected = detectCurrentRouteLocked(devices, available)
        if (available.isEmpty() || available.contains(detected)) {
            activeRoute = detected
        }
    }

    private fun buildStateMapLocked(
        devices: List<RouteDevice> = queryDevicesLocked(),
    ): Map<String, Any> {
        val available = computeAvailableRoutes(devices)
        val current = detectCurrentRouteLocked(devices, available)
        val headsetConnected =
            available.contains(ROUTE_BLUETOOTH) || available.contains(ROUTE_HEADSET)
        return mapOf(
            "supported" to true,
            "activeRoute" to current,
            "availableRoutes" to available,
            "speakerphoneOn" to (current == ROUTE_SPEAKER),
            "headsetConnected" to headsetConnected,
        )
    }

    private fun detectCurrentRouteLocked(
        devices: List<RouteDevice>,
        available: List<String>,
    ): String {
        if (sdkInt >= Build.VERSION_CODES.S) {
            val comm = try {
                backend.getCommunicationDevice()
            } catch (_: Throwable) {
                null
            }
            val mapped = comm?.let { routeForDevice(it) }
            if (mapped != null && (available.isEmpty() || available.contains(mapped))) {
                return mapped
            }
        }
        if (inCallSession && available.contains(activeRoute)) {
            return activeRoute
        }
        val speakerOn = try {
            backend.isSpeakerphoneOn
        } catch (_: Throwable) {
            false
        }
        if (speakerOn && available.contains(ROUTE_SPEAKER)) return ROUTE_SPEAKER
        return pickDefaultRoute(devices)
    }

    private fun pickDefaultRoute(devices: List<RouteDevice>): String {
        if (devices.any { isBluetoothDevice(it) }) return ROUTE_BLUETOOTH
        if (devices.any { isWiredHeadsetDevice(it) }) return ROUTE_HEADSET
        if (devices.any { isSpeakerDevice(it) }) return ROUTE_SPEAKER
        if (devices.any { isEarpieceDevice(it) }) return ROUTE_EARPIECE
        return ROUTE_SPEAKER
    }

    private fun computeAvailableRoutes(devices: List<RouteDevice>): List<String> {
        val routes = mutableListOf<String>()
        if (devices.any { isSpeakerDevice(it) }) routes.add(ROUTE_SPEAKER)
        if (devices.any { isEarpieceDevice(it) }) routes.add(ROUTE_EARPIECE)
        if (devices.any { isWiredHeadsetDevice(it) }) routes.add(ROUTE_HEADSET)
        if (devices.any { isBluetoothDevice(it) }) routes.add(ROUTE_BLUETOOTH)
        if (routes.isEmpty() && sdkInt < Build.VERSION_CODES.S) {
            routes.add(ROUTE_SPEAKER)
        }
        return routes
    }

    private fun findDeviceForRoute(
        devices: List<RouteDevice>,
        route: String,
    ): RouteDevice? {
        return when (route) {
            ROUTE_SPEAKER -> devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE }

            ROUTE_EARPIECE -> devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE }

            ROUTE_HEADSET -> devices.firstOrNull { isWiredHeadsetDevice(it) }

            ROUTE_BLUETOOTH -> {
                devices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                        (sdkInt >= Build.VERSION_CODES.S &&
                            it.type == AudioDeviceInfo.TYPE_BLE_HEADSET) ||
                        (sdkInt >= Build.VERSION_CODES.P &&
                            it.type == AudioDeviceInfo.TYPE_HEARING_AID)
                }
            }

            else -> null
        }
    }

    private fun routeForDevice(device: RouteDevice): String? {
        return when {
            isBluetoothDevice(device) -> ROUTE_BLUETOOTH
            isWiredHeadsetDevice(device) -> ROUTE_HEADSET
            isSpeakerDevice(device) -> ROUTE_SPEAKER
            isEarpieceDevice(device) -> ROUTE_EARPIECE
            else -> null
        }
    }

    private fun isHeadsetDevice(device: RouteDevice): Boolean =
        isBluetoothDevice(device) || isWiredHeadsetDevice(device)

    private fun isSpeakerDevice(device: RouteDevice): Boolean =
        device.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER ||
            device.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE

    private fun isEarpieceDevice(device: RouteDevice): Boolean =
        device.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE

    private fun isWiredHeadsetDevice(device: RouteDevice): Boolean =
        device.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
            device.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
            device.type == AudioDeviceInfo.TYPE_USB_HEADSET ||
            (sdkInt >= Build.VERSION_CODES.S &&
                device.type == AudioDeviceInfo.TYPE_USB_DEVICE)

    private fun isBluetoothDevice(device: RouteDevice): Boolean =
        device.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
            (sdkInt >= Build.VERSION_CODES.S &&
                device.type == AudioDeviceInfo.TYPE_BLE_HEADSET) ||
            (sdkInt >= Build.VERSION_CODES.P &&
                device.type == AudioDeviceInfo.TYPE_HEARING_AID)

    private fun normalizeRoute(raw: String): String {
        return when (raw.lowercase()) {
            ROUTE_SPEAKER -> ROUTE_SPEAKER
            ROUTE_EARPIECE -> ROUTE_EARPIECE
            ROUTE_BLUETOOTH -> ROUTE_BLUETOOTH
            ROUTE_HEADSET -> ROUTE_HEADSET
            else -> ROUTE_SPEAKER
        }
    }

    companion object {
        const val ROUTE_SPEAKER = "speaker"
        const val ROUTE_EARPIECE = "earpiece"
        const val ROUTE_HEADSET = "headset"
        const val ROUTE_BLUETOOTH = "bluetooth"
    }
}

/**
 * Manages live voice call audio routing across Android API 26+.
 */
class AudioRouteManager(
    context: Context,
    private val onStateChanged: (Map<String, Any>) -> Unit = {},
) {
    private val appContext = context.applicationContext
    private val audioManager: AudioManager? =
        appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val listenerLock = Any()

    private val core: AudioRouteCore? = audioManager?.let { am ->
        AudioRouteCore(
            backend = AndroidAudioRouteBackend(am),
            sdkInt = Build.VERSION.SDK_INT,
            onStateChanged = ::emitState,
        )
    }

    private var deviceCallback: AudioDeviceCallback? = null
    private var commDeviceListener: Any? = null // AudioManager.OnCommunicationDeviceChangedListener on API 31+

    fun enterCall(): Map<String, Any> {
        val am = audioManager ?: return unavailableState()
        val routeCore = core ?: return unavailableState()
        val state = routeCore.enterCall()
        synchronized(listenerLock) {
            registerListenersLocked(am)
        }
        return state
    }

    fun setRoute(requestedRoute: String): Map<String, Any> {
        return core?.setRoute(requestedRoute) ?: unavailableState()
    }

    fun getState(): Map<String, Any> {
        return core?.getState() ?: unavailableState()
    }

    fun exitCall() {
        val am = audioManager
        if (am != null) {
            synchronized(listenerLock) {
                unregisterListenersLocked(am)
            }
        }
        core?.exitCall()
    }

    private fun registerListenersLocked(am: AudioManager) {
        if (deviceCallback == null) {
            val cb = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
                    core?.onDevicesAdded(addedDevices.map { RouteDevice(it.id, it.type) })
                }

                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
                    core?.onDevicesRemoved(removedDevices.map { RouteDevice(it.id, it.type) })
                }
            }
            deviceCallback = cb
            try {
                am.registerAudioDeviceCallback(cb, mainHandler)
            } catch (t: Throwable) {
                Log.w(TAG, "Failed to register AudioDeviceCallback", t)
                deviceCallback = null
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && commDeviceListener == null) {
            val listener = AudioManager.OnCommunicationDeviceChangedListener { device ->
                core?.onCommunicationDeviceChanged(device?.let { RouteDevice(it.id, it.type) })
            }
            commDeviceListener = listener
            try {
                am.addOnCommunicationDeviceChangedListener(
                    { r -> mainHandler.post(r) },
                    listener,
                )
            } catch (t: Throwable) {
                Log.w(TAG, "Failed to register OnCommunicationDeviceChangedListener", t)
                commDeviceListener = null
            }
        }
    }

    private fun unregisterListenersLocked(am: AudioManager) {
        val cb = deviceCallback
        deviceCallback = null
        if (cb != null) {
            try {
                am.unregisterAudioDeviceCallback(cb)
            } catch (_: Throwable) {}
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val listener = commDeviceListener as? AudioManager.OnCommunicationDeviceChangedListener
            commDeviceListener = null
            if (listener != null) {
                try {
                    am.removeOnCommunicationDeviceChangedListener(listener)
                } catch (_: Throwable) {}
            }
        }
    }

    private fun emitState(state: Map<String, Any>) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            onStateChanged(state)
        } else {
            mainHandler.post { onStateChanged(state) }
        }
    }

    private fun unavailableState(): Map<String, Any> = mapOf(
        "supported" to false,
        "activeRoute" to ROUTE_SPEAKER,
        "availableRoutes" to listOf(ROUTE_SPEAKER),
        "speakerphoneOn" to true,
        "headsetConnected" to false,
    )

    companion object {
        private const val TAG = "EnsembleAudioRoute"
        const val ROUTE_SPEAKER = AudioRouteCore.ROUTE_SPEAKER
        const val ROUTE_EARPIECE = AudioRouteCore.ROUTE_EARPIECE
        const val ROUTE_HEADSET = AudioRouteCore.ROUTE_HEADSET
        const val ROUTE_BLUETOOTH = AudioRouteCore.ROUTE_BLUETOOTH
    }
}

private class AndroidAudioRouteBackend(
    private val am: AudioManager,
) : AudioRouteBackend {
    override var mode: Int
        get() = am.mode
        set(value) {
            am.mode = value
        }

    @Suppress("DEPRECATION")
    override var isSpeakerphoneOn: Boolean
        get() = am.isSpeakerphoneOn
        set(value) {
            am.isSpeakerphoneOn = value
        }

    @Suppress("DEPRECATION")
    override var isBluetoothScoOn: Boolean
        get() = am.isBluetoothScoOn
        set(value) {
            am.isBluetoothScoOn = value
        }

    @Suppress("DEPRECATION")
    override fun startBluetoothSco() {
        am.startBluetoothSco()
    }

    @Suppress("DEPRECATION")
    override fun stopBluetoothSco() {
        am.stopBluetoothSco()
    }

    override fun getCommunicationDevice(): RouteDevice? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        return am.communicationDevice?.let { RouteDevice(it.id, it.type) }
    }

    override fun getAvailableCommunicationDevices(): List<RouteDevice> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return emptyList()
        return am.availableCommunicationDevices.map { RouteDevice(it.id, it.type) }
    }

    override fun getOutputDevices(): List<RouteDevice> {
        return am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { RouteDevice(it.id, it.type) }
    }

    override fun setCommunicationDevice(device: RouteDevice): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return false
        val real = am.availableCommunicationDevices.firstOrNull { it.id == device.id }
            ?: return false
        return am.setCommunicationDevice(real)
    }

    override fun clearCommunicationDevice() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        am.clearCommunicationDevice()
    }

    override fun warn(message: String, error: Throwable?) {
        if (error != null) {
            Log.w("EnsembleAudioRoute", message, error)
        } else {
            Log.w("EnsembleAudioRoute", message)
        }
    }
}
