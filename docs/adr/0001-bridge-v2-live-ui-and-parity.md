# ADR 0001: Native Bridge v2, Enhanced Dynamic Island / Live Updates, and iOS-Android Parity

- **Status**: Accepted
- **Date**: 2026-12-11

## Context

The upstream `PocketRisu-App` wrapper provides reliable background keep-alive, iOS Live Activities, and Android Live Updates (Now Bar), but:
1. iOS Dynamic Island and Lock Screen views are minimal: generic spinner/icon, no character avatar, no pipeline progress visualization, no visual distinction between `thinking` (`추론중`) and `writing` (`응답 생성중`), and only a single `Stop` action.
2. iOS lacks biometric app lock / background privacy blur (Android already has PIN + biometric lock) and haptic feedback.
3. Users relying heavily on the **Provider Manager** plugin need explicit `추론중` (Amber), `도구 호출` (Violet), and `응답 생성중` (Emerald) tracking with token/char counters and speed — consistently across both **iOS** and **Android**.
4. Building unsigned `.ipa` and `.apk` releases from a Linux workstation requires automated GitHub Actions workflows.

## Decision

### 1. Bridge Protocol v2 (Shared by iOS `BridgeScript.swift` and Android `bridge.js`)
Support extended optional fields from `pocketrisu:generation` while maintaining full fallback compatibility with stock PocketRisu servers:
- `start`: `jobId`, `title`, `model`, `stage`, `avatar` (base64 JPEG thumbnail, ≤ 1800 raw bytes)
- `progress`: `jobId`, `chars`, `preview`, `thinking`, `extras`, `stage`, `phase`, `model`, `thoughtChars`, `countUnit`, `speed`, `toolName`, `retryInfo`
- `end`: `jobId`, `status`, `chars`, `preview`, `thoughtChars`
- Native → Page commands: `__pocketRisuStopGeneration(jobId)`, `__pocketRisuOpenChat(jobId)`, `__pocketRisuRerollGeneration(jobId)`, `__pocketRisuEdgeSwipe(direction)`.
- Tier-3 DOM fallback also observes `#yumi-flotting-window` (Provider Manager floating status) and `<details data-pm-thinking="v1">` so even stock servers with Provider Manager report `thinking` / `tool` / `writing`.

### 2. Avatar Delivery Without App Groups
Transmit a compact 48×48 JPEG (`≤ 1800 bytes` raw, `avatarData: Data?` on iOS `GenerationAttributes`, `Bitmap` large icon on Android) so iOS Live Activities stay safely below the 4 KB ActivityKit limit without requiring App Group entitlements (preserving zero-friction free Apple ID sideloading via Sideloadly / AltStore / SideStore).

### 3. iOS & Android Feature Parity
Both platforms implement:
- **Unified Phase Palette & Labels**:
  - `preparing` (`준비 중`, `#60A5FA`), `memory` (`메모리 처리`, `#DB2777`), `thinking` (`추론중`, `#F6AD55`), `tool` (`도구 호출`, `#A78BFA`), `waiting` (`응답 대기`, `#34D399`), `writing` (`응답 생성중`, `#34D399`), `extras` (`후처리 중`, `#8B5CF6`), `reconnecting` (`재연결 중`, `#60A5FA`), `done` (`응답 완료`, `#22C55E`), `failed` (`생성 실패`, `#EF4444`), `stopped` (`중지됨`, `#9CA3AF`).
- **4-Stage Pipeline Bar** (Prepare → Memory → Think/Tool/Write → Post-process) with active stage highlight.
- **Character Avatar** (iOS: circular avatar with phase-tinted ring in Dynamic Island Leading & Lock Screen; Android: circular `LargeIcon` on live & completion notifications).
- **Rich Metrics**: thinking count (`추론중 · 540t`), writing count & speed (`420자 · 38자/초` or `t/s`), active tool name (`도구: web_search`), retry info.
- **Interactive Actions**: `Stop` while running, `Reroll` (`다시 생성`) when `done`, `Retry` (`재시도`) when `failed`.
- **UX Polish**: Haptic feedback on phase transitions / completion (both platforms); iOS Face ID / Touch ID lock + app-switcher privacy blur (matching Android's existing lock); iOS edge-swipe gesture forwarding to the web mobile drawer.

### 4. CI Build Pipeline
Add `.github/workflows/build.yml` on `Sallos725/PocketRisu-App` using:
- `ubuntu-latest` (JDK 17 + Android SDK) to build `PocketRisu-Android.apk`
- `macos-latest` (Xcode + `xcodegen`) to build unsigned `PocketRisu-iOS.ipa` (with `CODE_SIGNING_ALLOWED=NO` packaged into `Payload/PocketRisu.app`)
Both artifacts are uploaded on push/PR/manual dispatch, and attached to GitHub Releases on version tags (`v*`).

## Consequences

- **Positive**: Identical user experience across iOS Dynamic Island and Android Now Bar / Live Updates; works seamlessly with Provider Manager v1.22.0; every push produces ready-to-install `.apk` and unsigned `.ipa` artifacts via GitHub Actions.
- **Trade-off**: Carrying a small JPEG thumbnail in `GenerationAttributes` adds ~1.5 KB to Live Activity initial attributes; strict byte-cap enforcement (`≤ 1800 bytes`) guarantees ActivityKit never rejects updates.
