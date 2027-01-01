# Sift backend

Go REST API for Sift, a personal social post aggregator. The service is meant to run on **GCP Cloud Run** with **Firestore**.

## What it does

- Stores curator-approved posts, plain-text filter instructions, and synced X leads per user
- Serves a paginated feed sorted by `curated_at` descending, hiding posts past `expires_at`
- Accepts batch upserts from the curator, canonicalizing URLs and deduping by SHA-256 of the canonical URL
- Issues Sign in with Apple sessions (15-minute access JWT + rotating refresh token)
- Triggers a cooldown-checked, HMAC-signed refresh webhook so the curator can fetch and approve new posts

User documents live under `users/{user_id}`. Machine API keys map to `SIFT_USER_ID` (default `joel`). Apple sessions use the resolved Sift user id as the JWT subject.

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
# set at least one auth secret, then load the file into this shell
set -a && source .env && set +a
go run ./cmd/sift-server
```

The in-memory store needs no GCP credentials.

The server listens on `PORT` (default `8080`). `GET /health` and `GET /ready` are unauthenticated.

```bash
curl -s localhost:8080/health
curl -s localhost:8080/ready
curl -s -H "Authorization: Bearer $SIFT_API_KEY" localhost:8080/v1/feed
```

For Sign in with Apple, also set `SIFT_JWT_SIGNING_KEY` to at least 32 bytes.

## Environment variables

| Variable | Default | Purpose |
| --- | --- | --- |
| `PORT` | `8080` | Listen port |
| `SIFT_API_KEY` | | RoleUser bearer key. At least one of `SIFT_API_KEY`, `SIFT_CURATOR_API_KEY`, `SIFT_PROBE_API_KEY`, or `SIFT_JWT_SIGNING_KEY` is required. |
| `SIFT_CURATOR_API_KEY` | | Optional RoleCurator key. Must be distinct from the other machine keys. |
| `SIFT_PROBE_API_KEY` | | Optional RoleProbe key. Must be distinct from the other machine keys. |
| `SIFT_JWT_SIGNING_KEY` | | Optional HS256 key for Apple access JWTs. Minimum 32 bytes. Required for Sign in with Apple. |
| `SIFT_APPLE_AUDIENCE` | `com.yobrosoft.sift` | Apple identity-token audience |
| `SIFT_APPLE_USER_MAP` | | Comma-separated `<apple_sub>=<user_id>` allowlist |
| `SIFT_APPLE_AUTO_PROVISION` | `true` if the user map is empty, else `false` | `true` or `false`. Creates a Sift user for an unknown Apple subject. |
| `SIFT_APPLE_AUTO_CLAIM_USER_ID` | | Optional reserved user id claimed by the first auto-provisioned Apple subject |
| `SIFT_USER_ID` | `joel` | Firestore user scope for machine API keys. Must not contain `/`. |
| `SIFT_STORE` | `memory` if no GCP project, else `firestore` | `memory` or `firestore`. Cloud Run (`K_SERVICE` set) rejects `memory`. |
| `SIFT_GCP_PROJECT` / `GOOGLE_CLOUD_PROJECT` | | Firestore project. Required when `SIFT_STORE=firestore`. |
| `SIFT_FIRESTORE_DATABASE` | `(default)` | Firestore database id |
| `SIFT_REFRESH_WEBHOOK_URL` | | Curator webhook URL. Must be an absolute `http` or `https` URL when set. |
| `SIFT_REFRESH_WEBHOOK_SECRET` | | HMAC-SHA256 secret for `X-Sift-Signature` |
| `SIFT_REFRESH_COOLDOWN` | `5m` | Per-user refresh cooldown. Must be a positive duration. |
| `SIFT_POST_TTL` | `168h` | How long curated posts remain visible in `GET /v1/feed`. Must be a positive duration. |
| `SIFT_FEED_DEFAULT_LIMIT` | `20` | Default `GET /v1/feed` page size |
| `SIFT_FEED_MAX_LIMIT` | `100` | Maximum `limit` query value. Default limit cannot exceed this. |

Lead expiry is not configured by environment variable: omitted `expires_at` defaults to 7 days, and a supplied value cannot exceed 14 days.

## Auth

`POST /v1/auth/apple`, `POST /v1/auth/refresh`, and `POST /v1/auth/logout` are unauthenticated. Other `/v1/*` routes require `Authorization: Bearer <token>`.

The token may be:

- `SIFT_API_KEY` — RoleUser, scoped to `SIFT_USER_ID`, may call every `/v1/*` route
- `SIFT_CURATOR_API_KEY` — RoleCurator: `POST /v1/posts`, `GET /v1/instructions`, `GET /v1/leads`
- `SIFT_PROBE_API_KEY` — RoleProbe: `GET /v1/feed`
- A Sift access JWT signed with `SIFT_JWT_SIGNING_KEY` — RoleUser, scoped to the JWT `sub`

Machine keys are compared in constant time. A valid JWT uses `iss=sift-api`, `role=user`, a 15-minute lifetime, and 60 seconds of clock skew. Missing or invalid credentials return `401` with `WWW-Authenticate: Bearer realm="sift"`. A valid credential with the wrong role returns `403`.

## REST API

Request bodies are capped at 1 MiB.

### `GET /health`

Unauthenticated liveness probe. Returns `200` with `{"status":"ok"}` without touching the store.

### `GET /ready`

Unauthenticated readiness probe. The in-memory store is immediately ready. Firestore performs a lightweight document read with a 2s timeout; a missing sentinel document still counts as reachable. Successful checks are cached for 5s. Failures are not cached.

- Ready: `200` with `{"status":"ready"}`
- Store unreachable or timed out: `503` with `{"status":"not_ready"}` and no store error details

### `POST /v1/auth/apple`

```json
{ "identity_token": "<Apple identity JWT>" }
```

Requires `SIFT_JWT_SIGNING_KEY`. Verifies the Apple RS256 identity token against Apple's JWKS (`iss=https://appleid.apple.com`, configured audience). Maps the Apple subject through `SIFT_APPLE_USER_MAP`, or auto-provisions a user when allowed. The first auto-provisioned subject can claim `SIFT_APPLE_AUTO_CLAIM_USER_ID` if that id is still free; later subjects get a deterministic `u_` + 24 hex chars id.

Success `200` (`Cache-Control: no-store`):

```json
{
  "access_token": "...",
  "token_type": "Bearer",
  "expires_in": 900,
  "refresh_token": "...",
  "user_id": "joel"
}
```

- Apple sign-in not configured: `503`
- Missing `identity_token`: `400`
- Invalid identity token: `401`
- Apple subject not allowed: `403`

### `POST /v1/auth/refresh`

```json
{ "refresh_token": "..." }
```

Requires `SIFT_JWT_SIGNING_KEY`. Refresh tokens last 30 days. A successful refresh rotates the token and returns the same body as Apple sign-in. Replaying a revoked or already-rotated token revokes the session family. If the Apple subject is no longer allowed, the family is revoked and the call returns `401`.

### `POST /v1/auth/logout`

```json
{ "refresh_token": "..." }
```

Revokes that refresh token. Success is `204` with an empty body. Missing `refresh_token` returns `400`.

### `GET /v1/feed`

Roles: user, probe.

Query parameters:

- `limit` — page size (default 20, max 100). Values above the max are clamped. Non-positive or non-integer values return `400`.
- `cursor` — opaque cursor from the previous page's `next_cursor`

Response:

```json
{
  "posts": [{ "id": "...", "platform": "x", "url": "https://x.com/...", "summary": "..." }],
  "next_cursor": "..."
}
```

`next_cursor` is `null` on the last page. Posts are sorted by `curated_at` descending, then `id` descending. Expired posts (`expires_at` in the past) are omitted. Legacy posts with a missing `expires_at` stay visible. Each list call scans at most 10 store batches while skipping expired items.

### `POST /v1/posts`

Roles: user, curator.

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
      "body": "optional full text",
      "thumbnail_url": "https://...",
      "author_avatar_url": "https://...",
      "media_urls": ["https://..."],
      "tags": ["ai"],
      "published_at": "2026-12-25T12:00:00Z",
      "curated_at": "2026-12-26T02:20:00Z"
    }
  ]
}
```

Required fields: `platform`, `url`, `author_name`, `author_handle`, `summary`, `published_at`. Allowed platforms: `x`, `youtube`, `rss`, `instagram`, `tiktok`, `web`, `hackernews`, `jack`. `curated_at` defaults to now (UTC) and is truncated to whole seconds. URLs are canonicalized and stored at `users/{user_id}/posts/{sha256(canonical_url)}`. Duplicate canonical URLs in one batch keep the last write.

The batch must contain 1–100 posts. An empty `posts` array or more than 100 items returns `400`. `url` cannot exceed 2048 bytes. `body` cannot exceed 10,000 characters. `media_urls` accepts at most 4 absolute `http`/`https` URLs.

A successful upsert returns `200`:

```json
{
  "upserted": 1,
  "posts": [{ "id": "...", "platform": "x", "url": "https://x.com/...", "summary": "..." }]
}
```

`upserted` is the number of posts written after canonical-URL deduplication. `posts` is the stored batch in first-seen canonical-URL order. Each stored post includes `expires_at`: `SIFT_POST_TTL` after `curated_at`, or after now if `curated_at` is in the past.

When `thumbnail_url`, `author_avatar_url`, or a `media_urls` entry is non-empty it must be an absolute `http` or `https` URL with a host and no credentials. Relative paths, `javascript:` URLs, and other schemes are rejected with `400`.

Canonicalization lowercases the scheme and host, strips default ports, fragments, trailing host dots, and common tracking query parameters (including `utm_*`), rewrites Twitter/X and YouTube share URLs, collapses X status URLs to `https://x.com/i/status/<id>`, and preserves percent-encoded path bytes such as `%2F`. Semicolon-delimited query strings are parsed as separate parameters, invalid percent-encoded queries are rejected, and portless IPv6 hosts keep their brackets (`http://[::1]/`). `http` vs `https` and a leading `www.` on generic hosts remain distinct. Shared cases live in [`../testdata/canonical_urls.json`](../testdata/canonical_urls.json).

### `GET /v1/instructions`

Roles: user, curator.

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

Role: user.

```json
{
  "instructions": "Topics, tone, and safety rules in plain text.",
  "trigger_refresh": false
}
```

`instructions` is required and must be a non-null string. `{}` or `{"instructions":null}` returns `400` and leaves the saved document unchanged. An explicit empty string is allowed.

Sets `updated_at` to now. The response includes the same `retry_at` and `cooldown_seconds` fields as `GET /v1/instructions`. When `trigger_refresh` is true, the same cooldown-checked refresh flow as `POST /v1/refresh` runs after the save. The PUT still returns `200` with the saved instructions; a `refresh` object reports `requested`, `cooldown`, `unconfigured`, or `failed`, and includes `retry_at` and `cooldown_seconds`. A successful PUT therefore stays `200` even when `POST /v1/refresh` would have returned `202`. A cooldown outcome also sets `Retry-After`.

### `GET /v1/leads`

Roles: user, curator.

Returns the synced X lead document. Expired leads are omitted. If none exists yet:

```json
{
  "leads": [],
  "updated_at": null
}
```

### `PUT /v1/leads`

Role: user. Unknown JSON fields are rejected.

```json
{
  "leads": [
    {
      "kind": "xHandle",
      "value": "@example",
      "weight": 0.9,
      "expires_at": "2027-01-08T00:00:00Z"
    }
  ]
}
```

`leads` is required. At most 10 items. Allowed kinds: `xHandle`, `topicQuery`. `xHandle` is stored as `@` plus 1–15 lowercase letters, digits, or underscores. `topicQuery` is whitespace-collapsed plain text up to 128 characters. `weight` defaults to `1` and must be between `0` and `1`. Duplicate kind+value pairs (case-insensitive) return `400`. Omitted `expires_at` defaults to 7 days from now; a supplied value must be in the future and within 14 days. The stored list is sorted by weight descending, then kind, then value. Success returns the saved document.

### `POST /v1/refresh`

Role: user.

Enforces the per-user cooldown using `last_refresh_requested_at`.

- Inside the cooldown: `429 Too Many Requests` with `Retry-After`, `retry_after_seconds`, `retry_at`, and `cooldown_seconds`
- Webhook URL or secret missing: `503` with a clear error
- Webhook call fails: `502` with an error; the recorded cooldown timestamp is rolled back so the client can retry without waiting out the cooldown
- Otherwise: records `last_refresh_requested_at`, POSTs a JSON payload to `SIFT_REFRESH_WEBHOOK_URL`, and returns `202` with `status` (`refresh_requested`), `last_refresh_requested_at`, `retry_at`, and `cooldown_seconds`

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
X-Sift-Signature: t=<unix_seconds>,v1=<hex HMAC>
```

The hex digest is lowercase HMAC-SHA256 of `"<unix_seconds>."` concatenated with the exact raw body bytes. Verify it with a constant-time compare.

## Firestore data model

```
users/{user_id}/posts/{url_sha256}
  id, platform, url, author_name, author_handle, title?, summary, body?,
  thumbnail_url?, author_avatar_url?, media_urls[]?, tags[],
  published_at, curated_at, expires_at?

users/{user_id}/config/instructions
  instructions, updated_at, last_refresh_requested_at?

users/{user_id}/config/leads
  leads[], updated_at

sessions/{sha256(refresh_token)}
  token_hash, user_id, apple_sub, family_id, created_at, expires_at,
  revoked_at?, replaced_by_hash?

apple_identities/{sha256(apple_sub)}
  apple_sub, user_id, created_at

apple_identity_claims/{user_id}
  apple_sub_hash, user_id, created_at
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
gofmt -l .
go vet ./...
go test -race ./...
go build ./...
```

CI also installs `staticcheck` (`honnef.co/go/tools/cmd/staticcheck@v0.8.2`) and fails if `gofmt -l .` reports files. Unit and `httptest` coverage uses the in-memory store, so CI does not need GCP credentials.

## Synthetic probe

`backend/cmd/probe` is a black-box checker for a running server. Full runs read `SIFT_API_KEY` (or `--api-key`). `--read-only` also accepts `SIFT_PROBE_API_KEY`. `--base-url` defaults to `SIFT_BASE_URL` or `http://127.0.0.1:8080`. `--user-id` defaults to `SIFT_PROBE_USER_ID`, then `SIFT_USER_ID`, then `sift-probe`; pair it with the server's `SIFT_USER_ID`. `--timeout` defaults to `10s`.

Read-only checks always run: `GET /health`, `GET /ready`, missing/wrong bearer token, and an invalid feed cursor. Mutating checks (`POST /v1/posts`, `PUT /v1/instructions`, and optional refresh) run automatically against loopback URLs unless `--read-only` is set. Non-loopback targets require `--allow-writes`.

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
  --set-env-vars SIFT_STORE=firestore,SIFT_GCP_PROJECT=PROJECT_ID,SIFT_USER_ID=joel,SIFT_APPLE_AUDIENCE=com.yobrosoft.sift \
  --set-secrets SIFT_API_KEY=sift-api-key:latest,SIFT_JWT_SIGNING_KEY=sift-jwt-signing-key:latest,SIFT_REFRESH_WEBHOOK_SECRET=sift-refresh-webhook-secret:latest
```

`--allow-unauthenticated` is for Cloud Run IAM; application auth still requires a bearer key or Apple access JWT. Cloud Run injects `PORT` and sets `K_SERVICE`; the process refuses `SIFT_STORE=memory` in that environment. Grant the Cloud Run service account Firestore access. Point liveness at `GET /health` and readiness at `GET /ready`. The process shuts down cleanly on `SIGINT`/`SIGTERM` and logs JSON via `log/slog`.
