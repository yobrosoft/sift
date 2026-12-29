package api

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/auth"
	"github.com/yobrosoft/sift/backend/internal/model"
	"github.com/yobrosoft/sift/backend/internal/store"
	"github.com/yobrosoft/sift/backend/internal/urlcanon"
	"github.com/yobrosoft/sift/backend/internal/webhook"
)

const testAPIKey = "test-api-key"

type fakeClock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *fakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *fakeClock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.t = c.t.Add(d)
}

type webhookCapture struct {
	mu     sync.Mutex
	bodies [][]byte
	sigs   []string
	status int
}

func (c *webhookCapture) handler() http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		c.mu.Lock()
		c.bodies = append(c.bodies, body)
		c.sigs = append(c.sigs, r.Header.Get(webhook.SignatureHeader))
		status := c.status
		c.mu.Unlock()
		if status == 0 {
			status = http.StatusAccepted
		}
		w.WriteHeader(status)
	}
}

func (c *webhookCapture) count() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.bodies)
}

type testEnv struct {
	server  *httptest.Server
	store   *store.Memory
	clock   *fakeClock
	hook    *webhookCapture
	hookSrv *httptest.Server
	secret  string
}

func newTestEnv(t *testing.T, webhookConfigured bool) *testEnv {
	t.Helper()

	clock := &fakeClock{t: time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)}
	mem := store.NewMemory()
	mem.SetNow(clock.Now)
	capture := &webhookCapture{}
	hookSrv := httptest.NewServer(capture.handler())
	t.Cleanup(hookSrv.Close)

	secret := "webhook-secret"
	wh := webhook.Client{}
	if webhookConfigured {
		wh = webhook.Client{URL: hookSrv.URL, Secret: secret, HTTPClient: hookSrv.Client()}
	}

	apiServer := NewServer(Options{
		Store: mem,
		Auth: auth.Middleware{
			APIKey: testAPIKey,
			UserID: "joel",
		},
		Webhook:          wh,
		Logger:           slog.New(slog.NewTextHandler(io.Discard, nil)),
		Clock:            clock,
		RefreshCooldown:  5 * time.Minute,
		FeedDefaultLimit: 20,
		FeedMaxLimit:     100,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	return &testEnv{
		server:  srv,
		store:   mem,
		clock:   clock,
		hook:    capture,
		hookSrv: hookSrv,
		secret:  secret,
	}
}

func (e *testEnv) do(t *testing.T, method, path string, body any, authz bool) *http.Response {
	t.Helper()
	var reader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		reader = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(method, e.server.URL+path, reader)
	if err != nil {
		t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if authz {
		req.Header.Set("Authorization", "Bearer "+testAPIKey)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func decodeBody(t *testing.T, resp *http.Response, dst any) {
	t.Helper()
	if err := json.NewDecoder(resp.Body).Decode(dst); err != nil {
		t.Fatal(err)
	}
}

func samplePost(url, summary string, curatedAt time.Time) map[string]any {
	return map[string]any{
		"platform":      "x",
		"url":           url,
		"author_name":   "Ada",
		"author_handle": "@ada",
		"summary":       summary,
		"tags":          []string{"ai"},
		"published_at":  "2026-12-25T12:00:00Z",
		"curated_at":    curatedAt.UTC().Format(time.RFC3339),
	}
}

func TestHealthUnauthenticated(t *testing.T) {
	env := newTestEnv(t, true)
	resp := env.do(t, http.MethodGet, "/health", nil, false)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, want 200", resp.StatusCode)
	}
	var body map[string]string
	decodeBody(t, resp, &body)
	if body["status"] != "ok" {
		t.Fatalf("status body = %q, want ok", body["status"])
	}
}

func TestReadyMemoryStore(t *testing.T) {
	env := newTestEnv(t, true)
	resp := env.do(t, http.MethodGet, "/ready", nil, false)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, want 200", resp.StatusCode)
	}
	var body map[string]string
	decodeBody(t, resp, &body)
	if body["status"] != "ready" {
		t.Fatalf("status body = %q, want ready", body["status"])
	}
}

func TestReadyUnavailableStore(t *testing.T) {
	mem := store.NewMemory()
	apiServer := NewServer(Options{
		Store: failingPingStore{Store: mem, err: errors.New("firestore ping: rpc error: code = Unavailable desc = connection refused")},
		Auth: auth.Middleware{
			APIKey: testAPIKey,
			UserID: "joel",
		},
		Logger:       slog.New(slog.NewTextHandler(io.Discard, nil)),
		ReadyTimeout: 50 * time.Millisecond,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	health, err := http.Get(srv.URL + "/health")
	if err != nil {
		t.Fatal(err)
	}
	defer health.Body.Close()
	if health.StatusCode != http.StatusOK {
		t.Fatalf("health status = %d, want 200 even when store is down", health.StatusCode)
	}

	resp, err := http.Get(srv.URL + "/ready")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("ready status = %d, want 503", resp.StatusCode)
	}
	raw, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), "connection refused") || strings.Contains(string(raw), "firestore") {
		t.Fatalf("ready leaked store error: %s", raw)
	}
	var body map[string]string
	if err := json.Unmarshal(raw, &body); err != nil {
		t.Fatal(err)
	}
	if body["status"] != "not_ready" {
		t.Fatalf("status body = %q, want not_ready", body["status"])
	}
}

func TestReadyTimesOutSlowStore(t *testing.T) {
	mem := store.NewMemory()
	apiServer := NewServer(Options{
		Store: failingPingStore{
			Store: mem,
			ping: func(ctx context.Context) error {
				<-ctx.Done()
				return ctx.Err()
			},
		},
		Auth: auth.Middleware{
			APIKey: testAPIKey,
			UserID: "joel",
		},
		Logger:       slog.New(slog.NewTextHandler(io.Discard, nil)),
		ReadyTimeout: 20 * time.Millisecond,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	resp, err := http.Get(srv.URL + "/ready")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("ready status = %d, want 503", resp.StatusCode)
	}
}

type failingPingStore struct {
	store.Store
	err  error
	ping func(context.Context) error
}

func (s failingPingStore) Ping(ctx context.Context) error {
	if s.ping != nil {
		return s.ping(ctx)
	}
	return s.err
}

type countingPingStore struct {
	store.Store
	mu    sync.Mutex
	pings int
	err   error
}

func (s *countingPingStore) Ping(ctx context.Context) error {
	s.mu.Lock()
	s.pings++
	err := s.err
	s.mu.Unlock()
	if err != nil {
		return err
	}
	return s.Store.Ping(ctx)
}

func (s *countingPingStore) count() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.pings
}

func TestReadyCachesSuccessfulPing(t *testing.T) {
	clock := &fakeClock{t: time.Date(2026, 12, 26, 3, 0, 0, 0, time.UTC)}
	counted := &countingPingStore{Store: store.NewMemory()}
	apiServer := NewServer(Options{
		Store: counted,
		Auth: auth.Middleware{
			APIKey: testAPIKey,
			UserID: "joel",
		},
		Logger:        slog.New(slog.NewTextHandler(io.Discard, nil)),
		Clock:         clock,
		ReadyCacheTTL: 5 * time.Second,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	for i := 0; i < 3; i++ {
		resp, err := http.Get(srv.URL + "/ready")
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("ready status = %d, want 200", resp.StatusCode)
		}
	}
	if counted.count() != 1 {
		t.Fatalf("pings = %d, want 1 within TTL", counted.count())
	}

	clock.Advance(5 * time.Second)
	resp, err := http.Get(srv.URL + "/ready")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("ready after TTL status = %d, want 200", resp.StatusCode)
	}
	if counted.count() != 2 {
		t.Fatalf("pings = %d, want 2 after TTL expiry", counted.count())
	}
}

func TestReadyDoesNotCacheFailures(t *testing.T) {
	counted := &countingPingStore{
		Store: store.NewMemory(),
		err:   errors.New("store unavailable"),
	}
	apiServer := NewServer(Options{
		Store: counted,
		Auth: auth.Middleware{
			APIKey: testAPIKey,
			UserID: "joel",
		},
		Logger:        slog.New(slog.NewTextHandler(io.Discard, nil)),
		ReadyCacheTTL: 5 * time.Second,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	for i := 0; i < 2; i++ {
		resp, err := http.Get(srv.URL + "/ready")
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusServiceUnavailable {
			t.Fatalf("ready status = %d, want 503", resp.StatusCode)
		}
	}
	if counted.count() != 2 {
		t.Fatalf("pings = %d, want 2 because failures are not cached", counted.count())
	}

	counted.mu.Lock()
	counted.err = nil
	counted.mu.Unlock()

	resp, err := http.Get(srv.URL + "/ready")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("ready after recovery status = %d, want 200", resp.StatusCode)
	}
	if counted.count() != 3 {
		t.Fatalf("pings = %d, want 3 after recovery ping", counted.count())
	}
}

func TestV1RequiresAuth(t *testing.T) {
	env := newTestEnv(t, true)
	resp := env.do(t, http.MethodGet, "/v1/feed", nil, false)
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("status = %d, want 401", resp.StatusCode)
	}

	req, err := http.NewRequest(http.MethodGet, env.server.URL+"/v1/feed", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer wrong-key")
	bad, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer bad.Body.Close()
	if bad.StatusCode != http.StatusUnauthorized {
		t.Fatalf("wrong key status = %d, want 401", bad.StatusCode)
	}
}

func TestUpsertCanonicalizesAndDedupes(t *testing.T) {
	env := newTestEnv(t, true)
	curated := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	resp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{
			samplePost("https://twitter.com/ada/status/1?s=20", "first take", curated),
			samplePost("https://x.com/ada/status/1/", "updated take", curated.Add(time.Minute)),
		},
	}, true)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, want 200", resp.StatusCode)
	}

	var out upsertPostsResponse
	decodeBody(t, resp, &out)
	if out.Upserted != 1 {
		t.Fatalf("upserted = %d, want 1", out.Upserted)
	}
	if len(out.Posts) != 1 {
		t.Fatalf("posts = %d, want 1", len(out.Posts))
	}
	canonical, err := urlcanon.Canonicalize("https://x.com/ada/status/1/")
	if err != nil {
		t.Fatal(err)
	}
	if out.Posts[0].URL != canonical {
		t.Fatalf("url = %q, want %q", out.Posts[0].URL, canonical)
	}
	if out.Posts[0].ID != urlcanon.ID(canonical) {
		t.Fatalf("id = %q, want sha256 of canonical url", out.Posts[0].ID)
	}
	if out.Posts[0].Summary != "updated take" {
		t.Fatalf("summary = %q, want last write to win", out.Posts[0].Summary)
	}

	feed := env.do(t, http.MethodGet, "/v1/feed", nil, true)
	var listed feedResponse
	decodeBody(t, feed, &listed)
	if len(listed.Posts) != 1 {
		t.Fatalf("feed posts = %d, want 1", len(listed.Posts))
	}
}

func TestUpsertRejectsInvalidPlatformAndDefaultsCuratedAt(t *testing.T) {
	env := newTestEnv(t, true)

	bad := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{{
			"platform":      "myspace",
			"url":           "https://example.com/p/1",
			"author_name":   "Ada",
			"author_handle": "@ada",
			"summary":       "nope",
			"published_at":  "2026-12-25T12:00:00Z",
		}},
	}, true)
	if bad.StatusCode != http.StatusBadRequest {
		t.Fatalf("status = %d, want 400", bad.StatusCode)
	}

	ok := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{{
			"platform":      "web",
			"url":           "https://example.com/p/1",
			"author_name":   "Ada",
			"author_handle": "@ada",
			"summary":       "A clean takeaway.",
			"published_at":  "2026-12-25T12:00:00Z",
		}},
	}, true)
	if ok.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, want 200", ok.StatusCode)
	}
	var out upsertPostsResponse
	decodeBody(t, ok, &out)
	if !out.Posts[0].CuratedAt.Equal(env.clock.Now()) {
		t.Fatalf("curated_at = %s, want clock now %s", out.Posts[0].CuratedAt, env.clock.Now())
	}
}

func TestFeedOrderingAndCursorPagination(t *testing.T) {
	env := newTestEnv(t, true)
	base := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	resp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{
			samplePost("https://example.com/a", "oldest", base),
			samplePost("https://example.com/c", "newest", base.Add(2*time.Minute)),
			samplePost("https://example.com/b", "middle", base.Add(time.Minute)),
		},
	}, true)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("upsert status = %d", resp.StatusCode)
	}

	page1 := env.do(t, http.MethodGet, "/v1/feed?limit=2", nil, true)
	var first feedResponse
	decodeBody(t, page1, &first)
	if len(first.Posts) != 2 {
		t.Fatalf("page1 len = %d, want 2", len(first.Posts))
	}
	if first.Posts[0].Summary != "newest" || first.Posts[1].Summary != "middle" {
		t.Fatalf("order = [%s, %s], want newest then middle", first.Posts[0].Summary, first.Posts[1].Summary)
	}
	if first.NextCursor == nil || *first.NextCursor == "" {
		t.Fatal("expected next_cursor on first page")
	}

	page2 := env.do(t, http.MethodGet, "/v1/feed?limit=2&cursor="+*first.NextCursor, nil, true)
	var second feedResponse
	decodeBody(t, page2, &second)
	if len(second.Posts) != 1 || second.Posts[0].Summary != "oldest" {
		t.Fatalf("page2 = %+v, want oldest only", second.Posts)
	}
	if second.NextCursor != nil {
		t.Fatalf("next_cursor = %v, want null", second.NextCursor)
	}
}

func TestInstructionsGetPutAndOptionalRefresh(t *testing.T) {
	env := newTestEnv(t, true)

	empty := env.do(t, http.MethodGet, "/v1/instructions", nil, true)
	if empty.StatusCode != http.StatusOK {
		t.Fatalf("get empty status = %d", empty.StatusCode)
	}
	var initial model.Instructions
	decodeBody(t, empty, &initial)
	if initial.Instructions != "" || initial.UpdatedAt != nil {
		t.Fatalf("empty instructions = %+v", initial)
	}

	saved := env.do(t, http.MethodPut, "/v1/instructions", map[string]any{
		"instructions": "Prefer primary sources. No outrage bait.",
	}, true)
	if saved.StatusCode != http.StatusOK {
		t.Fatalf("put status = %d", saved.StatusCode)
	}
	var afterPut model.Instructions
	decodeBody(t, saved, &afterPut)
	if afterPut.Instructions != "Prefer primary sources. No outrage bait." {
		t.Fatalf("instructions = %q", afterPut.Instructions)
	}
	if afterPut.UpdatedAt == nil {
		t.Fatal("expected updated_at")
	}
	if env.hook.count() != 0 {
		t.Fatal("put without trigger_refresh should not call webhook")
	}

	triggered := env.do(t, http.MethodPut, "/v1/instructions", map[string]any{
		"instructions":    "Prefer primary sources. Flag safety issues.",
		"trigger_refresh": true,
	}, true)
	if triggered.StatusCode != http.StatusOK {
		t.Fatalf("put+refresh status = %d", triggered.StatusCode)
	}
	if env.hook.count() != 1 {
		t.Fatalf("webhook calls = %d, want 1", env.hook.count())
	}
	if !strings.HasPrefix(env.hook.sigs[0], "t=") || !strings.Contains(env.hook.sigs[0], ",v1=") {
		t.Fatalf("instructions refresh signature %q is not Stripe-style t=,v1=", env.hook.sigs[0])
	}
	if !webhook.Verify(env.secret, env.hook.sigs[0], env.hook.bodies[0]) {
		t.Fatal("instructions refresh webhook signature did not verify")
	}
	var triggeredBody struct {
		Instructions string `json:"instructions"`
		Refresh      *struct {
			Status string `json:"status"`
		} `json:"refresh"`
	}
	decodeBody(t, triggered, &triggeredBody)
	if triggeredBody.Refresh == nil || triggeredBody.Refresh.Status != "requested" {
		t.Fatalf("refresh = %+v, want requested", triggeredBody.Refresh)
	}
}

func TestPutInstructionsTriggerRefreshDuringCooldownKeepsSave(t *testing.T) {
	env := newTestEnv(t, true)

	first := env.do(t, http.MethodPost, "/v1/refresh", map[string]any{}, true)
	if first.StatusCode != http.StatusAccepted {
		t.Fatalf("first refresh status = %d", first.StatusCode)
	}

	resp := env.do(t, http.MethodPut, "/v1/instructions", map[string]any{
		"instructions":    "Saved even if refresh is cooling down.",
		"trigger_refresh": true,
	}, true)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, want 200", resp.StatusCode)
	}
	var body struct {
		Instructions string `json:"instructions"`
		Refresh      *struct {
			Status            string `json:"status"`
			RetryAfterSeconds int    `json:"retry_after_seconds"`
		} `json:"refresh"`
	}
	decodeBody(t, resp, &body)
	if body.Instructions != "Saved even if refresh is cooling down." {
		t.Fatalf("instructions = %q", body.Instructions)
	}
	if body.Refresh == nil || body.Refresh.Status != "cooldown" || body.Refresh.RetryAfterSeconds <= 0 {
		t.Fatalf("refresh = %+v, want cooldown", body.Refresh)
	}
}

func TestFeedRejectsInvalidLimitAndCursor(t *testing.T) {
	env := newTestEnv(t, true)

	badLimit := env.do(t, http.MethodGet, "/v1/feed?limit=0", nil, true)
	if badLimit.StatusCode != http.StatusBadRequest {
		t.Fatalf("limit status = %d, want 400", badLimit.StatusCode)
	}
	badCursor := env.do(t, http.MethodGet, "/v1/feed?cursor=not-a-cursor", nil, true)
	if badCursor.StatusCode != http.StatusBadRequest {
		t.Fatalf("cursor status = %d, want 400", badCursor.StatusCode)
	}
}

func TestRefreshWebhookFailureRollsBackCooldown(t *testing.T) {
	env := newTestEnv(t, true)
	env.hook.status = http.StatusInternalServerError

	failed := env.do(t, http.MethodPost, "/v1/refresh", map[string]any{}, true)
	if failed.StatusCode != http.StatusBadGateway {
		t.Fatalf("status = %d, want 502", failed.StatusCode)
	}

	env.hook.status = http.StatusAccepted
	retry := env.do(t, http.MethodPost, "/v1/refresh", map[string]any{}, true)
	if retry.StatusCode != http.StatusAccepted {
		t.Fatalf("retry status = %d, want 202 after webhook failure rollback", retry.StatusCode)
	}
}

func TestRefreshCooldownAndHMACSignature(t *testing.T) {
	env := newTestEnv(t, true)

	first := env.do(t, http.MethodPost, "/v1/refresh", map[string]any{}, true)
	if first.StatusCode != http.StatusAccepted {
		t.Fatalf("first refresh status = %d, want 202", first.StatusCode)
	}
	if env.hook.count() != 1 {
		t.Fatalf("webhook calls = %d, want 1", env.hook.count())
	}
	if !strings.HasPrefix(env.hook.sigs[0], "t=") || !strings.Contains(env.hook.sigs[0], ",v1=") {
		t.Fatalf("refresh signature %q is not Stripe-style t=,v1=", env.hook.sigs[0])
	}
	if strings.HasPrefix(env.hook.sigs[0], "sha256=") {
		t.Fatalf("refresh signature %q used the legacy sha256= format", env.hook.sigs[0])
	}
	if !webhook.Verify(env.secret, env.hook.sigs[0], env.hook.bodies[0]) {
		t.Fatal("refresh webhook signature did not verify")
	}
	var payload webhook.Payload
	if err := json.Unmarshal(env.hook.bodies[0], &payload); err != nil {
		t.Fatal(err)
	}
	if payload.UserID != "joel" || payload.Trigger != "manual" {
		t.Fatalf("payload = %+v", payload)
	}

	second := env.do(t, http.MethodPost, "/v1/refresh", map[string]any{}, true)
	if second.StatusCode != http.StatusTooManyRequests {
		t.Fatalf("second refresh status = %d, want 429", second.StatusCode)
	}
	if second.Header.Get("Retry-After") == "" {
		t.Fatal("expected Retry-After header")
	}
	var cooldown map[string]any
	decodeBody(t, second, &cooldown)
	if cooldown["retry_after_seconds"] == nil {
		t.Fatal("expected retry_after_seconds")
	}
	if env.hook.count() != 1 {
		t.Fatal("cooldown should not send another webhook")
	}

	env.clock.Advance(5 * time.Minute)
	third := env.do(t, http.MethodPost, "/v1/refresh", map[string]any{}, true)
	if third.StatusCode != http.StatusAccepted {
		t.Fatalf("refresh after cooldown status = %d, want 202", third.StatusCode)
	}
	if env.hook.count() != 2 {
		t.Fatalf("webhook calls = %d, want 2", env.hook.count())
	}
}

func TestRefreshUnconfiguredWebhook(t *testing.T) {
	env := newTestEnv(t, false)
	resp := env.do(t, http.MethodPost, "/v1/refresh", map[string]any{}, true)
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("status = %d, want 503", resp.StatusCode)
	}
	var body map[string]string
	decodeBody(t, resp, &body)
	if body["error"] == "" {
		t.Fatal("expected clear error when webhook is unconfigured")
	}
}

func TestPutInstructionsRequiresPresentNonNullField(t *testing.T) {
	env := newTestEnv(t, true)

	saved := env.do(t, http.MethodPut, "/v1/instructions", map[string]any{
		"instructions": "Keep this text.",
	}, true)
	if saved.StatusCode != http.StatusOK {
		t.Fatalf("seed put status = %d", saved.StatusCode)
	}

	for _, body := range []any{
		map[string]any{},
		map[string]any{"instruction": "typo"},
		map[string]any{"instructions": nil},
	} {
		resp := env.do(t, http.MethodPut, "/v1/instructions", body, true)
		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("put %#v status = %d, want 400", body, resp.StatusCode)
		}
	}

	got := env.do(t, http.MethodGet, "/v1/instructions", nil, true)
	var inst model.Instructions
	decodeBody(t, got, &inst)
	if inst.Instructions != "Keep this text." {
		t.Fatalf("instructions = %q, want original text preserved", inst.Instructions)
	}

	cleared := env.do(t, http.MethodPut, "/v1/instructions", map[string]any{
		"instructions": "",
	}, true)
	if cleared.StatusCode != http.StatusOK {
		t.Fatalf("explicit empty instructions status = %d, want 200", cleared.StatusCode)
	}
}

func TestUpsertRejectsMalformedQueryAndInvalidThumbnails(t *testing.T) {
	env := newTestEnv(t, true)
	curated := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	seed := samplePost("https://example.com/p", "original post", curated)
	resp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{seed},
	}, true)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("seed status = %d", resp.StatusCode)
	}

	badQuery := samplePost("https://example.com/p?a=%ZZ", "should not overwrite", curated.Add(time.Minute))
	rejected := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{badQuery},
	}, true)
	if rejected.StatusCode != http.StatusBadRequest {
		t.Fatalf("malformed query status = %d, want 400", rejected.StatusCode)
	}

	semi := samplePost("https://example.com/p?a=1;b=2", "semicolon query post", curated.Add(2*time.Minute))
	semiResp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{semi},
	}, true)
	if semiResp.StatusCode != http.StatusOK {
		t.Fatalf("semicolon query status = %d, want 200", semiResp.StatusCode)
	}

	feed := env.do(t, http.MethodGet, "/v1/feed", nil, true)
	var listed feedResponse
	decodeBody(t, feed, &listed)
	if len(listed.Posts) != 2 {
		t.Fatalf("feed posts = %d, want original plus semicolon query post", len(listed.Posts))
	}
	foundOriginal := false
	for _, post := range listed.Posts {
		if post.Summary == "original post" && post.URL == "https://example.com/p" {
			foundOriginal = true
		}
		if post.URL == "https://example.com/p" && post.Summary != "original post" {
			t.Fatal("malformed or semicolon query overwrote the original post")
		}
	}
	if !foundOriginal {
		t.Fatal("original post missing after rejected malformed query")
	}

	for _, thumb := range []string{"javascript:alert(1)", "/relative/thumb.png", "https://"} {
		post := samplePost("https://example.com/thumb-check", "thumb", curated)
		post["thumbnail_url"] = thumb
		bad := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
			"posts": []map[string]any{post},
		}, true)
		if bad.StatusCode != http.StatusBadRequest {
			t.Fatalf("thumbnail %q status = %d, want 400", thumb, bad.StatusCode)
		}
	}

	okPost := samplePost("https://example.com/thumb-ok", "thumb ok", curated)
	okPost["thumbnail_url"] = "https://cdn.example.com/t.png"
	ok := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{okPost},
	}, true)
	if ok.StatusCode != http.StatusOK {
		t.Fatalf("valid thumbnail status = %d, want 200", ok.StatusCode)
	}
}

func TestCooldownMetadataOnInstructionsAndRefresh(t *testing.T) {
	env := newTestEnv(t, true)

	empty := env.do(t, http.MethodGet, "/v1/instructions", nil, true)
	var initial map[string]any
	decodeBody(t, empty, &initial)
	if initial["cooldown_seconds"] != float64(300) {
		t.Fatalf("cooldown_seconds = %v, want 300", initial["cooldown_seconds"])
	}
	if initial["retry_at"] != nil {
		t.Fatalf("retry_at = %v, want null when cooldown is inactive", initial["retry_at"])
	}

	saved := env.do(t, http.MethodPut, "/v1/instructions", map[string]any{
		"instructions": "Show a countdown.",
	}, true)
	var putBody map[string]any
	decodeBody(t, saved, &putBody)
	if putBody["cooldown_seconds"] != float64(300) {
		t.Fatalf("put cooldown_seconds = %v, want 300", putBody["cooldown_seconds"])
	}
	if putBody["retry_at"] != nil {
		t.Fatalf("put retry_at = %v, want null before refresh", putBody["retry_at"])
	}

	first := env.do(t, http.MethodPost, "/v1/refresh", map[string]any{}, true)
	if first.StatusCode != http.StatusAccepted {
		t.Fatalf("refresh status = %d, want 202", first.StatusCode)
	}
	var accepted map[string]any
	decodeBody(t, first, &accepted)
	wantRetryAt := env.clock.Now().Add(5 * time.Minute).UTC().Format(time.RFC3339)
	if accepted["retry_at"] != wantRetryAt {
		t.Fatalf("202 retry_at = %v, want %s", accepted["retry_at"], wantRetryAt)
	}
	if accepted["cooldown_seconds"] != float64(300) {
		t.Fatalf("202 cooldown_seconds = %v, want 300", accepted["cooldown_seconds"])
	}
	if accepted["status"] != "refresh_requested" {
		t.Fatalf("status = %v, want refresh_requested", accepted["status"])
	}

	got := env.do(t, http.MethodGet, "/v1/instructions", nil, true)
	var during map[string]any
	decodeBody(t, got, &during)
	if during["retry_at"] != wantRetryAt {
		t.Fatalf("get retry_at = %v, want %s", during["retry_at"], wantRetryAt)
	}

	second := env.do(t, http.MethodPost, "/v1/refresh", map[string]any{}, true)
	if second.StatusCode != http.StatusTooManyRequests {
		t.Fatalf("second refresh status = %d, want 429", second.StatusCode)
	}
	var limited map[string]any
	decodeBody(t, second, &limited)
	if limited["retry_at"] != wantRetryAt {
		t.Fatalf("429 retry_at = %v, want %s", limited["retry_at"], wantRetryAt)
	}
	if limited["cooldown_seconds"] != float64(300) {
		t.Fatalf("429 cooldown_seconds = %v, want 300", limited["cooldown_seconds"])
	}
	if limited["retry_after_seconds"] == nil {
		t.Fatal("expected backward-compatible retry_after_seconds")
	}

	putRefresh := env.do(t, http.MethodPut, "/v1/instructions", map[string]any{
		"instructions":    "Still cooling down.",
		"trigger_refresh": true,
	}, true)
	if putRefresh.StatusCode != http.StatusOK {
		t.Fatalf("put+refresh status = %d, want 200", putRefresh.StatusCode)
	}
	var putRefreshBody struct {
		RetryAt         *string `json:"retry_at"`
		CooldownSeconds int     `json:"cooldown_seconds"`
		Refresh         *struct {
			Status          string  `json:"status"`
			RetryAt         *string `json:"retry_at"`
			CooldownSeconds int     `json:"cooldown_seconds"`
		} `json:"refresh"`
	}
	decodeBody(t, putRefresh, &putRefreshBody)
	if putRefreshBody.RetryAt == nil || *putRefreshBody.RetryAt != wantRetryAt {
		t.Fatalf("put retry_at = %v, want %s", putRefreshBody.RetryAt, wantRetryAt)
	}
	if putRefreshBody.CooldownSeconds != 300 {
		t.Fatalf("put cooldown_seconds = %d, want 300", putRefreshBody.CooldownSeconds)
	}
	if putRefreshBody.Refresh == nil || putRefreshBody.Refresh.Status != "cooldown" {
		t.Fatalf("refresh = %+v, want cooldown", putRefreshBody.Refresh)
	}
	if putRefreshBody.Refresh.RetryAt == nil || *putRefreshBody.Refresh.RetryAt != wantRetryAt {
		t.Fatalf("refresh.retry_at = %v, want %s", putRefreshBody.Refresh.RetryAt, wantRetryAt)
	}
	if putRefreshBody.Refresh.CooldownSeconds != 300 {
		t.Fatalf("refresh.cooldown_seconds = %d, want 300", putRefreshBody.Refresh.CooldownSeconds)
	}

	env.clock.Advance(5 * time.Minute)
	after := env.do(t, http.MethodGet, "/v1/instructions", nil, true)
	var expired map[string]any
	decodeBody(t, after, &expired)
	if expired["retry_at"] != nil {
		t.Fatalf("retry_at after cooldown = %v, want null", expired["retry_at"])
	}
}

func TestUpsertAcceptsHackerNewsAndRejectsUnknownPlatform(t *testing.T) {
	env := newTestEnv(t, true)
	curated := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	okPost := samplePost("https://news.ycombinator.com/item?id=42", "hn takeaway", curated)
	okPost["platform"] = "HackerNews"
	ok := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{okPost},
	}, true)
	if ok.StatusCode != http.StatusOK {
		t.Fatalf("hackernews status = %d, want 200", ok.StatusCode)
	}
	var out upsertPostsResponse
	decodeBody(t, ok, &out)
	if len(out.Posts) != 1 || out.Posts[0].Platform != model.PlatformHackerNews {
		t.Fatalf("platform = %+v, want hackernews", out.Posts)
	}

	bad := samplePost("https://example.com/unknown-platform", "nope", curated)
	bad["platform"] = "myspace"
	rejected := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{bad},
	}, true)
	if rejected.StatusCode != http.StatusBadRequest {
		t.Fatalf("unknown platform status = %d, want 400", rejected.StatusCode)
	}
}

func TestUpsertPersistsRichPostContent(t *testing.T) {
	env := newTestEnv(t, true)
	curated := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	post := samplePost("https://news.ycombinator.com/item?id=7", "rich takeaway", curated)
	post["platform"] = "hackernews"
	post["body"] = "  Full source post text.  "
	post["author_avatar_url"] = "  https://cdn.example.com/ada.png  "
	post["media_urls"] = []string{
		"  https://cdn.example.com/one.png  ",
		"https://cdn.example.com/two.png",
	}

	resp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{post},
	}, true)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("upsert status = %d, want 200", resp.StatusCode)
	}
	var out upsertPostsResponse
	decodeBody(t, resp, &out)
	if len(out.Posts) != 1 {
		t.Fatalf("posts = %d, want 1", len(out.Posts))
	}
	got := out.Posts[0]
	if got.Body != "Full source post text." {
		t.Fatalf("body = %q, want trimmed text", got.Body)
	}
	if got.AuthorAvatarURL != "https://cdn.example.com/ada.png" {
		t.Fatalf("author_avatar_url = %q, want trimmed URL", got.AuthorAvatarURL)
	}
	if len(got.MediaURLs) != 2 || got.MediaURLs[0] != "https://cdn.example.com/one.png" || got.MediaURLs[1] != "https://cdn.example.com/two.png" {
		t.Fatalf("media_urls = %#v, want trimmed URLs", got.MediaURLs)
	}

	feed := env.do(t, http.MethodGet, "/v1/feed", nil, true)
	if feed.StatusCode != http.StatusOK {
		t.Fatalf("feed status = %d, want 200", feed.StatusCode)
	}
	var listed feedResponse
	decodeBody(t, feed, &listed)
	if len(listed.Posts) != 1 {
		t.Fatalf("feed posts = %d, want 1", len(listed.Posts))
	}
	listedPost := listed.Posts[0]
	if listedPost.Body != "Full source post text." || listedPost.AuthorAvatarURL != "https://cdn.example.com/ada.png" {
		t.Fatalf("feed post = %+v", listedPost)
	}
	if len(listedPost.MediaURLs) != 2 || listedPost.MediaURLs[0] != "https://cdn.example.com/one.png" {
		t.Fatalf("feed media_urls = %#v", listedPost.MediaURLs)
	}
}

func TestUpsertOmitsEmptyRichPostContent(t *testing.T) {
	env := newTestEnv(t, true)
	curated := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	resp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{samplePost("https://example.com/legacy", "legacy takeaway", curated)},
	}, true)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("upsert status = %d, want 200", resp.StatusCode)
	}

	assertOmitsRichContent := func(t *testing.T, raw []byte) {
		t.Helper()
		var payload map[string]any
		if err := json.Unmarshal(raw, &payload); err != nil {
			t.Fatal(err)
		}
		posts, ok := payload["posts"].([]any)
		if !ok || len(posts) != 1 {
			t.Fatalf("posts = %#v", payload["posts"])
		}
		post, ok := posts[0].(map[string]any)
		if !ok {
			t.Fatalf("post = %#v", posts[0])
		}
		for _, field := range []string{"body", "author_avatar_url", "media_urls"} {
			if _, exists := post[field]; exists {
				t.Fatalf("omitted field %s present in %#v", field, post)
			}
		}
	}

	upsertRaw, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	assertOmitsRichContent(t, upsertRaw)

	feed := env.do(t, http.MethodGet, "/v1/feed", nil, true)
	feedRaw, err := io.ReadAll(feed.Body)
	if err != nil {
		t.Fatal(err)
	}
	assertOmitsRichContent(t, feedRaw)
}

func TestUpsertRejectsInvalidRichPostContent(t *testing.T) {
	env := newTestEnv(t, true)
	curated := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	postError := func(t *testing.T, mutate func(map[string]any)) string {
		t.Helper()
		post := samplePost("https://example.com/rich-invalid", "invalid rich content", curated)
		mutate(post)
		resp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
			"posts": []map[string]any{post},
		}, true)
		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("status = %d, want 400", resp.StatusCode)
		}
		var body map[string]string
		decodeBody(t, resp, &body)
		if body["error"] == "" {
			t.Fatal("expected validation error message")
		}
		return body["error"]
	}

	tooLong := postError(t, func(post map[string]any) {
		post["body"] = strings.Repeat("世", 10001)
	})
	if !strings.Contains(tooLong, "body cannot exceed 10000 characters") {
		t.Fatalf("long body error = %q", tooLong)
	}

	okBody := samplePost("https://example.com/rich-body-limit", "body at limit", curated)
	okBody["body"] = strings.Repeat("世", 10000)
	ok := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{okBody},
	}, true)
	if ok.StatusCode != http.StatusOK {
		t.Fatalf("10000-rune body status = %d, want 200", ok.StatusCode)
	}

	for _, avatar := range []string{"javascript:alert(1)", "ftp://cdn.example.com/a.png", "data:image/png;base64,abc", "https://", "/relative/avatar.png", "not a url"} {
		errMsg := postError(t, func(post map[string]any) {
			post["author_avatar_url"] = avatar
		})
		if !strings.Contains(errMsg, "author_avatar_url must be an absolute http or https URL with a host") {
			t.Fatalf("avatar %q error = %q", avatar, errMsg)
		}
	}

	tooMany := postError(t, func(post map[string]any) {
		post["media_urls"] = []string{
			"https://cdn.example.com/1.png",
			"https://cdn.example.com/2.png",
			"https://cdn.example.com/3.png",
			"https://cdn.example.com/4.png",
			"https://cdn.example.com/5.png",
		}
	})
	if !strings.Contains(tooMany, "media_urls cannot exceed 4 items") {
		t.Fatalf("media_urls overflow error = %q", tooMany)
	}

	emptyMedia := postError(t, func(post map[string]any) {
		post["media_urls"] = []string{"https://cdn.example.com/ok.png", "   "}
	})
	if !strings.Contains(emptyMedia, "media_urls") {
		t.Fatalf("empty media error = %q", emptyMedia)
	}

	for _, media := range []string{"javascript:alert(1)", "ftp://cdn.example.com/a.png", "https://", "not-a-url"} {
		errMsg := postError(t, func(post map[string]any) {
			post["media_urls"] = []string{media}
		})
		if !strings.Contains(errMsg, "media_urls must be an absolute http or https URL with a host") {
			t.Fatalf("media %q error = %q", media, errMsg)
		}
	}

	feed := env.do(t, http.MethodGet, "/v1/feed", nil, true)
	var listed feedResponse
	decodeBody(t, feed, &listed)
	if len(listed.Posts) != 1 || listed.Posts[0].Summary != "body at limit" {
		t.Fatalf("rejected posts leaked into feed: %+v", listed.Posts)
	}
}

func sizedHTTPURL(n int) string {
	prefix := "https://cdn.example.com/"
	return prefix + strings.Repeat("a", n-len(prefix))
}

func TestUpsertURLLengthAndCredentialValidation(t *testing.T) {
	env := newTestEnv(t, true)
	curated := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	okURL := sizedHTTPURL(2048)
	if len(okURL) != 2048 {
		t.Fatalf("accepted URL length = %d, want 2048", len(okURL))
	}
	tooLongURL := sizedHTTPURL(2049)
	if len(tooLongURL) != 2049 {
		t.Fatalf("rejected URL length = %d, want 2049", len(tooLongURL))
	}

	okPost := samplePost("https://example.com/url-len-ok", "url length ok", curated)
	okPost["thumbnail_url"] = okURL
	okPost["author_avatar_url"] = okURL
	okPost["media_urls"] = []string{okURL}
	ok := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{okPost},
	}, true)
	if ok.StatusCode != http.StatusOK {
		t.Fatalf("2048-byte URL status = %d, want 200", ok.StatusCode)
	}

	okPostURL := samplePost(okURL, "post url length ok", curated)
	okPostURLResp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{okPostURL},
	}, true)
	if okPostURLResp.StatusCode != http.StatusOK {
		t.Fatalf("2048-byte post.url status = %d, want 200", okPostURLResp.StatusCode)
	}
	var accepted upsertPostsResponse
	decodeBody(t, okPostURLResp, &accepted)
	if accepted.Upserted != 1 || len(accepted.Posts) != 1 || accepted.Posts[0].URL != okURL {
		t.Fatalf("2048-byte post.url was not accepted: %+v", accepted)
	}

	paddedOK := samplePost("  "+okURL+"  ", "padded post url length ok", curated)
	paddedOKResp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
		"posts": []map[string]any{paddedOK},
	}, true)
	if paddedOKResp.StatusCode != http.StatusOK {
		t.Fatalf("padded 2048-byte post.url status = %d, want 200", paddedOKResp.StatusCode)
	}

	reject := func(t *testing.T, field string, mutate func(map[string]any), want string) {
		t.Helper()
		post := samplePost("https://example.com/url-reject-"+field, "url reject", curated)
		mutate(post)
		resp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
			"posts": []map[string]any{post},
		}, true)
		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("%s status = %d, want 400", field, resp.StatusCode)
		}
		var body map[string]string
		decodeBody(t, resp, &body)
		if !strings.Contains(body["error"], want) {
			t.Fatalf("%s error = %q, want %q", field, body["error"], want)
		}
	}

	reject(t, "url", func(post map[string]any) {
		post["url"] = tooLongURL
	}, "url cannot exceed 2048 bytes")
	reject(t, "url-padded", func(post map[string]any) {
		post["url"] = "  " + tooLongURL + "  "
	}, "url cannot exceed 2048 bytes")
	reject(t, "url-huge", func(post map[string]any) {
		post["url"] = sizedHTTPURL(900 * 1024)
	}, "url cannot exceed 2048 bytes")
	reject(t, "thumbnail_url", func(post map[string]any) {
		post["thumbnail_url"] = tooLongURL
	}, "thumbnail_url cannot exceed 2048 bytes")
	reject(t, "author_avatar_url", func(post map[string]any) {
		post["author_avatar_url"] = tooLongURL
	}, "author_avatar_url cannot exceed 2048 bytes")
	reject(t, "media_urls", func(post map[string]any) {
		post["media_urls"] = []string{tooLongURL}
	}, "media_urls cannot exceed 2048 bytes")

	credURL := "https://user:pass@example.com/img.png"
	reject(t, "thumbnail_url-creds", func(post map[string]any) {
		post["thumbnail_url"] = credURL
	}, "thumbnail_url must not include credentials")
	reject(t, "author_avatar_url-creds", func(post map[string]any) {
		post["author_avatar_url"] = credURL
	}, "author_avatar_url must not include credentials")
	reject(t, "media_urls-creds", func(post map[string]any) {
		post["media_urls"] = []string{credURL}
	}, "media_urls must not include credentials")
}

func TestRoleScopedKeysEndpointMatrix(t *testing.T) {
	const (
		userKey    = "matrix-user-key"
		curatorKey = "matrix-curator-key"
		probeKey   = "matrix-probe-key"
	)

	clock := &fakeClock{t: time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)}
	capture := &webhookCapture{}
	hookSrv := httptest.NewServer(capture.handler())
	t.Cleanup(hookSrv.Close)

	apiServer := NewServer(Options{
		Store: store.NewMemory(),
		Auth: auth.Middleware{
			APIKey:        userKey,
			CuratorAPIKey: curatorKey,
			ProbeAPIKey:   probeKey,
			UserID:        "joel",
		},
		Webhook:          webhook.Client{URL: hookSrv.URL, Secret: "webhook-secret", HTTPClient: hookSrv.Client()},
		Logger:           slog.New(slog.NewTextHandler(io.Discard, nil)),
		Clock:            clock,
		RefreshCooldown:  5 * time.Minute,
		FeedDefaultLimit: 20,
		FeedMaxLimit:     100,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	do := func(t *testing.T, method, path, token string, body any) *http.Response {
		t.Helper()
		var reader io.Reader
		if body != nil {
			raw, err := json.Marshal(body)
			if err != nil {
				t.Fatal(err)
			}
			reader = bytes.NewReader(raw)
		}
		req, err := http.NewRequest(method, srv.URL+path, reader)
		if err != nil {
			t.Fatal(err)
		}
		if body != nil {
			req.Header.Set("Content-Type", "application/json")
		}
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { resp.Body.Close() })
		return resp
	}

	for _, path := range []string{"/health", "/ready"} {
		resp := do(t, http.MethodGet, path, "", nil)
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("%s status = %d, want 200", path, resp.StatusCode)
		}
	}

	type endpoint struct {
		method string
		path   string
		body   any
		ok     int
	}
	endpoints := []endpoint{
		{http.MethodGet, "/v1/feed", nil, http.StatusOK},
		{http.MethodPost, "/v1/posts", map[string]any{
			"posts": []map[string]any{samplePost("https://example.com/matrix", "matrix", clock.Now())},
		}, http.StatusOK},
		{http.MethodGet, "/v1/instructions", nil, http.StatusOK},
		{http.MethodPut, "/v1/instructions", map[string]any{"instructions": "matrix"}, http.StatusOK},
		{http.MethodGet, "/v1/leads", nil, http.StatusOK},
		{http.MethodPut, "/v1/leads", map[string]any{
			"leads": []map[string]any{{"kind": "xHandle", "value": "@ada", "weight": 0.9}},
		}, http.StatusOK},
		{http.MethodPost, "/v1/refresh", map[string]any{}, http.StatusAccepted},
	}
	allowed := map[string]map[string]bool{
		userKey: {
			"GET /v1/feed":         true,
			"POST /v1/posts":       true,
			"GET /v1/instructions": true,
			"PUT /v1/instructions": true,
			"GET /v1/leads":        true,
			"PUT /v1/leads":        true,
			"POST /v1/refresh":     true,
		},
		curatorKey: {
			"POST /v1/posts":       true,
			"GET /v1/instructions": true,
			"GET /v1/leads":        true,
		},
		probeKey: {
			"GET /v1/feed": true,
		},
	}

	for _, ep := range endpoints {
		missing := do(t, ep.method, ep.path, "", ep.body)
		if missing.StatusCode != http.StatusUnauthorized {
			t.Fatalf("missing token %s %s status = %d, want 401", ep.method, ep.path, missing.StatusCode)
		}
		wrong := do(t, ep.method, ep.path, "wrong-matrix-key", ep.body)
		if wrong.StatusCode != http.StatusUnauthorized {
			t.Fatalf("wrong token %s %s status = %d, want 401", ep.method, ep.path, wrong.StatusCode)
		}
	}

	routeKey := func(ep endpoint) string { return ep.method + " " + ep.path }
	for _, token := range []string{userKey, curatorKey, probeKey} {
		for _, ep := range endpoints {
			resp := do(t, ep.method, ep.path, token, ep.body)
			want := http.StatusForbidden
			if allowed[token][routeKey(ep)] {
				want = ep.ok
			}
			if resp.StatusCode != want {
				t.Fatalf("%s status = %d, want %d", routeKey(ep), resp.StatusCode, want)
			}
			if want == http.StatusForbidden {
				var body map[string]string
				decodeBody(t, resp, &body)
				if body["error"] != "forbidden" {
					t.Fatalf("forbidden body = %#v", body)
				}
			}
			if token == userKey && ep.path == "/v1/refresh" {
				clock.Advance(5 * time.Minute)
			}
		}
	}

	unknown := do(t, http.MethodGet, "/v1/does-not-exist", "", nil)
	if unknown.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthenticated unknown path status = %d, want 401", unknown.StatusCode)
	}
	userUnknown := do(t, http.MethodGet, "/v1/does-not-exist", userKey, nil)
	if userUnknown.StatusCode != http.StatusNotFound {
		t.Fatalf("user unknown path status = %d, want 404", userUnknown.StatusCode)
	}
	for _, token := range []string{curatorKey, probeKey} {
		resp := do(t, http.MethodGet, "/v1/does-not-exist", token, nil)
		if resp.StatusCode != http.StatusForbidden {
			t.Fatalf("restricted unknown path status = %d, want 403", resp.StatusCode)
		}
	}

	userWrongMethod := do(t, http.MethodGet, "/v1/posts", userKey, nil)
	if userWrongMethod.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("user wrong method status = %d, want 405", userWrongMethod.StatusCode)
	}
	curatorWrongMethod := do(t, http.MethodGet, "/v1/posts", curatorKey, nil)
	if curatorWrongMethod.StatusCode != http.StatusForbidden {
		t.Fatalf("curator wrong method status = %d, want 403", curatorWrongMethod.StatusCode)
	}
}

func TestUpsertAcceptsJackAndExistingPlatforms(t *testing.T) {
	env := newTestEnv(t, true)
	curated := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)

	for i, platform := range []string{"jack", " JACK ", "x", "youtube", "rss", "instagram", "tiktok", "web", "hackernews"} {
		post := samplePost(fmt.Sprintf("https://example.com/platform-%d", i), "platform takeaway", curated)
		post["platform"] = platform
		resp := env.do(t, http.MethodPost, "/v1/posts", map[string]any{
			"posts": []map[string]any{post},
		}, true)
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("platform %q status = %d, want 200", platform, resp.StatusCode)
		}
		var out upsertPostsResponse
		decodeBody(t, resp, &out)
		want := strings.ToLower(strings.TrimSpace(platform))
		if len(out.Posts) != 1 || out.Posts[0].Platform != want {
			t.Fatalf("platform %q normalized = %+v, want %q", platform, out.Posts, want)
		}
	}
}

func TestUpsertPersistsExpiresAtFromPostTTL(t *testing.T) {
	clock := &fakeClock{t: time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)}
	mem := store.NewMemory()
	mem.SetNow(clock.Now)
	apiServer := NewServer(Options{
		Store: mem,
		Auth: auth.Middleware{
			APIKey: testAPIKey,
			UserID: "joel",
		},
		Logger:  slog.New(slog.NewTextHandler(io.Discard, nil)),
		Clock:   clock,
		PostTTL: 24 * time.Hour,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	curated := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)
	raw, err := json.Marshal(map[string]any{
		"posts": []map[string]any{samplePost("https://example.com/ttl", "ttl takeaway", curated)},
	})
	if err != nil {
		t.Fatal(err)
	}
	req, err := http.NewRequest(http.MethodPost, srv.URL+"/v1/posts", bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+testAPIKey)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, want 200", resp.StatusCode)
	}

	var out upsertPostsResponse
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		t.Fatal(err)
	}
	if len(out.Posts) != 1 || out.Posts[0].ExpiresAt == nil {
		t.Fatalf("upsert posts = %+v, want expires_at", out.Posts)
	}
	want := clock.Now().Add(24 * time.Hour)
	if !out.Posts[0].ExpiresAt.Equal(want) {
		t.Fatalf("expires_at = %s, want %s", out.Posts[0].ExpiresAt, want)
	}

	stored, _, err := mem.ListPosts(t.Context(), "joel", 10, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(stored) != 1 || stored[0].ExpiresAt == nil || !stored[0].ExpiresAt.Equal(want) {
		t.Fatalf("stored post = %+v, want expires_at %s", stored, want)
	}
}

func TestUpsertBackdatedCuratedAtRemainsVisible(t *testing.T) {
	clock := &fakeClock{t: time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)}
	mem := store.NewMemory()
	mem.SetNow(clock.Now)
	apiServer := NewServer(Options{
		Store: mem,
		Auth: auth.Middleware{
			APIKey: testAPIKey,
			UserID: "joel",
		},
		Logger:  slog.New(slog.NewTextHandler(io.Discard, nil)),
		Clock:   clock,
		PostTTL: 24 * time.Hour,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	stale := clock.Now().Add(-48 * time.Hour)
	raw, err := json.Marshal(map[string]any{
		"posts": []map[string]any{samplePost("https://example.com/backdated", "backdated takeaway", stale)},
	})
	if err != nil {
		t.Fatal(err)
	}
	req, err := http.NewRequest(http.MethodPost, srv.URL+"/v1/posts", bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+testAPIKey)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, want 200", resp.StatusCode)
	}

	var out upsertPostsResponse
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		t.Fatal(err)
	}
	wantExpiry := clock.Now().Add(24 * time.Hour)
	if len(out.Posts) != 1 || out.Posts[0].ExpiresAt == nil || !out.Posts[0].ExpiresAt.Equal(wantExpiry) {
		t.Fatalf("expires_at = %+v, want %s", out.Posts, wantExpiry)
	}
	if !out.Posts[0].CuratedAt.Equal(stale) {
		t.Fatalf("curated_at = %s, want caller-supplied %s", out.Posts[0].CuratedAt, stale)
	}

	feedReq, err := http.NewRequest(http.MethodGet, srv.URL+"/v1/feed", nil)
	if err != nil {
		t.Fatal(err)
	}
	feedReq.Header.Set("Authorization", "Bearer "+testAPIKey)
	feed, err := http.DefaultClient.Do(feedReq)
	if err != nil {
		t.Fatal(err)
	}
	defer feed.Body.Close()
	var listed feedResponse
	if err := json.NewDecoder(feed.Body).Decode(&listed); err != nil {
		t.Fatal(err)
	}
	if len(listed.Posts) != 1 || listed.Posts[0].Summary != "backdated takeaway" {
		t.Fatalf("feed = %+v, want backdated post still visible", listed.Posts)
	}
}

func TestFeedHidesExpiredPostsAndKeepsLegacy(t *testing.T) {
	env := newTestEnv(t, true)
	now := env.clock.Now()
	liveExpiry := now.Add(time.Hour)
	expiredAt := now
	posts := []model.Post{
		{ID: "live", Summary: "live", CuratedAt: now, PublishedAt: now, Tags: []string{}, ExpiresAt: &liveExpiry},
		{ID: "expired", Summary: "expired", CuratedAt: now.Add(-time.Minute), PublishedAt: now, Tags: []string{}, ExpiresAt: &expiredAt},
		{ID: "legacy", Summary: "legacy", CuratedAt: now.Add(-2 * time.Minute), PublishedAt: now, Tags: []string{}},
	}
	if err := env.store.UpsertPosts(t.Context(), "joel", posts); err != nil {
		t.Fatal(err)
	}

	feed := env.do(t, http.MethodGet, "/v1/feed", nil, true)
	var listed feedResponse
	decodeBody(t, feed, &listed)
	if len(listed.Posts) != 2 {
		t.Fatalf("feed posts = %+v, want live and legacy", listed.Posts)
	}
	if listed.Posts[0].ID != "live" || listed.Posts[1].ID != "legacy" {
		t.Fatalf("feed order = [%s, %s], want live then legacy", listed.Posts[0].ID, listed.Posts[1].ID)
	}

	env.clock.Advance(time.Hour)
	after := env.do(t, http.MethodGet, "/v1/feed", nil, true)
	decodeBody(t, after, &listed)
	if len(listed.Posts) != 1 || listed.Posts[0].ID != "legacy" {
		t.Fatalf("feed after ttl = %+v, want legacy only", listed.Posts)
	}
}

func TestFeedPaginationSkipsExpiredPostsAcrossPages(t *testing.T) {
	env := newTestEnv(t, true)
	base := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)
	now := env.clock.Now()
	live := now.Add(24 * time.Hour)
	expired := now.Add(-time.Minute)

	posts := []model.Post{
		{ID: "p6", Summary: "live-newest", CuratedAt: base.Add(5 * time.Minute), PublishedAt: base, Tags: []string{}, ExpiresAt: &live},
		{ID: "p5", Summary: "expired-a", CuratedAt: base.Add(4 * time.Minute), PublishedAt: base, Tags: []string{}, ExpiresAt: &expired},
		{ID: "p4", Summary: "live-mid", CuratedAt: base.Add(3 * time.Minute), PublishedAt: base, Tags: []string{}, ExpiresAt: &live},
		{ID: "p3", Summary: "expired-b", CuratedAt: base.Add(2 * time.Minute), PublishedAt: base, Tags: []string{}, ExpiresAt: &expired},
		{ID: "p2", Summary: "live-older", CuratedAt: base.Add(time.Minute), PublishedAt: base, Tags: []string{}, ExpiresAt: &live},
		{ID: "p1", Summary: "legacy-oldest", CuratedAt: base, PublishedAt: base, Tags: []string{}},
	}
	if err := env.store.UpsertPosts(t.Context(), "joel", posts); err != nil {
		t.Fatal(err)
	}

	page1 := env.do(t, http.MethodGet, "/v1/feed?limit=2", nil, true)
	var first feedResponse
	decodeBody(t, page1, &first)
	if len(first.Posts) != 2 || first.Posts[0].Summary != "live-newest" || first.Posts[1].Summary != "live-mid" {
		t.Fatalf("page1 = %+v, want live-newest then live-mid", first.Posts)
	}
	if first.NextCursor == nil || *first.NextCursor == "" {
		t.Fatal("expected next_cursor on first page")
	}

	page2 := env.do(t, http.MethodGet, "/v1/feed?limit=2&cursor="+*first.NextCursor, nil, true)
	var second feedResponse
	decodeBody(t, page2, &second)
	if len(second.Posts) != 2 || second.Posts[0].Summary != "live-older" || second.Posts[1].Summary != "legacy-oldest" {
		t.Fatalf("page2 = %+v, want live-older then legacy-oldest", second.Posts)
	}
	if second.NextCursor != nil {
		t.Fatalf("next_cursor = %v, want null", second.NextCursor)
	}
}
