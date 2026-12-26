# Sift backend

Go REST API for Sift, Joel's personal agent-curated social post aggregator. The service is meant to run on **GCP Cloud Run** with **Firestore** on the free tier.

## What it does

- Stores curator-approved posts and plain-text filter instructions per user
- Serves a paginated feed sorted by `curated_at` descending
- Accepts batch upserts from the curator, canonicalizing URLs and deduping by SHA-256 of the canonical URL
- Triggers a cooldown-checked, HMAC-signed refresh webhook so the curator can fetch and approve new posts

All documents are scoped under `users/{user_id}` from day one. v1 maps a single API key to `user_id=joel`.

## Requirements

- Go 1.26+
- Optional: a GCP project with Firestore in Native mode for production

## Local development

`.env.example` is a reference for the variables the server reads. The process does not load `.env` files; export values into the environment before starting.

```bash
cd backend
export SIFT_API_KEY=dev-secret
export SIFT_STORE=memory
go run ./cmd/sift-server
```

To reuse a copied `.env` file:

```bash
cp .env.example .env
# set SIFT_API_KEY, then load the file into this shell
set -a && source .env && set +a
go run ./cmd/sift-server
```

The in-memory store needs no GCP credentials.

The server listens on `PORT` (default `8080`). `GET /healthz` and `GET /readyz` are unauthenticated.

```bash
curl -s localhost:8080/healthz
curl -s localhost:8080/readyz
curl -s -H "Authorization: Bearer $SIFT_API_KEY" localhost:8080/v1/feed
```

## Environment variables

| Variable | Default | Purpose |
| --- | --- | --- |
| `PORT` | `8080` | Listen port |
| `SIFT_API_KEY` | required | Bearer token for `/v1/*` |
| `SIFT_USER_ID` | `joel` | Firestore user scope injected after auth |
| `SIFT_STORE` | `memory` if no GCP project, else `firestore` | `memory` or `firestore`. Cloud Run (`K_SERVICE` set) rejects `memory`. |
| `SIFT_GCP_PROJECT` / `GOOGLE_CLOUD_PROJECT` | | Firestore project |
| `SIFT_FIRESTORE_DATABASE` | `(default)` | Firestore database id |
| `SIFT_REFRESH_WEBHOOK_URL` | | Curator webhook URL |
| `SIFT_REFRESH_WEBHOOK_SECRET` | | HMAC-SHA256 secret for `X-Sift-Signature` |
| `SIFT_REFRESH_COOLDOWN` | `5m` | Per-user refresh cooldown (`5m`–`10m` recommended) |
| `SIFT_FEED_DEFAULT_LIMIT` | `20` | Default `GET /v1/feed` page size |
| `SIFT_FEED_MAX_LIMIT` | `100` | Maximum `limit` query value |

## Auth

`/v1/*` requires `Authorization: Bearer <SIFT_API_KEY>`. The middleware compares the key in constant time and injects `user_id` into `context.Context`, so handlers stay auth-agnostic.

## REST API

### `GET /healthz`

Unauthenticated liveness probe. Returns `200` with `{"status":"ok"}` without touching the store.

### `GET /readyz`

Unauthenticated readiness probe. The in-memory store is immediately ready. Firestore performs a lightweight document read with a 2s timeout; a missing sentinel document still counts as reachable. Successful checks are cached for 5s. Failures are not cached.

- Ready: `200` with `{"status":"ready"}`
- Store unreachable or timed out: `503` with `{"status":"not_ready"}` and no store error details

### `GET /v1/feed`

Query parameters:

- `limit` — page size (default 20, max 100)
- `cursor` — opaque cursor from the previous page's `next_cursor`

Response:

```json
{
  "posts": [{ "id": "...", "platform": "x", "url": "https://x.com/...", "summary": "..." }],
  "next_cursor": "..."
}
```

`next_cursor` is `null` on the last page. Posts are sorted by `curated_at` descending, then `id` descending.

### `POST /v1/posts`

Batch upsert approved posts:

```json
{
  "posts": [
    {
      "platform": "x",
      "url": "https://x.com/example/status/1",
      "author_name": "Example",
      "author_handle": "@example",
      "title": "optional",
      "summary": "One or two sentence takeaway written by the curator.",
      "thumbnail_url": "https://...",
      "tags": ["ai"],
      "published_at": "2026-12-25T12:00:00Z",
      "curated_at": "2026-12-26T02:20:00Z"
    }
  ]
}
```

Required fields: `platform`, `url`, `author_name`, `author_handle`, `summary`, `published_at`. Allowed platforms: `x`, `youtube`, `rss`, `instagram`, `tiktok`, `web`. `curated_at` defaults to now (UTC) and is truncated to whole seconds. URLs are canonicalized and stored at `users/{user_id}/posts/{sha256(canonical_url)}`. Duplicate canonical URLs in one batch keep the last write.

The batch must contain 1–100 posts. An empty `posts` array or more than 100 items returns `400`.

A successful upsert returns `200`:

```json
{
  "upserted": 1,
  "posts": [{ "id": "...", "platform": "x", "url": "https://x.com/...", "summary": "..." }]
}
```

`upserted` is the number of posts written after canonical-URL deduplication. `posts` is the stored batch in first-seen canonical-URL order.

When `thumbnail_url` is non-empty it must be an absolute `http` or `https` URL with a host. Relative paths, `javascript:` URLs, and other schemes are rejected with `400`.

Canonicalization lowercases the scheme and host, strips default ports, fragments, and common tracking query parameters, rewrites Twitter/X and YouTube share URLs, and preserves percent-encoded path bytes such as `%2F`. Semicolon-delimited query strings are parsed as separate parameters, invalid percent-encoded queries are rejected, and portless IPv6 hosts keep their brackets (`http://[::1]/`). `http` vs `https` and a leading `www.` on generic hosts remain distinct.

### `GET /v1/instructions`

Returns the current instructions document plus cooldown metadata for client countdowns. If none exists yet:

```json
{
  "instructions": "",
  "updated_at": null,
  "last_refresh_requested_at": null,
  "retry_at": null,
  "cooldown_seconds": 300
}
```

`cooldown_seconds` is the configured refresh cooldown. `retry_at` is an RFC3339 timestamp when a cooldown is active, otherwise `null`.

### `PUT /v1/instructions`

```json
{
  "instructions": "Topics, tone, and safety rules in plain text.",
  "trigger_refresh": false
}
```

`instructions` is required and must be a non-null string. `{}`, a misspelled field, or `{"instructions":null}` returns `400` and leaves the saved document unchanged. An explicit empty string is allowed.

Sets `updated_at` to now. The response includes the same `retry_at` and `cooldown_seconds` fields as `GET /v1/instructions`. When `trigger_refresh` is true, the same cooldown-checked refresh flow as `POST /v1/refresh` runs after the save. The PUT still returns `200` with the saved instructions; a `refresh` object reports `requested`, `cooldown`, `unconfigured`, or `failed`, and includes `retry_at` and `cooldown_seconds`. A successful PUT therefore stays `200` even when `POST /v1/refresh` would have returned `202`.

### `POST /v1/refresh`

Enforces the per-user cooldown using `last_refresh_requested_at`.

- Inside the cooldown: `429 Too Many Requests` with `Retry-After`, `retry_after_seconds`, `retry_at`, and `cooldown_seconds`
- Webhook URL or secret missing: `503` with a clear error
- Webhook call fails: `502` with an error; the recorded cooldown timestamp is rolled back so the client can retry without waiting out the cooldown
- Otherwise: records `last_refresh_requested_at`, POSTs a JSON payload to `SIFT_REFRESH_WEBHOOK_URL`, and returns `202` with `status`, `last_refresh_requested_at`, `retry_at`, and `cooldown_seconds`

The webhook POST body is:

```json
{
  "user_id": "joel",
  "requested_at": "2026-12-26T02:20:00Z",
  "trigger": "manual"
}
```

`trigger` is `"manual"` for `POST /v1/refresh` and `"instructions"` when `PUT /v1/instructions` sets `trigger_refresh` to true. `requested_at` is an RFC3339 UTC timestamp.

The body is signed with HMAC-SHA256 using `SIFT_REFRESH_WEBHOOK_SECRET`. The signature is sent as:

```
X-Sift-Signature: sha256=<hex HMAC>
```

Verify it with a constant-time compare of `HMAC-SHA256(secret, raw_body)`.

## Firestore data model

```
users/{user_id}/posts/{url_sha256}
  id, platform, url, author_name, author_handle, title?, summary,
  thumbnail_url?, tags[], published_at, curated_at

users/{user_id}/config/instructions
  instructions, updated_at, last_refresh_requested_at?
```

The feed query orders by `curated_at` descending and document id descending. The same composite index is checked in at [`firestore.indexes.json`](../firestore.indexes.json). Create it before serving production traffic:

```bash
gcloud firestore indexes composite create \
  --collection-group=posts \
  --query-scope=COLLECTION \
  --field-config field-path=curated_at,order=descending \
  --field-config field-path=__name__,order=descending
```

## Tests

```bash
cd backend
go vet ./...
go test -race ./...
go build ./...
```

Unit and `httptest` coverage uses the in-memory store, so CI does not need GCP credentials.

## Synthetic probe

`backend/cmd/probe` is a black-box checker for a running server. It reads `SIFT_API_KEY` (or `--api-key`) and defaults `--base-url` to `SIFT_BASE_URL` or `http://127.0.0.1:8080`. `--user-id` defaults to `SIFT_PROBE_USER_ID`, then `SIFT_USER_ID`, then `sift-probe`; pair it with the server's `SIFT_USER_ID`. `--timeout` defaults to `10s`.

Read-only checks always run: `GET /healthz`, `GET /readyz`, missing/wrong bearer token, and an invalid feed cursor. Mutating checks (`POST /v1/posts`, `PUT /v1/instructions`, and optional refresh) run automatically against loopback URLs. Non-loopback targets require `--allow-writes`.

```bash
cd backend
export SIFT_API_KEY=dev-secret
go run ./cmd/probe --base-url http://127.0.0.1:8080
```

Refresh checks stay off unless `--test-refresh` is set. That mode needs the same HMAC secret as the server and a local mock receiver:

```bash
export SIFT_REFRESH_WEBHOOK_SECRET=dev-webhook-secret
go run ./cmd/probe --webhook-server --listen 127.0.0.1:18081
```

Point the API server at `SIFT_REFRESH_WEBHOOK_URL=http://127.0.0.1:18081/`, then:

```bash
go run ./cmd/probe \
  --base-url http://127.0.0.1:8080 \
  --test-refresh \
  --webhook-capture-url http://127.0.0.1:18081
```

`--webhook-secret` defaults to `SIFT_REFRESH_WEBHOOK_SECRET`. `--webhook-capture-url` defaults to `SIFT_PROBE_WEBHOOK_CAPTURE_URL`. `--listen` defaults to `SIFT_PROBE_WEBHOOK_LISTEN` or `127.0.0.1:18081`. Probe output does not print API keys or webhook secrets.

## Cloud Run

Build and deploy the multi-stage image in `backend/Dockerfile` (distroless, CA certs included):

```bash
gcloud run deploy sift-api \
  --source backend \
  --region us-central1 \
  --allow-unauthenticated \
  --set-env-vars SIFT_STORE=firestore,SIFT_GCP_PROJECT=PROJECT_ID,SIFT_USER_ID=joel \
  --set-secrets SIFT_API_KEY=sift-api-key:latest,SIFT_REFRESH_WEBHOOK_SECRET=sift-refresh-webhook-secret:latest
```

`--allow-unauthenticated` is for Cloud Run IAM; application auth still requires the bearer API key. Cloud Run injects `PORT` and sets `K_SERVICE`; the process refuses `SIFT_STORE=memory` in that environment. Grant the Cloud Run service account Firestore access. Point liveness at `GET /healthz` and readiness at `GET /readyz`. The process shuts down cleanly on `SIGINT`/`SIGTERM` and logs JSON via `log/slog`.
