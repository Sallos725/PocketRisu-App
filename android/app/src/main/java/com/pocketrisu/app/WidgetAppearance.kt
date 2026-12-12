package com.pocketrisu.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF

/**
 * Per-widget visual appearance settings stored in SharedPreferences.
 * Supports per-instance overrides (by appWidgetId) falling back to the global default.
 */
data class WidgetAppearance(
    val theme: ThemePreset = ThemePreset.DARK_GLASS,
    val bgOpacity: Int = 85, // 0..100
    val textTone: TextTone = TextTone.AUTO,
    val cornerStyle: CornerStyle = CornerStyle.ROUNDED,
    val showBorder: Boolean = true,
    val showRowCards: Boolean = true,
    val showHeader: Boolean = true,
    val showChatSubtitle: Boolean = true,
    val maxItems: Int = 4,
) {
    enum class ThemePreset(
        val key: String,
        val label: String,
        val bgRgb: Int,
        val rowRgb: Int,
        val borderRgb: Int,
        val accentColor: Int,
        val defaultLightText: Boolean,
    ) {
        DARK_GLASS(
            key = "dark_glass",
            label = "다크 글래스",
            bgRgb = 0x14161E,
            rowRgb = 0x232838,
            borderRgb = 0xFFFFFF,
            accentColor = 0xFF8B7CF6.toInt(),
            defaultLightText = true,
        ),
        LIGHT_GLASS(
            key = "light_glass",
            label = "라이트 글래스",
            bgRgb = 0xF8FAFC,
            rowRgb = 0xE2E8F0,
            borderRgb = 0x0F172A,
            accentColor = 0xFF6D28D9.toInt(),
            defaultLightText = false,
        ),
        OLED_BLACK(
            key = "oled_black",
            label = "OLED 블랙",
            bgRgb = 0x000000,
            rowRgb = 0x161820,
            borderRgb = 0xFFFFFF,
            accentColor = 0xFF8B7CF6.toInt(),
            defaultLightText = true,
        ),
        VIOLET_GLASS(
            key = "violet_glass",
            label = "바이올렛",
            bgRgb = 0x1B142E,
            rowRgb = 0x2C214A,
            borderRgb = 0xC4B5FD,
            accentColor = 0xFFA78BFA.toInt(),
            defaultLightText = true,
        ),
        EMERALD_GLASS(
            key = "emerald_glass",
            label = "에메랄드",
            bgRgb = 0x0D1F1B,
            rowRgb = 0x16332C,
            borderRgb = 0x6EE7B7,
            accentColor = 0xFF34D399.toInt(),
            defaultLightText = true,
        );

        companion object {
            fun fromKey(raw: String?): ThemePreset =
                entries.firstOrNull { it.key == raw } ?: DARK_GLASS
        }
    }

    enum class TextTone(val key: String, val label: String) {
        AUTO("auto", "자동"),
        LIGHT("light", "화이트"),
        DARK("dark", "다크");

        companion object {
            fun fromKey(raw: String?): TextTone =
                entries.firstOrNull { it.key == raw } ?: AUTO
        }
    }

    enum class CornerStyle(val key: String, val label: String, val outerDp: Float, val rowDp: Float) {
        SHARP("sharp", "각짐", 0f, 0f),
        SOFT("soft", "약간", 12f, 8f),
        ROUNDED("rounded", "둥글게", 20f, 12f),
        PILL("pill", "필", 28f, 16f);

        companion object {
            fun fromKey(raw: String?): CornerStyle =
                entries.firstOrNull { it.key == raw } ?: ROUNDED
        }
    }

    fun usesLightText(): Boolean = when (textTone) {
        TextTone.LIGHT -> true
        TextTone.DARK -> false
        TextTone.AUTO -> theme.defaultLightText
    }

    fun titleColor(): Int = if (usesLightText()) 0xFFFFFFFF.toInt() else 0xFF0F172A.toInt()
    fun primaryTextColor(): Int = if (usesLightText()) 0xFFF3F4F6.toInt() else 0xFF111827.toInt()
    fun secondaryTextColor(): Int = if (usesLightText()) 0xFFCBD5E1.toInt() else 0xFF475569.toInt()
    fun iconTintColor(): Int = if (usesLightText()) 0xFFE2E8F0.toInt() else 0xFF334155.toInt()
    fun accentColor(): Int = theme.accentColor

    fun bgAlphaByte(): Int = (bgOpacity.coerceIn(0, 100) * 255 + 50) / 100

    /**
     * Row card alpha scales gracefully with background opacity so fully transparent
     * widgets with row cards enabled still look like soft frosted pills.
     */
    fun rowAlphaByte(): Int {
        if (!showRowCards) return 0
        val clamped = bgOpacity.coerceIn(0, 100)
        val pct = if (clamped == 0) 28 else (22 + (clamped * 68) / 100).coerceIn(22, 92)
        return (pct * 255 + 50) / 100
    }

    fun borderAlphaByte(): Int {
        if (!showBorder) return 0
        val pct = if (theme == ThemePreset.LIGHT_GLASS) 18 else 24
        return (pct * 255 + 50) / 100
    }

    /**
     * Renders a compact rounded-rect bitmap suitable for RemoteViews ImageView backgrounds.
     * Kept lightweight so Binder IPC stays far below the 1 MB transaction ceiling.
     */
    fun renderBackgroundBitmap(density: Float): Bitmap? {
        val fillAlpha = bgAlphaByte()
        val strokeAlpha = borderAlphaByte()
        if (fillAlpha == 0 && strokeAlpha == 0) return null

        val width = 320
        val height = 220
        val bmp = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val strokeWidth = if (strokeAlpha > 0) (1.25f * density).coerceIn(1.5f, 4f) else 0f
        val halfStroke = strokeWidth / 2f
        val radius = (cornerStyle.outerDp * (width / 260f)).coerceAtMost(height / 2f - 2f)
        val rect = RectF(halfStroke, halfStroke, width - halfStroke, height - halfStroke)

        if (fillAlpha > 0) {
            val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.FILL
                color = Color.argb(
                    fillAlpha,
                    Color.red(theme.bgRgb),
                    Color.green(theme.bgRgb),
                    Color.blue(theme.bgRgb),
                )
            }
            canvas.drawRoundRect(rect, radius, radius, fillPaint)
        }
        if (strokeAlpha > 0) {
            val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE
                this.strokeWidth = strokeWidth
                color = Color.argb(
                    strokeAlpha,
                    Color.red(theme.borderRgb),
                    Color.green(theme.borderRgb),
                    Color.blue(theme.borderRgb),
                )
            }
            canvas.drawRoundRect(rect, radius, radius, strokePaint)
        }
        return bmp
    }

    fun renderRowBitmap(): Bitmap? {
        val alpha = rowAlphaByte()
        if (alpha == 0) return null

        val width = 220
        val height = 44
        val bmp = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val radius = (cornerStyle.rowDp * (width / 220f)).coerceAtMost(height / 2f)
        val rect = RectF(0f, 0f, width.toFloat(), height.toFloat())
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = Color.argb(
                alpha,
                Color.red(theme.rowRgb),
                Color.green(theme.rowRgb),
                Color.blue(theme.rowRgb),
            )
        }
        canvas.drawRoundRect(rect, radius, radius, paint)
        return bmp
    }

    companion object {
        const val DEFAULT_WIDGET_ID = -1
        private const val PREFS_NAME = "widget_appearance"

        private fun prefs(context: Context) =
            context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

        private fun keyFor(appWidgetId: Int, field: String): String =
            if (appWidgetId == DEFAULT_WIDGET_ID) "default_$field" else "w_${appWidgetId}_$field"

        fun hasCustomConfig(context: Context, appWidgetId: Int): Boolean {
            if (appWidgetId == DEFAULT_WIDGET_ID) return false
            return prefs(context).contains(keyFor(appWidgetId, "theme"))
        }

        fun load(context: Context, appWidgetId: Int = DEFAULT_WIDGET_ID): WidgetAppearance {
            val p = prefs(context)
            val id = if (appWidgetId != DEFAULT_WIDGET_ID && p.contains(keyFor(appWidgetId, "theme"))) {
                appWidgetId
            } else {
                DEFAULT_WIDGET_ID
            }
            return WidgetAppearance(
                theme = ThemePreset.fromKey(p.getString(keyFor(id, "theme"), null)),
                bgOpacity = p.getInt(keyFor(id, "bg_opacity"), 85).coerceIn(0, 100),
                textTone = TextTone.fromKey(p.getString(keyFor(id, "text_tone"), null)),
                cornerStyle = CornerStyle.fromKey(p.getString(keyFor(id, "corner_style"), null)),
                showBorder = p.getBoolean(keyFor(id, "show_border"), true),
                showRowCards = p.getBoolean(keyFor(id, "show_row_cards"), true),
                showHeader = p.getBoolean(keyFor(id, "show_header"), true),
                showChatSubtitle = p.getBoolean(keyFor(id, "show_chat_subtitle"), true),
                maxItems = p.getInt(keyFor(id, "max_items"), 4).coerceIn(2, 4),
            )
        }

        fun save(context: Context, appWidgetId: Int, appearance: WidgetAppearance) {
            prefs(context).edit()
                .putString(keyFor(appWidgetId, "theme"), appearance.theme.key)
                .putInt(keyFor(appWidgetId, "bg_opacity"), appearance.bgOpacity.coerceIn(0, 100))
                .putString(keyFor(appWidgetId, "text_tone"), appearance.textTone.key)
                .putString(keyFor(appWidgetId, "corner_style"), appearance.cornerStyle.key)
                .putBoolean(keyFor(appWidgetId, "show_border"), appearance.showBorder)
                .putBoolean(keyFor(appWidgetId, "show_row_cards"), appearance.showRowCards)
                .putBoolean(keyFor(appWidgetId, "show_header"), appearance.showHeader)
                .putBoolean(keyFor(appWidgetId, "show_chat_subtitle"), appearance.showChatSubtitle)
                .putInt(keyFor(appWidgetId, "max_items"), appearance.maxItems.coerceIn(2, 4))
                .apply()
        }

        fun delete(context: Context, appWidgetId: Int) {
            if (appWidgetId == DEFAULT_WIDGET_ID) return
            val fields = listOf(
                "theme", "bg_opacity", "text_tone", "corner_style",
                "show_border", "show_row_cards", "show_header", "show_chat_subtitle", "max_items",
            )
            val editor = prefs(context).edit()
            for (f in fields) editor.remove(keyFor(appWidgetId, f))
            editor.apply()
        }
    }
}
