# Sift

Sift is a personal social post aggregator. A curator writes approved posts and filter instructions into a per-user store. The iOS app signs in with Apple, reads that feed, and can also fetch X, Hacker News, and YouTube sources on device.

This is a private monorepo.

## Layout

| Path | Purpose |
| --- | --- |
| [`backend/`](backend/) | Go REST API for Cloud Run + Firestore |
| [`ios/`](ios/) | Native SwiftUI iOS client |
| [`formal/`](formal/) | Lean 4 models, proofs, and oracles |
| [`firestore.indexes.json`](firestore.indexes.json) | Composite index for the feed query |
| [`testdata/canonical_urls.json`](testdata/canonical_urls.json) | Shared URL canonicalization cases |

The curator talks to Sift over the authenticated REST API. The iOS app uses the same API to sign in, read the feed, edit instructions, and request a refresh. On-device sources and engagement stay on the phone unless the client later syncs them through the API.

## Backend

The API stores curated posts, instructions, and synced X leads under `users/{user_id}` in Firestore. Callers authenticate with a machine bearer key or a Sign in with Apple access JWT. Unauthenticated `GET /health` and `GET /ready` are available for process and store probes.

See [`backend/README.md`](backend/README.md) for local development, environment variables, the REST contract, the synthetic probe, and Cloud Run notes.

## iOS

The SwiftUI client signs in with Apple, stores the refresh token in the Keychain, and keeps the backend URL in `UserDefaults`. See [`ios/README.md`](ios/README.md) for build, test, and usage notes.

## Formal verification

Lean 4 packages under [`formal/`](formal/) model auth sessions, feed TTL/pagination, refresh cooldown, on-device engagement, and local URL merge. See [`formal/README.md`](formal/README.md) for build and oracle commands.

## CI

GitHub Actions on pull requests and pushes to `main`:

- **Backend CI** checks `gofmt`, runs `staticcheck`, `go vet ./...`, `go test -race ./...`, and `go build ./...`, builds the backend Docker image, and runs the synthetic probe suite against a local in-memory server.
- **iOS CI** runs when `ios/`, `testdata/canonical_urls.json`, or the iOS workflow changes: `swift test`, an iOS Simulator build, and `xcodebuild test`.
- **Formal CI** builds each Lean package, checks proofs, and runs the matching oracle or Go differential tests.
