# Sift for iOS

SwiftUI client for Joel's personal Sift feed. The app talks to the Go REST API in `backend/` with `Authorization: Bearer <key>`, stores the API key in the iOS Keychain, and is meant to open in Xcode for Simulator runs and TestFlight archives.

There are no third-party dependencies.

## Requirements

- macOS with Xcode 15.4 or later
- iOS 17 Simulator or device
- A running Sift backend and API key

## Open in Xcode

```bash
open ios/Sift.xcodeproj
```

Select the **Sift** scheme and an iPhone Simulator, then Run.

On first launch the feed shows an unconfigured state. Open **Settings**, enter:

- Backend base URL, for example `https://YOUR-CLOUD-RUN-URL` or `http://127.0.0.1:8080` for a local server
- API key matching `SIFT_API_KEY`

The API key is written only to the Keychain (`Security.framework`). It is never stored in `UserDefaults`.

Local HTTP is allowed for Simulator via `NSAllowsLocalNetworking`. Use HTTPS for TestFlight and production.

## What the app does

- Chronological feed from `GET /v1/feed` with cursor pagination and pull-to-refresh
- Platform badges for `x`, `youtube`, `rss`, `instagram`, `tiktok`, and `web`
- Tapping a post opens the URL in `SFSafariViewController` with the standard **Done** button
- Instructions editor for `GET` / `PUT /v1/instructions`, with an optional refresh on save
- On-demand refresh via `POST /v1/refresh`, with a live cooldown countdown
- Settings sheet for backend URL and API key

Cooldown UI prefers optional `retry_at` (RFC3339) and `cooldown_seconds` when the backend sends them. If those fields are absent, the client falls back to `retry_after_seconds` and `last_refresh_requested_at` (using the backend default of 5 minutes when only the timestamp is present).

If **Refresh after save** cannot start because of cooldown, an unconfigured webhook, or a webhook failure, the PUT still succeeds and the editor reports that instructions saved.

## Tests

From Xcode: **Product → Test** with the Sift scheme.

From the command line on a Mac:

```bash
cd ios
xcodebuild test -scheme Sift -destination 'platform=iOS Simulator,name=iPhone 16'
```

The same core tests also run with SwiftPM, including on Linux:

```bash
cd ios
swift test
```

Coverage includes:

- JSON decoding/encoding for feed pagination, instructions, refresh, and optional cooldown fields
- API client requests with a `URLProtocol` mock (Bearer header, paths, query cursors, 401/429)
- Keychain store abstraction and confirmation that the API key is not written to `UserDefaults`

## Archive for TestFlight

1. Open `ios/Sift.xcodeproj` in Xcode.
2. Select the **Sift** target → **Signing & Capabilities**.
3. Choose your Team and confirm the bundle identifier `com.yobrosoft.sift` (change it if that ID is already taken).
4. Set a unique version/build if you are uploading again.
5. Choose **Any iOS Device (arm64)** as the destination.
6. **Product → Archive**.
7. In the Organizer, **Distribute App → App Store Connect → Upload**.
8. After processing, add the build to TestFlight in App Store Connect.

`ITSAppUsesNonExemptEncryption` is set to `false` because the app uses only standard HTTPS.

## Project layout

```
ios/
  Sift.xcodeproj          Xcode app, SiftCore static library, and unit tests
  Package.swift           SwiftPM package for SiftCore and Linux/macOS tests
  Sift/                   SwiftUI app
  SiftCore/               API client, models, Keychain settings store
  SiftTests/              Unit tests
```

Do not commit API keys, `.env` files, or signing certificates.
