# Sift iOS

Native SwiftUI client for the Sift REST API. The app shows the curated feed, lets you edit curator instructions, and can request a refresh.

## Requirements

- Xcode with the iOS 17 SDK
- iOS 17+ (iPhone and iPad)
- A running Sift backend URL and API key

## Layout

| Path | Purpose |
| --- | --- |
| `Sift.xcodeproj` | App and `SiftTests` targets |
| `Package.swift` | SwiftPM package for `SiftCore` and unit tests (`swift test`) |
| `Sift/` | SwiftUI app: feed, instructions, settings |
| `SiftCore/` | API client, models, Keychain and settings storage |
| `SiftTests/` | Unit tests |

`SiftCore` targets iOS 17 and macOS 14 so `swift test` can run the package tests on macOS.

## Run

1. Open `ios/Sift.xcodeproj` in Xcode.
2. Select the `Sift` scheme and an iOS Simulator, then run.
3. Open Settings, enter the backend URL and API key, and save.

The backend URL is stored in `UserDefaults`. The API key is stored in the iOS Keychain (`com.yobrosoft.sift`). Local HTTP backends are allowed (`NSAllowsLocalNetworking`). Device installs need a signing team; `DEVELOPMENT_TEAM` is empty in the project.

## Use

- Feed: pull to refresh, scroll to load the next page, tap a post to open an `http` or `https` URL in Safari.
- Instructions: edit the plain-text curator rules. **Refresh after save** asks the backend to trigger a refresh; the save still succeeds if the refresh is cooling down or fails.
- Refresh: the toolbar button calls `POST /v1/refresh` and shows a cooldown countdown from `retry_at` / `cooldown_seconds`.

Until Settings has a valid backend URL and API key, the feed shows a connect prompt.

## Tests

Package tests:

```bash
cd ios
swift test
```

Xcode tests use the `SiftTests` target in `Sift.xcodeproj`.
