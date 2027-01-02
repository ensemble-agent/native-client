package dev.ensemble.ensemble_client.device

import android.accessibilityservice.AccessibilityService
import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Shader
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.view.RoundedCorner
import android.view.View
import android.view.WindowManager
import android.view.animation.AccelerateDecelerateInterpolator
import android.view.animation.DecelerateInterpolator

/**
 * Draws non-interactive accessibility overlays above all apps while Ensemble
 * Remote Control is active:
 *  - A soft breathing border around the screen edges while the agent is working.
 *  - A crisp cursor indicator with ripple/trail animations for taps, drags,
 *    scrolls, and accessibility node actions.
 *
 * Uses TYPE_ACCESSIBILITY_OVERLAY so no SYSTEM_ALERT_WINDOW permission is needed.
 */
class AgentVisualOverlayManager(private val service: AccessibilityService) {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val windowManager: WindowManager?
        get() = service.getSystemService(Context.WINDOW_SERVICE) as? WindowManager

    private var borderView: BreathingBorderView? = null
    private var cursorView: CursorOverlayView? = null

    @Volatile
    var borderEnabled: Boolean = true

    @Volatile
    var cursorEnabled: Boolean = true

    @Volatile
    private var isWorking: Boolean = false

    @Volatile
    private var hiddenForCapture: Boolean = false

    fun setWorking(working: Boolean) {
        isWorking = working
        mainHandler.post {
            if (working && borderEnabled) {
                showBorder()
            } else {
                hideBorder()
            }
        }
    }

    fun updatePreferences(showCursor: Boolean, showBorder: Boolean) {
        cursorEnabled = showCursor
        borderEnabled = showBorder
        mainHandler.post {
            if (!showCursor) {
                cursorView?.clearAnimationNow()
            }
            if (isWorking && showBorder) {
                showBorder()
            } else {
                hideBorder()
            }
        }
    }

    fun showTap(x: Float, y: Float, longPress: Boolean = false) {
        if (!cursorEnabled) return
        mainHandler.post {
            if (!cursorEnabled) return@post
            val view = ensureCursorView() ?: return@post
            view.triggerTap(x, y, longPress)
        }
    }

    fun showDrag(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long) {
        if (!cursorEnabled) return
        mainHandler.post {
            if (!cursorEnabled) return@post
            val view = ensureCursorView() ?: return@post
            view.triggerDrag(x1, y1, x2, y2, durationMs.coerceIn(120L, 4_000L))
        }
    }

    fun setTemporarilyHiddenForCapture(hidden: Boolean) {
        hiddenForCapture = hidden
        mainHandler.post {
            cursorView?.visibility = if (hidden) View.INVISIBLE else View.VISIBLE
            borderView?.visibility = if (hidden) View.INVISIBLE else View.VISIBLE
        }
    }

    fun destroy() {
        isWorking = false
        mainHandler.post {
            removeBorderNow()
            removeCursorNow()
        }
    }

    private fun showBorder() {
        val wm = windowManager ?: return
        val existing = borderView
        if (existing != null) {
            existing.visibility = if (hiddenForCapture) View.INVISIBLE else View.VISIBLE
            existing.startBreathing(reducedMotion = isReducedMotionEnabled())
            return
        }
        val view = BreathingBorderView(service).apply {
            alpha = 0f
            visibility = if (hiddenForCapture) View.INVISIBLE else View.VISIBLE
        }
        try {
            wm.addView(view, buildOverlayParams())
            borderView = view
            view.startBreathing(reducedMotion = isReducedMotionEnabled())
            view.animate().alpha(1f).setDuration(220L).start()
        } catch (_: Throwable) {
            borderView = null
        }
    }

    private fun hideBorder() {
        val view = borderView ?: return
        view.animate().cancel()
        view.animate()
            .alpha(0f)
            .setDuration(260L)
            .setListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) {
                    if (!isWorking || !borderEnabled) {
                        removeBorderNow()
                    }
                }
            })
            .start()
    }

    private fun removeBorderNow() {
        val view = borderView ?: return
        borderView = null
        view.stopBreathing()
        view.animate().cancel()
        try {
            windowManager?.removeViewImmediate(view)
        } catch (_: Throwable) {}
    }

    private fun ensureCursorView(): CursorOverlayView? {
        val existing = cursorView
        if (existing != null) {
            existing.visibility = if (hiddenForCapture) View.INVISIBLE else View.VISIBLE
            return existing
        }
        val wm = windowManager ?: return null
        val view = CursorOverlayView(service) {
            if (!it.hasActiveEffects()) {
                removeCursorNow()
            }
        }.apply {
            visibility = if (hiddenForCapture) View.INVISIBLE else View.VISIBLE
        }
        return try {
            wm.addView(view, buildOverlayParams())
            cursorView = view
            view
        } catch (_: Throwable) {
            cursorView = null
            null
        }
    }

    private fun removeCursorNow() {
        val view = cursorView ?: return
        cursorView = null
        view.clearAnimationNow()
        try {
            windowManager?.removeViewImmediate(view)
        } catch (_: Throwable) {}
    }

    private fun buildOverlayParams(): WindowManager.LayoutParams {
        val flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
            WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED
        return WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            flags,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
    }

    private fun isReducedMotionEnabled(): Boolean {
        return try {
            Settings.Global.getFloat(
                service.contentResolver,
                Settings.Global.ANIMATOR_DURATION_SCALE,
                1f,
            ) == 0f
        } catch (_: Throwable) {
            false
        }
    }

    private class BreathingBorderView(context: Context) : View(context) {
        private val density = context.resources.displayMetrics.density
        private fun dp(v: Float): Float = v * density

        private val glowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = dp(11f)
        }
        private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = dp(3.5f)
        }
        private val bounds = RectF()
        private var breathValue = 0.5f
        private var cornerRadiusPx = dp(28f)
        private var animator: ValueAnimator? = null

        override fun onAttachedToWindow() {
            super.onAttachedToWindow()
            updateCornerRadiusFromInsets()
        }

        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            super.onSizeChanged(w, h, oldw, oldh)
            if (w > 0 && h > 0) {
                val gradient = LinearGradient(
                    0f,
                    0f,
                    w.toFloat(),
                    h.toFloat(),
                    intArrayOf(COLOR_CYAN, COLOR_MINT, COLOR_CYAN),
                    floatArrayOf(0f, 0.5f, 1f),
                    Shader.TileMode.CLAMP,
                )
                glowPaint.shader = gradient
                strokePaint.shader = gradient
                updateCornerRadiusFromInsets()
            }
        }

        private fun updateCornerRadiusFromInsets() {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val insets = rootWindowInsets
                val topLeft = insets?.getRoundedCorner(RoundedCorner.POSITION_TOP_LEFT)?.radius ?: 0
                val topRight = insets?.getRoundedCorner(RoundedCorner.POSITION_TOP_RIGHT)?.radius ?: 0
                val measured = maxOf(topLeft, topRight).toFloat()
                if (measured > 0f) {
                    cornerRadiusPx = measured
                }
            }
        }

        fun startBreathing(reducedMotion: Boolean) {
            if (reducedMotion) {
                stopBreathing()
                breathValue = 0.55f
                invalidate()
                return
            }
            if (animator?.isRunning == true) return
            animator = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 1650L
                repeatCount = ValueAnimator.INFINITE
                repeatMode = ValueAnimator.REVERSE
                interpolator = AccelerateDecelerateInterpolator()
                addUpdateListener {
                    breathValue = it.animatedValue as Float
                    invalidate()
                }
                start()
            }
        }

        fun stopBreathing() {
            animator?.cancel()
            animator = null
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            if (width <= 0 || height <= 0) return

            val glowAlpha = ((0.16f + 0.24f * breathValue) * 255f).toInt().coerceIn(0, 255)
            val strokeAlpha = ((0.42f + 0.48f * breathValue) * 255f).toInt().coerceIn(0, 255)
            glowPaint.alpha = glowAlpha
            strokePaint.alpha = strokeAlpha

            val glowInset = glowPaint.strokeWidth / 2f
            bounds.set(glowInset, glowInset, width - glowInset, height - glowInset)
            canvas.drawRoundRect(bounds, cornerRadiusPx, cornerRadiusPx, glowPaint)

            val strokeInset = strokePaint.strokeWidth / 2f
            bounds.set(strokeInset, strokeInset, width - strokeInset, height - strokeInset)
            canvas.drawRoundRect(bounds, cornerRadiusPx, cornerRadiusPx, strokePaint)
        }
    }

    private class CursorOverlayView(
        context: Context,
        private val onIdle: (CursorOverlayView) -> Unit,
    ) : View(context) {
        private val density = context.resources.displayMetrics.density
        private fun dp(v: Float): Float = v * density

        private data class TapEffect(
            var x: Float,
            var y: Float,
            var progress: Float = 0f,
            val longPress: Boolean = false,
            var animator: ValueAnimator? = null,
        )

        private data class DragEffect(
            val x1: Float,
            val y1: Float,
            val x2: Float,
            val y2: Float,
            var moveProgress: Float = 0f,
            var fadeAlpha: Float = 1f,
            var animator: ValueAnimator? = null,
        )

        private val taps = mutableListOf<TapEffect>()
        private var drag: DragEffect? = null

        private val rippleFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = COLOR_CYAN
        }
        private val rippleStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = dp(2.2f)
            color = COLOR_CYAN
        }
        private val cursorShadowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = Color.argb(95, 0, 0, 0)
        }
        private val cursorFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = Color.WHITE
        }
        private val cursorAccentPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = dp(2f)
            color = COLOR_CYAN
        }
        private val trailPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = dp(4f)
            strokeCap = Paint.Cap.ROUND
            color = COLOR_CYAN
        }
        private val pointerPath = Path()

        fun hasActiveEffects(): Boolean = taps.isNotEmpty() || drag != null

        fun triggerTap(x: Float, y: Float, longPress: Boolean) {
            val effect = TapEffect(x = x, y = y, longPress = longPress)
            taps.add(effect)
            if (taps.size > 6) {
                taps.removeAt(0).animator?.cancel()
            }
            val duration = if (longPress) 760L else 480L
            effect.animator = ValueAnimator.ofFloat(0f, 1f).apply {
                this.duration = duration
                interpolator = DecelerateInterpolator()
                addUpdateListener {
                    effect.progress = it.animatedValue as Float
                    invalidate()
                }
                addListener(object : AnimatorListenerAdapter() {
                    override fun onAnimationEnd(animation: Animator) {
                        taps.remove(effect)
                        invalidate()
                        if (!hasActiveEffects()) {
                            onIdle(this@CursorOverlayView)
                        }
                    }
                })
                start()
            }
            invalidate()
        }

        fun triggerDrag(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long) {
            drag?.animator?.cancel()
            val effect = DragEffect(x1, y1, x2, y2)
            drag = effect
            val totalDuration = durationMs + 320L
            val moveRatio = durationMs.toFloat() / totalDuration.toFloat()
            effect.animator = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = totalDuration
                interpolator = AccelerateDecelerateInterpolator()
                addUpdateListener {
                    val v = it.animatedValue as Float
                    effect.moveProgress = (v / moveRatio).coerceIn(0f, 1f)
                    effect.fadeAlpha = if (v <= moveRatio) {
                        1f
                    } else {
                        (1f - ((v - moveRatio) / (1f - moveRatio))).coerceIn(0f, 1f)
                    }
                    invalidate()
                }
                addListener(object : AnimatorListenerAdapter() {
                    override fun onAnimationEnd(animation: Animator) {
                        if (drag === effect) {
                            drag = null
                        }
                        invalidate()
                        if (!hasActiveEffects()) {
                            onIdle(this@CursorOverlayView)
                        }
                    }
                })
                start()
            }
            invalidate()
        }

        fun clearAnimationNow() {
            for (t in taps) {
                t.animator?.cancel()
            }
            taps.clear()
            drag?.animator?.cancel()
            drag = null
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)

            drag?.let { d ->
                val curX = d.x1 + (d.x2 - d.x1) * d.moveProgress
                val curY = d.y1 + (d.y2 - d.y1) * d.moveProgress
                trailPaint.alpha = (165 * d.fadeAlpha).toInt().coerceIn(0, 255)
                canvas.drawLine(d.x1, d.y1, curX, curY, trailPaint)

                rippleFillPaint.alpha = (52 * d.fadeAlpha).toInt().coerceIn(0, 255)
                canvas.drawCircle(curX, curY, dp(16f), rippleFillPaint)

                drawCursorPointer(canvas, curX, curY, d.fadeAlpha)
            }

            for (t in taps) {
                val p = t.progress
                val fade = (1f - p).coerceIn(0f, 1f)
                val maxRadius = if (t.longPress) dp(42f) else dp(32f)
                val radius = dp(8f) + (maxRadius - dp(8f)) * p

                rippleFillPaint.alpha = (60 * fade * fade).toInt().coerceIn(0, 255)
                canvas.drawCircle(t.x, t.y, radius, rippleFillPaint)

                rippleStrokePaint.alpha = (220 * fade).toInt().coerceIn(0, 255)
                rippleStrokePaint.strokeWidth = dp(2.4f) * (0.65f + 0.35f * fade)
                canvas.drawCircle(t.x, t.y, radius, rippleStrokePaint)

                // Keep cursor crisp during initial tap impact then gently fade away.
                val cursorAlpha = if (p < 0.55f) 1f else ((1f - p) / 0.45f).coerceIn(0f, 1f)
                drawCursorPointer(canvas, t.x, t.y, cursorAlpha)
            }
        }

        private fun drawCursorPointer(canvas: Canvas, x: Float, y: Float, alpha: Float) {
            val a = (255 * alpha).toInt().coerceIn(0, 255)
            // Tiny contact dot right at the exact tap coordinate
            cursorShadowPaint.alpha = (95 * alpha).toInt().coerceIn(0, 255)
            canvas.drawCircle(x, y + dp(1.5f), dp(5.5f), cursorShadowPaint)

            cursorFillPaint.alpha = a
            canvas.drawCircle(x, y, dp(4.5f), cursorFillPaint)

            cursorAccentPaint.alpha = a
            canvas.drawCircle(x, y, dp(4.5f), cursorAccentPaint)

            // Crisp pointer arrow anchored at (x, y)
            pointerPath.reset()
            pointerPath.moveTo(x, y)
            pointerPath.lineTo(x, y + dp(20f))
            pointerPath.lineTo(x + dp(5.2f), y + dp(15.2f))
            pointerPath.lineTo(x + dp(9.5f), y + dp(21.5f))
            pointerPath.lineTo(x + dp(12.2f), y + dp(19.8f))
            pointerPath.lineTo(x + dp(8f), y + dp(13.8f))
            pointerPath.lineTo(x + dp(14.2f), y + dp(13.6f))
            pointerPath.close()

            canvas.save()
            canvas.translate(dp(1f), dp(2f))
            canvas.drawPath(pointerPath, cursorShadowPaint)
            canvas.restore()

            canvas.drawPath(pointerPath, cursorFillPaint)
            cursorAccentPaint.strokeWidth = dp(1.5f)
            canvas.drawPath(pointerPath, cursorAccentPaint)
            cursorAccentPaint.strokeWidth = dp(2f)
        }
    }

    companion object {
        private const val COLOR_CYAN = 0xFF38BDF8.toInt()
        private const val COLOR_MINT = 0xFF10B981.toInt()
    }
}
