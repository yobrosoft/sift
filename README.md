# Sift

Sift is a personal, agent-curated social post aggregator. A curator agent writes approved posts and filter instructions into a per-user store; clients read a clean feed of those posts.

This is a private monorepo.

## Layout

| Path | Status | Purpose |
| --- | --- | --- |
| [`backend/`](backend/) | On `main` | Go REST API for Cloud Run + Firestore |
| `ios/` | Not yet on `main` | Native iOS client |

The curator talks to Sift over the authenticated REST API.

## Backend (v1)

The API stores curated posts and instructions under `users/{user_id}` in Firestore so additional users can be added later without a schema migration. v1 authenticates with a bearer API key mapped to a single `user_id` (default `joel`).

See [`backend/README.md`](backend/README.md) for local development, environment variables, the REST contract, and Cloud Run notes.

## CI

GitHub Actions runs `go vet ./...`, `go test -race ./...`, `go build ./...`, and builds the backend Docker image on pull requests and pushes to `main`.
