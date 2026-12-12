# ADR 0002: Music-Safe Background Keep-Alive (Web Audio Off by Default)

- **Status**: Accepted
- **Date**: 2026-12-12

## Context

`PocketRisu-App` previously enabled Web Audio `strongKeepAlive` (`AudioContext` playing a 20 Hz sine wave inside the WebView) by default on both iOS and Android. On iOS, activating a WebKit `AudioContext` claims an additional media audio session that can pause or duck background music/podcasts (Apple Music, Spotify, YouTube).

With PocketRisu server-side durable streaming (`ADR 0003` in `pocketrisu-src`), server journals preserve LLM responses even if the mobile client suspends or drops connectivity.

## Decision

1. **Default `strongKeepAlive` (Web Audio) to `false`** on both iOS (`strong_keepalive_v2`) and Android (`strong_keepalive_v2`) so music/audio playback in other apps is never interrupted by default. Users can still opt in via Settings if using a stock server without durable streaming.
2. **Keep native music-safe keep-alive optional and non-intrusive on iOS**:
   - `KeepAlive.swift` continues using `AVAudioSession.Category.playback` with `[.mixWithOthers]` (allowing background music to keep playing concurrently while keeping the app alive for local completion notifications and live Dynamic Island updates), and omits `.notifyOthersOnDeactivation` on `stop()` to avoid spurious audio-session state transitions in other media apps.
   - Add an explicit `audio_keepalive` toggle (default `true`) in iOS Settings so users who want zero background audio session usage can disable it completely while relying on server-side journaling.

## Consequences

- **Positive**: Eliminates music interruption caused by WebKit's `AudioContext` while preserving app-local completion notifications and real-time Dynamic Island updates (and guaranteeing zero generation loss via server-side journaling).
- **Trade-off**: Against stock PocketRisu servers without durable streaming, users who disable both Web Audio and native `.mixWithOthers` audio may experience OS suspension after ~30 seconds in background.
