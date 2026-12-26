package api

import (
	"bytes"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"io"
	"log/slog"
	"math/big"
	"net/http"
	"net/http/httptest"
	"sync"
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/auth"
	"github.com/yobrosoft/sift/backend/internal/model"
	"github.com/yobrosoft/sift/backend/internal/store"
	"github.com/yobrosoft/sift/backend/internal/webhook"
)

const testJWTKey = "0123456789abcdef0123456789abcdef"

type appleAuthEnv struct {
	server     *httptest.Server
	store      *store.Memory
	clock      *fakeClock
	jwks       *httptest.Server
	appleKey   *rsa.PrivateKey
	kid        string
	appleUsers map[string]string
}

func newAppleAuthEnv(t *testing.T, configured bool) *appleAuthEnv {
	t.Helper()

	clock := &fakeClock{t: time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)}
	mem := store.NewMemory()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	kid := "kid-1"
	var mu sync.Mutex
	jwks := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		_ = json.NewEncoder(w).Encode(map[string]any{
			"keys": []map[string]string{{
				"kty": "RSA",
				"kid": kid,
				"n":   base64.RawURLEncoding.EncodeToString(key.PublicKey.N.Bytes()),
				"e":   base64.RawURLEncoding.EncodeToString(big.NewInt(int64(key.PublicKey.E)).Bytes()),
			}},
		})
	}))
	t.Cleanup(jwks.Close)

	hook := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusAccepted)
	}))
	t.Cleanup(hook.Close)

	opts := Options{
		Store: mem,
		Auth: auth.Middleware{
			APIKey: testAPIKey,
			UserID: "joel",
		},
		Webhook:          webhook.Client{URL: hook.URL, Secret: "webhook-secret", HTTPClient: hook.Client()},
		Logger:           slog.New(slog.NewTextHandler(io.Discard, nil)),
		Clock:            clock,
		RefreshCooldown:  5 * time.Minute,
		FeedDefaultLimit: 20,
		FeedMaxLimit:     100,
	}
	var appleUsers map[string]string
	if configured {
		opts.JWTSigningKey = testJWTKey
		appleUsers = map[string]string{
			"001234.abcd": "joel",
			"005678.efgh": "nicole",
		}
		opts.AppleUsers = appleUsers
		opts.AppleVerifier = auth.NewAppleVerifier(auth.AppleVerifierOptions{
			JWKSURL:    jwks.URL,
			HTTPClient: jwks.Client(),
		})
		opts.Auth.JWTSigningKey = testJWTKey
	}

	srv := httptest.NewServer(NewServer(opts))
	t.Cleanup(srv.Close)
	return &appleAuthEnv{server: srv, store: mem, clock: clock, jwks: jwks, appleKey: key, kid: kid, appleUsers: appleUsers}
}

func (e *appleAuthEnv) appleToken(t *testing.T, sub string) string {
	t.Helper()
	return e.appleTokenWithClaims(t, map[string]any{
		"iss": auth.AppleIssuer,
		"aud": auth.DefaultAppleAudience,
		"exp": e.clock.Now().Add(time.Hour).Unix(),
		"sub": sub,
	})
}

func (e *appleAuthEnv) appleTokenWithClaims(t *testing.T, claims map[string]any) string {
	t.Helper()
	header, err := json.Marshal(map[string]any{"alg": "RS256", "kid": e.kid})
	if err != nil {
		t.Fatal(err)
	}
	payload, err := json.Marshal(claims)
	if err != nil {
		t.Fatal(err)
	}
	headerPart := base64.RawURLEncoding.EncodeToString(header)
	payloadPart := base64.RawURLEncoding.EncodeToString(payload)
	signingInput := headerPart + "." + payloadPart
	sum := sha256.Sum256([]byte(signingInput))
	sig, err := rsa.SignPKCS1v15(rand.Reader, e.appleKey, crypto.SHA256, sum[:])
	if err != nil {
		t.Fatal(err)
	}
	return signingInput + "." + base64.RawURLEncoding.EncodeToString(sig)
}

func (e *appleAuthEnv) post(t *testing.T, path string, body any, bearer string) *http.Response {
	t.Helper()
	var reader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		reader = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(http.MethodPost, e.server.URL+path, reader)
	if err != nil {
		t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func (e *appleAuthEnv) get(t *testing.T, path, bearer string) *http.Response {
	t.Helper()
	req, err := http.NewRequest(http.MethodGet, e.server.URL+path, nil)
	if err != nil {
		t.Fatal(err)
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func (e *appleAuthEnv) put(t *testing.T, path, bearer string, body any) *http.Response {
	t.Helper()
	raw, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	req, err := http.NewRequest(http.MethodPut, e.server.URL+path, bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+bearer)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func signIn(t *testing.T, env *appleAuthEnv, sub string) tokenResponse {
	t.Helper()
	resp := env.post(t, "/v1/auth/apple", map[string]string{"identity_token": env.appleToken(t, sub)}, "")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("apple sign-in status = %d, want 200", resp.StatusCode)
	}
	if got := resp.Header.Get("Cache-Control"); got != "no-store" {
		t.Fatalf("apple Cache-Control = %q, want no-store", got)
	}
	var body tokenResponse
	decodeBody(t, resp, &body)
	if body.AccessToken == "" || body.RefreshToken == "" || body.TokenType != "Bearer" || body.ExpiresIn != 900 {
		t.Fatalf("token response = %+v", body)
	}
	return body
}

func TestAppleSignInIssuesTokens(t *testing.T) {
	env := newAppleAuthEnv(t, true)
	got := signIn(t, env, "001234.abcd")
	if got.UserID != "joel" {
		t.Fatalf("user_id = %q, want joel", got.UserID)
	}
	feed := env.get(t, "/v1/feed", got.AccessToken)
	if feed.StatusCode != http.StatusOK {
		t.Fatalf("feed status = %d, want 200", feed.StatusCode)
	}
}

func TestAppleSignInRejectsInvalidRequests(t *testing.T) {
	env := newAppleAuthEnv(t, true)

	missing := env.post(t, "/v1/auth/apple", map[string]string{}, "")
	if missing.StatusCode != http.StatusBadRequest {
		t.Fatalf("missing token status = %d, want 400", missing.StatusCode)
	}

	req, err := http.NewRequest(http.MethodPost, env.server.URL+"/v1/auth/apple", bytes.NewReader([]byte("{")))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	badJSON, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer badJSON.Body.Close()
	if badJSON.StatusCode != http.StatusBadRequest {
		t.Fatalf("invalid JSON status = %d, want 400", badJSON.StatusCode)
	}

	wrongAud := env.appleTokenWithClaims(t, map[string]any{
		"iss": auth.AppleIssuer, "aud": "com.other.app", "exp": env.clock.Now().Add(time.Hour).Unix(), "sub": "001234.abcd",
	})
	wrongIss := env.appleTokenWithClaims(t, map[string]any{
		"iss": "https://example.com", "aud": auth.DefaultAppleAudience, "exp": env.clock.Now().Add(time.Hour).Unix(), "sub": "001234.abcd",
	})
	expired := env.appleTokenWithClaims(t, map[string]any{
		"iss": auth.AppleIssuer, "aud": auth.DefaultAppleAudience, "exp": env.clock.Now().Add(-2 * time.Minute).Unix(), "sub": "001234.abcd",
	})
	valid := env.appleToken(t, "001234.abcd")
	tampered := valid[:len(valid)-2] + "zz"

	noneHeader, _ := json.Marshal(map[string]any{"alg": "none", "kid": env.kid})
	nonePayload, _ := json.Marshal(map[string]any{
		"iss": auth.AppleIssuer, "aud": auth.DefaultAppleAudience, "exp": env.clock.Now().Add(time.Hour).Unix(), "sub": "001234.abcd",
	})
	none := base64.RawURLEncoding.EncodeToString(noneHeader) + "." + base64.RawURLEncoding.EncodeToString(nonePayload) + ".e30"

	unknownKidHeader, _ := json.Marshal(map[string]any{"alg": "RS256", "kid": "missing"})
	unknownKid := base64.RawURLEncoding.EncodeToString(unknownKidHeader) + "." + base64.RawURLEncoding.EncodeToString(nonePayload) + ".e30"

	for _, token := range []string{wrongAud, wrongIss, expired, tampered, none, unknownKid} {
		resp := env.post(t, "/v1/auth/apple", map[string]string{"identity_token": token}, "")
		if resp.StatusCode != http.StatusUnauthorized {
			t.Fatalf("invalid apple token status = %d, want 401", resp.StatusCode)
		}
	}

	unlisted := env.post(t, "/v1/auth/apple", map[string]string{"identity_token": env.appleToken(t, "009999.zzzz")}, "")
	if unlisted.StatusCode != http.StatusForbidden {
		t.Fatalf("unlisted sub status = %d, want 403", unlisted.StatusCode)
	}
}

func TestAppleSignInUnconfiguredReturns503(t *testing.T) {
	env := newAppleAuthEnv(t, false)
	resp := env.post(t, "/v1/auth/apple", map[string]string{"identity_token": "anything"}, "")
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("status = %d, want 503", resp.StatusCode)
	}
	refresh := env.post(t, "/v1/auth/refresh", map[string]string{"refresh_token": "anything"}, "")
	if refresh.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("refresh status = %d, want 503", refresh.StatusCode)
	}
}

func TestAccessJWTUserIsolation(t *testing.T) {
	env := newAppleAuthEnv(t, true)
	joel := signIn(t, env, "001234.abcd")
	nicole := signIn(t, env, "005678.efgh")

	ts := env.clock.Now()
	if err := env.store.UpsertPosts(t.Context(), "joel", []model.Post{{
		ID: "joel-post", Summary: "joel only", CuratedAt: ts, Tags: []string{}, PublishedAt: ts, Platform: "web", URL: "https://example.com/joel", AuthorName: "A", AuthorHandle: "@a",
	}}); err != nil {
		t.Fatal(err)
	}
	if err := env.store.UpsertPosts(t.Context(), "nicole", []model.Post{{
		ID: "nicole-post", Summary: "nicole only", CuratedAt: ts, Tags: []string{}, PublishedAt: ts, Platform: "web", URL: "https://example.com/nicole", AuthorName: "B", AuthorHandle: "@b",
	}}); err != nil {
		t.Fatal(err)
	}
	if _, err := env.store.PutInstructions(t.Context(), "nicole", "nicole instructions", ts); err != nil {
		t.Fatal(err)
	}

	joelFeed := env.get(t, "/v1/feed", joel.AccessToken)
	var joelBody feedResponse
	decodeBody(t, joelFeed, &joelBody)
	if len(joelBody.Posts) != 1 || joelBody.Posts[0].ID != "joel-post" {
		t.Fatalf("joel feed = %+v", joelBody.Posts)
	}

	nicoleFeed := env.get(t, "/v1/feed", nicole.AccessToken)
	var nicoleBody feedResponse
	decodeBody(t, nicoleFeed, &nicoleBody)
	if len(nicoleBody.Posts) != 1 || nicoleBody.Posts[0].ID != "nicole-post" {
		t.Fatalf("nicole feed = %+v", nicoleBody.Posts)
	}

	put := env.put(t, "/v1/instructions", joel.AccessToken, map[string]any{"instructions": "joel instructions"})
	if put.StatusCode != http.StatusOK {
		t.Fatalf("put instructions status = %d, want 200", put.StatusCode)
	}
	nicoleInst := env.get(t, "/v1/instructions", nicole.AccessToken)
	var inst map[string]any
	decodeBody(t, nicoleInst, &inst)
	if inst["instructions"] != "nicole instructions" {
		t.Fatalf("nicole instructions = %#v", inst["instructions"])
	}

	refresh := env.post(t, "/v1/refresh", map[string]any{}, joel.AccessToken)
	if refresh.StatusCode != http.StatusAccepted {
		t.Fatalf("jwt refresh status = %d, want 202", refresh.StatusCode)
	}
	nicoleRefresh := env.post(t, "/v1/refresh", map[string]any{}, nicole.AccessToken)
	if nicoleRefresh.StatusCode != http.StatusAccepted {
		t.Fatalf("nicole jwt refresh status = %d, want 202", nicoleRefresh.StatusCode)
	}
}

func TestAccessJWTRejectsExpiredTamperedAndWrongAlg(t *testing.T) {
	env := newAppleAuthEnv(t, true)
	now := env.clock.Now()
	valid, err := auth.IssueAccessToken("joel", testJWTKey, now)
	if err != nil {
		t.Fatal(err)
	}
	expired, err := auth.IssueAccessToken("joel", testJWTKey, now.Add(-auth.AccessTokenTTL-2*time.Minute))
	if err != nil {
		t.Fatal(err)
	}
	tampered := valid[:len(valid)-2] + "zz"
	noneHeader, _ := json.Marshal(map[string]any{"alg": "none", "typ": "JWT"})
	nonePayload, _ := json.Marshal(map[string]any{
		"iss": "sift-api", "sub": "joel", "role": "user", "iat": now.Unix(), "exp": now.Add(auth.AccessTokenTTL).Unix(), "jti": "abc",
	})
	none := base64.RawURLEncoding.EncodeToString(noneHeader) + "." + base64.RawURLEncoding.EncodeToString(nonePayload) + ".e30"

	for _, token := range []string{expired, tampered, none} {
		resp := env.get(t, "/v1/feed", token)
		if resp.StatusCode != http.StatusUnauthorized {
			t.Fatalf("token status = %d, want 401", resp.StatusCode)
		}
	}
}

func TestRefreshRotationAndReplayRevokesFamily(t *testing.T) {
	env := newAppleAuthEnv(t, true)
	first := signIn(t, env, "001234.abcd")

	rotated := env.post(t, "/v1/auth/refresh", map[string]string{"refresh_token": first.RefreshToken}, "")
	if rotated.StatusCode != http.StatusOK {
		t.Fatalf("refresh status = %d, want 200", rotated.StatusCode)
	}
	if got := rotated.Header.Get("Cache-Control"); got != "no-store" {
		t.Fatalf("refresh Cache-Control = %q, want no-store", got)
	}
	var second tokenResponse
	decodeBody(t, rotated, &second)
	if second.RefreshToken == "" || second.RefreshToken == first.RefreshToken {
		t.Fatalf("expected rotated refresh token, got %+v", second)
	}
	feed := env.get(t, "/v1/feed", second.AccessToken)
	if feed.StatusCode != http.StatusOK {
		t.Fatalf("rotated access jwt status = %d, want 200", feed.StatusCode)
	}

	again := env.post(t, "/v1/auth/refresh", map[string]string{"refresh_token": second.RefreshToken}, "")
	if again.StatusCode != http.StatusOK {
		t.Fatalf("second refresh status = %d, want 200", again.StatusCode)
	}
	var third tokenResponse
	decodeBody(t, again, &third)
	if third.RefreshToken == "" || third.UserID != "joel" {
		t.Fatalf("second rotation = %+v", third)
	}

	replay := env.post(t, "/v1/auth/refresh", map[string]string{"refresh_token": first.RefreshToken}, "")
	if replay.StatusCode != http.StatusUnauthorized {
		t.Fatalf("replay status = %d, want 401", replay.StatusCode)
	}
	successor := env.post(t, "/v1/auth/refresh", map[string]string{"refresh_token": third.RefreshToken}, "")
	if successor.StatusCode != http.StatusUnauthorized {
		t.Fatalf("successor after replay status = %d, want 401", successor.StatusCode)
	}
}

func TestRefreshRejectsRemovedAppleAllowlistEntry(t *testing.T) {
	env := newAppleAuthEnv(t, true)
	session := signIn(t, env, "001234.abcd")
	delete(env.appleUsers, "001234.abcd")

	refresh := env.post(t, "/v1/auth/refresh", map[string]string{"refresh_token": session.RefreshToken}, "")
	if refresh.StatusCode != http.StatusUnauthorized {
		t.Fatalf("refresh after allowlist removal status = %d, want 401", refresh.StatusCode)
	}

	env.appleUsers["001234.abcd"] = "joel"
	retry := env.post(t, "/v1/auth/refresh", map[string]string{"refresh_token": session.RefreshToken}, "")
	if retry.StatusCode != http.StatusUnauthorized {
		t.Fatalf("refresh after family revocation status = %d, want 401", retry.StatusCode)
	}
}

func TestRefreshRejectsRemappedAppleAllowlistEntry(t *testing.T) {
	env := newAppleAuthEnv(t, true)
	session := signIn(t, env, "001234.abcd")
	env.appleUsers["001234.abcd"] = "nicole"

	refresh := env.post(t, "/v1/auth/refresh", map[string]string{"refresh_token": session.RefreshToken}, "")
	if refresh.StatusCode != http.StatusUnauthorized {
		t.Fatalf("refresh after allowlist remap status = %d, want 401", refresh.StatusCode)
	}

	env.appleUsers["001234.abcd"] = "joel"
	retry := env.post(t, "/v1/auth/refresh", map[string]string{"refresh_token": session.RefreshToken}, "")
	if retry.StatusCode != http.StatusUnauthorized {
		t.Fatalf("refresh after remap family revocation status = %d, want 401", retry.StatusCode)
	}
}

func TestLogoutRevokesRefreshTokenIdempotently(t *testing.T) {
	env := newAppleAuthEnv(t, true)
	session := signIn(t, env, "001234.abcd")

	logout := env.post(t, "/v1/auth/logout", map[string]string{"refresh_token": session.RefreshToken}, "")
	if logout.StatusCode != http.StatusNoContent {
		t.Fatalf("logout status = %d, want 204", logout.StatusCode)
	}
	again := env.post(t, "/v1/auth/logout", map[string]string{"refresh_token": session.RefreshToken}, "")
	if again.StatusCode != http.StatusNoContent {
		t.Fatalf("second logout status = %d, want 204", again.StatusCode)
	}
	unknown := env.post(t, "/v1/auth/logout", map[string]string{"refresh_token": "unknown-refresh-token"}, "")
	if unknown.StatusCode != http.StatusNoContent {
		t.Fatalf("unknown logout status = %d, want 204", unknown.StatusCode)
	}
	refresh := env.post(t, "/v1/auth/refresh", map[string]string{"refresh_token": session.RefreshToken}, "")
	if refresh.StatusCode != http.StatusUnauthorized {
		t.Fatalf("refresh after logout status = %d, want 401", refresh.StatusCode)
	}
}

func TestAuthEndpointsValidateBodies(t *testing.T) {
	env := newAppleAuthEnv(t, true)
	refresh := env.post(t, "/v1/auth/refresh", map[string]string{}, "")
	if refresh.StatusCode != http.StatusBadRequest {
		t.Fatalf("missing refresh_token status = %d, want 400", refresh.StatusCode)
	}
	logout := env.post(t, "/v1/auth/logout", map[string]string{}, "")
	if logout.StatusCode != http.StatusBadRequest {
		t.Fatalf("missing logout refresh_token status = %d, want 400", logout.StatusCode)
	}
}
