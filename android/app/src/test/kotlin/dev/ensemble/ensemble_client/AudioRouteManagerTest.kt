package dev.ensemble.ensemble_client

import android.media.AudioDeviceInfo
import android.media.AudioManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

private class FakeAudioRouteBackend : AudioRouteBackend {
    override var mode: Int = AudioManager.MODE_NORMAL
    override var isSpeakerphoneOn: Boolean = false
    override var isBluetoothScoOn: Boolean = false

    var commDevice: RouteDevice? = null
    var availableCommDevices: List<RouteDevice> = emptyList()
    var outputs: List<RouteDevice> = emptyList()

    var startScoCalls = 0
    var stopScoCalls = 0
    var clearCommCalls = 0
    var setCommHandler: (RouteDevice) -> Boolean = { device ->
        commDevice = device
        true
    }

    override fun startBluetoothSco() {
        startScoCalls++
    }

    override fun stopBluetoothSco() {
        stopScoCalls++
    }

    override fun getCommunicationDevice(): RouteDevice? = commDevice

    override fun getAvailableCommunicationDevices(): List<RouteDevice> =
        availableCommDevices

    override fun getOutputDevices(): List<RouteDevice> = outputs

    override fun setCommunicationDevice(device: RouteDevice): Boolean =
        setCommHandler(device)

    override fun clearCommunicationDevice() {
        clearCommCalls++
        commDevice = null
    }

    override fun warn(message: String, error: Throwable?) {}
}

class AudioRouteManagerTest {
    private val earpiece = RouteDevice(id = 1, type = AudioDeviceInfo.TYPE_BUILTIN_EARPIECE)
    private val speaker = RouteDevice(id = 2, type = AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
    private val btSco = RouteDevice(id = 3, type = AudioDeviceInfo.TYPE_BLUETOOTH_SCO)
    private val btA2dp = RouteDevice(id = 4, type = AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
    private val hearingAid = RouteDevice(id = 5, type = AudioDeviceInfo.TYPE_HEARING_AID)

    @Test
    fun api31_setRouteReturnsFalse_keepsPreviousRouteAndDoesNotEmitRejectedRoute() {
        val backend = FakeAudioRouteBackend().apply {
            availableCommDevices = listOf(earpiece, speaker)
            commDevice = earpiece
        }
        val emitted = mutableListOf<Map<String, Any>>()
        val core = AudioRouteCore(backend, sdkInt = 34, onStateChanged = { emitted.add(it) })

        val initial = core.enterCall()
        assertEquals(AudioRouteCore.ROUTE_SPEAKER, initial["activeRoute"])
        assertEquals(AudioManager.MODE_IN_COMMUNICATION, backend.mode)

        // Switch to earpiece succeeds.
        val toEarpiece = core.setRoute(AudioRouteCore.ROUTE_EARPIECE)
        assertEquals(true, toEarpiece["routeApplied"])
        assertEquals(AudioRouteCore.ROUTE_EARPIECE, toEarpiece["activeRoute"])
        assertEquals(1, emitted.size)

        // Switch back to speaker rejected (returns false).
        backend.setCommHandler = { false }
        val rejected = core.setRoute(AudioRouteCore.ROUTE_SPEAKER)
        assertEquals(false, rejected["routeApplied"])
        assertEquals(AudioRouteCore.ROUTE_EARPIECE, rejected["activeRoute"])
        assertEquals(false, rejected["speakerphoneOn"])
        assertNotNull(rejected["error"])
        // Must not emit the rejected route.
        assertEquals(1, emitted.size)
    }

    @Test
    fun api31_setRouteThrows_keepsPreviousRouteAndReportsError() {
        val backend = FakeAudioRouteBackend().apply {
            availableCommDevices = listOf(earpiece, speaker)
            commDevice = speaker
        }
        val core = AudioRouteCore(backend, sdkInt = 33)
        core.enterCall()

        backend.setCommHandler = { throw IllegalArgumentException("device gone") }
        val result = core.setRoute(AudioRouteCore.ROUTE_EARPIECE)
        assertEquals(false, result["routeApplied"])
        assertEquals(AudioRouteCore.ROUTE_SPEAKER, result["activeRoute"])
        assertEquals(true, result["speakerphoneOn"])
        assertNotNull(result["error"])
    }

    @Test
    fun api31_emptyAvailableCommunicationDevices_doesNotFallbackToOutputDevices() {
        val backend = FakeAudioRouteBackend().apply {
            availableCommDevices = emptyList()
            outputs = listOf(earpiece, speaker, btA2dp)
        }
        val core = AudioRouteCore(backend, sdkInt = 33)
        val initial = core.enterCall()
        assertEquals(emptyList<String>(), initial["availableRoutes"])

        val setRes = core.setRoute(AudioRouteCore.ROUTE_SPEAKER)
        assertEquals(false, setRes["routeApplied"])
        assertNotNull(setRes["error"])
    }

    @Test
    fun api29_a2dpOnlyBluetooth_defaultsToSpeakerNotEarpieceOrBluetooth() {
        val backend = FakeAudioRouteBackend().apply {
            outputs = listOf(earpiece, speaker, btA2dp)
        }
        val core = AudioRouteCore(backend, sdkInt = 29)
        val state = core.enterCall()

        assertEquals(AudioRouteCore.ROUTE_SPEAKER, state["activeRoute"])
        assertEquals(true, state["speakerphoneOn"])
        assertEquals(false, state["headsetConnected"])
        assertTrue(backend.isSpeakerphoneOn)
        assertEquals(0, backend.startScoCalls)
        assertFalse((state["availableRoutes"] as List<*>).contains(AudioRouteCore.ROUTE_BLUETOOTH))
    }

    @Test
    fun api29_bluetoothSco_defaultsToBluetoothAndRestoresOnExit() {
        val backend = FakeAudioRouteBackend().apply {
            mode = AudioManager.MODE_NORMAL
            isSpeakerphoneOn = false
            outputs = listOf(earpiece, speaker, btA2dp, btSco)
        }
        val core = AudioRouteCore(backend, sdkInt = 29)
        val state = core.enterCall()

        assertEquals(AudioRouteCore.ROUTE_BLUETOOTH, state["activeRoute"])
        assertEquals(true, state["headsetConnected"])
        assertFalse(backend.isSpeakerphoneOn)
        assertEquals(1, backend.startScoCalls)
        assertTrue(backend.isBluetoothScoOn)

        core.exitCall()
        assertEquals(1, backend.stopScoCalls)
        assertFalse(backend.isBluetoothScoOn)
        assertFalse(backend.isSpeakerphoneOn)
        assertEquals(AudioManager.MODE_NORMAL, backend.mode)
    }

    @Test
    fun api29_hearingAid_defaultsToBluetoothWithoutStartingSco() {
        val backend = FakeAudioRouteBackend().apply {
            outputs = listOf(earpiece, speaker, hearingAid)
        }
        val core = AudioRouteCore(backend, sdkInt = 29)
        val state = core.enterCall()

        assertEquals(AudioRouteCore.ROUTE_BLUETOOTH, state["activeRoute"])
        assertEquals(true, state["headsetConnected"])
        assertFalse(backend.isSpeakerphoneOn)
        assertEquals(0, backend.startScoCalls)
    }

    @Test
    fun api31_btTeardownEarpieceBeforeRemoval_fallsBackToSpeaker() {
        val backend = FakeAudioRouteBackend().apply {
            availableCommDevices = listOf(earpiece, speaker, btSco)
            commDevice = btSco
        }
        val core = AudioRouteCore(backend, sdkInt = 34)
        val initial = core.enterCall()
        assertEquals(AudioRouteCore.ROUTE_BLUETOOTH, initial["activeRoute"])

        // Android shifts communication device to earpiece BEFORE onAudioDevicesRemoved fires.
        backend.commDevice = earpiece
        core.onCommunicationDeviceChanged(earpiece)
        assertEquals(AudioRouteCore.ROUTE_EARPIECE, core.getState()["activeRoute"])

        // Now BT disappears.
        backend.availableCommDevices = listOf(earpiece, speaker)
        core.onDevicesRemoved(listOf(btSco))
        val after = core.getState()
        assertEquals(AudioRouteCore.ROUTE_SPEAKER, after["activeRoute"])
        assertEquals(speaker, backend.commDevice)
    }

    @Test
    fun api31_btTeardownWhenUserExplicitlySelectedEarpiece_staysOnEarpiece() {
        val backend = FakeAudioRouteBackend().apply {
            availableCommDevices = listOf(earpiece, speaker, btSco)
            commDevice = btSco
        }
        val core = AudioRouteCore(backend, sdkInt = 34)
        core.enterCall()

        val chosen = core.setRoute(AudioRouteCore.ROUTE_EARPIECE)
        assertEquals(true, chosen["routeApplied"])
        assertEquals(AudioRouteCore.ROUTE_EARPIECE, chosen["activeRoute"])

        backend.availableCommDevices = listOf(earpiece, speaker)
        core.onDevicesRemoved(listOf(btSco))
        assertEquals(AudioRouteCore.ROUTE_EARPIECE, core.getState()["activeRoute"])
    }
}
