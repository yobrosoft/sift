package main

import (
	"flag"
	"fmt"
	"io"
	"os"
	"strings"
	"time"
)

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("sift-probe", flag.ContinueOnError)
	fs.SetOutput(stderr)

	baseURL := fs.String("base-url", getenv("SIFT_BASE_URL", "http://127.0.0.1:8080"), "Sift API base URL")
	apiKey := fs.String("api-key", "", "Bearer API key (prefer SIFT_API_KEY; --read-only also accepts SIFT_PROBE_API_KEY)")
	userID := fs.String("user-id", firstNonEmpty(os.Getenv("SIFT_PROBE_USER_ID"), os.Getenv("SIFT_USER_ID"), "sift-probe"), "Probe user scope label; pair with a dedicated SIFT_USER_ID on the server")
	timeout := fs.Duration("timeout", 10*time.Second, "Per-request timeout")
	testRefresh := fs.Bool("test-refresh", false, "Exercise POST /v1/refresh against a local mock webhook")
	webhookSecret := fs.String("webhook-secret", os.Getenv("SIFT_REFRESH_WEBHOOK_SECRET"), "HMAC secret used to verify X-Sift-Signature")
	webhookCapture := fs.String("webhook-capture-url", os.Getenv("SIFT_PROBE_WEBHOOK_CAPTURE_URL"), "Base URL of the local mock webhook receiver")
	webhookServer := fs.Bool("webhook-server", false, "Run the local mock webhook receiver and exit only on error")
	listen := fs.String("listen", getenv("SIFT_PROBE_WEBHOOK_LISTEN", "127.0.0.1:18081"), "Listen address for --webhook-server")
	allowWrites := fs.Bool("allow-writes", false, "Allow mutating checks against non-loopback base URLs")
	readOnly := fs.Bool("read-only", false, "Run only read-only checks (health, ready, auth, invalid cursor)")

	if err := fs.Parse(args); err != nil {
		return 2
	}

	if *webhookServer {
		if strings.TrimSpace(*webhookSecret) == "" {
			fmt.Fprintln(stderr, "webhook server requires --webhook-secret or SIFT_REFRESH_WEBHOOK_SECRET")
			return 2
		}
		if err := serveWebhookMock(*listen, *webhookSecret, stdout); err != nil {
			fmt.Fprintf(stderr, "webhook server: %v\n", err)
			return 1
		}
		return 0
	}

	cfg := probeConfig{
		BaseURL:           strings.TrimRight(strings.TrimSpace(*baseURL), "/"),
		APIKey:            resolveAPIKey(*apiKey, *readOnly),
		UserID:            strings.TrimSpace(*userID),
		Timeout:           *timeout,
		TestRefresh:       *testRefresh,
		WebhookSecret:     strings.TrimSpace(*webhookSecret),
		WebhookCaptureURL: strings.TrimRight(strings.TrimSpace(*webhookCapture), "/"),
		AllowWrites:       *allowWrites,
		ReadOnly:          *readOnly,
	}
	if cfg.BaseURL == "" {
		fmt.Fprintln(stderr, "SIFT_BASE_URL or --base-url is required")
		return 2
	}
	if cfg.APIKey == "" {
		if cfg.ReadOnly {
			fmt.Fprintln(stderr, "SIFT_PROBE_API_KEY, SIFT_API_KEY, or --api-key is required")
		} else {
			fmt.Fprintln(stderr, "SIFT_API_KEY or --api-key is required")
		}
		return 2
	}
	if cfg.UserID == "" {
		fmt.Fprintln(stderr, "--user-id must be non-empty")
		return 2
	}
	if strings.Contains(cfg.UserID, "/") {
		fmt.Fprintln(stderr, "--user-id must not contain '/'")
		return 2
	}
	if cfg.TestRefresh && !cfg.ReadOnly {
		if cfg.WebhookSecret == "" {
			fmt.Fprintln(stderr, "--test-refresh requires --webhook-secret or SIFT_REFRESH_WEBHOOK_SECRET")
			return 2
		}
		if cfg.WebhookCaptureURL == "" {
			fmt.Fprintln(stderr, "--test-refresh requires --webhook-capture-url or SIFT_PROBE_WEBHOOK_CAPTURE_URL")
			return 2
		}
	}

	return runProbe(cfg, stdout)
}

func resolveAPIKey(flagValue string, readOnly bool) string {
	if v := strings.TrimSpace(flagValue); v != "" {
		return v
	}
	if readOnly {
		return firstNonEmpty(os.Getenv("SIFT_PROBE_API_KEY"), os.Getenv("SIFT_API_KEY"))
	}
	return strings.TrimSpace(os.Getenv("SIFT_API_KEY"))
}

func getenv(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if strings.TrimSpace(v) != "" {
			return strings.TrimSpace(v)
		}
	}
	return ""
}
