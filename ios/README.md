# Sift iOS

Native SwiftUI client for Sift. The app signs in with Apple, shows the curated feed, lets you follow on-device sources, edit curator instructions, and request a refresh.

## Requirements

- Xcode with the iOS 17 SDK
- iOS 17+ (iPhone and iPad)
- Sign in with Apple (bundle id `com.yobrosoft.sift`)
- A Sift backend that has `SIFT_JWT_SIGNING_KEY` set
- Optional: an X API Bearer Token to fetch X sources
- Optional: iOS 26+ and Apple Intelligence for on-device curation

## Layout

| Path | Purpose |
| --- | --- |
| `Sift.xcodeproj` | App and `SiftTests` targets |
| `Package.swift` | SwiftPM package for `SiftCore`, the app model, and unit tests (`swift test`) |
| `Sift/` | SwiftUI app: sign-in, onboarding, feed, sources, instructions, settings |
| `SiftCore/` | API client, auth session, models, source fetchers, Keychain and settings storage |
| `SiftTests/` | Unit tests |

`SiftCore` targets iOS 17 and macOS 14 so `swift test` can run the package tests on macOS.

## Run

1. Open `ios/Sift.xcodeproj` in Xcode.
2. Select the `Sift` scheme and an iOS Simulator, then run.
3. Sign in with Apple.
4. If curator instructions are empty, save preferences before the feed opens.

The default backend URL is `https://sift-api-151782966477.asia-southeast1.run.app`. Settings can override it for local development. The backend URL is stored in `UserDefaults`. The refresh token, user id, and X Bearer Token are stored in the iOS Keychain (`com.yobrosoft.sift`). The access JWT stays in memory. Local HTTP backends are allowed (`NSAllowsLocalNetworking`). Device installs need a signing team; `DEVELOPMENT_TEAM` is empty in the project. The Sign in with Apple entitlement is `com.apple.developer.applesignin`.

## Use

- Sign-in: Sign in with Apple. The app exchanges the identity token at `POST /v1/auth/apple` and refreshes the session at `POST /v1/auth/refresh`.
- Onboarding: first-time users save plain-text curator preferences before the feed opens.
- Feed: filter by source, pull to refresh, scroll to load the next page, tap a post to open an `http` or `https` URL. Swipe or use the context menu to boost or dismiss a post. New posts that arrive in the background wait behind a pill until you tap it.
- Sources: Settings → Sources. Add X handles or topics, Hacker News feeds or topics, and YouTube `@channel` or `UC...` ids. Up to 100 sources stay active. X fetches need a Bearer Token stored in the Keychain and follow a separate cadence (default every 4 hours). RSS, Atom, and YouTube fetches reuse cached `ETag` / `Last-Modified` validators and treat HTTP 304 as success.
- Decision model: **External Model** (default) asks the backend curator through `POST /v1/refresh`. **Apple Intelligence** fetches enabled sources on device and keeps approved posts locally.
- Instructions: edit the plain-text curator rules. **Refresh after save** asks the backend to trigger a refresh; the save still succeeds if the refresh is cooling down or fails.
- Refresh: pull to refresh reloads the feed, then requests curation. External-model refresh calls `POST /v1/refresh` and honors `retry_at` / `cooldown_seconds`. The app also polls about every 7 minutes while active and registers background refresh as `com.yobrosoft.sift.refresh`.
- Settings: discovery mix (Balanced, Focused, Exploratory), sources, instructions, optional server URL override, and Sign Out.

## Tests

Package tests:

```bash
cd ios
swift test
```

Xcode tests use the `SiftTests` target in `Sift.xcodeproj`. CI builds the `Sift` scheme for the iOS Simulator and runs:

```bash
xcodebuild test \
  -project Sift.xcodeproj \
  -scheme Sift \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,id=<udid>'
```
