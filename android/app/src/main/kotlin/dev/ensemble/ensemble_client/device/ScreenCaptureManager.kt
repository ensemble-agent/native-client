package dev.ensemble.ensemble_client.device

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.DisplayMetrics
import android.view.Display
import android.view.WindowManager
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt

data class CapturedFrame(
    val bytes: ByteArray,
    val width: Int,
    val height: Int,
    val screenWidth: Int,
    val screenHeight: Int,
    val scale: Double,
    val display: Int,
    val mimeType: String = "image/jpeg",
)

data class ScreenMetrics(
    val width: Int,
    val height: Int,
    val densityDpi: Int,
)

class ScreenCaptureManager(private val appContext: Context) {

    private val lock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val captureThread = HandlerThread("EnsembleScreenCapture").apply { start() }
    private val captureHandler = Handler(captureThread.looper)

    private var pendingResultCode: Int? = null
    private var pendingResultData: Intent? = null
    private var pendingConsentCallback: ((Boolean) -> Unit)? = null

    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var lastBitmap: Bitmap? = null
    private var virtualDisplayWidth: Int = 0
    private var virtualDisplayHeight: Int = 0
    private var virtualDisplayDpi: Int = 0
    private val pendingCaptureQueue = ArrayDeque<CaptureRequest>()
    private var captureInFlight = false

    private data class CaptureRequest(
        val metrics: ScreenMetrics,
        val displayId: Int,
        val maxWidth: Int,
        val callback: (Result<CapturedFrame>) -> Unit,
    )

    @Volatile
    var onProjectionStopped: (() -> Unit)? = null

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            releaseProjection()
            onProjectionStopped?.invoke()
        }
    }

    fun hasMediaProjectionConsent(): Boolean {
        synchronized(lock) {
            return mediaProjection != null ||
                (pendingResultCode == Activity.RESULT_OK && pendingResultData != null)
        }
    }

    fun requestConsent(activity: Activity, onResult: (Boolean) -> Unit) {
        val mpm = appContext.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        if (mpm == null) {
            onResult(false)
            return
        }
        synchronized(lock) {
            pendingConsentCallback?.invoke(false)
            pendingConsentCallback = onResult
        }
        activity.startActivityForResult(
            mpm.createScreenCaptureIntent(),
            REQUEST_CODE_MEDIA_PROJECTION,
        )
    }

    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_MEDIA_PROJECTION) return false
        val cb: ((Boolean) -> Unit)?
        val granted = resultCode == Activity.RESULT_OK && data != null
        synchronized(lock) {
            if (granted) {
                pendingResultCode = resultCode
                pendingResultData = data
            } else {
                pendingResultCode = null
                pendingResultData = null
            }
            cb = pendingConsentCallback
            pendingConsentCallback = null
        }
        cb?.invoke(granted)
        return true
    }

    fun releaseProjection() {
        synchronized(lock) {
            try {
                virtualDisplay?.release()
            } catch (_: Throwable) {}
            virtualDisplay = null
            try {
                imageReader?.setOnImageAvailableListener(null, null)
                imageReader?.close()
            } catch (_: Throwable) {}
            imageReader = null
            lastBitmap?.recycle()
            lastBitmap = null
            virtualDisplayWidth = 0
            virtualDisplayHeight = 0
            virtualDisplayDpi = 0
            try {
                mediaProjection?.unregisterCallback(projectionCallback)
            } catch (_: Throwable) {}
            try {
                mediaProjection?.stop()
            } catch (_: Throwable) {}
            mediaProjection = null
            pendingResultCode = null
            pendingResultData = null
        }
    }

    fun getScreenMetrics(displayId: Int = Display.DEFAULT_DISPLAY): ScreenMetrics? {
        val dm = appContext.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager ?: return null
        val display = dm.getDisplay(displayId) ?: return null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val displayContext = appContext.createDisplayContext(display)
                val metricsContext = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    appContext.createWindowContext(
                        display,
                        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                        null,
                    )
                } else {
                    displayContext
                }
                val wm = metricsContext.getSystemService(WindowManager::class.java)
                if (wm != null) {
                    val bounds = wm.maximumWindowMetrics.bounds
                    val densityDpi = displayContext.resources.configuration.densityDpi
                    if (bounds.width() > 0 && bounds.height() > 0) {
                        return ScreenMetrics(
                            width = bounds.width(),
                            height = bounds.height(),
                            densityDpi = if (densityDpi > 0) densityDpi else DisplayMetrics.DENSITY_DEFAULT,
                        )
                    }
                }
            } catch (_: Throwable) {
                // Fall back to Display.getRealSize/getRealMetrics below.
            }
        }
        val size = Point()
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        display.getRealSize(size)
        @Suppress("DEPRECATION")
        display.getRealMetrics(metrics)
        if (size.x <= 0 || size.y <= 0) return null
        return ScreenMetrics(
            width = size.x,
            height = size.y,
            densityDpi = metrics.densityDpi.takeIf { it > 0 } ?: DisplayMetrics.DENSITY_DEFAULT,
        )
    }

    fun capture(
        displayId: Int,
        maxWidth: Int,
        callback: (Result<CapturedFrame>) -> Unit,
    ) {
        val metrics = getScreenMetrics(displayId)
        if (metrics == null) {
            callback(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.INVALID_ARGS,
                        "Display $displayId not found.",
                    ),
                ),
            )
            return
        }
        val safeMaxWidth = maxWidth.coerceAtLeast(1)

        if (hasMediaProjectionConsent() && displayId == Display.DEFAULT_DISPLAY) {
            captureWithMediaProjection(metrics, displayId, safeMaxWidth) { projRes ->
                if (projRes.isFailure &&
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                    EnsembleAccessibilityService.instance != null
                ) {
                    captureWithAccessibility(metrics, displayId, safeMaxWidth, callback)
                } else {
                    callback(projRes)
                }
            }
            return
        }

        val accessibility = EnsembleAccessibilityService.instance
        if (displayId == Display.DEFAULT_DISPLAY &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            accessibility != null
        ) {
            captureWithAccessibility(metrics, displayId, safeMaxWidth, callback)
            return
        }

        callback(
            Result.failure(
                DeviceToolException(
                    DeviceErrorCodes.CAPABILITY_DISABLED,
                    "Screen capture permission is not granted.",
                ),
            ),
        )
    }

    private fun captureWithAccessibility(
        metrics: ScreenMetrics,
        displayId: Int,
        maxWidth: Int,
        callback: (Result<CapturedFrame>) -> Unit,
    ) {
        val accessibility = EnsembleAccessibilityService.instance
        if (accessibility == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            callback(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.CAPABILITY_DISABLED,
                        "Screen capture permission is not granted.",
                    ),
                ),
            )
            return
        }
        accessibility.takeAccessibilityScreenshot { res ->
            res.fold(
                onSuccess = { bitmap ->
                    try {
                        val frame = encodeFrame(
                            source = bitmap,
                            screenWidth = metrics.width,
                            screenHeight = metrics.height,
                            maxWidth = maxWidth,
                            displayId = displayId,
                        )
                        callback(Result.success(frame))
                    } catch (t: Throwable) {
                        callback(
                            Result.failure(
                                DeviceToolException(
                                    DeviceErrorCodes.EXECUTION_FAILED,
                                    t.message ?: "Failed to encode screenshot.",
                                ),
                            ),
                        )
                    } finally {
                        bitmap.recycle()
                    }
                },
                onFailure = { err -> callback(Result.failure(err)) },
            )
        }
    }

    private fun captureWithMediaProjection(
        metrics: ScreenMetrics,
        displayId: Int,
        maxWidth: Int,
        callback: (Result<CapturedFrame>) -> Unit,
    ) {
        captureHandler.post {
            pendingCaptureQueue.addLast(CaptureRequest(metrics, displayId, maxWidth, callback))
            drainCaptureQueue()
        }
    }

    private fun drainCaptureQueue() {
        if (captureInFlight) return
        val request = pendingCaptureQueue.removeFirstOrNull() ?: return
        captureInFlight = true
        executeSingleProjectionCapture(request) { result ->
            captureInFlight = false
            request.callback(result)
            captureHandler.post { drainCaptureQueue() }
        }
    }

    private fun executeSingleProjectionCapture(
        request: CaptureRequest,
        finish: (Result<CapturedFrame>) -> Unit,
    ) {
        val metrics = request.metrics
        val displayId = request.displayId
        val maxWidth = request.maxWidth
        try {
            val projection = ensureProjection()
            if (projection == null) {
                finish(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.CAPABILITY_DISABLED,
                            "MediaProjection consent is not available.",
                        ),
                    ),
                )
                return
            }

            val reader = ensureVirtualDisplayAndReader(projection, metrics)
            if (reader == null) {
                finish(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.EXECUTION_FAILED,
                            "Failed to create VirtualDisplay.",
                        ),
                    ),
                )
                return
            }

            val immediate = try {
                reader.acquireLatestImage()
            } catch (_: Throwable) {
                null
            }
            if (immediate != null) {
                finish(decodeAndCacheImage(immediate, metrics, maxWidth, displayId))
                return
            }

            val hasCached = synchronized(lock) {
                lastBitmap != null &&
                    lastBitmap?.width == metrics.width &&
                    lastBitmap?.height == metrics.height
            }
            val waitMs = if (hasCached) STATIC_SCREEN_WAIT_MS else CAPTURE_TIMEOUT_MS
            val completed = AtomicBoolean(false)

            val timeoutRunnable = Runnable {
                if (!completed.compareAndSet(false, true)) return@Runnable
                clearReaderListenerSafe(reader)
                val cachedCopy = synchronized(lock) {
                    lastBitmap?.takeIf {
                        it.width == metrics.width && it.height == metrics.height
                    }?.copy(Bitmap.Config.ARGB_8888, false)
                }
                if (cachedCopy != null) {
                    try {
                        val frame = encodeFrame(
                            source = cachedCopy,
                            screenWidth = metrics.width,
                            screenHeight = metrics.height,
                            maxWidth = maxWidth,
                            displayId = displayId,
                        )
                        finish(Result.success(frame))
                    } catch (t: Throwable) {
                        finish(
                            Result.failure(
                                DeviceToolException(
                                    DeviceErrorCodes.EXECUTION_FAILED,
                                    t.message ?: "Failed to encode cached frame.",
                                ),
                            ),
                        )
                    } finally {
                        cachedCopy.recycle()
                    }
                } else {
                    finish(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.TIMEOUT,
                                "Timed out waiting for screen capture frame.",
                            ),
                        ),
                    )
                }
            }

            try {
                reader.setOnImageAvailableListener(
                    { r ->
                        if (completed.get()) return@setOnImageAvailableListener
                        val img = try {
                            r.acquireLatestImage()
                        } catch (_: Throwable) {
                            null
                        } ?: return@setOnImageAvailableListener
                        if (!completed.compareAndSet(false, true)) {
                            img.close()
                            return@setOnImageAvailableListener
                        }
                        captureHandler.removeCallbacks(timeoutRunnable)
                        clearReaderListenerSafe(r)
                        finish(decodeAndCacheImage(img, metrics, maxWidth, displayId))
                    },
                    captureHandler,
                )
            } catch (e: IllegalStateException) {
                if (completed.compareAndSet(false, true)) {
                    finish(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.EXECUTION_FAILED,
                                e.message ?: "Screen capture ImageReader closed.",
                            ),
                        ),
                    )
                }
                return
            }
            captureHandler.postDelayed(timeoutRunnable, waitMs)
        } catch (se: SecurityException) {
            releaseProjection()
            finish(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.CAPABILITY_DISABLED,
                        se.message ?: "MediaProjection permission revoked.",
                    ),
                ),
            )
        } catch (t: Throwable) {
            finish(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.EXECUTION_FAILED,
                        t.message ?: "MediaProjection capture failed.",
                    ),
                ),
            )
        }
    }

    private fun clearReaderListenerSafe(reader: ImageReader) {
        val isActive = synchronized(lock) { reader === imageReader }
        if (!isActive) return
        try {
            reader.setOnImageAvailableListener(null, null)
        } catch (_: IllegalStateException) {
        }
    }

    private fun decodeAndCacheImage(
        image: Image,
        metrics: ScreenMetrics,
        maxWidth: Int,
        displayId: Int,
    ): Result<CapturedFrame> {
        var bitmap: Bitmap? = null
        return try {
            bitmap = imageToBitmap(image)
            val cacheCopy = bitmap.copy(Bitmap.Config.ARGB_8888, false)
            synchronized(lock) {
                lastBitmap?.recycle()
                lastBitmap = cacheCopy
            }
            val frame = encodeFrame(
                source = bitmap,
                screenWidth = metrics.width,
                screenHeight = metrics.height,
                maxWidth = maxWidth,
                displayId = displayId,
            )
            Result.success(frame)
        } catch (t: Throwable) {
            Result.failure(
                DeviceToolException(
                    DeviceErrorCodes.EXECUTION_FAILED,
                    t.message ?: "Failed to encode captured frame.",
                ),
            )
        } finally {
            bitmap?.recycle()
            image.close()
        }
    }

    private fun ensureProjection(): MediaProjection? {
        val needsPromotion = synchronized(lock) {
            if (mediaProjection != null) return mediaProjection
            val code = pendingResultCode ?: return null
            val data = pendingResultData ?: return null
            code == Activity.RESULT_OK && data != null
        }
        if (!needsPromotion) return null

        // Promote foreground service outside lock so main thread releaseProjection() cannot deadlock.
        DeviceForegroundService.ensureRunningForProjection(appContext)

        synchronized(lock) {
            mediaProjection?.let { return it }
            val code = pendingResultCode ?: return null
            val data = pendingResultData ?: return null
            if (code != Activity.RESULT_OK) return null

            val mpm = appContext.getSystemService(Context.MEDIA_PROJECTION_SERVICE)
                as? MediaProjectionManager ?: return null
            val created = mpm.getMediaProjection(code, data) ?: return null
            created.registerCallback(projectionCallback, mainHandler)
            mediaProjection = created
            pendingResultCode = null
            pendingResultData = null
            return created
        }
    }

    private fun ensureVirtualDisplayAndReader(
        projection: MediaProjection,
        metrics: ScreenMetrics,
    ): ImageReader? {
        synchronized(lock) {
            val existingVd = virtualDisplay
            val existingReader = imageReader
            if (existingVd != null && existingReader != null) {
                if (virtualDisplayWidth == metrics.width &&
                    virtualDisplayHeight == metrics.height &&
                    virtualDisplayDpi == metrics.densityDpi
                ) {
                    return existingReader
                }
                existingReader.setOnImageAvailableListener(null, null)
                existingReader.close()
                lastBitmap?.recycle()
                lastBitmap = null

                val nextReader = ImageReader.newInstance(
                    metrics.width,
                    metrics.height,
                    PixelFormat.RGBA_8888,
                    2,
                )
                existingVd.resize(metrics.width, metrics.height, metrics.densityDpi)
                existingVd.surface = nextReader.surface
                imageReader = nextReader
                virtualDisplayWidth = metrics.width
                virtualDisplayHeight = metrics.height
                virtualDisplayDpi = metrics.densityDpi
                return nextReader
            }

            val reader = ImageReader.newInstance(
                metrics.width,
                metrics.height,
                PixelFormat.RGBA_8888,
                2,
            )
            val created = projection.createVirtualDisplay(
                "EnsembleRemoteCapture",
                metrics.width,
                metrics.height,
                metrics.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface,
                null,
                captureHandler,
            )
            if (created == null) {
                reader.close()
                return null
            }
            virtualDisplay = created
            imageReader = reader
            virtualDisplayWidth = metrics.width
            virtualDisplayHeight = metrics.height
            virtualDisplayDpi = metrics.densityDpi
            return reader
        }
    }

    private fun imageToBitmap(image: Image): Bitmap {
        val width = image.width
        val height = image.height
        val plane = image.planes[0]
        val buffer = plane.buffer
        buffer.rewind()
        val pixelStride = plane.pixelStride
        val rowStride = plane.rowStride
        val rowPadding = (rowStride - pixelStride * width).coerceAtLeast(0)
        val paddedWidth = width + (if (pixelStride > 0) rowPadding / pixelStride else 0)
        val fullBitmap = Bitmap.createBitmap(paddedWidth, height, Bitmap.Config.ARGB_8888)
        fullBitmap.copyPixelsFromBuffer(buffer)
        return if (paddedWidth == width) {
            fullBitmap
        } else {
            val cropped = Bitmap.createBitmap(fullBitmap, 0, 0, width, height)
            fullBitmap.recycle()
            cropped
        }
    }

    private fun encodeFrame(
        source: Bitmap,
        screenWidth: Int,
        screenHeight: Int,
        maxWidth: Int,
        displayId: Int,
    ): CapturedFrame {
        var current: Bitmap = source
        var ownsCurrent = false
        try {
            if (current.width > maxWidth) {
                val targetW = maxWidth
                val targetH = (current.height * (maxWidth.toDouble() / current.width))
                    .roundToInt()
                    .coerceAtLeast(1)
                val scaled = Bitmap.createScaledBitmap(current, targetW, targetH, true)
                if (ownsCurrent && scaled !== current) current.recycle()
                current = scaled
                ownsCurrent = true
            }

            var bytes = compressJpeg(current, 85)
            val qualities = intArrayOf(70, 55, 40)
            for (q in qualities) {
                if (bytes.size <= MAX_JPEG_BYTES) break
                bytes = compressJpeg(current, q)
            }

            var downscaleAttempts = 0
            while (bytes.size > MAX_JPEG_BYTES && downscaleAttempts < 3 && current.width > 160) {
                downscaleAttempts++
                val nextW = (current.width * 0.75).roundToInt().coerceAtLeast(1)
                val nextH = (current.height * 0.75).roundToInt().coerceAtLeast(1)
                val nextBitmap = Bitmap.createScaledBitmap(current, nextW, nextH, true)
                if (ownsCurrent && nextBitmap !== current) current.recycle()
                current = nextBitmap
                ownsCurrent = true
                bytes = compressJpeg(current, 60)
                if (bytes.size > MAX_JPEG_BYTES) {
                    bytes = compressJpeg(current, 45)
                }
            }

            val scale = if (screenWidth > 0) {
                current.width.toDouble() / screenWidth.toDouble()
            } else {
                1.0
            }
            return CapturedFrame(
                bytes = bytes,
                width = current.width,
                height = current.height,
                screenWidth = screenWidth,
                screenHeight = screenHeight,
                scale = scale,
                display = displayId,
            )
        } finally {
            if (ownsCurrent) {
                current.recycle()
            }
        }
    }

    private fun compressJpeg(bitmap: Bitmap, quality: Int): ByteArray {
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
        return out.toByteArray()
    }

    companion object {
        const val REQUEST_CODE_MEDIA_PROJECTION = 9201
        private const val CAPTURE_TIMEOUT_MS = 2_500L
        private const val STATIC_SCREEN_WAIT_MS = 250L
        private const val MAX_JPEG_BYTES = 1_500_000
    }
}
