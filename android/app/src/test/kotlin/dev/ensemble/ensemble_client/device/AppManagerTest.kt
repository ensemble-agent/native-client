package dev.ensemble.ensemble_client.device

import android.content.ActivityNotFoundException
import android.content.Intent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AppManagerTest {

    @Test
    fun buildPackageLaunchCandidates_includesLauncherInfoAndMain() {
        val candidates = AppManager.buildPackageLaunchCandidates("com.google.android.gm")
        assertEquals(3, candidates.size)
        assertEquals(
            AppManager.LaunchCandidate(
                action = Intent.ACTION_MAIN,
                category = Intent.CATEGORY_LAUNCHER,
                packageName = "com.google.android.gm",
            ),
            candidates[0],
        )
        assertEquals(
            AppManager.LaunchCandidate(
                action = Intent.ACTION_MAIN,
                category = Intent.CATEGORY_INFO,
                packageName = "com.google.android.gm",
            ),
            candidates[1],
        )
        assertEquals(
            AppManager.LaunchCandidate(
                action = Intent.ACTION_MAIN,
                category = null,
                packageName = "com.google.android.gm",
            ),
            candidates[2],
        )
    }

    @Test
    fun buildPackageLaunchCandidates_addsComponentCandidateWhenSlashPresent() {
        val candidates = AppManager.buildPackageLaunchCandidates("com.example.app/.MainActivity")
        assertEquals(4, candidates.size)
        assertEquals("com.example.app/.MainActivity", candidates[3].component)
    }

    @Test
    fun launchPackage_triesDirectLauncherWhenPackageManagerHidesPackage() {
        val attempted = mutableListOf<String>()
        val result = AppManager.launchPackage<String>(
            target = "com.google.android.gm",
            resolveLaunchIntent = { null }, // Simulates Android 11+ visibility hiding
            buildCandidateIntent = { c -> "${c.action}:${c.category}:${c.packageName}" },
            startActivity = { intent ->
                attempted.add(intent)
                // Succeed on first direct MAIN/LAUNCHER intent.
            },
        )

        assertTrue(result.isSuccess)
        assertEquals(
            listOf("${Intent.ACTION_MAIN}:${Intent.CATEGORY_LAUNCHER}:com.google.android.gm"),
            attempted,
        )
    }

    @Test
    fun launchPackage_fallsBackThroughCandidatesOnActivityNotFound() {
        val attempted = mutableListOf<String>()
        val result = AppManager.launchPackage<String>(
            target = "com.google.android.gm",
            resolveLaunchIntent = { null },
            buildCandidateIntent = { c -> "${c.action}:${c.category}:${c.packageName}" },
            startActivity = { intent ->
                attempted.add(intent)
                if (intent.contains(Intent.CATEGORY_LAUNCHER)) {
                    throw ActivityNotFoundException("no launcher")
                }
            },
        )

        assertTrue(result.isSuccess)
        assertEquals(2, attempted.size)
        assertTrue(attempted[1].contains(Intent.CATEGORY_INFO))
    }

    @Test
    fun launchPackage_failsWhenAllCandidatesThrowActivityNotFound() {
        val result = AppManager.launchPackage<String>(
            target = "com.missing.app",
            resolveLaunchIntent = { null },
            buildCandidateIntent = { c -> "${c.action}:${c.category}:${c.packageName}" },
            startActivity = { throw ActivityNotFoundException("not installed") },
        )

        assertTrue(result.isFailure)
        val err = result.exceptionOrNull() as DeviceToolException
        assertEquals(DeviceErrorCodes.EXECUTION_FAILED, err.code)
        assertTrue(err.message?.contains("com.missing.app") == true)
    }

    @Test
    fun launchPackage_stopsImmediatelyOnSecurityException() {
        val attempted = mutableListOf<String>()
        val result = AppManager.launchPackage<String>(
            target = "com.locked.app",
            resolveLaunchIntent = { "resolved:com.locked.app" },
            buildCandidateIntent = { c -> "${c.action}:${c.category}:${c.packageName}" },
            startActivity = { intent ->
                attempted.add(intent)
                throw SecurityException("not exported")
            },
        )

        assertTrue(result.isFailure)
        assertEquals(listOf("resolved:com.locked.app"), attempted)
        val err = result.exceptionOrNull() as DeviceToolException
        assertEquals(DeviceErrorCodes.EXECUTION_FAILED, err.code)
    }
}
