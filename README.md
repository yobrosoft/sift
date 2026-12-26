# Sift

Sift is a personal, agent-curated social post aggregator. A curator agent writes approved posts and filter instructions into a per-user store; clients read a clean feed of those posts.

This is a private monorepo.

## Layout

| Path | Status | Purpose |
| --- | --- | --- |
| [`backend/`](backend/) | PR #1 | Go REST API for Cloud Run + Firestore |
| `ios/` | PR #2 | Native iOS client (coming next) |

MCP tools are intentionally out of scope for the first backend PR. The curator talks to Sift over the authenticated REST API.

## Backend (v1)

The API stores curated posts and instructions under `users/{user_id}` in Firestore so additional users can be added later without a schema migration. v1 authenticates with a bearer API key mapped to a single `user_id` (default `joel`).

See [`backend/README.md`](backend/README.md) for local development, environment variables, the REST contract, readiness probes, the synthetic probe CLI, and Cloud Run notes.

The feed pagination query needs the composite index in [`firestore.indexes.json`](firestore.indexes.json) (`posts`: `curated_at` DESC, `__name__` DESC).

## CI

GitHub Actions runs `go vet ./...`, `go test -race ./...`, and `go build ./...` for the backend on pull requests and pushes to `main`. It also builds `backend/Dockerfile` and runs the black-box synthetic probe suite against a local in-memory server.
