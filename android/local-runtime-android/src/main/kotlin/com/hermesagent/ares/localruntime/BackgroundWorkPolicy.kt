package com.hermesagent.ares.localruntime

/**
 * Pure lifecycle policy for the embedded runtime (no Android types; JVM-unit-tested).
 *
 * - Cloud-model turns, cron and other Hermes background work are registered by id via [setWork]
 *   (Dart: `setBackgroundWork`). While any is active, background is enabled and the runtime is
 *   running, [LocalRuntimeService] is held as a foreground service with the persistent
 *   "Hermes is working" notification, so Android neither freezes nor kills `:local_hermes`.
 * - A reply of the local llama.cpp model is work too (ids starting with [LOCAL_WORK_PREFIX]): while
 *   one runs the model stays loaded, the service stays in the foreground and nothing is stopped,
 *   whether or not the app is visible. An idle model is unloaded some time after the app is hidden
 *   (Hermes and both loopback servers stay up) and reloaded when the app is visible again.
 * - Only real memory pressure counts as critical. `TRIM_MEMORY_UI_HIDDEN` (20) and the background
 *   levels (40, 60) are numerically above `RUNNING_CRITICAL` (15) but only mean "not visible".
 * - With no active work, the pre-existing background stop behaviour remains allowed; with active
 *   work, critical trim-memory only unloads the model and never stops the runtime.
 * - Work ids expire after [maxWorkAgeMs] so a lost "inactive" call cannot pin a notification forever.
 */
class BackgroundWorkPolicy(
    private val clock: () -> Long = System::currentTimeMillis,
    private val maxWorkAgeMs: Long = DEFAULT_MAX_WORK_AGE_MS,
) {
    enum class TrimAction { NONE, STOP_RUNTIME, UNLOAD_MODEL_ONLY }

    data class Decision(
        val holdForegroundService: Boolean,
        val notificationText: String,
        val activeWorkCount: Int,
        val unloadLocalModel: Boolean,
        val reloadLocalModel: Boolean,
        val allowStopRuntimeOnBackground: Boolean,
        val localReplyActive: Boolean = false,
    )

    private data class Work(val label: String?, val since: Long)

    private val lock = Any()
    private val work = LinkedHashMap<String, Work>()
    private var backgroundEnabled = true
    private var runtimeRunning = false
    private var appForeground = true

    fun setBackgroundEnabled(enabled: Boolean) = synchronized(lock) { backgroundEnabled = enabled }

    fun setRuntimeRunning(running: Boolean) = synchronized(lock) {
        runtimeRunning = running
        if (!running) work.clear()
    }

    fun setAppForeground(foreground: Boolean) = synchronized(lock) { appForeground = foreground }

    fun setWork(workId: String, active: Boolean, label: String? = null) = synchronized(lock) {
        if (workId.isBlank()) return@synchronized
        if (active) {
            work[workId] = Work(label?.takeIf { it.isNotBlank() }, clock())
        } else {
            work.remove(workId)
        }
    }

    fun isBackgroundEnabled(): Boolean = synchronized(lock) { backgroundEnabled }

    fun isAppForeground(): Boolean = synchronized(lock) { appForeground }

    private fun pruneLocked() {
        val now = clock()
        work.entries.removeAll { now - it.value.since > maxWorkAgeMs }
    }

    fun decide(): Decision = synchronized(lock) {
        pruneLocked()
        val active = work.isNotEmpty()
        val localReply = localReplyActiveLocked()
        Decision(
            // The user switch covers cloud work; a reply the user is waiting for always counts.
            holdForegroundService = runtimeRunning && (localReply || backgroundEnabled && active),
            notificationText = work.values.lastOrNull { it.label != null }?.label ?: DEFAULT_TEXT,
            activeWorkCount = work.size,
            unloadLocalModel = runtimeRunning && !appForeground && !localReply,
            reloadLocalModel = runtimeRunning && appForeground,
            allowStopRuntimeOnBackground = !active,
            localReplyActive = runtimeRunning && localReply,
        )
    }

    private fun localReplyActiveLocked(): Boolean = work.keys.any { it.startsWith(LOCAL_WORK_PREFIX) }

    fun onCriticalTrim(): TrimAction = synchronized(lock) {
        pruneLocked()
        when {
            localReplyActiveLocked() -> TrimAction.NONE
            // While the app is visible the model reloads on the next request; Hermes stays connected.
            work.isNotEmpty() || appForeground -> TrimAction.UNLOAD_MODEL_ONLY
            else -> TrimAction.STOP_RUNTIME
        }
    }

    companion object {
        const val DEFAULT_MAX_WORK_AGE_MS = 6L * 60L * 60L * 1000L
        const val LOCAL_WORK_PREFIX = "local:"

        private const val TRIM_RUNNING_CRITICAL = 15
        private const val TRIM_COMPLETE = 80

        fun isCriticalTrim(level: Int): Boolean = level == TRIM_RUNNING_CRITICAL || level >= TRIM_COMPLETE

        const val DEFAULT_TEXT = "Running a cloud task in the background"
    }
}
