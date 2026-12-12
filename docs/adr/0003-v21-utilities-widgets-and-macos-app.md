# ADR 0003: Phase 3 & 4 — v2.1 Native Utilities, Widgets, and Native macOS App

- **Status**: Accepted
- **Date**: 2026-12-12

## Context

With Bridge Protocol v2.1 and server-side durable streaming in place, users want:
1. **iOS & Android v2.1 parity**:
   - In-app **Quick Utility Overlay** invoked by a **3-finger tap** (zero interference with custom in-bot HUDs): quick reload, cache clear, server profile switcher, KeepAlive/thought-preview toggles, and live connection/memory diagnostics.
   - **iOS image long-press save & share sheet** (matching Android's long-press image save).
   - **Dynamic Island / Now Bar v2.1 polish**: optional 1-line `thoughtPreview` during `thinking`, completion summary card (total duration + thinking/output count + speed), and smoother active indicators.
   - **Home/Lock screen widgets**: iOS `AppIntentConfiguration` (zero App Group entitlements — free Apple ID compatible) querying `GET /api/widget/recent`, and Android `AppWidgetProvider` synced automatically from the app + `/api/widget/recent`.
2. **Native macOS 14+ App (`macos/`)**:
   - Dedicated SwiftUI + AppKit `WKWebView` target sharing the Bridge v2.1 protocol.
   - **Menu Bar Live Indicator (`MenuBarExtra`)**: macOS counterpart to Dynamic Island showing real-time phase (`추론중` / `도구 호출` / `응답 생성중`) + count, with a rich popover (avatar, 4-stage bar, preview, stop/reroll/open).
   - **App Nap Prevention**: `ProcessInfo.processInfo.beginActivity` during active generations so minimized/background windows never throttle.
   - **Desktop Power Features**: Global toggle hotkey (`Option + Space` via Carbon `RegisterEventHotKey`), Touch ID lock (`LocalAuthentication`), Dock badge + `UNUserNotificationCenter` completion notifications, multi-server profiles (`Cmd+1/2/3`), native file open/download panels.
3. **Unified 3-Platform CI (`.github/workflows/build.yml`)**:
   - Single GitHub Actions workflow building `PocketRisu-Android.apk`, unsigned `PocketRisu-iOS.ipa`, and `PocketRisu-macOS.dmg` (+ `.app.zip`).

## Decision

Implement three isolated native targets in `Sallos725/PocketRisu-App`:
- `ios/` (v2.1.0, build 8) — iOS 17+ / iPadOS 17+, free Apple ID compatible (no App Groups).
- `android/` (v2.1.0, versionCode 8) — Android 10+ / Live Updates API 36.
- `macos/` (v2.1.0, build 8) — macOS 14+, XcodeGen-managed `macos/project.yml`, packaged into `.dmg` in CI.

## Deep-Link & Bridge v2.1 Contract
- `pocketrisu://open?jobId=<id>` — focus active/recent job chat.
- `pocketrisu://open-char?chaId=<chaId>&chatId=<chatId>` — focus specific character & chat from widgets.
- `pocketrisu://reroll?jobId=<id>` — reroll/retry latest response.
- Page → Native events:
  - `progress` adds optional `thoughtPreview` (string, ≤ 120 chars).
  - `recent-chats` (`{ type: 'recent-chats', items: [{ chaId, chatId, name, chatName, lastInteraction }] }`) for automatic widget caching.
  - `image-action` (`{ type: 'image-action', src, alt }`) on iOS/macOS for native save/share sheet.
- Native → Page commands:
  - `window.__pocketRisuOpenChar(chaId, chatId)` → dispatches `pocketrisu:open-char`.

## Consequences

- **Positive**: Complete cross-Apple + Android ecosystem (iPhone, iPad, Mac, Android) built automatically on every push with zero 7-day signing expiration on macOS and zero App Group friction on free-ID iOS sideloading.
- **Trade-off**: Three native targets require maintaining strict protocol parity across Swift (iOS/macOS) and Kotlin (Android); centralized ADRs and CI compilation catch any drift immediately.
