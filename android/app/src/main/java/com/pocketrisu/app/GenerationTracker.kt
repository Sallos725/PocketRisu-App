package com.pocketrisu.app

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Shader
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Base64
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.util.Locale

/**
 * Turns the page's Bridge v2 generation events into a live notification — a Live Update
 * (Android 16 promoted ongoing notification), which One UI shows in the Now Bar
 * and the status bar chip — keeps the app running meanwhile through
 * [GenerationService], triggers subtle foreground haptics on key transitions,
 * and notifies when an answer finishes while the app is in the background.
 *
 * Main thread only.
 */
@SuppressLint("StaticFieldLeak") // holds the application context only
object GenerationTracker {
    // Unified iOS/Android phase palette & labels (see ADR 0001):
    //   PREPARING    #60A5FA — prompt/lorebook preparation
    //   MEMORY       #DB2777 — memory processing (HypaV3)
    //   THINKING     #F6AD55 — model reasoning / Provider Manager 추론중 (Amber)
    //   TOOL         #A78BFA — tool calling / Provider Manager 도구 호출 (Violet)
    //   WAITING      #34D399 — waiting for first token (Emerald)
    //   WRITING      #34D399 — streaming output (Emerald)
    //   EXTRAS       #8B5CF6 — post-processing (Lightboard / scripts)
    //   RECONNECTING #60A5FA — reconnecting / retrying
    enum class Phase(
        val title: String,
        val tint: Int,
        val iconRes: Int,
        val stageIndex: Int,
    ) {
        PREPARING("준비 중", COLOR_STAGE_1, R.drawable.ic_stat_prepare, 1),
        MEMORY("메모리 처리", COLOR_STAGE_2, R.drawable.ic_stat_memory, 2),
        THINKING("추론중", COLOR_THINKING, R.drawable.ic_stat_thinking, 3),
        TOOL("도구 호출", COLOR_TOOL, R.drawable.ic_stat_tool, 3),
        WAITING("응답 대기", COLOR_STAGE_3, R.drawable.ic_stat_writing, 3),
        WRITING("응답 생성중", COLOR_STAGE_3, R.drawable.ic_stat_writing, 3),
        EXTRAS("후처리 중", COLOR_STAGE_4, R.drawable.ic_stat_extras, 4),
        RECONNECTING("재연결 중", COLOR_STAGE_1, R.drawable.ic_stat_cube, 3),
        DONE("응답 완료", 0xFF22C55E.toInt(), R.drawable.ic_stat_cube, 4),
        FAILED("생성 실패", 0xFFEF4444.toInt(), R.drawable.ic_stat_cube, 4),
        STOPPED("중지됨", Color.GRAY, R.drawable.ic_stat_cube, 4);
    }

    private enum class HapticKind { TRANSITION, DONE, FAILED }

    private class Job(
        val jobId: String,
        val notificationId: Int,
        var title: String,
        var model: String,
        /** Wall clock, for the notification's chronometer. */
        val startedAt: Long,
    ) {
        var phase = Phase.WAITING
        var chars = 0
        var preview = ""
        var avatarBitmap: Bitmap? = null
        var thoughtChars = 0
        var thoughtPreview = ""
        var countUnit = "자"
        var pmSpeed: Int? = null
        var toolName = ""
        var retryInfo = ""
        var liveModel = ""
        var recovering = false
        val startedElapsedRealtime = SystemClock.elapsedRealtime()
        var firstTextAt = 0L
        var lastEvent = SystemClock.elapsedRealtime()
        var lastPushed = 0L
        var pendingPush: Runnable? = null

        val effectiveModel: String get() = liveModel.ifEmpty { model }
    }

    const val EXTRA_OPEN_JOB_ID = "open_job_id"

    private const val COLOR_STAGE_1 = 0xFF60A5FA.toInt()  // blue: preparing / reconnecting
    private const val COLOR_STAGE_2 = 0xFFDB2777.toInt()  // rose: memory
    private const val COLOR_THINKING = 0xFFF6AD55.toInt() // amber: thinking / reasoning
    private const val COLOR_TOOL = 0xFFA78BFA.toInt()     // violet: tool call
    private const val COLOR_STAGE_3 = 0xFF34D399.toInt()  // emerald: waiting / writing
    private const val COLOR_STAGE_4 = 0xFF8B5CF6.toInt()  // purple: post-processing

    private const val TAG = "Generation"
    /** No event from the page for this long: give up on that job. */
    private const val STALE_AFTER_MS = 30 * 60 * 1000L
    /** Grace period to keep FGS alive while a crashed renderer reloads and re-attaches. */
    private const val RECOVERY_GRACE_MS = 25_000L
    /** The system drops bursts of updates anyway; once a second is plenty. */
    private const val MIN_PUSH_INTERVAL_MS = 1000L
    private const val PREVIEW_CHARS = 200
    private const val THOUGHT_PREVIEW_CHARS = 120
    private const val AVATAR_SIZE_PX = 128
    private const val MAX_AVATAR_BASE64_LEN = 64 * 1024

    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())
    private val jobs = LinkedHashMap<String, Job>()
    private var nextNotificationId = 1000

    /** Set by the visible MainActivity. */
    var appVisible = false
    /** Called with true when the first generation starts, false when the last ends. */
    var onRunningChanged: ((Boolean) -> Unit)? = null
    /** Called when the user taps the Stop action on a live notification. */
    var onStopRequested: ((String) -> Unit)? = null
    /** Called when the user taps Reroll / Retry on a finished notification. */
    var onRerollRequested: ((String) -> Unit)? = null

    private var service: GenerationService? = null
    private var foregroundId: Int? = null

    val isRunning: Boolean get() = jobs.isNotEmpty()
    val activeJobCount: Int get() = jobs.size

    fun init(context: Context) {
        app = context.applicationContext
    }

    // ---- events from the page ----

    fun handle(msg: JSONObject) {
        val jobId = msg.optString("jobId")
        if (jobId.isEmpty()) return
        when (msg.optString("type")) {
            "start" -> start(
                jobId = jobId,
                title = msg.optString("title"),
                model = msg.optString("model"),
                stage = msg.optInt("stage", 0),
                avatarBase64 = msg.optString("avatar"),
            )
            "progress" -> progress(
                jobId = jobId,
                chars = msg.optInt("chars"),
                preview = msg.optString("preview"),
                thinking = msg.optBoolean("thinking"),
                extras = msg.optBoolean("extras"),
                stage = msg.optInt("stage", 0),
                explicitPhase = msg.optString("phase"),
                liveModel = msg.optString("model"),
                thoughtChars = msg.optInt("thoughtChars", 0),
                thoughtPreview = msg.optString("thoughtPreview"),
                countUnit = msg.optString("countUnit"),
                pmSpeed = if (msg.has("speed") && !msg.isNull("speed")) {
                    msg.optInt("speed", -1).takeIf { it > 0 }
                } else {
                    null
                },
                toolName = msg.optString("toolName"),
                retryInfo = msg.optString("retryInfo"),
            )
            "end" -> finish(
                jobId = jobId,
                phase = when (msg.optString("status")) {
                    "done" -> Phase.DONE
                    "stopped" -> Phase.STOPPED
                    else -> Phase.FAILED
                },
                chars = if (msg.has("chars")) msg.optInt("chars") else null,
                preview = if (msg.has("preview")) msg.optString("preview") else null,
                thoughtChars = if (msg.has("thoughtChars")) msg.optInt("thoughtChars") else null,
                countUnit = msg.optString("countUnit"),
            )
        }
    }

    /** The page's renderer died: keep the foreground service alive briefly while
     *  the reloaded page picks up any server-side job, so Android does not block
     *  restarting the service from the background. */
    fun pageWasLost(allowRecovery: Boolean = true) {
        if (!allowRecovery || jobs.isEmpty()) {
            main.removeCallbacks(recoveryTimeout)
            for (jobId in jobs.keys.toList()) end(jobId, notifyPhase = null)
            return
        }
        for (job in jobs.values) {
            job.recovering = true
            job.phase = Phase.RECONNECTING
            job.lastEvent = SystemClock.elapsedRealtime()
            post(job)
        }
        main.removeCallbacks(recoveryTimeout)
        main.postDelayed(recoveryTimeout, RECOVERY_GRACE_MS)
    }

    fun requestStop(jobId: String) {
        onStopRequested?.invoke(jobId)
    }

    fun requestReroll(jobId: String) {
        onRerollRequested?.invoke(jobId)
    }

    /** API 36 diagnostic: checks whether our live notification satisfies Live Update promotion rules. */
    fun hasPromotableCharacteristics(): Boolean? {
        if (Build.VERSION.SDK_INT < 36) return null
        val sample = Job("diag", 0, "진단", "PocketRisu", System.currentTimeMillis()).apply {
            phase = Phase.WRITING
            chars = 120
            preview = "진단용 미리보기"
        }
        return build(sample).hasPromotableCharacteristics()
    }

    /** At launch: live notifications left by a process that died. */
    fun endLeftovers() {
        val nm = app.getSystemService(NotificationManager::class.java)
        for (sbn in nm.activeNotifications) {
            if (sbn.notification.channelId == PocketRisuApp.CHANNEL_LIVE) nm.cancel(sbn.tag, sbn.id)
        }
    }

    // ---- service hand-off ----

    /** GenerationService started: it becomes foreground with the oldest job's notification. */
    internal fun attach(s: GenerationService): Pair<Int, Notification>? {
        val job = jobs.values.firstOrNull() ?: return null
        service = s
        foregroundId = job.notificationId
        return job.notificationId to build(job)
    }

    internal fun detach(s: GenerationService) {
        if (service === s) {
            service = null
            foregroundId = null
        }
    }

    // ---- lifecycle of one job ----

    private fun start(
        jobId: String,
        title: String,
        model: String,
        stage: Int = 0,
        avatarBase64: String = "",
    ) {
        val decodedAvatar = if (avatarBase64.isNotEmpty()) decodeCircularAvatar(avatarBase64) else null
        val existing = jobs[jobId]
        if (existing != null) {
            if (!existing.recovering) return
            existing.recovering = false
            if (title.isNotEmpty()) existing.title = title
            if (model.isNotEmpty()) existing.model = model
            if (decodedAvatar != null) existing.avatarBitmap = decodedAvatar
            existing.phase = phaseFor(stage, existing.chars, thinking = false, extras = false)
            existing.lastEvent = SystemClock.elapsedRealtime()
            post(existing)
            if (jobs.values.none { it.recovering }) main.removeCallbacks(recoveryTimeout)
            return
        }
        val wasRunning = isRunning
        val job = Job(jobId, nextNotificationId++, title, model.ifEmpty { "PocketRisu" }, System.currentTimeMillis()).apply {
            phase = phaseFor(stage, chars = 0, thinking = false, extras = false)
            avatarBitmap = decodedAvatar
        }
        jobs[jobId] = job
        post(job)
        if (service == null) {
            try {
                ContextCompat.startForegroundService(app, Intent(app, GenerationService::class.java))
            } catch (e: Exception) {
                // Started from the background (a page reloaded there picking a job
                // up again): the notification still shows, without the service.
                Log.w(TAG, "foreground service refused", e)
            }
        }
        if (!wasRunning) {
            onRunningChanged?.invoke(true)
            main.postDelayed(watchdog, 60_000)
        }
    }

    private fun progress(
        jobId: String,
        chars: Int,
        preview: String,
        thinking: Boolean,
        extras: Boolean,
        stage: Int = 0,
        explicitPhase: String = "",
        liveModel: String = "",
        thoughtChars: Int = 0,
        thoughtPreview: String = "",
        countUnit: String = "",
        pmSpeed: Int? = null,
        toolName: String = "",
        retryInfo: String = "",
    ) {
        val job = jobs[jobId] ?: return
        if (job.recovering) {
            job.recovering = false
            if (jobs.values.none { it.recovering }) main.removeCallbacks(recoveryTimeout)
        }
        job.lastEvent = SystemClock.elapsedRealtime()
        if (chars > 0 && job.firstTextAt == 0L) job.firstTextAt = job.lastEvent
        job.chars = chars
        job.preview = clip(preview)
        if (thoughtChars > 0) job.thoughtChars = thoughtChars
        val cleanedThought = flatten(thoughtPreview)
        if (cleanedThought.isNotEmpty()) {
            job.thoughtPreview = cleanedThought.takeLast(THOUGHT_PREVIEW_CHARS)
        }
        if (countUnit.isNotEmpty()) job.countUnit = countUnit
        job.pmSpeed = pmSpeed
        job.toolName = toolName.trim()
        job.retryInfo = retryInfo.trim()
        if (liveModel.isNotEmpty()) job.liveModel = liveModel.trim()

        val previousPhase = job.phase
        val phase = phaseFor(stage, chars, thinking, extras, explicitPhase, job.toolName)
        job.phase = phase
        val phaseChanged = phase != previousPhase
        if (appVisible && phaseChanged && (previousPhase == Phase.THINKING || previousPhase == Phase.TOOL) && phase == Phase.WRITING) {
            triggerHaptic(HapticKind.TRANSITION)
        }
        val briefMemoryExit = previousPhase == Phase.MEMORY && phase == Phase.PREPARING
        schedulePush(
            job,
            immediate = phaseChanged && !briefMemoryExit,
            coalesceDelayMs = if (briefMemoryExit) 150L else null,
        )
    }

    private fun phaseFor(
        stage: Int,
        chars: Int,
        thinking: Boolean,
        extras: Boolean,
        explicitPhase: String = "",
        toolName: String = "",
    ): Phase {
        when (explicitPhase.lowercase(Locale.ROOT)) {
            "preparing" -> return Phase.PREPARING
            "memory" -> return Phase.MEMORY
            "thinking" -> return Phase.THINKING
            "tool" -> return Phase.TOOL
            "waiting" -> return Phase.WAITING
            "writing" -> return Phase.WRITING
            "extras" -> return Phase.EXTRAS
            "reconnecting" -> return Phase.RECONNECTING
        }
        return when {
            extras || stage == 4 -> Phase.EXTRAS
            toolName.isNotEmpty() -> Phase.TOOL
            chars > 0 -> Phase.WRITING
            thinking -> Phase.THINKING
            stage == 3 -> Phase.WAITING
            stage == 2 -> Phase.MEMORY
            stage == 1 -> Phase.PREPARING
            else -> Phase.WAITING
        }
    }

    private fun finish(
        jobId: String,
        phase: Phase,
        chars: Int?,
        preview: String?,
        thoughtChars: Int?,
        countUnit: String = "",
    ) {
        val job = jobs[jobId] ?: return
        job.phase = phase
        if (chars != null) job.chars = chars
        if (preview != null) job.preview = clip(preview)
        if (thoughtChars != null && thoughtChars > 0) job.thoughtChars = thoughtChars
        if (countUnit.isNotEmpty()) job.countUnit = countUnit
        if (appVisible) {
            when (phase) {
                Phase.DONE -> triggerHaptic(HapticKind.DONE)
                Phase.FAILED -> triggerHaptic(HapticKind.FAILED)
                else -> Unit
            }
        }
        end(jobId, notifyPhase = phase)
    }

    private fun end(jobId: String, notifyPhase: Phase?) {
        val job = jobs.remove(jobId) ?: return
        job.pendingPush?.let { main.removeCallbacks(it) }
        job.pendingPush = null
        val nm = NotificationManagerCompat.from(app)
        val s = service
        if (s != null && foregroundId == job.notificationId) {
            val next = jobs.values.firstOrNull()
            if (next != null) {
                foregroundId = next.notificationId
                s.switchTo(next.notificationId, build(next))
            } else {
                s.finish()
                service = null
                foregroundId = null
            }
        }
        nm.cancel(job.notificationId)

        if (!appVisible && (notifyPhase == Phase.DONE || notifyPhase == Phase.FAILED)) {
            notifyFinished(job, notifyPhase)
        }
        if (jobs.isEmpty()) {
            main.removeCallbacks(watchdog)
            main.removeCallbacks(recoveryTimeout)
            onRunningChanged?.invoke(false)
        } else if (jobs.values.none { it.recovering }) {
            main.removeCallbacks(recoveryTimeout)
        }
    }

    // ---- notifications ----

    private fun schedulePush(job: Job, immediate: Boolean = false, coalesceDelayMs: Long? = null) {
        if (immediate) {
            job.pendingPush?.let { main.removeCallbacks(it) }
            job.pendingPush = null
            post(job)
            return
        }
        val wait: Long
        if (coalesceDelayMs != null) {
            job.pendingPush?.let { main.removeCallbacks(it) }
            job.pendingPush = null
            wait = coalesceDelayMs
        } else {
            wait = job.lastPushed + MIN_PUSH_INTERVAL_MS - SystemClock.elapsedRealtime()
            if (wait <= 0L) {
                job.pendingPush?.let { main.removeCallbacks(it) }
                job.pendingPush = null
                post(job)
                return
            }
            if (job.pendingPush != null) return
        }
        val task = Runnable {
            job.pendingPush = null
            if (jobs[job.jobId] === job) post(job)
        }
        job.pendingPush = task
        main.postDelayed(task, wait)
    }

    private fun post(job: Job) {
        job.lastPushed = SystemClock.elapsedRealtime()
        if (!canNotify()) return
        try {
            NotificationManagerCompat.from(app).notify(job.notificationId, build(job))
        } catch (e: SecurityException) {
            Log.w(TAG, "notify refused", e)
        }
    }

    private fun build(job: Job): Notification {
        val hidePreview = AppLock.shouldHideNotificationPreview(app)
        val preview = if (hidePreview) "" else flatten(job.preview)
        val stageMessage = when (job.phase) {
            Phase.PREPARING -> "프롬프트와 로어북을 준비하는 중이에요…"
            Phase.MEMORY -> "메모리(기억)를 정리하는 중이에요…"
            Phase.THINKING -> "모델이 추론하는 중이에요…"
            Phase.TOOL -> if (!hidePreview && job.toolName.isNotEmpty()) {
                "도구(${job.toolName})를 호출하는 중이에요…"
            } else {
                "도구를 호출하는 중이에요…"
            }
            Phase.WRITING -> "응답을 생성하는 중이에요…"
            Phase.EXTRAS -> "후처리를 진행하는 중이에요…"
            Phase.RECONNECTING -> if (job.retryInfo.isNotEmpty()) {
                "${formatRetry(job.retryInfo)} · 연결을 복구하는 중이에요…"
            } else {
                "연결을 다시 시도하는 중이에요…"
            }
            else -> "응답을 기다리는 중이에요…"
        }
        val showPreview = !hidePreview && (job.phase == Phase.WRITING || (job.phase == Phase.EXTRAS && preview.isNotEmpty()))
        val showThoughtPreview = !hidePreview &&
            job.phase == Phase.THINKING &&
            AppSettings.isShowThoughtPreview(app) &&
            job.thoughtPreview.isNotEmpty()
        val thoughtSnippet = if (showThoughtPreview) {
            val flat = flatten(job.thoughtPreview)
            if (flat.length > 100) "💭 …${flat.takeLast(99)}" else "💭 $flat"
        } else {
            ""
        }
        val metricsLine = buildMetricsLine(job, hidePreview)
        val collapsedSource = when {
            showPreview && preview.isNotEmpty() -> preview
            metricsLine.isNotEmpty() -> metricsLine
            thoughtSnippet.isNotEmpty() -> thoughtSnippet
            else -> stageMessage
        }
        val collapsedBody = if (collapsedSource.length > 80) "…${collapsedSource.takeLast(79)}" else collapsedSource
        val expandedBody = buildExpandedBody(
            job = job,
            stageMessage = stageMessage,
            metricsLine = metricsLine,
            preview = if (showPreview) preview else "",
            thoughtSnippet = thoughtSnippet,
        )
        val displayTitle = if (hidePreview) "" else job.title
        val title = if (displayTitle.isNotEmpty()) "$displayTitle · ${job.phase.title}" else job.phase.title
        val sub = buildSubText(job, hidePreview)

        val b = NotificationCompat.Builder(app, PocketRisuApp.CHANNEL_LIVE)
            .setSmallIcon(job.phase.iconRes)
            .setContentTitle(title)
            .setContentText(collapsedBody)
            .setSubText(sub)
            .setStyle(NotificationCompat.BigTextStyle().bigText(expandedBody))
            .setColor(job.phase.tint)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setContentIntent(openApp(job.jobId, job.notificationId))
            .addAction(0, "중지", stopJobIntent(job))
            // Counts up on its own: it keeps moving even when the page sends nothing.
            .setWhen(job.startedAt)
            .setShowWhen(true)
            .setUsesChronometer(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            // Live Update: Now Bar, lock screen and the status bar chip (Android 16+).
            .setRequestPromotedOngoing(true)

        if (!hidePreview && job.avatarBitmap != null) {
            b.setLargeIcon(job.avatarBitmap)
        }
        applyStageProgress(b, job.phase)
        shortChip(job)?.let { b.setShortCriticalText(it) }
        return b.build()
    }

    private fun applyStageProgress(builder: NotificationCompat.Builder, phase: Phase) {
        when (phase) {
            Phase.PREPARING -> builder.setProgress(100, 20, false)
            Phase.MEMORY -> builder.setProgress(100, 45, false)
            Phase.WAITING -> builder.setProgress(100, 60, false)
            Phase.THINKING -> builder.setProgress(100, 68, false)
            Phase.TOOL -> builder.setProgress(100, 72, false)
            Phase.WRITING -> builder.setProgress(100, 82, false)
            Phase.EXTRAS -> builder.setProgress(100, 94, false)
            Phase.RECONNECTING -> builder.setProgress(0, 0, true)
            else -> builder.setProgress(0, 0, true)
        }
    }

    private fun pipelineLine(phase: Phase): String = when (phase.stageIndex) {
        1 -> "● 1/4 준비  ○ 메모리  ○ 생성  ○ 후처리"
        2 -> "✓ 준비  ● 2/4 메모리  ○ 생성  ○ 후처리"
        3 -> "✓ 준비  ✓ 메모리  ● 3/4 ${phase.title}  ○ 후처리"
        else -> "✓ 준비  ✓ 메모리  ✓ 생성  ● 4/4 후처리"
    }

    private fun buildMetricsLine(job: Job, hidePreview: Boolean): String {
        val parts = mutableListOf<String>()
        if (job.phase == Phase.THINKING) {
            if (job.thoughtChars > 0) {
                parts.add("추론중 · ${formatCount(job.thoughtChars, job.countUnit)}")
            }
            resolveSpeedText(job)?.let { parts.add(it) }
        }
        if (job.toolName.isNotEmpty() && !hidePreview) {
            parts.add("도구: ${job.toolName}")
        }
        if (job.retryInfo.isNotEmpty()) {
            parts.add(formatRetry(job.retryInfo))
        }
        if (job.chars > 0) {
            parts.add(formatCount(job.chars, job.countUnit))
            if (job.phase == Phase.WRITING) {
                resolveSpeedText(job)?.let { parts.add(it) }
            }
        }
        if (job.thoughtChars > 0 && job.phase != Phase.THINKING) {
            parts.add("추론 ${formatCount(job.thoughtChars, job.countUnit)}")
        }
        return parts.joinToString(" · ")
    }

    private fun buildExpandedBody(
        job: Job,
        stageMessage: String,
        metricsLine: String,
        preview: String,
        thoughtSnippet: String = "",
    ): String = buildString {
        append(pipelineLine(job.phase))
        if (metricsLine.isNotEmpty()) {
            append('\n')
            append(metricsLine)
        }
        if (preview.isNotEmpty()) {
            append('\n')
            append(preview)
        } else if (thoughtSnippet.isNotEmpty()) {
            append('\n')
            append(thoughtSnippet)
        } else if (metricsLine.isEmpty()) {
            append('\n')
            append(stageMessage)
        }
    }

    private fun buildSubText(job: Job, hidePreview: Boolean): String {
        val parts = mutableListOf<String>()
        if (job.effectiveModel.isNotEmpty()) parts.add(job.effectiveModel)
        when {
            job.phase == Phase.THINKING && job.thoughtChars > 0 -> {
                parts.add("추론 ${formatCount(job.thoughtChars, job.countUnit)}")
                resolveSpeedText(job)?.let { parts.add(it) }
            }
            job.phase == Phase.TOOL && job.toolName.isNotEmpty() && !hidePreview -> {
                parts.add("도구: ${job.toolName}")
            }
            job.chars > 0 -> {
                parts.add(formatCount(job.chars, job.countUnit))
                if (job.phase == Phase.WRITING) {
                    resolveSpeedText(job)?.let { parts.add(it) }
                }
            }
        }
        if (job.retryInfo.isNotEmpty()) parts.add(formatRetry(job.retryInfo))
        return parts.joinToString(" · ")
    }

    private fun resolveSpeedText(job: Job): String? {
        val isTokens = isTokenUnit(job.countUnit)
        val unitLabel = if (isTokens) "t/s" else "자/초"
        val pm = job.pmSpeed
        if (pm != null && pm > 0) return "$pm$unitLabel"
        if (job.phase == Phase.WRITING && job.chars > 0 && job.firstTextAt > 0L) {
            val elapsedMs = SystemClock.elapsedRealtime() - job.firstTextAt
            if (elapsedMs >= 1500L) {
                val rate = (job.chars * 1000L / elapsedMs).toInt()
                if (rate > 0) return "$rate$unitLabel"
            }
        }
        return null
    }

    private fun shortChip(job: Job): String? = when (job.phase) {
        Phase.PREPARING -> "준비"
        Phase.MEMORY -> "메모리"
        Phase.THINKING -> if (job.thoughtChars > 0) {
            "추론 ${formatCompactCount(job.thoughtChars, job.countUnit)}"
        } else {
            "추론중"
        }
        Phase.TOOL -> "도구"
        Phase.WAITING -> "대기"
        Phase.WRITING -> if (job.chars > 0) formatCompactCount(job.chars, job.countUnit) else "생성중"
        Phase.EXTRAS -> "후처리"
        Phase.RECONNECTING -> if (job.retryInfo.isNotEmpty()) "재시도" else "재연결"
        else -> null
    }

    private fun notifyFinished(job: Job, phase: Phase) {
        if (!canNotify()) return
        val hidePreview = AppLock.shouldHideNotificationPreview(app)
        val tail = if (hidePreview) "" else flatten(job.preview)
        val summaryLine = if (phase == Phase.DONE) buildCompletionSummary(job) else ""
        val collapsedBody = when {
            tail.isNotEmpty() -> tail.takeLast(160)
            summaryLine.isNotEmpty() -> summaryLine
            else -> "탭해서 확인하세요."
        }
        val expandedBody = when {
            summaryLine.isNotEmpty() && tail.isNotEmpty() -> "$summaryLine\n${tail.takeLast(160)}"
            summaryLine.isNotEmpty() -> summaryLine
            tail.isNotEmpty() -> tail.takeLast(160)
            else -> "탭해서 확인하세요."
        }
        val statusLabel = if (phase == Phase.DONE) "응답 완료" else "생성 실패"
        val displayTitle = if (hidePreview) "" else job.title
        val title = if (displayTitle.isNotEmpty()) "$displayTitle · $statusLabel" else statusLabel
        val subParts = mutableListOf<String>()
        if (job.effectiveModel.isNotEmpty()) subParts.add(job.effectiveModel)
        if (job.chars > 0) subParts.add(formatCount(job.chars, job.countUnit))
        if (job.thoughtChars > 0) subParts.add("추론 ${formatCount(job.thoughtChars, job.countUnit)}")
        val doneId = nextNotificationId++
        val rerollLabel = if (phase == Phase.FAILED) "재시도" else "다시 생성"
        val builder = NotificationCompat.Builder(app, PocketRisuApp.CHANNEL_DONE)
            .setSmallIcon(R.drawable.ic_stat_cube)
            .setContentTitle(title)
            .setSubText(subParts.joinToString(" · "))
            .setContentText(collapsedBody)
            .setStyle(NotificationCompat.BigTextStyle().bigText(expandedBody))
            .setColor(phase.tint)
            .setAutoCancel(true)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setContentIntent(openApp(job.jobId, doneId))
            .addAction(0, rerollLabel, rerollJobIntent(job, doneId))
        if (!hidePreview && job.avatarBitmap != null) {
            builder.setLargeIcon(job.avatarBitmap)
        }
        try {
            NotificationManagerCompat.from(app).notify(doneId, builder.build())
        } catch (e: SecurityException) {
            Log.w(TAG, "notify refused", e)
        }
    }

    private fun buildCompletionSummary(job: Job): String {
        val monotonicMs = (SystemClock.elapsedRealtime() - job.startedElapsedRealtime).coerceAtLeast(0L)
        val wallMs = (System.currentTimeMillis() - job.startedAt).coerceAtLeast(0L)
        val elapsedMs = maxOf(monotonicMs, wallMs)
        val elapsedSec = elapsedMs / 1000.0
        val durationText = if (elapsedSec >= 60.0) {
            val mins = (elapsedSec / 60.0).toInt()
            val secs = (elapsedSec % 60.0).toInt()
            "${mins}분 ${secs}초"
        } else {
            String.format(Locale.ROOT, "%.1f초", elapsedSec.coerceAtLeast(0.1))
        }
        val parts = mutableListOf<String>()
        parts.add("⏱ $durationText")
        if (job.thoughtChars > 0) {
            parts.add("추론 ${formatCount(job.thoughtChars, job.countUnit)}")
        }
        if (job.chars > 0) {
            parts.add("출력 ${formatCount(job.chars, job.countUnit)}")
        }
        resolveAverageSpeedText(job, elapsedMs)?.let { parts.add("평균 $it") }
        return parts.joinToString(" · ")
    }

    private fun resolveAverageSpeedText(job: Job, totalElapsedMs: Long): String? {
        val isTokens = isTokenUnit(job.countUnit)
        val unitLabel = if (isTokens) "t/s" else "자/초"
        if (job.chars > 0) {
            val streamMs = if (job.firstTextAt > 0L) {
                (SystemClock.elapsedRealtime() - job.firstTextAt).coerceAtLeast(250L)
            } else {
                totalElapsedMs.coerceAtLeast(250L)
            }
            val rate = (job.chars * 1000L / streamMs).toInt()
            if (rate > 0) return "$rate$unitLabel"
        }
        val pm = job.pmSpeed
        if (pm != null && pm > 0) return "$pm$unitLabel"
        return null
    }

    private fun openApp(jobId: String, requestCode: Int): PendingIntent {
        val intent = Intent(app, MainActivity::class.java)
            .putExtra(EXTRA_OPEN_JOB_ID, jobId)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(app, requestCode, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    private fun stopJobIntent(job: Job): PendingIntent {
        val intent = Intent(app, GenerationService::class.java)
            .setAction(GenerationService.ACTION_STOP_JOB)
            .putExtra(GenerationService.EXTRA_JOB_ID, job.jobId)
        return PendingIntent.getService(app, job.notificationId + 50_000, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    private fun rerollJobIntent(job: Job, notificationId: Int): PendingIntent {
        val intent = Intent(app, GenerationActionReceiver::class.java)
            .setAction(GenerationService.ACTION_REROLL_JOB)
            .putExtra(GenerationService.EXTRA_JOB_ID, job.jobId)
            .putExtra(GenerationActionReceiver.EXTRA_NOTIFICATION_ID, notificationId)
        return PendingIntent.getBroadcast(
            app,
            notificationId + 100_000,
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    // ---- haptics & avatar helpers ----

    private fun triggerHaptic(kind: HapticKind) {
        if (!AppSettings.isHapticsEnabled(app)) return
        try {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= 31) {
                app.getSystemService(VibratorManager::class.java)?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                app.getSystemService(Vibrator::class.java)
            }
            if (vibrator == null || !vibrator.hasVibrator()) return
            val effectId = when (kind) {
                HapticKind.TRANSITION -> VibrationEffect.EFFECT_TICK
                HapticKind.DONE -> VibrationEffect.EFFECT_CLICK
                HapticKind.FAILED -> VibrationEffect.EFFECT_DOUBLE_CLICK
            }
            vibrator.vibrate(VibrationEffect.createPredefined(effectId))
        } catch (_: Exception) {}
    }

    private fun decodeCircularAvatar(raw: String): Bitmap? {
        val trimmed = raw.trim()
        val comma = trimmed.indexOf(',')
        val clean = if (trimmed.startsWith("data:", ignoreCase = true) && comma >= 0) {
            trimmed.substring(comma + 1)
        } else {
            trimmed
        }
        if (clean.isEmpty() || clean.length > MAX_AVATAR_BASE64_LEN) return null
        return try {
            val bytes = Base64.decode(clean, Base64.DEFAULT)
            if (bytes.isEmpty()) return null
            val src = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return null
            try {
                toCircularBitmap(src, AVATAR_SIZE_PX)
            } finally {
                src.recycle()
            }
        } catch (_: Exception) {
            null
        } catch (_: OutOfMemoryError) {
            null
        }
    }

    private fun toCircularBitmap(src: Bitmap, size: Int): Bitmap {
        val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        val shader = BitmapShader(src, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        val scale = size.toFloat() / minOf(src.width, src.height).coerceAtLeast(1)
        val dx = (size - src.width * scale) / 2f
        val dy = (size - src.height * scale) / 2f
        shader.setLocalMatrix(Matrix().apply {
            setScale(scale, scale)
            postTranslate(dx, dy)
        })
        paint.shader = shader
        val radius = size / 2f
        canvas.drawCircle(radius, radius, radius, paint)
        return out
    }

    // Not checkSelfPermission(POST_NOTIFICATIONS): before Android 13 that permission
    // does not exist and always reads as denied.
    private fun canNotify(): Boolean = NotificationManagerCompat.from(app).areNotificationsEnabled()

    private val recoveryTimeout = Runnable {
        for (job in jobs.values.toList()) {
            if (job.recovering) end(job.jobId, notifyPhase = null)
        }
    }

    private val watchdog = object : Runnable {
        override fun run() {
            val now = SystemClock.elapsedRealtime()
            for (job in jobs.values.toList()) {
                if (now - job.lastEvent > STALE_AFTER_MS) end(job.jobId, notifyPhase = null)
            }
            if (jobs.isNotEmpty()) main.postDelayed(this, 60_000)
        }
    }

    private fun clip(s: String) = s.takeLast(PREVIEW_CHARS)

    private fun flatten(s: String) = s.replace(Regex("\\s*\\n\\s*"), " ").trim()

    private fun formatRetry(raw: String): String {
        val trimmed = raw.trim()
        return if (trimmed.startsWith("재시도")) trimmed else "재시도 $trimmed"
    }

    private fun isTokenUnit(unit: String): Boolean {
        val u = unit.trim().lowercase(Locale.ROOT)
        return u == "t" || u == "tok" || u == "token" || u == "tokens" || u == "토큰"
    }

    /** Formats count with unit: 540t, 1,234t, 1,234자, 1.2만자. */
    private fun formatCount(n: Int, unit: String): String =
        if (isTokenUnit(unit)) {
            String.format(Locale.ROOT, "%,dt", n)
        } else if (n >= 10_000) {
            String.format(Locale.ROOT, "%.1f만자", n / 10_000.0)
        } else {
            String.format(Locale.ROOT, "%,d자", n)
        }

    /** Compact count for status bar / Now Bar chip (<= 7 chars). */
    private fun formatCompactCount(n: Int, unit: String): String =
        if (isTokenUnit(unit)) {
            if (n >= 1_000) String.format(Locale.ROOT, "%.1fk", n / 1000.0) else "${n}t"
        } else {
            if (n >= 10_000) String.format(Locale.ROOT, "%.1f만자", n / 10_000.0)
            else if (n >= 1_000) String.format(Locale.ROOT, "%.1fk", n / 1000.0)
            else "${n}자"
        }
}
