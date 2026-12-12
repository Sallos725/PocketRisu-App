package com.pocketrisu.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Log
import android.view.View
import android.webkit.CookieManager
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * Home screen widget showing up to 4 recent characters/chats.
 * Automatically synced from WebView `recent-chats` bridge events and optionally
 * refreshed in the background via `GET <serverUrl>/api/widget/recent?limit=4`.
 */
class RecentChatsWidgetProvider : AppWidgetProvider() {

    data class RecentChatItem(
        val chaId: String,
        val chatId: String,
        val name: String,
        val chatName: String,
        val lastInteraction: Long = 0L,
    )

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ACTION_REFRESH) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, RecentChatsWidgetProvider::class.java))
            if (ids.isNotEmpty()) {
                updateWidgets(context, mgr, ids)
                refreshFromServer(context, ids)
            }
            return
        }
        super.onReceive(context, intent)
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        updateWidgets(context, appWidgetManager, appWidgetIds)
        if (AppSettings.load(context).serverUrl != null) {
            refreshFromServer(context, appWidgetIds)
        }
    }

    private fun refreshFromServer(context: Context, appWidgetIds: IntArray) {
        val appCtx = context.applicationContext
        val pendingResult = goAsync()
        Thread {
            try {
                val fetched = fetchRecentChatsFromServer(appCtx)
                if (fetched != null) {
                    saveCachedChats(appCtx, fetched)
                    val mgr = AppWidgetManager.getInstance(appCtx)
                    updateWidgets(appCtx, mgr, appWidgetIds)
                }
            } catch (e: Exception) {
                Log.w(TAG, "widget refresh failed", e)
            } finally {
                pendingResult.finish()
            }
        }.start()
    }

    companion object {
        const val ACTION_REFRESH = "com.pocketrisu.app.WIDGET_REFRESH_RECENT"
        private const val TAG = "RecentChatsWidget"
        private const val PREFS_NAME = "widget_recent_chats"
        private const val KEY_ITEMS_JSON = "items_json"
        private const val MAX_ITEMS = 4
        private const val HTTP_TIMEOUT_MS = 5000

        private val ROW_IDS = intArrayOf(R.id.row_0, R.id.row_1, R.id.row_2, R.id.row_3)
        private val ROW_NAME_IDS = intArrayOf(R.id.row_0_name, R.id.row_1_name, R.id.row_2_name, R.id.row_3_name)
        private val ROW_CHAT_IDS = intArrayOf(R.id.row_0_chat, R.id.row_1_chat, R.id.row_2_chat, R.id.row_3_chat)

        fun saveCachedChats(context: Context, rawItemsJson: String) {
            context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_ITEMS_JSON, rawItemsJson)
                .apply()
        }

        fun loadCachedChats(context: Context): List<RecentChatItem> {
            val raw = context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getString(KEY_ITEMS_JSON, null)
                ?: return emptyList()
            return parseItems(raw)
        }

        fun requestUpdate(context: Context) {
            val appCtx = context.applicationContext
            val mgr = AppWidgetManager.getInstance(appCtx)
            val ids = mgr.getAppWidgetIds(ComponentName(appCtx, RecentChatsWidgetProvider::class.java))
            if (ids.isNotEmpty()) {
                updateWidgets(appCtx, mgr, ids)
            }
        }

        private fun updateWidgets(
            context: Context,
            appWidgetManager: AppWidgetManager,
            appWidgetIds: IntArray,
        ) {
            val items = loadCachedChats(context)
            for (appWidgetId in appWidgetIds) {
                val views = buildRemoteViews(context, appWidgetId, items)
                appWidgetManager.updateAppWidget(appWidgetId, views)
            }
        }

        private fun buildRemoteViews(
            context: Context,
            appWidgetId: Int,
            items: List<RecentChatItem>,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_recent_chats)

            // Header title & empty view open the main app.
            val openAppIntent = Intent(context, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            val openAppPending = PendingIntent.getActivity(
                context,
                40_000 + (appWidgetId and 0x0FFF),
                openAppIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            views.setOnClickPendingIntent(R.id.widget_title, openAppPending)
            views.setOnClickPendingIntent(R.id.widget_empty, openAppPending)

            // Refresh button triggers background refresh broadcast.
            val refreshIntent = Intent(context, RecentChatsWidgetProvider::class.java).apply {
                action = ACTION_REFRESH
            }
            val refreshPending = PendingIntent.getBroadcast(
                context,
                45_000 + (appWidgetId and 0x0FFF),
                refreshIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            views.setOnClickPendingIntent(R.id.widget_refresh, refreshPending)

            if (items.isEmpty()) {
                views.setViewVisibility(R.id.widget_empty, View.VISIBLE)
                for (rowId in ROW_IDS) {
                    views.setViewVisibility(rowId, View.GONE)
                }
            } else {
                views.setViewVisibility(R.id.widget_empty, View.GONE)
                val count = minOf(items.size, MAX_ITEMS)
                for (i in 0 until MAX_ITEMS) {
                    if (i < count) {
                        val item = items[i]
                        views.setViewVisibility(ROW_IDS[i], View.VISIBLE)
                        views.setTextViewText(ROW_NAME_IDS[i], item.name.ifBlank { item.chaId })
                        if (item.chatName.isNotBlank()) {
                            views.setViewVisibility(ROW_CHAT_IDS[i], View.VISIBLE)
                            views.setTextViewText(ROW_CHAT_IDS[i], item.chatName)
                        } else {
                            views.setViewVisibility(ROW_CHAT_IDS[i], View.GONE)
                        }
                        val rowIntent = Intent(context, MainActivity::class.java).apply {
                            action = Intent.ACTION_VIEW
                            data = Uri.Builder()
                                .scheme("pocketrisu")
                                .authority("open-char")
                                .appendQueryParameter("chaId", item.chaId)
                                .appendQueryParameter("chatId", item.chatId)
                                .build()
                            putExtra(MainActivity.EXTRA_OPEN_CHA_ID, item.chaId)
                            putExtra(MainActivity.EXTRA_OPEN_CHAT_ID, item.chatId)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        }
                        val rowRequestCode = 50_000 + (appWidgetId and 0x0FFF) * 10 + i
                        val rowPending = PendingIntent.getActivity(
                            context,
                            rowRequestCode,
                            rowIntent,
                            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                        )
                        views.setOnClickPendingIntent(ROW_IDS[i], rowPending)
                    } else {
                        views.setViewVisibility(ROW_IDS[i], View.GONE)
                    }
                }
            }
            return views
        }

        private fun parseItems(rawJson: String): List<RecentChatItem> {
            val trimmed = rawJson.trim()
            if (trimmed.isEmpty()) return emptyList()
            val array = try {
                if (trimmed.startsWith("[")) {
                    JSONArray(trimmed)
                } else {
                    JSONObject(trimmed).optJSONArray("items") ?: return emptyList()
                }
            } catch (_: Exception) {
                return emptyList()
            }
            val result = ArrayList<RecentChatItem>(minOf(array.length(), MAX_ITEMS))
            for (i in 0 until array.length()) {
                if (result.size >= MAX_ITEMS) break
                val obj = array.optJSONObject(i) ?: continue
                val chaId = obj.optString("chaId").trim()
                if (chaId.isEmpty()) continue
                val chatId = obj.optString("chatId").trim()
                val name = obj.optString("name").trim()
                val chatName = obj.optString("chatName").trim()
                val lastInteraction = obj.optLong("lastInteraction", 0L)
                result.add(RecentChatItem(chaId, chatId, name, chatName, lastInteraction))
            }
            return result
        }

        private fun fetchRecentChatsFromServer(context: Context): String? {
            val server = AppSettings.load(context).serverUrl ?: return null
            val origin = AppSettings.originOf(server)
            val endpoint = "$origin/api/widget/recent?limit=$MAX_ITEMS"
            val conn = (URL(endpoint).openConnection() as? HttpURLConnection) ?: return null
            return try {
                conn.requestMethod = "GET"
                conn.connectTimeout = HTTP_TIMEOUT_MS
                conn.readTimeout = HTTP_TIMEOUT_MS
                conn.setRequestProperty("Accept", "application/json")
                val cookie = try {
                    CookieManager.getInstance().getCookie(origin)
                } catch (_: Throwable) {
                    null
                }
                if (!cookie.isNullOrEmpty()) {
                    conn.setRequestProperty("Cookie", cookie)
                }
                if (conn.responseCode !in 200..299) return null
                val body = conn.inputStream.bufferedReader().use { it.readText() }
                val trimmed = body.trim()
                val arr = if (trimmed.startsWith("[")) {
                    JSONArray(trimmed)
                } else {
                    JSONObject(trimmed).optJSONArray("items") ?: return null
                }
                arr.toString()
            } catch (e: Exception) {
                Log.w(TAG, "GET $endpoint failed", e)
                null
            } finally {
                conn.disconnect()
            }
        }
    }
}
