package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"sync"
)

const maxWebhookBody = 1 << 20

type webhookCapture struct {
	mu        sync.Mutex
	secret    string
	count     int
	signature string
	body      []byte
}

type webhookLast struct {
	Count     int    `json:"count"`
	Signature string `json:"signature"`
	Body      string `json:"body"`
	ValidHMAC bool   `json:"valid_hmac"`
}

func webhookMockHandler(secret string) http.Handler {
	capture := &webhookCapture{secret: secret}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"status":"ok"}`))
	})
	mux.HandleFunc("POST /", capture.handleDelivery)
	mux.HandleFunc("GET /last", capture.handleLast)
	return mux
}

func serveWebhookMock(addr, secret string, stdout io.Writer) error {
	fmt.Fprintf(stdout, "sift-probe webhook mock listening on %s\n", addr)
	return http.ListenAndServe(addr, webhookMockHandler(secret))
}

func (c *webhookCapture) handleDelivery(w http.ResponseWriter, r *http.Request) {
	body, err := io.ReadAll(io.LimitReader(r.Body, maxWebhookBody+1))
	if err != nil {
		http.Error(w, "read body", http.StatusBadRequest)
		return
	}
	if len(body) > maxWebhookBody {
		http.Error(w, "body too large", http.StatusRequestEntityTooLarge)
		return
	}

	c.mu.Lock()
	c.count++
	c.signature = r.Header.Get("X-Sift-Signature")
	c.body = append([]byte(nil), body...)
	c.mu.Unlock()

	w.WriteHeader(http.StatusAccepted)
}

func (c *webhookCapture) handleLast(w http.ResponseWriter, _ *http.Request) {
	c.mu.Lock()
	last := webhookLast{
		Count:     c.count,
		Signature: c.signature,
		Body:      string(c.body),
		ValidHMAC: verifyHMAC(c.secret, c.signature, c.body),
	}
	c.mu.Unlock()

	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(last)
}

func signHMAC(secret string, body []byte) string {
	mac := hmac.New(sha256.New, []byte(secret))
	_, _ = mac.Write(body)
	return "sha256=" + hex.EncodeToString(mac.Sum(nil))
}

func verifyHMAC(secret, header string, body []byte) bool {
	if secret == "" || header == "" {
		return false
	}
	expected := signHMAC(secret, body)
	return hmac.Equal([]byte(expected), []byte(header))
}
