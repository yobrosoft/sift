package webhook

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestSignAndVerify(t *testing.T) {
	t.Parallel()

	body := []byte(`{"user_id":"joel"}`)
	now := time.Unix(1798258800, 0).UTC()
	sig := SignAt("topsecret", body, now)
	if !Verify("topsecret", sig, body) {
		t.Fatal("expected signature to verify")
	}
	if !Verify("topsecret", Sign("topsecret", body), body) {
		t.Fatal("expected Sign to produce a verifiable signature")
	}
	if Verify("topsecret", sig, []byte(`{"user_id":"other"}`)) {
		t.Fatal("expected tampered body to fail verification")
	}
	if Verify("other", sig, body) {
		t.Fatal("expected wrong secret to fail verification")
	}
}

func TestSignAtStripeStyleVector(t *testing.T) {
	t.Parallel()

	secret := "whsec_test"
	body := []byte(`{"user_id":"joel","trigger":"manual"}`)
	now := time.Unix(1492774577, 123000000).UTC()
	unixSeconds := now.Unix()
	if unixSeconds != 1492774577 {
		t.Fatalf("unix seconds = %d, want 1492774577", unixSeconds)
	}

	got := SignAt(secret, body, now)
	wantMAC := hmac.New(sha256.New, []byte(secret))
	_, _ = wantMAC.Write([]byte(fmt.Sprintf("%d.", unixSeconds)))
	_, _ = wantMAC.Write(body)
	want := "t=" + strconv.FormatInt(unixSeconds, 10) + ",v1=" + hex.EncodeToString(wantMAC.Sum(nil))
	if got != want {
		t.Fatalf("SignAt = %q, want %q", got, want)
	}
	if !strings.HasPrefix(got, "t=1492774577,v1=") {
		t.Fatalf("header %q is not Stripe-style t=,v1=", got)
	}
	if !Verify(secret, got, body) {
		t.Fatal("expected Stripe-style vector to verify")
	}
}

func TestVerifyRejectsTimestampTampering(t *testing.T) {
	t.Parallel()

	body := []byte(`{"user_id":"joel"}`)
	now := time.Unix(1798258800, 0).UTC()
	sig := SignAt("topsecret", body, now)
	tampered := strings.Replace(sig, "t=1798258800", "t=1798258801", 1)
	if tampered == sig {
		t.Fatal("failed to tamper timestamp")
	}
	if Verify("topsecret", tampered, body) {
		t.Fatal("expected timestamp tampering to fail verification")
	}
}

func TestVerifyRejectsMalformedHeaders(t *testing.T) {
	t.Parallel()

	secret := "topsecret"
	body := []byte(`{"user_id":"joel"}`)
	now := time.Unix(1798258800, 0).UTC()
	valid := SignAt(secret, body, now)
	_, digest, ok := strings.Cut(valid, ",v1=")
	if !ok {
		t.Fatalf("valid signature %q missing v1", valid)
	}

	cases := []struct {
		name   string
		header string
	}{
		{name: "empty", header: ""},
		{name: "missing t", header: "v1=" + digest},
		{name: "missing v1", header: "t=1798258800"},
		{name: "non-numeric t", header: "t=not-a-timestamp,v1=" + digest},
		{name: "legacy sha256", header: "sha256=" + digest},
		{name: "extra field", header: valid + ",v0=" + digest},
		{name: "empty t", header: "t=,v1=" + digest},
		{name: "empty v1", header: "t=1798258800,v1="},
		{name: "empty fields", header: "t=,v1="},
		{name: "reversed fields", header: "v1=" + digest + ",t=1798258800"},
		{name: "short digest", header: "t=1798258800,v1=abcd"},
		{name: "non-hex digest", header: "t=1798258800,v1=" + strings.Repeat("z", 64)},
		{name: "leading zero timestamp", header: "t=01798258800,v1=" + digest},
		{name: "plus timestamp", header: "t=+1798258800,v1=" + digest},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			if Verify(secret, tc.header, body) {
				t.Fatalf("header %q should not verify", tc.header)
			}
		})
	}
}

func TestNotifyRefreshSendsSignedPOST(t *testing.T) {
	t.Parallel()

	var gotSig string
	var gotBody []byte
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			t.Errorf("method = %s", r.Method)
		}
		gotSig = r.Header.Get(SignatureHeader)
		gotBody, _ = io.ReadAll(r.Body)
		w.WriteHeader(http.StatusAccepted)
	}))
	t.Cleanup(srv.Close)

	now := time.Unix(1798258800, 0).UTC()
	client := Client{
		URL:        srv.URL,
		Secret:     "hook-secret",
		HTTPClient: srv.Client(),
		Now:        func() time.Time { return now },
	}
	payload := Payload{UserID: "joel", RequestedAt: "2026-12-26T02:20:00Z", Trigger: "manual"}
	if err := client.NotifyRefresh(t.Context(), payload); err != nil {
		t.Fatal(err)
	}
	want := SignAt("hook-secret", gotBody, now)
	if gotSig != want {
		t.Fatalf("signature = %q, want %q", gotSig, want)
	}
	if !Verify("hook-secret", gotSig, gotBody) {
		t.Fatalf("signature %q did not verify", gotSig)
	}
	var decoded Payload
	if err := json.Unmarshal(gotBody, &decoded); err != nil {
		t.Fatal(err)
	}
	if decoded.UserID != "joel" || decoded.Trigger != "manual" {
		t.Fatalf("payload = %+v", decoded)
	}
}
