package dev.ensemble.ensemble_client.assistant

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.AnimatorSet
import android.animation.ObjectAnimator
import android.animation.ValueAnimator
import android.app.ActivityOptions
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.service.voice.VoiceInteractionSession
import android.text.Editable
import android.text.TextUtils
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import android.view.animation.PathInterpolator
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.PopupWindow
import android.widget.ScrollView
import android.widget.TextView
import dev.ensemble.ensemble_client.EnsembleApplication
import dev.ensemble.ensemble_client.MainActivity
import dev.ensemble.ensemble_client.PendingAssistantPrompt
import dev.ensemble.ensemble_client.R
import org.json.JSONArray
import java.io.File
import java.io.FileOutputStream

private data class AssistantModelOption(
    val id: String,
    val displayName: String,
    val groupKey: String = "other",
    val groupLabel: String = "Other",
    val groupOrder: Int = 999,
)

private data class AssistantModelGroup(
    val key: String,
    val label: String,
    val order: Int,
    val models: List<AssistantModelOption>,
)

class EnsembleVoiceInteractionSession(context: Context) : VoiceInteractionSession(context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var latestScreenshot: Bitmap? = null
    private var screenshotAttached = false
    private var isDarkMode = true

    private var rootContainer: FrameLayout? = null
    private var cardContainer: LinearLayout? = null
    private var auraGlowView: View? = null
    private var screenshotChip: LinearLayout? = null
    private var screenshotPreviewImg: ImageView? = null
    private var screenshotBtn: LinearLayout? = null
    private var screenshotIconView: ScreenCaptureIconView? = null
    private var screenshotLabelView: TextView? = null
    private var promptInput: EditText? = null
    private var sendBtn: FrameLayout? = null
    private var modelPillText: TextView? = null
    private var statusHintText: TextView? = null

    private var models: List<AssistantModelOption> = emptyList()
    private var selectedModelId: String = ""
    private var isConfigured = false
    private var autoAttachScreen = false
    private var autoFocusKeyboard = true
    private var hapticsEnabled = true
    private var quickChipsEnabled = true
    private var submittedAlready = false
    private var quickChipsRow: HorizontalScrollView? = null

    private val appleEase = PathInterpolator(0.22f, 1.0f, 0.36f, 1.0f)

    override fun onShow(args: Bundle?, showFlags: Int) {
        super.onShow(args, showFlags)
        submittedAlready = false
        screenshotAttached = false
        // Ensure Flutter engine is warm in background while user interacts with overlay
        mainHandler.post {
            try {
                EnsembleApplication.ensureWarmEngine(context)
            } catch (_: Throwable) {
            }
        }
        window?.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        reloadConfiguration()
        if (isConfigured && autoAttachScreen && latestScreenshot != null && !screenshotAttached) {
            toggleScreenshotAttachment(forceOff = false, haptic = false)
        }
        animateEntrance()
    }

    override fun onHandleScreenshot(screenshot: Bitmap?) {
        super.onHandleScreenshot(screenshot)
        if (screenshot != null) {
            latestScreenshot = screenshot
            if (isConfigured && autoAttachScreen && !screenshotAttached) {
                mainHandler.post {
                    if (!screenshotAttached && latestScreenshot != null) {
                        toggleScreenshotAttachment(forceOff = false, haptic = false)
                    }
                }
            }
        }
    }

    override fun onCreateContentView(): View {
        reloadConfiguration()
        val bgColor = if (isDarkMode) Color.parseColor("#212121") else Color.parseColor("#FFFFFF")
        val surfaceColor = if (isDarkMode) Color.parseColor("#2F2F2F") else Color.parseColor("#F4F4F4")
        val borderColor = if (isDarkMode) Color.parseColor("#26FFFFFF") else Color.parseColor("#1A000000")
        val textColor = if (isDarkMode) Color.parseColor("#ECECEC") else Color.parseColor("#0D0D0D")
        val secondaryColor = if (isDarkMode) Color.parseColor("#B4B4B4") else Color.parseColor("#5D5D5D")
        val mutedColor = if (isDarkMode) Color.parseColor("#8E8E8E") else Color.parseColor("#8F8F8F")

        val root = FrameLayout(context).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.parseColor("#66000000"))
            setOnClickListener { dismissWithAnimation() }
        }
        rootContainer = root

        // Subtle Mint -> Cyan -> Indigo aura bar beneath the overlay card
        val aura = View(context).apply {
            background = GradientDrawable(
                GradientDrawable.Orientation.LEFT_RIGHT,
                intArrayOf(
                    Color.parseColor("#5510B981"),
                    Color.parseColor("#5506B6D4"),
                    Color.parseColor("#556366F1"),
                ),
            ).apply {
                cornerRadius = dp(28).toFloat()
            }
            alpha = 0f
        }
        auraGlowView = aura
        root.addView(
            aura,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                dp(8),
                Gravity.BOTTOM,
            ).apply {
                leftMargin = dp(28)
                rightMargin = dp(28)
                bottomMargin = dp(18)
            },
        )

        val card = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(14), dp(16), dp(16))
            background = GradientDrawable().apply {
                setColor(bgColor)
                cornerRadius = dp(28).toFloat()
                setStroke(dp(1), borderColor)
            }
            elevation = dp(18).toFloat()
            isClickable = true
            isFocusable = true
            alpha = 0f
            translationY = dp(48).toFloat()
            scaleX = 0.94f
            scaleY = 0.94f
        }
        cardContainer = card

        if (!isConfigured) {
            card.addView(buildUnconfiguredView(textColor, secondaryColor, bgColor))
        } else {
            card.addView(buildHeaderRow(surfaceColor, borderColor, textColor, secondaryColor))
            card.addView(buildScreenshotChip(surfaceColor, borderColor, textColor, mutedColor))
            card.addView(buildStatusHint(mutedColor))
            card.addView(buildQuickChipsRow(surfaceColor, borderColor, secondaryColor))
            card.addView(buildPromptBar(surfaceColor, borderColor, textColor, secondaryColor, mutedColor, bgColor))
        }

        root.addView(
            card,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM,
            ).apply {
                leftMargin = dp(12)
                rightMargin = dp(12)
                bottomMargin = dp(14)
            },
        )

        root.setOnApplyWindowInsetsListener { _, insets ->
            val bottomInset = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                insets.getInsets(WindowInsets.Type.ime() or WindowInsets.Type.systemBars()).bottom
            } else {
                @Suppress("DEPRECATION")
                insets.systemWindowInsetBottom
            }
            val cardLp = card.layoutParams as? FrameLayout.LayoutParams
            if (cardLp != null) {
                cardLp.bottomMargin = dp(14) + bottomInset
                card.layoutParams = cardLp
            }
            val auraLp = aura.layoutParams as? FrameLayout.LayoutParams
            if (auraLp != null) {
                auraLp.bottomMargin = dp(18) + bottomInset
                aura.layoutParams = auraLp
            }
            insets
        }
        root.requestApplyInsets()

        return root
    }

    private fun buildUnconfiguredView(
        textColor: Int,
        secondaryColor: Int,
        bgColor: Int,
    ): View {
        val box = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(4), dp(4), dp(4), dp(4))
        }
        val titleRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        titleRow.addView(EnsembleMarkView(context), LinearLayout.LayoutParams(dp(22), dp(22)))
        titleRow.addView(
            TextView(context).apply {
                text = "Ensemble Assistant"
                setTextColor(textColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                paint.isFakeBoldText = true
                setPadding(dp(10), 0, 0, 0)
            },
        )
        box.addView(titleRow)
        box.addView(
            TextView(context).apply {
                text = "Configure your Ensemble server and sign in once to message Ensemble from anywhere."
                setTextColor(secondaryColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                setPadding(0, dp(8), 0, dp(14))
            },
        )
        val openBtn = TextView(context).apply {
            text = "Open Ensemble to Sign In"
            gravity = Gravity.CENTER
            setTextColor(bgColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            paint.isFakeBoldText = true
            setPadding(dp(16), dp(11), dp(16), dp(11))
            background = GradientDrawable().apply {
                setColor(textColor)
                cornerRadius = dp(8).toFloat()
            }
            setOnClickListener {
                launchMainAppSmoothly(prompt = null, screenshotPath = null)
            }
        }
        box.addView(openBtn)
        return box
    }

    private fun buildHeaderRow(
        surfaceColor: Int,
        borderColor: Int,
        textColor: Int,
        secondaryColor: Int,
    ): View {
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(2), 0, dp(2), dp(12))
        }

        row.addView(
            EnsembleMarkView(context),
            LinearLayout.LayoutParams(dp(20), dp(20)).apply { rightMargin = dp(8) },
        )

        val selectedModel = models.firstOrNull { it.id == selectedModelId } ?: models.firstOrNull()
        val modelLabel = TextView(context).apply {
            text = selectedModel?.displayName ?: "Ensemble"
            setTextColor(textColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            paint.isFakeBoldText = true
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        modelPillText = modelLabel

        val modelPill = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(6), dp(10), dp(6))
            background = GradientDrawable().apply {
                setColor(surfaceColor)
                cornerRadius = dp(8).toFloat()
                setStroke(dp(1), borderColor)
            }
            addView(modelLabel, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                weight = 1f
            })
            addView(
                TextView(context).apply {
                    text = " ▾"
                    setTextColor(secondaryColor)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                },
            )
            setOnClickListener { anchor ->
                if (models.isEmpty()) return@setOnClickListener
                showThemedModelPopup(
                    anchor = anchor,
                    surfaceColor = surfaceColor,
                    borderColor = borderColor,
                    textColor = textColor,
                    secondaryColor = secondaryColor,
                )
            }
        }
        row.addView(
            modelPill,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                weight = 1f
                rightMargin = dp(8)
            },
        )

        val closeBtn = TextView(context).apply {
            text = "✕"
            gravity = Gravity.CENTER
            setTextColor(secondaryColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setOnClickListener { dismissWithAnimation() }
        }
        row.addView(closeBtn, LinearLayout.LayoutParams(dp(32), dp(32)))

        return row
    }

    private fun showThemedModelPopup(
        anchor: View,
        surfaceColor: Int,
        borderColor: Int,
        textColor: Int,
        secondaryColor: Int,
    ) {
        val bgPopup = if (isDarkMode) Color.parseColor("#252525") else Color.parseColor("#FFFFFF")
        val dividerColor = if (isDarkMode) Color.parseColor("#1AFFFFFF") else Color.parseColor("#14000000")
        val mutedColor = if (isDarkMode) Color.parseColor("#8E8E8E") else Color.parseColor("#6E6E6E")
        val emerald = Color.parseColor("#10B981")

        val listLayout = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(6), dp(6), dp(6), dp(6))
        }

        val grouped = models
            .groupBy { it.groupKey.ifEmpty { "other" } }
            .map { (key, items) ->
                val first = items.first()
                AssistantModelGroup(
                    key = key,
                    label = first.groupLabel.ifEmpty { "Other" },
                    order = first.groupOrder,
                    models = items,
                )
            }
            .sortedWith(
                compareBy<AssistantModelGroup> { it.order }
                    .thenBy { it.label.lowercase() },
            )

        lateinit var popupWindow: PopupWindow
        grouped.forEachIndexed { groupIdx, group ->
            if (groupIdx > 0) {
                listLayout.addView(
                    View(context).apply {
                        setBackgroundColor(dividerColor)
                    },
                    LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        dp(1),
                    ).apply {
                        leftMargin = dp(8)
                        rightMargin = dp(8)
                        topMargin = dp(6)
                        bottomMargin = dp(4)
                    },
                )
            }
            listLayout.addView(
                TextView(context).apply {
                    text = group.label.uppercase()
                    setTextColor(mutedColor)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
                    paint.isFakeBoldText = true
                    letterSpacing = 0.06f
                    setPadding(dp(10), if (groupIdx == 0) dp(4) else dp(4), dp(10), dp(4))
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                },
                LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ),
            )
            group.models.forEach { m ->
                val active = m.id == selectedModelId
                val itemRow = LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(dp(10), dp(9), dp(10), dp(9))
                    background = GradientDrawable().apply {
                        setColor(if (active) surfaceColor else Color.TRANSPARENT)
                        cornerRadius = dp(8).toFloat()
                    }
                    addView(
                        TextView(context).apply {
                            text = m.displayName
                            setTextColor(textColor)
                            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                            paint.isFakeBoldText = active
                            maxLines = 1
                            ellipsize = TextUtils.TruncateAt.END
                        },
                        LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f),
                    )
                    if (active) {
                        addView(
                            TextView(context).apply {
                                text = "✓"
                                setTextColor(emerald)
                                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                                paint.isFakeBoldText = true
                                setPadding(dp(8), 0, 0, 0)
                            },
                        )
                    }
                    setOnClickListener {
                        selectedModelId = m.id
                        modelPillText?.text = m.displayName
                        prefs().edit().putString("flutter.ensemble.selectedModelId", m.id).apply()
                        popupWindow.dismiss()
                    }
                }
                listLayout.addView(
                    itemRow,
                    LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                    ),
                )
            }
        }

        val scroll = ScrollView(context).apply {
            isVerticalScrollBarEnabled = false
            addView(listLayout)
        }

        val card = FrameLayout(context).apply {
            background = GradientDrawable().apply {
                setColor(bgPopup)
                cornerRadius = dp(12).toFloat()
                setStroke(dp(1), borderColor)
            }
            elevation = dp(14).toFloat()
            addView(scroll)
            alpha = 0f
            scaleX = 0.95f
            scaleY = 0.95f
        }

        val popupWidth = dp(264)
        val maxHeight = dp(340)
        card.measure(
            View.MeasureSpec.makeMeasureSpec(popupWidth, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(maxHeight, View.MeasureSpec.AT_MOST),
        )
        val measuredH = card.measuredHeight.coerceAtMost(maxHeight)

        popupWindow = PopupWindow(card, popupWidth, measuredH, true).apply {
            isOutsideTouchable = true
            elevation = dp(14).toFloat()
            showAsDropDown(anchor, 0, dp(6))
        }

        card.animate()
            .alpha(1f)
            .scaleX(1f)
            .scaleY(1f)
            .setDuration(180)
            .setInterpolator(appleEase)
            .start()
    }

    private fun buildScreenshotChip(
        surfaceColor: Int,
        borderColor: Int,
        textColor: Int,
        mutedColor: Int,
    ): View {
        val chip = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = View.GONE
            setPadding(dp(8), dp(6), dp(10), dp(6))
            background = GradientDrawable().apply {
                setColor(surfaceColor)
                cornerRadius = dp(16).toFloat()
                setStroke(dp(1), borderColor)
            }
        }
        screenshotChip = chip

        val thumb = ImageView(context).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            background = GradientDrawable().apply { cornerRadius = dp(10).toFloat() }
            clipToOutline = true
        }
        screenshotPreviewImg = thumb
        chip.addView(thumb, LinearLayout.LayoutParams(dp(38), dp(38)).apply { rightMargin = dp(10) })

        val labels = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
        }
        labels.addView(
            TextView(context).apply {
                text = "Current screen view"
                setTextColor(textColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                paint.isFakeBoldText = true
            },
        )
        labels.addView(
            TextView(context).apply {
                text = "Attached to prompt"
                setTextColor(mutedColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
            },
        )
        chip.addView(labels, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        chip.addView(
            TextView(context).apply {
                text = "✕"
                gravity = Gravity.CENTER
                setTextColor(mutedColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                setOnClickListener { toggleScreenshotAttachment(forceOff = true) }
            },
            LinearLayout.LayoutParams(dp(28), dp(28)),
        )

        val wrapper = FrameLayout(context).apply {
            setPadding(0, 0, 0, dp(10))
            addView(chip)
        }
        return wrapper
    }

    private fun buildStatusHint(mutedColor: Int): View {
        val hint = TextView(context).apply {
            visibility = View.GONE
            setTextColor(Color.parseColor("#F59E0B"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            setPadding(dp(4), 0, dp(4), dp(8))
        }
        statusHintText = hint
        return hint
    }

    private fun buildQuickChipsRow(
        surfaceColor: Int,
        borderColor: Int,
        secondaryColor: Int,
    ): View {
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(10))
        }

        val chips = listOf(
            "Summarize screen" to true,
            "Explain this" to true,
            "Translate" to false,
            "Action items" to false,
        )

        chips.forEachIndexed { index, (label, wantsScreen) ->
            val chip = TextView(context).apply {
                text = label
                setTextColor(secondaryColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                paint.isFakeBoldText = true
                setPadding(dp(10), dp(6), dp(10), dp(6))
                background = GradientDrawable().apply {
                    setColor(surfaceColor)
                    cornerRadius = dp(8).toFloat()
                    setStroke(dp(1), borderColor)
                }
                setOnClickListener {
                    if (hapticsEnabled) {
                        performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                    }
                    if (wantsScreen && latestScreenshot != null && !screenshotAttached) {
                        toggleScreenshotAttachment(forceOff = false, haptic = false)
                    }
                    val promptText = when (label) {
                        "Summarize screen" -> "Summarize what is on my screen."
                        "Explain this" -> "Explain what is shown here clearly."
                        "Translate" -> "Translate this into English: "
                        else -> "List the key action items from this."
                    }
                    promptInput?.apply {
                        setText(promptText)
                        setSelection(promptText.length)
                        requestFocus()
                    }
                    updateSendButtonState()
                }
            }
            row.addView(
                chip,
                LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply {
                    if (index < chips.lastIndex) rightMargin = dp(6)
                },
            )
        }

        val scroll = HorizontalScrollView(context).apply {
            isHorizontalScrollBarEnabled = false
            visibility = if (quickChipsEnabled) View.VISIBLE else View.GONE
            addView(row)
        }
        quickChipsRow = scroll
        return scroll
    }

    private fun buildPromptBar(
        surfaceColor: Int,
        borderColor: Int,
        textColor: Int,
        secondaryColor: Int,
        mutedColor: Int,
        bgColor: Int,
    ): View {
        val bar = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), dp(6), dp(8), dp(6))
            background = GradientDrawable().apply {
                setColor(surfaceColor)
                cornerRadius = dp(28).toFloat()
                setStroke(dp(1), borderColor)
            }
        }

        // Clear, self-explanatory Screen Capture toggle pill inside the bar
        val shotIcon = ScreenCaptureIconView(context, secondaryColor)
        screenshotIconView = shotIcon
        val shotLabel = TextView(context).apply {
            text = "Screen"
            setTextColor(secondaryColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            paint.isFakeBoldText = true
        }
        screenshotLabelView = shotLabel

        val shotPill = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            contentDescription = "Capture and attach screenshot of current screen"
            setPadding(dp(10), dp(7), dp(11), dp(7))
            background = GradientDrawable().apply {
                setColor(if (isDarkMode) Color.parseColor("#18FFFFFF") else Color.parseColor("#0D000000"))
                cornerRadius = dp(8).toFloat()
                setStroke(dp(1), borderColor)
            }
            addView(shotIcon, LinearLayout.LayoutParams(dp(16), dp(16)).apply { rightMargin = dp(6) })
            addView(shotLabel)
            setOnClickListener { toggleScreenshotAttachment(forceOff = false) }
        }
        screenshotBtn = shotPill
        bar.addView(shotPill, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) })

        val input = EditText(context).apply {
            hint = "Ask Ensemble..."
            setHintTextColor(mutedColor)
            setTextColor(textColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            background = null
            maxLines = 4
            imeOptions = EditorInfo.IME_ACTION_SEND
            inputType = android.text.InputType.TYPE_CLASS_TEXT or
                android.text.InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or
                android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE
            setPadding(dp(6), dp(8), dp(6), dp(8))
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEND) {
                    submitPrompt()
                    true
                } else {
                    false
                }
            }
        }
        promptInput = input
        bar.addView(input, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        val sendIcon = SendArrowIconView(context, bgColor)
        val sendCircle = FrameLayout(context).apply {
            alpha = 0.28f
            isEnabled = false
            background = GradientDrawable().apply {
                cornerRadius = dp(8).toFloat()
                setColor(textColor)
            }
            addView(sendIcon, FrameLayout.LayoutParams(dp(18), dp(18), Gravity.CENTER))
            setOnClickListener { submitPrompt() }
        }
        sendBtn = sendCircle
        bar.addView(sendCircle, LinearLayout.LayoutParams(dp(34), dp(34)).apply { leftMargin = dp(6) })

        input.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                updateSendButtonState()
            }
            override fun afterTextChanged(s: Editable?) {}
        })

        return bar
    }

    private fun toggleScreenshotAttachment(forceOff: Boolean, haptic: Boolean = true) {
        val chip = screenshotChip ?: return
        val btn = screenshotBtn ?: return
        val icon = screenshotIconView ?: return
        val label = screenshotLabelView

        if (haptic && hapticsEnabled) {
            btn.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
        }
        val inactiveColor = if (isDarkMode) Color.parseColor("#B4B4B4") else Color.parseColor("#5D5D5D")
        val inactiveBg = if (isDarkMode) Color.parseColor("#18FFFFFF") else Color.parseColor("#0D000000")
        val inactiveBorder = if (isDarkMode) Color.parseColor("#26FFFFFF") else Color.parseColor("#1A000000")

        if (forceOff || screenshotAttached) {
            screenshotAttached = false
            chip.visibility = View.GONE
            statusHintText?.visibility = View.GONE
            (btn.background as? GradientDrawable)?.apply {
                setColor(inactiveBg)
                setStroke(dp(1), inactiveBorder)
            }
            icon.setTintColor(inactiveColor)
            label?.apply {
                text = "Screen"
                setTextColor(inactiveColor)
            }
            updateSendButtonState()
            return
        }

        val bmp = latestScreenshot
        if (bmp == null) {
            statusHintText?.apply {
                text = "Screen context isn't enabled in Android Assistant settings."
                visibility = View.VISIBLE
            }
            return
        }

        statusHintText?.visibility = View.GONE
        screenshotAttached = true
        screenshotPreviewImg?.setImageBitmap(bmp)
        chip.alpha = 0f
        chip.scaleY = 0.9f
        chip.visibility = View.VISIBLE
        chip.animate()
            .alpha(1f)
            .scaleY(1f)
            .setDuration(200)
            .setInterpolator(appleEase)
            .start()
        val emerald = Color.parseColor("#10B981")
        (btn.background as? GradientDrawable)?.apply {
            setColor(Color.parseColor("#2410B981"))
            setStroke(dp(1), Color.parseColor("#6610B981"))
        }
        icon.setTintColor(emerald)
        label?.apply {
            text = "Attached"
            setTextColor(emerald)
        }
        updateSendButtonState()
    }

    private fun updateSendButtonState() {
        val hasText = !promptInput?.text?.toString()?.trim().isNullOrEmpty()
        val enabled = hasText || screenshotAttached
        sendBtn?.apply {
            isEnabled = enabled
            animate().alpha(if (enabled) 1f else 0.28f).setDuration(140).start()
        }
    }

    private fun submitPrompt() {
        if (submittedAlready) return
        val text = promptInput?.text?.toString()?.trim() ?: ""
        if (text.isEmpty() && !screenshotAttached) return
        submittedAlready = true
        sendBtn?.isEnabled = false

        var screenshotPath: String? = null
        if (screenshotAttached && latestScreenshot != null) {
            try {
                val outFile = File(context.cacheDir, "assistant_screen_${System.currentTimeMillis()}.png")
                FileOutputStream(outFile).use { fos ->
                    latestScreenshot!!.compress(Bitmap.CompressFormat.PNG, 92, fos)
                }
                screenshotPath = outFile.absolutePath
            } catch (_: Throwable) {
            }
        }

        launchMainAppSmoothly(prompt = text, screenshotPath = screenshotPath)
    }

    private fun launchMainAppSmoothly(prompt: String?, screenshotPath: String?) {
        val engine = EnsembleApplication.ensureWarmEngine(context)
        EnsembleApplication.bindChannel(engine)
        val pending = if (prompt != null) {
            PendingAssistantPrompt(
                prompt = prompt,
                modelId = selectedModelId.ifEmpty { null },
                screenshotPath = screenshotPath,
            ).also { EnsembleApplication.dispatchAssistantPrompt(it) }
        } else {
            null
        }

        val intent = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            if (pending != null) {
                putExtra(MainActivity.EXTRA_FROM_ASSISTANT, true)
                putExtra(MainActivity.EXTRA_REQUEST_ID, pending.requestId)
                putExtra(MainActivity.EXTRA_PROMPT, pending.prompt)
                if (!pending.modelId.isNullOrEmpty()) {
                    putExtra(MainActivity.EXTRA_MODEL_ID, pending.modelId)
                }
                if (!pending.screenshotPath.isNullOrEmpty()) {
                    putExtra(MainActivity.EXTRA_SCREENSHOT_PATH, pending.screenshotPath)
                }
            }
        }

        val opts = ActivityOptions.makeCustomAnimation(
            context,
            R.anim.ensemble_open_enter,
            R.anim.ensemble_open_exit,
        )

        val card = cardContainer
        if (card != null) {
            // Smooth Apple-style lift-and-expand morph right into MainActivity without any blank frame
            card.animate()
                .translationY(-dp(22).toFloat())
                .scaleX(1.03f)
                .scaleY(1.03f)
                .setDuration(150)
                .setInterpolator(appleEase)
                .setListener(object : AnimatorListenerAdapter() {
                    override fun onAnimationEnd(animation: Animator) {
                        context.startActivity(intent, opts.toBundle())
                        mainHandler.postDelayed({ finish() }, 90)
                    }
                })
                .start()
        } else {
            context.startActivity(intent, opts.toBundle())
            finish()
        }
    }

    private fun animateEntrance() {
        val card = cardContainer ?: return
        val aura = auraGlowView
        val set = AnimatorSet().apply {
            playTogether(
                ObjectAnimator.ofFloat(card, View.ALPHA, 0f, 1f),
                ObjectAnimator.ofFloat(card, View.TRANSLATION_Y, dp(48).toFloat(), 0f),
                ObjectAnimator.ofFloat(card, View.SCALE_X, 0.94f, 1f),
                ObjectAnimator.ofFloat(card, View.SCALE_Y, 0.94f, 1f),
            )
            duration = 280
            interpolator = appleEase
        }
        set.start()

        if (aura != null) {
            ValueAnimator.ofFloat(0f, 0.95f, 0.45f).apply {
                duration = 650
                addUpdateListener { anim ->
                    aura.alpha = anim.animatedValue as Float
                }
                start()
            }
        }

        if (isConfigured && autoFocusKeyboard) {
            mainHandler.postDelayed({
                promptInput?.requestFocus()
                val imm = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
                promptInput?.let { imm?.showSoftInput(it, InputMethodManager.SHOW_IMPLICIT) }
            }, 140)
        }
    }

    private fun dismissWithAnimation() {
        val card = cardContainer
        if (card == null) {
            finish()
            return
        }
        card.animate()
            .translationY(dp(36).toFloat())
            .scaleX(0.95f)
            .scaleY(0.95f)
            .alpha(0f)
            .setDuration(180)
            .setInterpolator(appleEase)
            .setListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) {
                    finish()
                }
            })
            .start()
    }

    private fun prefs(): SharedPreferences =
        context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

    private fun reloadConfiguration() {
        val p = prefs()
        val configuredFlag = p.getBoolean("flutter.ensemble.assistantConfigured", false)
        val serverUrl = p.getString("flutter.ensemble.serverUrl", "") ?: ""
        isConfigured = configuredFlag && serverUrl.isNotEmpty()
        isDarkMode = p.getBoolean("flutter.ensemble.darkMode", true)
        autoAttachScreen = p.getBoolean("flutter.ensemble.assistantAutoAttachScreen", false)
        autoFocusKeyboard = p.getBoolean("flutter.ensemble.assistantAutoFocusKeyboard", true)
        hapticsEnabled = p.getBoolean("flutter.ensemble.assistantHapticsEnabled", true)
        quickChipsEnabled = p.getBoolean("flutter.ensemble.assistantQuickChipsEnabled", true)
        quickChipsRow?.visibility = if (quickChipsEnabled) View.VISIBLE else View.GONE
        val overrideModelId = p.getString("flutter.ensemble.assistantModelIdOverride", "") ?: ""
        val defaultModelId = p.getString("flutter.ensemble.assistantDefaultModelId", "") ?: ""
        val lastSelectedModelId = p.getString("flutter.ensemble.selectedModelId", "") ?: ""

        val parsedModels = mutableListOf<AssistantModelOption>()
        val rawModels = p.getString("flutter.ensemble.modelsCache", "") ?: ""
        if (rawModels.isNotEmpty()) {
            try {
                val arr = JSONArray(rawModels)
                for (i in 0 until arr.length()) {
                    val obj = arr.optJSONObject(i) ?: continue
                    val id = obj.optString("id", "")
                    val name = obj.optString("displayName", "")
                    if (id.isNotEmpty() && name.isNotEmpty()) {
                        val groupKey = obj.optString("groupKey", "other").ifEmpty { "other" }
                        val groupLabel = obj.optString("groupLabel", "Other").ifEmpty { "Other" }
                        val groupOrder = obj.optInt("groupOrder", 999)
                        parsedModels.add(
                            AssistantModelOption(
                                id = id,
                                displayName = name,
                                groupKey = groupKey,
                                groupLabel = groupLabel,
                                groupOrder = groupOrder,
                            ),
                        )
                    }
                }
            } catch (_: Throwable) {
            }
        }
        models = parsedModels
        selectedModelId = when {
            overrideModelId.isNotEmpty() && parsedModels.any { it.id == overrideModelId } -> overrideModelId
            defaultModelId.isNotEmpty() && parsedModels.any { it.id == defaultModelId } -> defaultModelId
            lastSelectedModelId.isNotEmpty() && parsedModels.any { it.id == lastSelectedModelId } -> lastSelectedModelId
            else -> parsedModels.firstOrNull()?.id ?: ""
        }
        val activeModel = parsedModels.firstOrNull { it.id == selectedModelId } ?: parsedModels.firstOrNull()
        modelPillText?.text = activeModel?.displayName ?: "Ensemble"
    }

    private fun dp(value: Int): Int {
        return TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            context.resources.displayMetrics,
        ).toInt()
    }
}

private class EnsembleMarkView(context: Context) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val path = Path()

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        paint.shader = LinearGradient(
            0f,
            0f,
            w,
            h,
            intArrayOf(
                Color.parseColor("#10B981"),
                Color.parseColor("#06B6D4"),
                Color.parseColor("#6366F1"),
            ),
            floatArrayOf(0f, 0.5f, 1f),
            Shader.TileMode.CLAMP,
        )

        val sx = w / 24f
        val sy = h / 24f

        fun addChevron(topY: Float) {
            path.moveTo(12f * sx, topY * sy)
            path.lineTo(21f * sx, (topY + 5.1f) * sy)
            path.lineTo(21f * sx, (topY + 7.8f) * sy)
            path.lineTo(12f * sx, (topY + 2.7f) * sy)
            path.lineTo(3f * sx, (topY + 7.8f) * sy)
            path.lineTo(3f * sx, (topY + 5.1f) * sy)
            path.close()
        }

        path.reset()
        addChevron(2.5f)
        addChevron(8.0f)
        addChevron(13.5f)
        canvas.drawPath(path, paint)
    }
}

private class ScreenCaptureIconView(context: Context, initialColor: Int) : View(context) {
    private var tintColor = initialColor
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }

    fun setTintColor(color: Int) {
        tintColor = color
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        val sw = w * 0.11f
        strokePaint.color = tintColor
        strokePaint.strokeWidth = sw
        fillPaint.color = tintColor

        val pad = sw
        val cLen = w * 0.24f
        val r = w * 0.14f

        // Four viewfinder crop corners representing screen capture
        val p = Path().apply {
            moveTo(pad, pad + cLen)
            lineTo(pad, pad + r)
            quadTo(pad, pad, pad + r, pad)
            lineTo(pad + cLen, pad)

            moveTo(w - pad - cLen, pad)
            lineTo(w - pad - r, pad)
            quadTo(w - pad, pad, w - pad, pad + r)
            lineTo(w - pad, pad + cLen)

            moveTo(pad, h - pad - cLen)
            lineTo(pad, h - pad - r)
            quadTo(pad, h - pad, pad + r, h - pad)
            lineTo(pad + cLen, h - pad)

            moveTo(w - pad - cLen, h - pad)
            lineTo(w - pad - r, h - pad)
            quadTo(w - pad, h - pad, w - pad, h - pad - r)
            lineTo(w - pad, h - pad - cLen)
        }
        canvas.drawPath(p, strokePaint)

        // Inner small screen card silhouette
        val ix = w * 0.30f
        val iy = h * 0.30f
        canvas.drawRoundRect(ix, iy, w - ix, h - iy, w * 0.08f, w * 0.08f, strokePaint)
    }
}

private class SendArrowIconView(context: Context, color: Int) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        paint.strokeWidth = w * 0.145f
        val cx = w * 0.5f
        val top = h * 0.22f
        val bottom = h * 0.78f
        val wingX = w * 0.28f
        val wingY = h * 0.46f

        val path = Path().apply {
            moveTo(cx, bottom)
            lineTo(cx, top)
            moveTo(cx - wingX, wingY)
            lineTo(cx, top)
            lineTo(cx + wingX, wingY)
        }
        canvas.drawPath(path, paint)
    }
}
