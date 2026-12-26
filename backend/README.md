# Sift backend

Go REST API for Sift, Joel's personal agent-curated social post aggregator. The service is meant to run on **GCP Cloud Run** with **Firestore** on the free tier.

PR #1 ships the REST API only. MCP tools are intentionally deferred.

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

```bash
cd backend
cp .env.example .env
# set SIFT_API_KEY in the environment; the in-memory store needs no GCP credentials
export SIFT_API_KEY=dev-secret
export SIFT_STORE=memory
go run ./cmd/sift-server
```

The server listens on `PORT` (default `8080`). `GET /healthz` is an unauthenticated liveness probe. `GET /readyz` is an unauthenticated readiness probe that checks the store.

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

`/v1/*` requires `Authorization: Bearer <SIFT_API_KEY>`. The middleware compares the key in constant time and injects `user_id` into `context.Context`, so handlers stay auth-agnostic. Sign in with Apple / Firebase Auth JWTs can replace this middleware later without changing handlers.

## REST API

### `GET /healthz`

Unauthenticated liveness probe. Returns `200 {"status":"ok"}` without touching the store.

### `GET /readyz`

Unauthenticated readiness probe. The in-memory store is immediately ready. Firestore readiness is a lightweight document read with a short timeout. Returns `200 {"status":"ready"}` when the store is reachable and `503 {"status":"not_ready"}` when it is not. The error body does not include credentials or raw store errors.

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
- Otherwise: records `last_refresh_requested_at`, POSTs a JSON payload to `SIFT_REFRESH_WEBHOOK_URL`, and returns `202` with `status`, `last_refresh_requested_at`, `retry_at`, and `cooldown_seconds`
- If the webhook fails, the recorded timestamp is rolled back so the client can retry without waiting out the cooldown

The webhook body is signed with HMAC-SHA256 using `SIFT_REFRESH_WEBHOOK_SECRET`. The signature is sent as:

```
X-Sift-Signature: sha256=<hex>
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

The feed query orders by `curated_at` descending and document id descending. Create this composite index before serving production traffic. The same definition is committed in [`../firestore.indexes.json`](../firestore.indexes.json):

```bash
gcloud firestore indexes composite create \
  --collection-group=posts \
  --query-scope=COLLECTION \
  --field-config field-path=curated_at,order=descending \
  --field-config field-path=__name__,order=descending
```

Or deploy the committed file with the Firebase CLI from the repo root:

```bash
firebase deploy --only firestore:indexes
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

`backend/cmd/probe` is a stdlib-only black-box checker. Point it at any running Sift API:

```bash
export SIFT_BASE_URL=http://127.0.0.1:8080
export SIFT_API_KEY=dev-secret
go run ./cmd/probe --user-id sift-probe
```

`--user-id` labels the probe run and is used in isolated probe post URLs. v1 still maps one API key to the server's `SIFT_USER_ID`, so live probes should target a dedicated probe user (for example `SIFT_USER_ID=sift-probe`) rather than a real feed. The instructions check restores the previous text after the round-trip.

Refresh checks are opt-in so staging and production probes do not call a live curator webhook or burn a cooldown:

```bash
# terminal 1: local mock receiver
go run ./cmd/probe --webhook-server --listen 127.0.0.1:18081 --webhook-secret "$SIFT_REFRESH_WEBHOOK_SECRET"

# terminal 2: API configured with SIFT_REFRESH_WEBHOOK_URL=http://127.0.0.1:18081/
go run ./cmd/probe --user-id sift-probe --test-refresh --webhook-capture-url http://127.0.0.1:18081
```

The suite asserts `/healthz`, `/readyz`, auth rejection, canonical URL dedupe, feed pagination, instructions, and (when `--test-refresh` is set) `202` + HMAC-SHA256 `X-Sift-Signature` + `429` with `Retry-After`. It prints one PASS/FAIL line per check and exits non-zero on any failure.

## Cloud Run

Build and deploy the multi-stage image in `backend/Dockerfile` (distroless, CA certs included). Keep these flags on manual and future deploys so a personal instance stays inside the Cloud Run free tier: scale to zero when idle, cap runaway instances, and use request-based CPU.

| Flag | Suggested value | Why |
| --- | --- | --- |
| `--min-instances=0` | `0` | Scale to zero; idle min instances are billed |
| `--max-instances` | `2` | Hard cap so a traffic spike cannot fan out |
| `--concurrency` | `80` | Default; share one instance across concurrent requests |
| `--memory` | `512Mi` | Enough for the Go API + Firestore client without over-allocating GiB-seconds |
| `--cpu` | `1` | One vCPU with CPU throttling (request-based billing) |

```bash
gcloud run deploy sift-api \
  --source backend \
  --region us-central1 \
  --allow-unauthenticated \
  --min-instances=0 \
  --max-instances=2 \
  --concurrency=80 \
  --memory=512Mi \
  --cpu=1 \
  --cpu-throttling \
  --set-env-vars SIFT_STORE=firestore,SIFT_GCP_PROJECT=PROJECT_ID,SIFT_USER_ID=joel \
  --set-secrets SIFT_API_KEY=sift-api-key:latest,SIFT_REFRESH_WEBHOOK_SECRET=sift-refresh-webhook-secret:latest
```

`--allow-unauthenticated` is for Cloud Run IAM; application auth still requires the bearer API key. Use `/healthz` as the liveness probe and `/readyz` as the startup or readiness probe. Grant the Cloud Run service account Firestore access. The process shuts down cleanly on `SIGINT`/`SIGTERM` and logs JSON via `log/slog`.
