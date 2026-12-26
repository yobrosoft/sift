package webhook

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

const (
	SignatureHeader     = "X-Sift-Signature"
	maxResponseBodyRead = 1 << 20
)

// Payload is POSTed to the curator webhook when a refresh is requested.
type Payload struct {
	UserID      string `json:"user_id"`
	RequestedAt string `json:"requested_at"`
	Trigger     string `json:"trigger"`
}

type Client struct {
	URL        string
	Secret     string
	HTTPClient *http.Client
	Now        func() time.Time
}

func (c Client) Configured() bool {
	return c.URL != "" && c.Secret != ""
}

func ValidateURL(raw string) error {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil
	}
	u, err := url.Parse(raw)
	if err != nil {
		return fmt.Errorf("invalid webhook url: %w", err)
	}
	if u.Scheme != "http" && u.Scheme != "https" {
		return fmt.Errorf("webhook url must be an absolute http or https URL")
	}
	if u.Host == "" {
		return fmt.Errorf("webhook url must be an absolute http or https URL")
	}
	return nil
}

func (c Client) now() time.Time {
	if c.Now != nil {
		return c.Now()
	}
	return time.Now()
}

// Sign returns a Stripe-style X-Sift-Signature header for body at the current time.
func Sign(secret string, body []byte) string {
	return SignAt(secret, body, time.Now())
}

// SignAt returns a Stripe-style X-Sift-Signature header for body at now.
// The header is t=<unix_seconds>,v1=<hex>, where hex is lowercase HMAC-SHA256
// of "<unix_seconds>." concatenated with the exact raw body bytes.
func SignAt(secret string, body []byte, now time.Time) string {
	unixSeconds := now.Unix()
	return "t=" + strconv.FormatInt(unixSeconds, 10) + ",v1=" + hex.EncodeToString(signatureMAC(secret, unixSeconds, body))
}

func signatureMAC(secret string, unixSeconds int64, body []byte) []byte {
	mac := hmac.New(sha256.New, []byte(secret))
	_, _ = mac.Write([]byte(fmt.Sprintf("%d.", unixSeconds)))
	_, _ = mac.Write(body)
	return mac.Sum(nil)
}

// Verify reports whether header is a valid Stripe-style signature of body.
func Verify(secret, header string, body []byte) bool {
	unixSeconds, digest, ok := parseSignatureHeader(header)
	if !ok {
		return false
	}
	got, err := hex.DecodeString(digest)
	if err != nil {
		return false
	}
	return hmac.Equal(signatureMAC(secret, unixSeconds, body), got)
}

func parseSignatureHeader(header string) (unixSeconds int64, digest string, ok bool) {
	parts := strings.Split(header, ",")
	if len(parts) != 2 {
		return 0, "", false
	}
	tsPart, v1Part := parts[0], parts[1]
	if !strings.HasPrefix(tsPart, "t=") || !strings.HasPrefix(v1Part, "v1=") {
		return 0, "", false
	}
	ts := strings.TrimPrefix(tsPart, "t=")
	digest = strings.TrimPrefix(v1Part, "v1=")
	if ts == "" || digest == "" {
		return 0, "", false
	}
	unixSeconds, err := strconv.ParseInt(ts, 10, 64)
	if err != nil || strconv.FormatInt(unixSeconds, 10) != ts {
		return 0, "", false
	}
	if len(digest) != hex.EncodedLen(sha256.Size) {
		return 0, "", false
	}
	if _, err := hex.DecodeString(digest); err != nil {
		return 0, "", false
	}
	return unixSeconds, digest, true
}

func defaultHTTPClient() *http.Client {
	return &http.Client{
		Timeout: 10 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
}

func (c Client) NotifyRefresh(ctx context.Context, payload Payload) error {
	if !c.Configured() {
		return fmt.Errorf("refresh webhook is not configured")
	}
	if err := ValidateURL(c.URL); err != nil {
		return err
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return fmt.Errorf("marshal webhook payload: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.URL, bytes.NewReader(body))
	if err != nil {
		return fmt.Errorf("create webhook request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set(SignatureHeader, SignAt(c.Secret, body, c.now()))

	client := c.HTTPClient
	if client == nil {
		client = defaultHTTPClient()
	}
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("send webhook: %w", err)
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, maxResponseBodyRead))
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("webhook returned status %d", resp.StatusCode)
	}
	return nil
}
