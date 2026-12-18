package dev.ensemble.ensemble_client

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log

/**
 * Manages live voice call audio routing across Android API 26+.
 *
 * - API 31+ (Android 12+): uses [AudioManager.setCommunicationDevice] /
 *   [AudioManager.clearCommunicationDevice] and [AudioManager.availableCommunicationDevices].
 * - API 26-30: falls back to deprecated `isSpeakerphoneOn` and Bluetooth SCO APIs.
 *
 * Saves the previous audio mode and route once when a call starts, defaults to
 * loudspeaker unless a Bluetooth or wired/USB headset is connected, tracks hot-plug
 * changes via [AudioDeviceCallback], and restores the prior state on call end.
 */
class AudioRouteManager(
    context: Context,
    private val onStateChanged: (Map<String, Any>) -> Unit = {},
) {
    private val appContext = context.applicationContext
    private val audioManager: AudioManager? =
        appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val lock = Any()

    private var inCallSession = false
    private var previousMode: Int = AudioManager.MODE_NORMAL
    private var previousSpeakerphoneOn: Boolean = false
    private var previousBluetoothScoOn: Boolean = false
    private var previousCommunicationDeviceId: Int? = null
    private var startedBluetoothSco: Boolean = false

    private var activeRoute: String = ROUTE_SPEAKER
    private val knownHeadsetIds = mutableSetOf<Int>()
    private var lastEmittedState: Map<String, Any>? = null

    private var deviceCallback: AudioDeviceCallback? = null
    private var commDeviceListener: Any? = null // AudioManager.OnCommunicationDeviceChangedListener on API 31+

    /**
     * Enters `MODE_IN_COMMUNICATION`, saves prior audio state (idempotent if
     * already inside a call session), selects the default route (headset if
     * connected, otherwise loudspeaker), and registers device listeners.
     */
    fun enterCall(): Map<String, Any> {
        val state: Map<String, Any>
        synchronized(lock) {
            val am = audioManager
            if (am == null) {
                return unavailableState()
            }

            if (!inCallSession) {
                savePreviousStateLocked(am)
                inCallSession = true
                lastEmittedState = null
                try {
                    am.mode = AudioManager.MODE_IN_COMMUNICATION
                } catch (t: Throwable) {
                    Log.w(TAG, "Failed to enter MODE_IN_COMMUNICATION", t)
                }
                val devices = queryDevicesLocked(am)
                knownHeadsetIds.clear()
                for (d in devices) {
                    if (isBluetoothDevice(d) || isWiredHeadsetDevice(d)) {
                        knownHeadsetIds.add(d.id)
                    }
                }
                registerListenersLocked(am)
                val defaultRoute = pickDefaultRoute(devices)
                applyRouteLocked(am, defaultRoute, devices)
            }

            state = buildStateMapLocked(am)
            lastEmittedState = state
        }
        return state
    }

    /**
     * Switches the active call audio route. Safe to call repeatedly while a
     * call is active; falls back to the default available route if the
     * requested route is currently unavailable.
     */
    fun setRoute(requestedRoute: String): Map<String, Any> {
        val normalized = normalizeRoute(requestedRoute)
        val state: Map<String, Any>
        val changed: Boolean
        synchronized(lock) {
            val am = audioManager ?: return unavailableState()
            if (!inCallSession) {
                state = buildStateMapLocked(am)
                return state
            }
            val devices = queryDevicesLocked(am)
            val resolved = if (computeAvailableRoutes(devices).contains(normalized)) {
                normalized
            } else {
                pickDefaultRoute(devices)
            }
            applyRouteLocked(am, resolved, devices)
            state = buildStateMapLocked(am)
            changed = state != lastEmittedState
            lastEmittedState = state
        }
        if (changed) {
            emitState(state)
        }
        return state
    }

    /** Returns a snapshot of the current audio route state. */
    fun getState(): Map<String, Any> {
        synchronized(lock) {
            val am = audioManager ?: return unavailableState()
            return buildStateMapLocked(am)
        }
    }

    /**
     * Unregisters device listeners and restores the audio mode and route that
     * were active before [enterCall]. Safe to call when not in a call.
     */
    fun exitCall() {
        val stateToEmit: Map<String, Any>?
        synchronized(lock) {
            val am = audioManager
            if (!inCallSession || am == null) {
                inCallSession = false
                knownHeadsetIds.clear()
                return
            }

            unregisterListenersLocked(am)
            restorePreviousStateLocked(am)

            inCallSession = false
            knownHeadsetIds.clear()
            activeRoute = ROUTE_SPEAKER
            stateToEmit = buildStateMapLocked(am)
            lastEmittedState = stateToEmit
        }
        if (stateToEmit != null) {
            emitState(stateToEmit)
        }
    }

    private fun savePreviousStateLocked(am: AudioManager) {
        previousMode = try {
            am.mode
        } catch (_: Throwable) {
            AudioManager.MODE_NORMAL
        }
        @Suppress("DEPRECATION")
        previousSpeakerphoneOn = try {
            am.isSpeakerphoneOn
        } catch (_: Throwable) {
            false
        }
        @Suppress("DEPRECATION")
        previousBluetoothScoOn = try {
            am.isBluetoothScoOn
        } catch (_: Throwable) {
            false
        }
        previousCommunicationDeviceId = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                am.communicationDevice?.id
            } catch (_: Throwable) {
                null
            }
        } else {
            null
        }
        startedBluetoothSco = false
    }

    private fun restorePreviousStateLocked(am: AudioManager) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                val prevId = previousCommunicationDeviceId
                val prevDevice = if (prevId != null) {
                    am.availableCommunicationDevices.firstOrNull { it.id == prevId }
                } else {
                    null
                }
                if (prevDevice != null) {
                    am.setCommunicationDevice(prevDevice)
                } else {
                    am.clearCommunicationDevice()
                }
            } catch (t: Throwable) {
                Log.w(TAG, "Failed to restore communication device", t)
            }
        } else {
            @Suppress("DEPRECATION")
            try {
                if (startedBluetoothSco) {
                    am.stopBluetoothSco()
                    am.isBluetoothScoOn = previousBluetoothScoOn
                    startedBluetoothSco = false
                }
            } catch (t: Throwable) {
                Log.w(TAG, "Failed to restore Bluetooth SCO", t)
            }
            @Suppress("DEPRECATION")
            try {
                am.isSpeakerphoneOn = previousSpeakerphoneOn
            } catch (t: Throwable) {
                Log.w(TAG, "Failed to restore speakerphone state", t)
            }
        }

        try {
            am.mode = previousMode
        } catch (t: Throwable) {
            Log.w(TAG, "Failed to restore audio mode", t)
        }
        previousCommunicationDeviceId = null
    }

    private fun queryDevicesLocked(am: AudioManager): List<AudioDeviceInfo> {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val comm = am.availableCommunicationDevices
                if (comm.isNotEmpty()) {
                    comm
                } else {
                    am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).toList()
                }
            } else {
                am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).toList()
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    private fun applyRouteLocked(
        am: AudioManager,
        route: String,
        devices: List<AudioDeviceInfo>,
    ) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            applyRouteApi31Locked(am, route, devices)
        } else {
            applyRouteLegacyLocked(am, route, devices)
        }
        activeRoute = route
    }

    private fun applyRouteApi31Locked(
        am: AudioManager,
        route: String,
        devices: List<AudioDeviceInfo>,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        val target = findDeviceForRoute(devices, route)
        try {
            if (target != null) {
                val ok = am.setCommunicationDevice(target)
                if (!ok) {
                    Log.w(TAG, "setCommunicationDevice returned false for route=$route type=${target.type}")
                }
            } else if (route == ROUTE_EARPIECE || route == ROUTE_HEADSET) {
                am.clearCommunicationDevice()
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Failed to set communication device for route=$route", t)
        }
    }

    @Suppress("DEPRECATION")
    private fun applyRouteLegacyLocked(
        am: AudioManager,
        route: String,
        devices: List<AudioDeviceInfo>,
    ) {
        try {
            when (route) {
                ROUTE_BLUETOOTH -> {
                    am.isSpeakerphoneOn = false
                    val hasSco = devices.any { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
                    if (hasSco && !startedBluetoothSco) {
                        am.startBluetoothSco()
                        am.isBluetoothScoOn = true
                        startedBluetoothSco = true
                    }
                }

                ROUTE_SPEAKER -> {
                    if (startedBluetoothSco) {
                        am.stopBluetoothSco()
                        am.isBluetoothScoOn = false
                        startedBluetoothSco = false
                    }
                    am.isSpeakerphoneOn = true
                }

                ROUTE_HEADSET, ROUTE_EARPIECE -> {
                    if (startedBluetoothSco) {
                        am.stopBluetoothSco()
                        am.isBluetoothScoOn = false
                        startedBluetoothSco = false
                    }
                    am.isSpeakerphoneOn = false
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Failed to apply legacy route=$route", t)
        }
    }

    private fun registerListenersLocked(am: AudioManager) {
        if (deviceCallback == null) {
            val cb = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
                    handleDevicesAdded(addedDevices)
                }

                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
                    handleDevicesRemoved(removedDevices)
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
                handleCommunicationDeviceChanged(device)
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

    private fun handleDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
        val stateToEmit: Map<String, Any>?
        synchronized(lock) {
            val am = audioManager ?: return
            if (!inCallSession) return

            val newHeadsets = addedDevices.filter {
                (isBluetoothDevice(it) || isWiredHeadsetDevice(it)) &&
                    knownHeadsetIds.add(it.id)
            }
            val devices = queryDevicesLocked(am)
            if (newHeadsets.isNotEmpty()) {
                val targetRoute = if (newHeadsets.any { isBluetoothDevice(it) }) {
                    ROUTE_BLUETOOTH
                } else {
                    ROUTE_HEADSET
                }
                if (computeAvailableRoutes(devices).contains(targetRoute)) {
                    applyRouteLocked(am, targetRoute, devices)
                }
            }
            val state = buildStateMapLocked(am)
            stateToEmit = if (state != lastEmittedState) {
                lastEmittedState = state
                state
            } else {
                null
            }
        }
        if (stateToEmit != null) {
            emitState(stateToEmit)
        }
    }

    private fun handleDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
        val stateToEmit: Map<String, Any>?
        synchronized(lock) {
            val am = audioManager ?: return
            if (!inCallSession) return

            for (d in removedDevices) {
                knownHeadsetIds.remove(d.id)
            }
            val devices = queryDevicesLocked(am)
            val available = computeAvailableRoutes(devices)
            if (!available.contains(activeRoute)) {
                applyRouteLocked(am, pickDefaultRoute(devices), devices)
            }
            val state = buildStateMapLocked(am)
            stateToEmit = if (state != lastEmittedState) {
                lastEmittedState = state
                state
            } else {
                null
            }
        }
        if (stateToEmit != null) {
            emitState(stateToEmit)
        }
    }

    private fun handleCommunicationDeviceChanged(device: AudioDeviceInfo?) {
        val stateToEmit: Map<String, Any>?
        synchronized(lock) {
            val am = audioManager ?: return
            if (!inCallSession) return
            val mapped = device?.let { routeForDevice(it) }
            if (mapped != null) {
                activeRoute = mapped
            }
            val state = buildStateMapLocked(am)
            stateToEmit = if (state != lastEmittedState) {
                lastEmittedState = state
                state
            } else {
                null
            }
        }
        if (stateToEmit != null) {
            emitState(stateToEmit)
        }
    }

    private fun buildStateMapLocked(am: AudioManager): Map<String, Any> {
        val devices = queryDevicesLocked(am)
        val available = computeAvailableRoutes(devices)
        val current = if (inCallSession && available.contains(activeRoute)) {
            activeRoute
        } else {
            detectCurrentRouteLocked(am, devices, available)
        }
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
        am: AudioManager,
        devices: List<AudioDeviceInfo>,
        available: List<String>,
    ): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val comm = try {
                am.communicationDevice
            } catch (_: Throwable) {
                null
            }
            val mapped = comm?.let { routeForDevice(it) }
            if (mapped != null && available.contains(mapped)) return mapped
        }
        @Suppress("DEPRECATION")
        val speakerOn = try {
            am.isSpeakerphoneOn
        } catch (_: Throwable) {
            false
        }
        if (speakerOn && available.contains(ROUTE_SPEAKER)) return ROUTE_SPEAKER
        return pickDefaultRoute(devices)
    }

    private fun pickDefaultRoute(devices: List<AudioDeviceInfo>): String {
        if (devices.any { isBluetoothDevice(it) }) return ROUTE_BLUETOOTH
        if (devices.any { isWiredHeadsetDevice(it) }) return ROUTE_HEADSET
        if (devices.any { isSpeakerDevice(it) }) return ROUTE_SPEAKER
        if (devices.any { isEarpieceDevice(it) }) return ROUTE_EARPIECE
        return ROUTE_SPEAKER
    }

    private fun computeAvailableRoutes(devices: List<AudioDeviceInfo>): List<String> {
        val routes = mutableListOf<String>()
        if (devices.any { isSpeakerDevice(it) }) routes.add(ROUTE_SPEAKER)
        if (devices.any { isEarpieceDevice(it) }) routes.add(ROUTE_EARPIECE)
        if (devices.any { isWiredHeadsetDevice(it) }) routes.add(ROUTE_HEADSET)
        if (devices.any { isBluetoothDevice(it) }) routes.add(ROUTE_BLUETOOTH)
        if (routes.isEmpty()) routes.add(ROUTE_SPEAKER)
        return routes
    }

    private fun findDeviceForRoute(
        devices: List<AudioDeviceInfo>,
        route: String,
    ): AudioDeviceInfo? {
        return when (route) {
            ROUTE_SPEAKER -> devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE }

            ROUTE_EARPIECE -> devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE }

            ROUTE_HEADSET -> devices.firstOrNull { isWiredHeadsetDevice(it) }

            ROUTE_BLUETOOTH -> {
                devices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                        (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                            it.type == AudioDeviceInfo.TYPE_BLE_HEADSET) ||
                        (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                            it.type == AudioDeviceInfo.TYPE_HEARING_AID)
                } ?: devices.firstOrNull { isBluetoothDevice(it) }
            }

            else -> null
        }
    }

    private fun routeForDevice(device: AudioDeviceInfo): String? {
        return when {
            isBluetoothDevice(device) -> ROUTE_BLUETOOTH
            isWiredHeadsetDevice(device) -> ROUTE_HEADSET
            isSpeakerDevice(device) -> ROUTE_SPEAKER
            isEarpieceDevice(device) -> ROUTE_EARPIECE
            else -> null
        }
    }

    private fun isSpeakerDevice(device: AudioDeviceInfo): Boolean {
        return device.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER ||
            device.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE
    }

    private fun isEarpieceDevice(device: AudioDeviceInfo): Boolean {
        return device.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
    }

    private fun isWiredHeadsetDevice(device: AudioDeviceInfo): Boolean {
        return device.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
            device.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
            device.type == AudioDeviceInfo.TYPE_USB_HEADSET ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                device.type == AudioDeviceInfo.TYPE_USB_DEVICE)
    }

    private fun isBluetoothDevice(device: AudioDeviceInfo): Boolean {
        return device.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                device.type == AudioDeviceInfo.TYPE_BLE_HEADSET) ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                device.type == AudioDeviceInfo.TYPE_HEARING_AID) ||
            (Build.VERSION.SDK_INT < Build.VERSION_CODES.S &&
                device.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
    }

    private fun normalizeRoute(raw: String): String {
        return when (raw.lowercase()) {
            ROUTE_SPEAKER -> ROUTE_SPEAKER
            ROUTE_EARPIECE -> ROUTE_EARPIECE
            ROUTE_BLUETOOTH -> ROUTE_BLUETOOTH
            ROUTE_HEADSET -> ROUTE_HEADSET
            else -> ROUTE_SPEAKER
        }
    }

    private fun unavailableState(): Map<String, Any> = mapOf(
        "supported" to false,
        "activeRoute" to ROUTE_SPEAKER,
        "availableRoutes" to listOf(ROUTE_SPEAKER),
        "speakerphoneOn" to true,
        "headsetConnected" to false,
    )

    private fun emitState(state: Map<String, Any>) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            onStateChanged(state)
        } else {
            mainHandler.post { onStateChanged(state) }
        }
    }

    companion object {
        private const val TAG = "EnsembleAudioRoute"
        const val ROUTE_SPEAKER = "speaker"
        const val ROUTE_EARPIECE = "earpiece"
        const val ROUTE_HEADSET = "headset"
        const val ROUTE_BLUETOOTH = "bluetooth"
    }
}
