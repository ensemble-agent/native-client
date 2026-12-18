package dev.ensemble.ensemble_client.device

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceChannelHandlerTest {

    @Test
    fun activePermissionDialogHandle_completesOnceWhenDismissRacesWithUserAction() {
        val resolutions = mutableListOf<Boolean>()
        var viewDismissed = 0
        val handle = ActivePermissionDialogHandle(
            dismissView = { viewDismissed++ },
            onResolve = { accepted -> resolutions.add(accepted) },
        )

        assertTrue(handle.complete(true))
        assertFalse(handle.dismiss())
        assertFalse(handle.complete(false))

        assertEquals(0, viewDismissed)
        assertEquals(listOf(true), resolutions)
    }

    @Test
    fun activePermissionDialogHandle_dismissCompletesOnceBeforeOnDismissListener() {
        val resolutions = mutableListOf<Boolean>()
        var viewDismissed = 0
        lateinit var handle: ActivePermissionDialogHandle
        handle = ActivePermissionDialogHandle(
            dismissView = {
                viewDismissed++
                // Simulate AlertDialog.dismiss() synchronously firing OnDismissListener.
                handle.complete(false)
            },
            onResolve = { accepted -> resolutions.add(accepted) },
        )

        handle.dismiss()
        assertFalse(handle.complete(true))
        assertFalse(handle.dismiss())

        assertEquals(1, viewDismissed)
        assertEquals(listOf(false), resolutions)
    }

    @Test
    fun activePermissionDialogHandle_dismissStillResolvesIfViewDismissThrows() {
        val resolutions = mutableListOf<Boolean>()
        val handle = ActivePermissionDialogHandle(
            dismissView = { throw IllegalStateException("window detached") },
            onResolve = { accepted -> resolutions.add(accepted) },
        )

        assertTrue(handle.dismiss())
        assertFalse(handle.complete(true))
        assertEquals(listOf(false), resolutions)
    }
}
