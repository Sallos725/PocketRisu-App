package com.pocketrisu.app

import android.content.Context
import android.net.Uri

/** Values set in 설정 (SettingsActivity). */
data class AppSettings(
    val serverUrl: Uri?,
    val strongKeepAlive: Boolean,
    val hapticsEnabled: Boolean = true,
    val showThoughtPreview: Boolean = true,
) {
    /** True when changes require recreating the WebView (server URL or keep-alive script flag). */
    fun requiresWebViewReload(other: AppSettings?): Boolean =
        other == null || serverUrl != other.serverUrl || strongKeepAlive != other.strongKeepAlive

    companion object {
        const val DEFAULT_SERVER = ""
        private const val PREFS = "settings"
        const val KEY_SERVER = "server_url"
        const val KEY_STRONG = "strong_keepalive_v2"
        const val KEY_HAPTICS = "haptics_enabled"
        const val KEY_SHOW_THOUGHT_PREVIEW = "show_thought_preview"
        const val KEY_WIDGET_TOKEN = "widget_auth_token"

        fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        fun rawServer(context: Context): String =
            prefs(context).getString(KEY_SERVER, DEFAULT_SERVER) ?: DEFAULT_SERVER

        fun widgetToken(context: Context): String =
            prefs(context).getString(KEY_WIDGET_TOKEN, "") ?: ""

        fun setWidgetToken(context: Context, token: String) {
            prefs(context).edit().putString(KEY_WIDGET_TOKEN, token.trim()).apply()
        }

        fun isStrongKeepAlive(context: Context): Boolean =
            prefs(context).getBoolean(KEY_STRONG, false)

        fun setStrongKeepAlive(context: Context, enabled: Boolean) {
            prefs(context).edit().putBoolean(KEY_STRONG, enabled).apply()
        }

        fun isHapticsEnabled(context: Context): Boolean =
            prefs(context).getBoolean(KEY_HAPTICS, true)

        fun setHapticsEnabled(context: Context, enabled: Boolean) {
            prefs(context).edit().putBoolean(KEY_HAPTICS, enabled).apply()
        }

        fun isShowThoughtPreview(context: Context): Boolean =
            prefs(context).getBoolean(KEY_SHOW_THOUGHT_PREVIEW, true)

        fun setShowThoughtPreview(context: Context, enabled: Boolean) {
            prefs(context).edit().putBoolean(KEY_SHOW_THOUGHT_PREVIEW, enabled).apply()
        }

        fun load(context: Context): AppSettings {
            val p = prefs(context)
            return AppSettings(
                parseServer(rawServer(context)),
                p.getBoolean(KEY_STRONG, false),
                p.getBoolean(KEY_HAPTICS, true),
                p.getBoolean(KEY_SHOW_THOUGHT_PREVIEW, true),
            )
        }

        /** "risu.example.com" → https://risu.example.com; null when empty or invalid. */
        fun parseServer(input: String): Uri? {
            var raw = input.trim()
            if (raw.isEmpty()) return null
            if (!raw.contains("://")) raw = "https://$raw"
            val uri = Uri.parse(raw)
            val scheme = uri.scheme?.lowercase()
            if (scheme != "http" && scheme != "https") return null
            return if (uri.host.isNullOrEmpty()) null else uri
        }

        /** scheme://host[:port], normalized as WebView origin rules want it. */
        fun originOf(uri: Uri): String {
            val scheme = uri.scheme?.lowercase().orEmpty()
            val host = uri.host?.lowercase().orEmpty()
            val isDefaultPort = (scheme == "https" && uri.port == 443) || (scheme == "http" && uri.port == 80)
            val port = if (uri.port != -1 && !isDefaultPort) ":${uri.port}" else ""
            return "$scheme://$host$port"
        }
    }
}
