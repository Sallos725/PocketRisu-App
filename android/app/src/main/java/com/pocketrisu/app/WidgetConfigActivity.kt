package com.pocketrisu.app

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.view.Gravity
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat

/**
 * Interactive visual customizer for the Recent Chats home screen widget.
 * Launches on widget placement, long-press → Settings (Android 12+ reconfigurable),
 * or from SettingsActivity for configuring default appearance across all widgets.
 */
class WidgetConfigActivity : ComponentActivity() {

    private var appWidgetId: Int = AppWidgetManager.INVALID_APPWIDGET_ID
    private var appearance: WidgetAppearance = WidgetAppearance()
    private var previewLightWallpaper: Boolean = false

    private lateinit var previewStage: FrameLayout
    private lateinit var previewWidgetView: View
    private lateinit var previewWallpaperBtn: TextView
    private lateinit var opacityValueLabel: TextView
    private lateinit var opacitySeekBar: SeekBar

    private val themeChips = mutableMapOf<WidgetAppearance.ThemePreset, TextView>()
    private val textToneChips = mutableMapOf<WidgetAppearance.TextTone, TextView>()
    private val cornerChips = mutableMapOf<WidgetAppearance.CornerStyle, TextView>()
    private val countChips = mutableMapOf<Int, TextView>()
    private val opacityPresets = mutableMapOf<Int, TextView>()

    private lateinit var borderSwitch: Switch
    private lateinit var rowCardsSwitch: Switch
    private lateinit var headerSwitch: Switch
    private lateinit var subtitleSwitch: Switch

    private var suppressSeekCallback = false

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(SystemBarStyle.dark(Color.TRANSPARENT), SystemBarStyle.dark(Color.TRANSPARENT))
        super.onCreate(savedInstanceState)

        // Default cancelled result if launched by launcher for a new widget.
        setResult(RESULT_CANCELED)

        appWidgetId = intent?.extras?.getInt(
            AppWidgetManager.EXTRA_APPWIDGET_ID,
            AppWidgetManager.INVALID_APPWIDGET_ID,
        ) ?: AppWidgetManager.INVALID_APPWIDGET_ID

        appearance = WidgetAppearance.load(
            this,
            if (appWidgetId == AppWidgetManager.INVALID_APPWIDGET_ID) WidgetAppearance.DEFAULT_WIDGET_ID else appWidgetId,
        )

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(0xFF0E1017.toInt())
        }

        // Top bar
        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(20), dp(14), dp(16), dp(10))
        }
        val titleCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        titleCol.addView(TextView(this).apply {
            text = "위젯 스타일 설정"
            textSize = 18f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        titleCol.addView(TextView(this).apply {
            text = if (appWidgetId == AppWidgetManager.INVALID_APPWIDGET_ID) {
                "기본 스타일 및 설치된 위젯에 적용"
            } else {
                "이 위젯에 개별 스타일 적용"
            }
            textSize = 12f
            setTextColor(0xFF94A3B8.toInt())
        })
        topBar.addView(titleCol, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        previewWallpaperBtn = TextView(this).apply {
            text = "밝은 배경 미리보기"
            textSize = 12f
            setTextColor(0xFFE2E8F0.toInt())
            setPadding(dp(12), dp(7), dp(12), dp(7))
            background = pillDrawable(0xFF1F2433.toInt(), 0xFF334155.toInt(), dp(16).toFloat())
            setOnClickListener {
                previewLightWallpaper = !previewLightWallpaper
                updatePreviewWallpaper()
            }
        }
        topBar.addView(previewWallpaperBtn)
        root.addView(topBar)

        // Sticky live preview stage
        previewStage = FrameLayout(this).apply {
            setPadding(dp(20), dp(16), dp(20), dp(16))
        }
        previewWidgetView = LayoutInflater.from(this).inflate(R.layout.widget_recent_chats, previewStage, false)
        previewStage.addView(
            previewWidgetView,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT),
        )
        root.addView(
            previewStage,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                setMargins(dp(16), dp(4), dp(16), dp(8))
            },
        )

        // Scrollable controls
        val controls = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(8), dp(20), dp(20))
        }

        // 1. Background opacity slider + quick presets
        val opacityHeader = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(8), 0, dp(4))
        }
        opacityHeader.addView(
            sectionLabel("배경 투명도"),
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f),
        )
        opacityValueLabel = TextView(this).apply {
            textSize = 14f
            setTextColor(0xFFC4B5FD.toInt())
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        opacityHeader.addView(opacityValueLabel)
        controls.addView(opacityHeader)

        opacitySeekBar = SeekBar(this).apply {
            max = 20 // 0..100 in 5% steps
            progress = (appearance.bgOpacity / 5).coerceIn(0, 20)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(seekBar: SeekBar?, progress: Int, fromUser: Boolean) {
                    if (suppressSeekCallback) return
                    appearance = appearance.copy(bgOpacity = progress * 5)
                    refreshUi()
                }
                override fun onStartTrackingTouch(seekBar: SeekBar?) {}
                override fun onStopTrackingTouch(seekBar: SeekBar?) {}
            })
        }
        controls.addView(opacitySeekBar)

        val presetRow = chipRow()
        for ((pct, label) in listOf(0 to "완전 투명 0%", 45 to "반투명 45%", 85 to "글래스 85%", 100 to "불투명 100%")) {
            val chip = makeChip(label) {
                appearance = appearance.copy(bgOpacity = pct)
                suppressSeekCallback = true
                opacitySeekBar.progress = pct / 5
                suppressSeekCallback = false
                refreshUi()
            }
            opacityPresets[pct] = chip
            presetRow.addView(chip)
        }
        controls.addView(wrapHorizontal(presetRow))

        // 2. Theme preset
        controls.addView(sectionLabel("위젯 테마"))
        val themeRow = chipRow()
        for (preset in WidgetAppearance.ThemePreset.entries) {
            val chip = makeChip(preset.label) {
                appearance = appearance.copy(theme = preset)
                refreshUi()
            }
            themeChips[preset] = chip
            themeRow.addView(chip)
        }
        controls.addView(wrapHorizontal(themeRow))

        // 3. Text color tone
        controls.addView(sectionLabel("글자 색상 (투명 배경 가독성)"))
        val toneRow = chipRow()
        for (tone in WidgetAppearance.TextTone.entries) {
            val chip = makeChip(tone.label) {
                appearance = appearance.copy(textTone = tone)
                refreshUi()
            }
            textToneChips[tone] = chip
            toneRow.addView(chip)
        }
        controls.addView(wrapHorizontal(toneRow))

        // 4. Corner radius
        controls.addView(sectionLabel("모서리 둥글기"))
        val cornerRow = chipRow()
        for (corner in WidgetAppearance.CornerStyle.entries) {
            val chip = makeChip(corner.label) {
                appearance = appearance.copy(cornerStyle = corner)
                refreshUi()
            }
            cornerChips[corner] = chip
            cornerRow.addView(chip)
        }
        controls.addView(wrapHorizontal(cornerRow))

        // 5. Visible item count
        controls.addView(sectionLabel("표시할 최근 채팅 개수"))
        val countRow = chipRow()
        for (cnt in listOf(2, 3, 4)) {
            val chip = makeChip("${cnt}개") {
                appearance = appearance.copy(maxItems = cnt)
                refreshUi()
            }
            countChips[cnt] = chip
            countRow.addView(chip)
        }
        controls.addView(wrapHorizontal(countRow))

        // 6. Visual toggles
        controls.addView(sectionLabel("레이아웃 & 비주얼 옵션"))
        borderSwitch = makeSwitch("외곽 유리 테두리 표시", appearance.showBorder) { checked ->
            appearance = appearance.copy(showBorder = checked)
            refreshUi()
        }
        controls.addView(borderSwitch)

        rowCardsSwitch = makeSwitch("항목 카드 배경 표시", appearance.showRowCards) { checked ->
            appearance = appearance.copy(showRowCards = checked)
            refreshUi()
        }
        controls.addView(rowCardsSwitch)

        headerSwitch = makeSwitch("상단 헤더 (제목 · 새로고침) 표시", appearance.showHeader) { checked ->
            appearance = appearance.copy(showHeader = checked)
            refreshUi()
        }
        controls.addView(headerSwitch)

        subtitleSwitch = makeSwitch("채팅방 부제목(2번째 줄) 표시", appearance.showChatSubtitle) { checked ->
            appearance = appearance.copy(showChatSubtitle = checked)
            refreshUi()
        }
        controls.addView(subtitleSwitch)

        val scroll = ScrollView(this).apply {
            addView(controls)
        }
        root.addView(scroll, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        // Bottom action bar
        val bottomBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(16), dp(10), dp(16), dp(14))
            setBackgroundColor(0xFF141722.toInt())
        }
        val cancelBtn = Button(this).apply {
            text = "취소"
            isAllCaps = false
            setTextColor(0xFFCBD5E1.toInt())
            background = pillDrawable(0xFF1E2230.toInt(), 0xFF334155.toInt(), dp(12).toFloat())
            setOnClickListener { finish() }
        }
        val applyBtn = Button(this).apply {
            text = "적용"
            isAllCaps = false
            setTextColor(Color.WHITE)
            background = pillDrawable(0xFF7C3AED.toInt(), 0xFF8B5CF6.toInt(), dp(12).toFloat())
            setOnClickListener { applyAndFinish() }
        }
        bottomBar.addView(
            cancelBtn,
            LinearLayout.LayoutParams(0, dp(46), 1f).apply { marginEnd = dp(10) },
        )
        bottomBar.addView(
            applyBtn,
            LinearLayout.LayoutParams(0, dp(46), 2f),
        )
        root.addView(bottomBar)

        ViewCompat.setOnApplyWindowInsetsListener(root) { v, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            WindowInsetsCompat.CONSUMED
        }

        setContentView(root)
        updatePreviewWallpaper()
        refreshUi()
    }

    private fun updatePreviewWallpaper() {
        val grad = if (previewLightWallpaper) {
            GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                intArrayOf(0xFFE0F2FE.toInt(), 0xFFF5D0FE.toInt(), 0xFFFEF3C7.toInt()),
            )
        } else {
            GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                intArrayOf(0xFF1E1B4B.toInt(), 0xFF0F172A.toInt(), 0xFF064E3B.toInt()),
            )
        }
        grad.cornerRadius = dp(20).toFloat()
        previewStage.background = grad
        previewWallpaperBtn.text = if (previewLightWallpaper) "어두운 배경 미리보기" else "밝은 배경 미리보기"
    }

    private fun refreshUi() {
        opacityValueLabel.text = if (appearance.bgOpacity == 0) "0% (완전 투명)" else "${appearance.bgOpacity}%"

        for ((pct, chip) in opacityPresets) {
            styleChip(chip, appearance.bgOpacity == pct)
        }
        for ((preset, chip) in themeChips) {
            styleChip(chip, appearance.theme == preset)
        }
        for ((tone, chip) in textToneChips) {
            styleChip(chip, appearance.textTone == tone)
        }
        for ((corner, chip) in cornerChips) {
            styleChip(chip, appearance.cornerStyle == corner)
        }
        for ((cnt, chip) in countChips) {
            styleChip(chip, appearance.maxItems == cnt)
        }

        renderLivePreview()
    }

    private fun renderLivePreview() {
        val v = previewWidgetView
        val density = resources.displayMetrics.density
        val bgImage = v.findViewById<ImageView>(R.id.widget_bg_image)
        val bgBmp = appearance.renderBackgroundBitmap(density)
        if (bgBmp != null) {
            bgImage.visibility = View.VISIBLE
            bgImage.setImageBitmap(bgBmp)
        } else {
            bgImage.visibility = View.GONE
        }

        val header = v.findViewById<View>(R.id.widget_header)
        header.visibility = if (appearance.showHeader) View.VISIBLE else View.GONE
        v.findViewById<TextView>(R.id.widget_title).setTextColor(appearance.titleColor())
        v.findViewById<ImageView>(R.id.widget_header_icon).setColorFilter(appearance.accentColor())
        v.findViewById<ImageButton>(R.id.widget_refresh).setColorFilter(appearance.iconTintColor())
        v.findViewById<View>(R.id.widget_empty).visibility = View.GONE

        val cached = RecentChatsWidgetProvider.loadCachedChats(this)
        val sampleItems = if (cached.isNotEmpty()) {
            cached
        } else {
            listOf(
                RecentChatsWidgetProvider.RecentChatItem("p1", "c1", "세라", "에피소드 12 · 밤산책"),
                RecentChatsWidgetProvider.RecentChatItem("p2", "c2", "루나", "별빛 카페에서의 대화"),
                RecentChatsWidgetProvider.RecentChatItem("p3", "c3", "아린", "새로운 모험의 시작"),
                RecentChatsWidgetProvider.RecentChatItem("p4", "c4", "노아", "기본 채팅"),
            )
        }

        val rowIds = intArrayOf(R.id.row_0, R.id.row_1, R.id.row_2, R.id.row_3)
        val rowBgIds = intArrayOf(R.id.row_0_bg, R.id.row_1_bg, R.id.row_2_bg, R.id.row_3_bg)
        val nameIds = intArrayOf(R.id.row_0_name, R.id.row_1_name, R.id.row_2_name, R.id.row_3_name)
        val chatIds = intArrayOf(R.id.row_0_chat, R.id.row_1_chat, R.id.row_2_chat, R.id.row_3_chat)

        val rowBmp = appearance.renderRowBitmap()
        val limit = appearance.maxItems.coerceIn(2, 4)
        val count = minOf(sampleItems.size, limit)
        for (i in 0 until 4) {
            val row = v.findViewById<View>(rowIds[i])
            if (i < count) {
                val item = sampleItems[i]
                row.visibility = View.VISIBLE
                val rowBg = v.findViewById<ImageView>(rowBgIds[i])
                if (rowBmp != null) {
                    rowBg.visibility = View.VISIBLE
                    rowBg.setImageBitmap(rowBmp)
                } else {
                    rowBg.visibility = View.GONE
                }
                val nameTv = v.findViewById<TextView>(nameIds[i])
                val chatTv = v.findViewById<TextView>(chatIds[i])
                nameTv.setTextColor(appearance.primaryTextColor())
                nameTv.text = item.name
                chatTv.setTextColor(appearance.secondaryTextColor())
                if (appearance.showChatSubtitle && item.chatName.isNotBlank()) {
                    chatTv.visibility = View.VISIBLE
                    chatTv.text = item.chatName
                } else {
                    chatTv.visibility = View.GONE
                }
            } else {
                row.visibility = View.GONE
            }
        }
    }

    private fun applyAndFinish() {
        if (appWidgetId == AppWidgetManager.INVALID_APPWIDGET_ID) {
            // Save as global default and also update all existing widgets that don't have custom overrides
            // (and refresh all placed widgets).
            WidgetAppearance.save(this, WidgetAppearance.DEFAULT_WIDGET_ID, appearance)
            val mgr = AppWidgetManager.getInstance(this)
            val ids = mgr.getAppWidgetIds(ComponentName(this, RecentChatsWidgetProvider::class.java))
            for (id in ids) {
                WidgetAppearance.save(this, id, appearance)
            }
            if (ids.isNotEmpty()) {
                RecentChatsWidgetProvider.requestUpdateForIds(this, ids)
            }
            Toast.makeText(this, "위젯 스타일을 적용했어요.", Toast.LENGTH_SHORT).show()
            finish()
            return
        }

        WidgetAppearance.save(this, appWidgetId, appearance)
        WidgetAppearance.save(this, WidgetAppearance.DEFAULT_WIDGET_ID, appearance)
        RecentChatsWidgetProvider.requestUpdateForIds(this, intArrayOf(appWidgetId))

        val resultIntent = Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId)
        setResult(RESULT_OK, resultIntent)
        finish()
    }

    private fun sectionLabel(text: String) = TextView(this).apply {
        this.text = text
        textSize = 13f
        setTextColor(0xFFA78BFA.toInt())
        setTypeface(typeface, android.graphics.Typeface.BOLD)
        setPadding(0, dp(16), 0, dp(8))
    }

    private fun chipRow() = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
    }

    private fun wrapHorizontal(row: LinearLayout) = HorizontalScrollView(this).apply {
        isHorizontalScrollBarEnabled = false
        addView(row)
    }

    private fun makeChip(label: String, onClick: () -> Unit): TextView = TextView(this).apply {
        text = label
        textSize = 13f
        setPadding(dp(14), dp(8), dp(14), dp(8))
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { marginEnd = dp(8) }
        setOnClickListener { onClick() }
    }

    private fun styleChip(chip: TextView, selected: Boolean) {
        if (selected) {
            chip.setTextColor(Color.WHITE)
            chip.background = pillDrawable(0xFF7C3AED.toInt(), 0xFFA78BFA.toInt(), dp(18).toFloat())
        } else {
            chip.setTextColor(0xFFCBD5E1.toInt())
            chip.background = pillDrawable(0xFF1A1E2B.toInt(), 0xFF2D3348.toInt(), dp(18).toFloat())
        }
    }

    private fun makeSwitch(label: String, checked: Boolean, onChanged: (Boolean) -> Unit): Switch =
        Switch(this).apply {
            text = label
            textSize = 15f
            setTextColor(0xFFF1F5F9.toInt())
            isChecked = checked
            setPadding(0, dp(8), 0, dp(8))
            setOnCheckedChangeListener { _, isChecked -> onChanged(isChecked) }
        }

    private fun pillDrawable(fill: Int, stroke: Int, radius: Float): GradientDrawable =
        GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            setColor(fill)
            setStroke(dp(1), stroke)
            cornerRadius = radius
        }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()
}
