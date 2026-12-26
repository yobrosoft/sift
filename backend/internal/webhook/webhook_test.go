package webhook

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestSignAndVerify(t *testing.T) {
	t.Parallel()

	body := []byte(`{"user_id":"joel"}`)
	sig := Sign("topsecret", body)
	if !Verify("topsecret", sig, body) {
		t.Fatal("expected signature to verify")
	}
	if Verify("topsecret", sig, []byte(`{"user_id":"other"}`)) {
		t.Fatal("expected tampered body to fail verification")
	}
	if Verify("other", sig, body) {
		t.Fatal("expected wrong secret to fail verification")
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

	client := Client{URL: srv.URL, Secret: "hook-secret", HTTPClient: srv.Client()}
	payload := Payload{UserID: "joel", RequestedAt: "2026-12-26T02:20:00Z", Trigger: "manual"}
	if err := client.NotifyRefresh(t.Context(), payload); err != nil {
		t.Fatal(err)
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
