# Sift

Sift is a personal, agent-curated social post aggregator. A curator agent writes approved posts and filter instructions into a per-user store; clients read a clean feed of those posts.

This is a private monorepo.

## Layout

| Path | Purpose |
| --- | --- |
| [`backend/`](backend/) | Go REST API for Cloud Run + Firestore |
| [`ios/`](ios/) | Native SwiftUI iOS client |
| [`firestore.indexes.json`](firestore.indexes.json) | Composite index for the feed query |

The curator talks to Sift over the authenticated REST API. The iOS app uses the same API to read the feed, edit instructions, and request a refresh.

## Backend

The API stores curated posts and instructions under `users/{user_id}` in Firestore. v1 authenticates with a bearer API key mapped to a single `user_id` (default `joel`). Unauthenticated `GET /healthz` and `GET /readyz` are available for process and store probes.

See [`backend/README.md`](backend/README.md) for local development, environment variables, the REST contract, the synthetic probe, and Cloud Run notes.

## iOS

The SwiftUI client stores the backend URL on device and the API key in the Keychain. See [`ios/README.md`](ios/README.md) for build, test, and usage notes.

## CI

GitHub Actions runs `go vet ./...`, `go test -race ./...`, `go build ./...`, builds the backend Docker image, and runs the synthetic probe suite against a local in-memory server on pull requests and pushes to `main`.
