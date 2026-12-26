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
		"PASS  healthz",
		"PASS  readyz",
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

func TestVerifyHMAC(t *testing.T) {
	body := []byte(`{"user_id":"sift-probe"}`)
	sig := signHMAC("secret", body)
	if !verifyHMAC("secret", sig, body) {
		t.Fatal("expected valid signature")
	}
	if verifyHMAC("secret", sig, []byte(`{}`)) {
		t.Fatal("expected body mismatch to fail")
	}
	if verifyHMAC("other", sig, body) {
		t.Fatal("expected secret mismatch to fail")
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
