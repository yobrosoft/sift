package main

import (
	"bytes"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/api"
	"github.com/yobrosoft/sift/backend/internal/auth"
	"github.com/yobrosoft/sift/backend/internal/store"
	"github.com/yobrosoft/sift/backend/internal/webhook"
)

func TestProbeSuiteAgainstMemoryServer(t *testing.T) {
	secret := "probe-webhook-secret"
	hook := httptest.NewServer(webhookMockHandler(secret))
	t.Cleanup(hook.Close)

	apiServer := api.NewServer(api.Options{
		Store: store.NewMemory(),
		Auth: auth.Middleware{
			APIKey: "probe-api-key",
			UserID: "sift-probe",
		},
		Webhook: webhook.Client{
			URL:        hook.URL + "/",
			Secret:     secret,
			HTTPClient: hook.Client(),
		},
		Logger:           slog.New(slog.NewTextHandler(io.Discard, nil)),
		RefreshCooldown:  5 * time.Minute,
		FeedDefaultLimit: 20,
		FeedMaxLimit:     100,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	var stdout bytes.Buffer
	code := runProbe(probeConfig{
		BaseURL:           srv.URL,
		APIKey:            "probe-api-key",
		UserID:            "sift-probe",
		Timeout:           5 * time.Second,
		TestRefresh:       true,
		WebhookSecret:     secret,
		WebhookCaptureURL: hook.URL,
	}, &stdout)
	if code != 0 {
		t.Fatalf("probe exit %d\n%s", code, stdout.String())
	}
	out := stdout.String()
	for _, want := range []string{
		"PASS  health",
		"PASS  ready",
		"PASS  auth missing token",
		"PASS  auth wrong token",
		"PASS  canonical dedupe",
		"PASS  feed pagination",
		"PASS  invalid cursor",
		"PASS  instructions round-trip",
		"PASS  instructions missing field",
		"PASS  refresh accepted",
		"PASS  refresh hmac",
		"PASS  refresh cooldown",
		"12 passed, 0 failed",
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("output missing %q\n%s", want, out)
		}
	}
	if strings.Contains(out, "probe-api-key") || strings.Contains(out, secret) {
		t.Fatal("probe output leaked a secret")
	}
}

func TestProbeRefreshSkippedByDefault(t *testing.T) {
	apiServer := api.NewServer(api.Options{
		Store: store.NewMemory(),
		Auth: auth.Middleware{
			APIKey: "probe-api-key",
			UserID: "sift-probe",
		},
		Logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	var stdout bytes.Buffer
	code := runProbe(probeConfig{
		BaseURL: srv.URL,
		APIKey:  "probe-api-key",
		UserID:  "sift-probe",
		Timeout: 5 * time.Second,
	}, &stdout)
	if code != 0 {
		t.Fatalf("probe exit %d\n%s", code, stdout.String())
	}
	if !strings.Contains(stdout.String(), "SKIP  refresh") {
		t.Fatalf("expected refresh skip\n%s", stdout.String())
	}
}

func TestProbeRefusesWritesToNonLocalURL(t *testing.T) {
	stub := newNonLocalReadOnlyStub()

	var stdout bytes.Buffer
	code := runProbe(probeConfig{
		BaseURL:    "https://sift.example",
		APIKey:     "probe-api-key",
		UserID:     "sift-probe",
		Timeout:    5 * time.Second,
		HTTPClient: stub.client,
	}, &stdout)
	if code == 0 {
		t.Fatalf("expected non-zero exit for non-local writes\n%s", stdout.String())
	}
	if stub.mutating != 0 {
		t.Fatalf("mutating requests = %d, want 0", stub.mutating)
	}
	if stub.requests == 0 {
		t.Fatal("expected read-only checks to run before refusing writes")
	}
	if !strings.Contains(stdout.String(), "non-loopback target requires --allow-writes") {
		t.Fatalf("missing write-guard failure\n%s", stdout.String())
	}
}

func TestProbeReadOnlyAgainstMemoryServer(t *testing.T) {
	apiServer := api.NewServer(api.Options{
		Store: store.NewMemory(),
		Auth: auth.Middleware{
			APIKey: "probe-api-key",
			UserID: "sift-probe",
		},
		Logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	var stdout bytes.Buffer
	code := runProbe(probeConfig{
		BaseURL:  srv.URL,
		APIKey:   "probe-api-key",
		UserID:   "sift-probe",
		Timeout:  5 * time.Second,
		ReadOnly: true,
	}, &stdout)
	if code != 0 {
		t.Fatalf("probe exit %d\n%s", code, stdout.String())
	}
	out := stdout.String()
	for _, want := range []string{
		"PASS  health",
		"PASS  ready",
		"PASS  auth missing token",
		"PASS  auth wrong token",
		"PASS  invalid cursor",
		"5 passed, 0 failed",
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("output missing %q\n%s", want, out)
		}
	}
	for _, skip := range []string{
		"canonical dedupe",
		"feed pagination",
		"instructions round-trip",
		"instructions missing field",
		"write guard",
		"SKIP  refresh",
	} {
		if strings.Contains(out, skip) {
			t.Fatalf("read-only probe ran or reported %q\n%s", skip, out)
		}
	}
}

func TestProbeReadOnlyAgainstNonLocalURLWithoutAllowWrites(t *testing.T) {
	stub := newNonLocalReadOnlyStub()

	var stdout bytes.Buffer
	code := runProbe(probeConfig{
		BaseURL:    "https://sift.example",
		APIKey:     "probe-api-key",
		UserID:     "sift-probe",
		Timeout:    5 * time.Second,
		ReadOnly:   true,
		HTTPClient: stub.client,
	}, &stdout)
	if code != 0 {
		t.Fatalf("expected read-only probe to succeed without --allow-writes, exit %d\n%s", code, stdout.String())
	}
	if stub.mutating != 0 {
		t.Fatalf("mutating requests = %d, want 0", stub.mutating)
	}
	if stub.requests == 0 {
		t.Fatal("expected read-only checks to run")
	}
	out := stdout.String()
	if strings.Contains(out, "non-loopback target requires --allow-writes") {
		t.Fatalf("read-only probe tripped the write guard\n%s", out)
	}
	for _, want := range []string{
		"PASS  health",
		"PASS  ready",
		"PASS  auth missing token",
		"PASS  auth wrong token",
		"PASS  invalid cursor",
		"5 passed, 0 failed",
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("output missing %q\n%s", want, out)
		}
	}
}

func TestRunReadOnlyFlagAgainstNonLocalURL(t *testing.T) {
	stub := newNonLocalReadOnlyStub()
	origTransport := http.DefaultTransport
	http.DefaultTransport = stub.client.Transport
	t.Cleanup(func() { http.DefaultTransport = origTransport })

	var stdout, stderr bytes.Buffer
	code := run([]string{
		"--base-url", "https://sift.example",
		"--api-key", "probe-api-key",
		"--user-id", "sift-probe",
		"--read-only",
	}, &stdout, &stderr)
	if code != 0 {
		t.Fatalf("run --read-only exit %d\nstdout:\n%s\nstderr:\n%s", code, stdout.String(), stderr.String())
	}
	if stub.mutating != 0 {
		t.Fatalf("mutating requests = %d, want 0", stub.mutating)
	}
	if strings.Contains(stdout.String(), "non-loopback target requires --allow-writes") {
		t.Fatalf("--read-only tripped the write guard\n%s", stdout.String())
	}
}

func TestRunNonLocalURLRequiresAllowWritesWhenReadOnlyFalse(t *testing.T) {
	stub := newNonLocalReadOnlyStub()
	origTransport := http.DefaultTransport
	http.DefaultTransport = stub.client.Transport
	t.Cleanup(func() { http.DefaultTransport = origTransport })

	var stdout, stderr bytes.Buffer
	code := run([]string{
		"--base-url", "https://sift.example",
		"--api-key", "probe-api-key",
		"--user-id", "sift-probe",
	}, &stdout, &stderr)
	if code == 0 {
		t.Fatalf("expected non-zero exit when --read-only is false\n%s", stdout.String())
	}
	if stub.mutating != 0 {
		t.Fatalf("mutating requests = %d, want 0", stub.mutating)
	}
	if !strings.Contains(stdout.String(), "non-loopback target requires --allow-writes") {
		t.Fatalf("missing write-guard failure\n%s", stdout.String())
	}
}

type nonLocalReadOnlyStub struct {
	client   *http.Client
	mutating int
	requests int
}

func newNonLocalReadOnlyStub() *nonLocalReadOnlyStub {
	stub := &nonLocalReadOnlyStub{}
	stub.client = &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		stub.requests++
		if req.Method == http.MethodPost || req.Method == http.MethodPut {
			stub.mutating++
		}
		rec := httptest.NewRecorder()
		switch {
		case req.URL.Path == "/health":
			rec.Header().Set("Content-Type", "application/json")
			rec.WriteHeader(http.StatusOK)
			_, _ = rec.Write([]byte(`{"status":"ok"}`))
		case req.URL.Path == "/ready":
			rec.Header().Set("Content-Type", "application/json")
			rec.WriteHeader(http.StatusOK)
			_, _ = rec.Write([]byte(`{"status":"ready"}`))
		case req.URL.Path == "/v1/feed" && req.Header.Get("Authorization") == "":
			rec.Header().Set("WWW-Authenticate", `Bearer realm="sift"`)
			rec.WriteHeader(http.StatusUnauthorized)
			_, _ = rec.Write([]byte(`{"error":"unauthorized"}`))
		case req.URL.Path == "/v1/feed" && req.Header.Get("Authorization") == "Bearer wrong-probe-token":
			rec.Header().Set("WWW-Authenticate", `Bearer realm="sift"`)
			rec.WriteHeader(http.StatusUnauthorized)
			_, _ = rec.Write([]byte(`{"error":"unauthorized"}`))
		case req.URL.Path == "/v1/feed":
			rec.WriteHeader(http.StatusBadRequest)
			_, _ = rec.Write([]byte(`{"error":"invalid cursor"}`))
		default:
			rec.WriteHeader(http.StatusInternalServerError)
		}
		return rec.Result(), nil
	})}
	return stub
}

func TestProbeReadOnlyWithProbeAPIKey(t *testing.T) {
	apiServer := api.NewServer(api.Options{
		Store: store.NewMemory(),
		Auth: auth.Middleware{
			APIKey:        "probe-user-key",
			ProbeAPIKey:   "probe-readonly-key",
			CuratorAPIKey: "probe-curator-key",
			UserID:        "sift-probe",
		},
		Logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	var stdout bytes.Buffer
	code := runProbe(probeConfig{
		BaseURL:  srv.URL,
		APIKey:   "probe-readonly-key",
		UserID:   "sift-probe",
		Timeout:  5 * time.Second,
		ReadOnly: true,
	}, &stdout)
	if code != 0 {
		t.Fatalf("probe exit %d\n%s", code, stdout.String())
	}
	out := stdout.String()
	for _, want := range []string{
		"PASS  health",
		"PASS  ready",
		"PASS  auth missing token",
		"PASS  auth wrong token",
		"PASS  invalid cursor",
		"5 passed, 0 failed",
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("output missing %q\n%s", want, out)
		}
	}
	if strings.Contains(out, "probe-readonly-key") || strings.Contains(out, "probe-user-key") {
		t.Fatal("probe output leaked a secret")
	}
}

func TestResolveAPIKeyReadOnlyFallback(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "user-env-key")
	t.Setenv("SIFT_PROBE_API_KEY", "probe-env-key")

	if got := resolveAPIKey("flag-key", true); got != "flag-key" {
		t.Fatalf("explicit --api-key = %q, want flag-key", got)
	}
	if got := resolveAPIKey("", true); got != "probe-env-key" {
		t.Fatalf("read-only fallback = %q, want probe-env-key", got)
	}

	t.Setenv("SIFT_PROBE_API_KEY", "")
	if got := resolveAPIKey("", true); got != "user-env-key" {
		t.Fatalf("read-only fallback without probe key = %q, want user-env-key", got)
	}
	if got := resolveAPIKey("", false); got != "user-env-key" {
		t.Fatalf("full probe key = %q, want user-env-key", got)
	}

	t.Setenv("SIFT_API_KEY", "")
	t.Setenv("SIFT_PROBE_API_KEY", "probe-env-key")
	if got := resolveAPIKey("", false); got != "" {
		t.Fatalf("full probe must not fall back to SIFT_PROBE_API_KEY, got %q", got)
	}
}

func TestRunReadOnlyUsesProbeAPIKeyFromEnv(t *testing.T) {
	apiServer := api.NewServer(api.Options{
		Store: store.NewMemory(),
		Auth: auth.Middleware{
			ProbeAPIKey: "env-probe-key",
			UserID:      "sift-probe",
		},
		Logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	t.Setenv("SIFT_API_KEY", "")
	t.Setenv("SIFT_PROBE_API_KEY", "env-probe-key")

	var stdout, stderr bytes.Buffer
	code := run([]string{
		"--base-url", srv.URL,
		"--user-id", "sift-probe",
		"--read-only",
	}, &stdout, &stderr)
	if code != 0 {
		t.Fatalf("run --read-only exit %d\nstdout:\n%s\nstderr:\n%s", code, stdout.String(), stderr.String())
	}
	if !strings.Contains(stdout.String(), "5 passed, 0 failed") {
		t.Fatalf("expected read-only probe success\n%s", stdout.String())
	}
}

func TestRunFullProbeRequiresUserAPIKey(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "")
	t.Setenv("SIFT_PROBE_API_KEY", "env-probe-key")

	var stdout, stderr bytes.Buffer
	code := run([]string{
		"--base-url", "http://127.0.0.1:8080",
		"--user-id", "sift-probe",
	}, &stdout, &stderr)
	if code != 2 {
		t.Fatalf("exit = %d, want 2\nstderr:\n%s", code, stderr.String())
	}
	if !strings.Contains(stderr.String(), "SIFT_API_KEY or --api-key is required") {
		t.Fatalf("stderr = %q", stderr.String())
	}
}

func TestLoopbackBaseURL(t *testing.T) {
	for _, raw := range []string{
		"http://localhost:8080",
		"http://127.0.0.1:8080",
		"http://[::1]:8080",
	} {
		if !isLoopbackBaseURL(raw) {
			t.Fatalf("%s should be loopback", raw)
		}
	}
	if isLoopbackBaseURL("https://sift.example") {
		t.Fatal("non-local host should not be treated as loopback")
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(req *http.Request) (*http.Response, error) {
	return f(req)
}

func TestVerifyHMAC(t *testing.T) {
	body := []byte(`{"user_id":"sift-probe"}`)
	now := time.Unix(1798258800, 0).UTC()
	sig := webhook.SignAt("secret", body, now)
	if !verifyHMAC("secret", sig, body) {
		t.Fatal("expected valid signature")
	}
	if verifyHMAC("secret", sig, []byte(`{}`)) {
		t.Fatal("expected body mismatch to fail")
	}
	if verifyHMAC("other", sig, body) {
		t.Fatal("expected secret mismatch to fail")
	}
	tampered := strings.Replace(sig, "t=1798258800", "t=1798258801", 1)
	if verifyHMAC("secret", tampered, body) {
		t.Fatal("expected timestamp tampering to fail")
	}
	_, digest, ok := strings.Cut(sig, ",v1=")
	if !ok {
		t.Fatalf("signature %q missing v1", sig)
	}
	for _, header := range []string{
		"v1=" + digest,
		"t=1798258800",
		"t=not-a-timestamp,v1=" + digest,
		"sha256=" + digest,
		sig + ",v0=" + digest,
		"t=,v1=" + digest,
		"t=1798258800,v1=",
	} {
		if verifyHMAC("secret", header, body) {
			t.Fatalf("malformed header %q should not verify", header)
		}
	}
}

func TestWebhookMockRecordsSignature(t *testing.T) {
	srv := httptest.NewServer(webhookMockHandler("secret"))
	t.Cleanup(srv.Close)

	body := []byte(`{"trigger":"manual"}`)
	req, err := http.NewRequest(http.MethodPost, srv.URL+"/", bytes.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("X-Sift-Signature", signHMAC("secret", body))
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusAccepted {
		t.Fatalf("status = %d, want 202", resp.StatusCode)
	}

	got, err := http.Get(srv.URL + "/last")
	if err != nil {
		t.Fatal(err)
	}
	defer got.Body.Close()
	raw, _ := io.ReadAll(got.Body)
	if !bytes.Contains(raw, []byte(`"valid_hmac":true`)) {
		t.Fatalf("last = %s", raw)
	}
}
