# PocketRisu App (iOS · Android · macOS)

셀프호스팅 [PocketRisu](https://github.com/PocketRisu/PocketRisu) 웹앱을 **iPhone / iPad, Android, macOS**에서 네이티브 경험으로 사용하기 위한 3플랫폼 래퍼 앱입니다.

```mermaid
flowchart LR
    PM["Provider Manager / PocketRisu Web"] -->|"Bridge Protocol v2.1\n(phase, thoughtPreview, avatar, toolName)"| Bridge["Native WebView Bridge"]
    Server["PocketRisu Server\n(/api/model-jobs + /api/sync/events + /api/widget/recent)"] <-->|"Durable Journal + SSE Sync"| PM
    Bridge --> iOS["iOS / iPadOS\nDynamic Island · Lock Screen · Widget · Face ID"]
    Bridge --> Android["Android\nLive Updates (Now Bar) · Home Widget · Biometric"]
    Bridge --> macOS["macOS\nMenu Bar Live HUD · App Nap Guard · Option+Space · Touch ID"]
```

---

## 주요 기능 (v2.1)

### 공통 (iOS · Android · macOS 1:1 패리티)
- **Provider Manager 실시간 단계 연동 (플러그인 무수정)**:
  - 🔵 **준비 중 / 재연결** (`#60A5FA`)
  - 🔴 **메모리 처리 (HypaV3)** (`#DB2777`)
  - 🟠 **추론중 (`thinking`)** (`#F6AD55`) — 토큰/글자 수 + 선택적 추론 1줄 미리보기
  - 🟣 **도구 호출 (`tool`)** (`#A78BFA`) — 현재 실행 중인 도구명 표시
  - 🟢 **응답 생성중 (`writing`)** (`#34D399`) — 글자/토큰 수 + 실시간 속도(`t/s` / `자/초`) + 프리뷰
  - 🟣 **후처리 (Lightboard)** (`#8B5CF6`)
- **캐릭터 원형 아바타 + 4단계 파이프라인 스텝 바 + 완료 요약 카드** (총 소요 시간·추론량·본문량·평균 속도)
- **인터랙티브 제어**: 진행 중 `중지`, 완료 시 `다시 생성(리롤)`, 실패 시 `재시도`
- **음악 공존 백그라운드 전략**: Web Audio(`strong_keepalive_v2`) 기본 OFF — 음악/유튜브 재생을 끊지 않으며 서버사이드 저널링(`/api/model-jobs`)과 결합해 생성 유실을 방지합니다.

### iOS / iPadOS (iOS 17+, 무료 Apple ID 사이드로드 호환)
- **Edge-to-Edge 풀스크린**: 다이나믹 아일랜드·홈 인디케이터까지 자연스럽게 확장 (`viewport-fit=cover`)
- **다이나믹 아일랜드 & 잠금화면 Live Activity**: App Group 없이 48×48 JPEG 아바타(≤1.8KB) 표시
- **홈 화면 / 잠금화면 위젯 (`RecentChatsWidget`)**: App Group 없이 `AppIntentConfiguration`으로 서버 주소 지정 → 최근 채팅 바로가기 딥링크
- **3손가락 탭 인앱 퀵 유틸리티**: 새로고침, 웹 캐시 정리(로그인 유지), KeepAlive/추론 미리보기/햅틱 토글, 메모리 진단
- **이미지 롱프레스 저장 & 공유 시트**, **Face ID / 프라이버시 블러**, **좌/우 엣지 스와이프 드로어**, **1초 네이티브 백그라운드 폴링 하트비트**

### Android (Android 10+ / Live Updates API 36)
- **Live Updates (One UI Now Bar)** + 원형 캐릭터 `LargeIcon` + 4단계 진행 표시 + 추론 1줄 미리보기 + 완료 요약
- **홈 화면 위젯 (`RecentChatsWidgetProvider`)**: 최근 채팅 자동 동기화 + 원탭 직행
- **3손가락 탭 빠른 도구**, **PIN + 생체 잠금**, **햅틱 진동**

### macOS (macOS 14+, 7일 재서명 만료 없음)
- **상단 메뉴바 라이브 인디케이터 (`MenuBarExtra`)**: 다른 앱 작업 중에도 `추론중` / `도구 호출` / `응답 생성중` 실시간 확인 + 팝오버에서 아바타·4단계 바·프리뷰·중지/리롤 제어
- **App Nap 방지 (`ProcessInfo.beginActivity`)**: 창을 최소화하거나 백그라운드에 둬도 생성 끊김 없음
- **글로벌 단축키 (`⌥ + Space`)** 창 즉시 소환/숨김, **멀티 서버 프로파일 (`Cmd+1/2/3`)**, **Touch ID 잠금**, **Dock 뱃지 & 완료 알림**, **`Cmd+K` 퀵 유틸리티**

---

## 빌드 & 설치

GitHub Actions(`.github/workflows/build.yml`)에서 푸시 및 태그(`v*`)마다 3플랫폼 아티팩트를 자동 빌드합니다:
- **Android**: `PocketRisu-Android.apk`
- **iOS / iPadOS**: `PocketRisu-iOS.ipa` (Sideloadly / AltStore / SideStore) 또는 Xcode에서 `ios/PocketRisuApp.xcodeproj` 열어 직접 `Cmd + R`
- **macOS**: `PocketRisu-macOS.dmg` / `PocketRisu-macOS.app.zip` (또는 `cd macos && xcodegen generate && open PocketRisuMac.xcodeproj`)

> 설계 결정 문서는 [`docs/adr/`](./docs/adr/)에 기록되어 있습니다.
