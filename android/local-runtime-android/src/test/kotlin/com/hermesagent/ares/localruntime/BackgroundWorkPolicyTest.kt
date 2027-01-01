package com.hermesagent.ares.localruntime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BackgroundWorkPolicyTest {
    private var now = 1_000L
    private fun policy() = BackgroundWorkPolicy(clock = { now }, maxWorkAgeMs = 60_000L)

    @Test
    fun cloudWorkHoldsForegroundServiceOnlyWhileEnabledActiveAndRunning() {
        val p = policy()
        p.setRuntimeRunning(true)
        assertFalse(p.decide().holdForegroundService)
        p.setWork("turn-1", active = true, label = "Cloud reply")
        assertTrue(p.decide().holdForegroundService)
        assertEquals("Cloud reply", p.decide().notificationText)
        p.setBackgroundEnabled(false)
        assertFalse("user switch disables background work", p.decide().holdForegroundService)
        p.setBackgroundEnabled(true)
        p.setRuntimeRunning(false)
        assertFalse("no service without a running runtime", p.decide().holdForegroundService)
        p.setRuntimeRunning(true)
        p.setWork("turn-1", active = false)
        assertFalse(p.decide().holdForegroundService)
    }

    @Test
    fun multipleWorkItemsAreReferenceCountedByIdNotByCalls() {
        val p = policy()
        p.setRuntimeRunning(true)
        p.setWork("a", true)
        p.setWork("a", true)
        p.setWork("b", true)
        p.setWork("a", false)
        assertTrue(p.decide().holdForegroundService)
        assertEquals(1, p.decide().activeWorkCount)
        p.setWork("b", false)
        assertFalse(p.decide().holdForegroundService)
    }

    @Test
    fun backgroundingUnloadsOnlyTheLocalModelAndNeverStopsActiveCloudWork() {
        val p = policy()
        p.setRuntimeRunning(true)
        p.setWork("turn", true)
        p.setAppForeground(false)
        val d = p.decide()
        assertTrue(d.unloadLocalModel)
        assertFalse(d.reloadLocalModel)
        assertFalse("an active cloud turn must not be killed", d.allowStopRuntimeOnBackground)
        assertTrue(d.holdForegroundService)

        p.setAppForeground(true)
        val back = p.decide()
        assertFalse(back.unloadLocalModel)
        assertTrue("local model reloads when the app is visible again", back.reloadLocalModel)
    }

    @Test
    fun idleBackgroundKeepsExistingStopBehaviourAllowed() {
        val p = policy()
        p.setRuntimeRunning(true)
        p.setAppForeground(false)
        val d = p.decide()
        assertTrue(d.unloadLocalModel)
        assertTrue(d.allowStopRuntimeOnBackground)
        assertFalse(d.holdForegroundService)
    }

    @Test
    fun trimMemoryUnloadsModelInsteadOfStoppingWhileWorkIsActive() {
        val p = policy()
        p.setRuntimeRunning(true)
        assertEquals("a visible app keeps its connection", BackgroundWorkPolicy.TrimAction.UNLOAD_MODEL_ONLY, p.onCriticalTrim())
        p.setAppForeground(false)
        assertEquals(BackgroundWorkPolicy.TrimAction.STOP_RUNTIME, p.onCriticalTrim())
        p.setWork("cron", true)
        assertEquals(BackgroundWorkPolicy.TrimAction.UNLOAD_MODEL_ONLY, p.onCriticalTrim())
    }

    @Test
    fun hidingTheAppIsNotMemoryPressure() {
        // UI_HIDDEN, BACKGROUND and MODERATE only say that the app is not visible.
        listOf(5, 10, 20, 40, 60).forEach { assertFalse("level $it", BackgroundWorkPolicy.isCriticalTrim(it)) }
        listOf(15, 80).forEach { assertTrue("level $it", BackgroundWorkPolicy.isCriticalTrim(it)) }
    }

    @Test
    fun aRunningLocalReplySurvivesAppSwitchAndMemoryPressure() {
        val p = policy()
        p.setRuntimeRunning(true)
        p.setBackgroundEnabled(false)
        p.setWork("local:chat-1", active = true, label = "Answering on this device")
        p.setAppForeground(false)
        val d = p.decide()
        assertFalse("never unload in the middle of a reply", d.unloadLocalModel)
        assertTrue("held even when background cloud work is switched off", d.holdForegroundService)
        assertTrue(d.localReplyActive)
        assertFalse(d.allowStopRuntimeOnBackground)
        assertEquals(BackgroundWorkPolicy.TrimAction.NONE, p.onCriticalTrim())

        p.setWork("local:chat-1", active = false)
        val done = p.decide()
        assertTrue("idle and hidden: the model may go", done.unloadLocalModel)
        assertFalse(done.holdForegroundService)
        assertFalse(done.localReplyActive)
    }

    @Test
    fun forgottenWorkExpiresSoTheNotificationCannotLeakForever() {
        val p = policy()
        p.setRuntimeRunning(true)
        p.setWork("leaked", true)
        now += 59_000L
        assertTrue(p.decide().holdForegroundService)
        now += 2_000L
        assertFalse(p.decide().holdForegroundService)
        assertEquals(0, p.decide().activeWorkCount)
    }

    @Test
    fun runtimeStopClearsAllWork() {
        val p = policy()
        p.setRuntimeRunning(true)
        p.setWork("a", true)
        p.setRuntimeRunning(false)
        p.setRuntimeRunning(true)
        assertFalse(p.decide().holdForegroundService)
    }
}
