package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"
)

type probeConfig struct {
	BaseURL           string
	APIKey            string
	UserID            string
	Timeout           time.Duration
	TestRefresh       bool
	WebhookSecret     string
	WebhookCaptureURL string
	AllowWrites       bool
	ReadOnly          bool
	HTTPClient        *http.Client
}

type checkResult struct {
	Name     string
	Endpoint string
	Status   int
	Latency  time.Duration
	Err      string
}

type probeClient struct {
	cfg    probeConfig
	client *http.Client
	runID  string
}

type httpResult struct {
	Status  int
	Header  http.Header
	Body    []byte
	Latency time.Duration
}

func runProbe(cfg probeConfig, stdout io.Writer) int {
	client := cfg.HTTPClient
	if client == nil {
		client = &http.Client{Timeout: cfg.Timeout}
	}
	p := &probeClient{
		cfg:    cfg,
		client: client,
		runID:  fmt.Sprintf("%d", time.Now().UTC().UnixNano()),
	}

	fmt.Fprintf(stdout, "sift-probe  base=%s  user_id=%s\n", cfg.BaseURL, cfg.UserID)

	results := []checkResult{
		p.checkHealth(),
		p.checkReady(),
		p.checkAuthMissing(),
		p.checkAuthWrong(),
		p.checkInvalidCursor(),
	}
	if !cfg.ReadOnly {
		if !p.writesPermitted() {
			results = append(results, checkResult{
				Name:     "write guard",
				Endpoint: "mutating checks",
				Err:      "non-loopback target requires --allow-writes",
			})
		} else {
			results = append(results,
				p.checkCanonicalDedupe(),
				p.checkFeedPagination(),
				p.checkInstructionsRoundTrip(),
				p.checkInstructionsMissingField(),
			)
			if cfg.TestRefresh {
				results = append(results, p.checkRefresh()...)
			} else {
				fmt.Fprintln(stdout, "SKIP  refresh                 POST /v1/refresh                      --   --     (--test-refresh not set)")
			}
		}
	}

	failed := 0
	for _, result := range results {
		printResult(stdout, result)
		if result.Err != "" {
			failed++
		}
	}

	passed := len(results) - failed
	fmt.Fprintf(stdout, "%d passed, %d failed\n", passed, failed)
	if failed > 0 {
		return 1
	}
	return 0
}

func (p *probeClient) writesPermitted() bool {
	return p.cfg.AllowWrites || isLoopbackBaseURL(p.cfg.BaseURL)
}

func isLoopbackBaseURL(raw string) bool {
	u, err := url.Parse(raw)
	if err != nil {
		return false
	}
	host := u.Hostname()
	if strings.EqualFold(host, "localhost") {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func printResult(stdout io.Writer, result checkResult) {
	status := "PASS"
	if result.Err != "" {
		status = "FAIL"
	}
	code := " --"
	if result.Status > 0 {
		code = fmt.Sprintf("%3d", result.Status)
	}
	latency := "    --"
	if result.Latency > 0 {
		latency = fmt.Sprintf("%6.1fms", float64(result.Latency.Microseconds())/1000)
	}
	fmt.Fprintf(stdout, "%s  %-22s  %-36s  %s  %s", status, result.Name, result.Endpoint, code, latency)
	if result.Err != "" {
		fmt.Fprintf(stdout, "  %s", result.Err)
	}
	fmt.Fprintln(stdout)
}

func (p *probeClient) checkHealth() checkResult {
	res, err := p.do(http.MethodGet, "/health", nil, "")
	out := checkResult{Name: "health", Endpoint: "GET /health", Status: res.Status, Latency: res.Latency}
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if res.Status != http.StatusOK {
		out.Err = fmt.Sprintf("want 200, got %d", res.Status)
		return out
	}
	var body map[string]string
	if err := json.Unmarshal(res.Body, &body); err != nil {
		out.Err = "response is not JSON"
		return out
	}
	if body["status"] != "ok" {
		out.Err = fmt.Sprintf("status=%q, want ok", body["status"])
	}
	return out
}

func (p *probeClient) checkReady() checkResult {
	res, err := p.do(http.MethodGet, "/ready", nil, "")
	out := checkResult{Name: "ready", Endpoint: "GET /ready", Status: res.Status, Latency: res.Latency}
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if res.Status != http.StatusOK {
		out.Err = fmt.Sprintf("want 200, got %d", res.Status)
		return out
	}
	var body map[string]string
	if err := json.Unmarshal(res.Body, &body); err != nil {
		out.Err = "response is not JSON"
		return out
	}
	if body["status"] != "ready" {
		out.Err = fmt.Sprintf("status=%q, want ready", body["status"])
	}
	return out
}

func (p *probeClient) checkAuthMissing() checkResult {
	res, err := p.do(http.MethodGet, "/v1/feed", nil, "")
	return p.expectUnauthorized("auth missing token", "GET /v1/feed", res, err)
}

func (p *probeClient) checkAuthWrong() checkResult {
	res, err := p.do(http.MethodGet, "/v1/feed", nil, "wrong-probe-token")
	return p.expectUnauthorized("auth wrong token", "GET /v1/feed", res, err)
}

func (p *probeClient) expectUnauthorized(name, endpoint string, res httpResult, err error) checkResult {
	out := checkResult{Name: name, Endpoint: endpoint, Status: res.Status, Latency: res.Latency}
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if res.Status != http.StatusUnauthorized {
		out.Err = fmt.Sprintf("want 401, got %d", res.Status)
		return out
	}
	if res.Header.Get("WWW-Authenticate") == "" {
		out.Err = "missing WWW-Authenticate header"
	}
	return out
}

func (p *probeClient) checkCanonicalDedupe() checkResult {
	statusID := p.runID
	canonical := "https://x.com/siftprobe/status/" + statusID
	variants := []string{
		"https://twitter.com/siftprobe/status/" + statusID + "?s=20",
		"https://x.com/siftprobe/status/" + statusID + "?s=20&t=sharetoken",
		canonical + "/?utm_source=probe&fbclid=abc",
	}

	posts := make([]map[string]any, 0, len(variants))
	base := time.Now().UTC().Truncate(time.Second)
	for i, raw := range variants {
		posts = append(posts, probePost(raw, fmt.Sprintf("dedupe %d", i), base.Add(time.Duration(i)*time.Second)))
	}

	res, err := p.doJSON(http.MethodPost, "/v1/posts", map[string]any{"posts": posts}, p.cfg.APIKey)
	out := checkResult{Name: "canonical dedupe", Endpoint: "POST /v1/posts", Status: res.Status, Latency: res.Latency}
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if res.Status != http.StatusOK {
		out.Err = fmt.Sprintf("want 200, got %d", res.Status)
		return out
	}

	feed, err := p.do(http.MethodGet, "/v1/feed?limit=100", nil, p.cfg.APIKey)
	out.Latency += feed.Latency
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if feed.Status != http.StatusOK {
		out.Err = fmt.Sprintf("feed want 200, got %d", feed.Status)
		return out
	}
	var listed struct {
		Posts []struct {
			URL string `json:"url"`
		} `json:"posts"`
	}
	if err := json.Unmarshal(feed.Body, &listed); err != nil {
		out.Err = "feed response is not JSON"
		return out
	}
	matches := 0
	for _, post := range listed.Posts {
		if post.URL == canonical {
			matches++
		}
	}
	if matches != 1 {
		out.Err = fmt.Sprintf("canonical url appeared %d times, want 1", matches)
	}
	return out
}

func (p *probeClient) checkFeedPagination() checkResult {
	base := time.Now().UTC().Truncate(time.Second).Add(2 * time.Minute)
	posts := []map[string]any{
		probePost(p.probeURL("page-a"), "page a", base),
		probePost(p.probeURL("page-b"), "page b", base.Add(time.Second)),
		probePost(p.probeURL("page-c"), "page c", base.Add(2*time.Second)),
	}
	upsert, err := p.doJSON(http.MethodPost, "/v1/posts", map[string]any{"posts": posts}, p.cfg.APIKey)
	out := checkResult{Name: "feed pagination", Endpoint: "GET /v1/feed", Status: upsert.Status, Latency: upsert.Latency}
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if upsert.Status != http.StatusOK {
		out.Err = fmt.Sprintf("seed posts want 200, got %d", upsert.Status)
		return out
	}

	seen := 0
	cursor := ""
	for page := 0; page < 1000; page++ {
		path := "/v1/feed?limit=2"
		if cursor != "" {
			path += "&cursor=" + url.QueryEscape(cursor)
		}
		res, err := p.do(http.MethodGet, path, nil, p.cfg.APIKey)
		out.Status = res.Status
		out.Latency += res.Latency
		if err != nil {
			out.Err = err.Error()
			return out
		}
		if res.Status != http.StatusOK {
			out.Err = fmt.Sprintf("want 200, got %d", res.Status)
			return out
		}
		var body struct {
			Posts      []json.RawMessage `json:"posts"`
			NextCursor *string           `json:"next_cursor"`
		}
		if err := json.Unmarshal(res.Body, &body); err != nil {
			out.Err = "feed response is not JSON"
			return out
		}
		if len(body.Posts) > 2 {
			out.Err = fmt.Sprintf("page returned %d posts, want <= 2", len(body.Posts))
			return out
		}
		seen += len(body.Posts)
		if body.NextCursor == nil {
			if seen < 3 {
				out.Err = fmt.Sprintf("walked %d posts, want at least the 3 seeded posts", seen)
			}
			return out
		}
		if *body.NextCursor == "" {
			out.Err = "next_cursor was empty instead of null on last page"
			return out
		}
		cursor = *body.NextCursor
	}
	out.Err = "pagination did not reach next_cursor null"
	return out
}

func (p *probeClient) checkInvalidCursor() checkResult {
	res, err := p.do(http.MethodGet, "/v1/feed?cursor=not-a-cursor", nil, p.cfg.APIKey)
	out := checkResult{Name: "invalid cursor", Endpoint: "GET /v1/feed", Status: res.Status, Latency: res.Latency}
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if res.Status != http.StatusBadRequest {
		out.Err = fmt.Sprintf("want 400, got %d", res.Status)
	}
	return out
}

func (p *probeClient) checkInstructionsRoundTrip() checkResult {
	original, res, err := p.getInstructions()
	out := checkResult{Name: "instructions round-trip", Endpoint: "PUT /v1/instructions", Status: res.Status, Latency: res.Latency}
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if res.Status != http.StatusOK {
		out.Err = fmt.Sprintf("GET want 200, got %d", res.Status)
		return out
	}

	want := "sift-probe " + p.cfg.UserID + " " + p.runID
	put, err := p.doJSON(http.MethodPut, "/v1/instructions", map[string]any{"instructions": want}, p.cfg.APIKey)
	out.Status = put.Status
	out.Latency += put.Latency
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if put.Status != http.StatusOK {
		out.Err = fmt.Sprintf("PUT want 200, got %d", put.Status)
		return out
	}

	got, getRes, err := p.getInstructions()
	out.Latency += getRes.Latency
	if err != nil {
		out.Err = err.Error()
		_ = p.restoreInstructions(original)
		return out
	}
	if getRes.Status != http.StatusOK {
		out.Err = fmt.Sprintf("GET after PUT want 200, got %d", getRes.Status)
		_ = p.restoreInstructions(original)
		return out
	}
	if got != want {
		out.Err = "GET instructions did not match PUT body"
	}

	restore := p.restoreInstructions(original)
	out.Latency += restore.Latency
	if restore.Err != "" && out.Err == "" {
		out.Err = "restore original instructions: " + restore.Err
		out.Status = restore.Status
	}
	return out
}

func (p *probeClient) checkInstructionsMissingField() checkResult {
	res, err := p.doJSON(http.MethodPut, "/v1/instructions", map[string]any{}, p.cfg.APIKey)
	out := checkResult{Name: "instructions missing field", Endpoint: "PUT /v1/instructions", Status: res.Status, Latency: res.Latency}
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if res.Status != http.StatusBadRequest {
		out.Err = fmt.Sprintf("want 400, got %d", res.Status)
	}
	return out
}

func (p *probeClient) checkRefresh() []checkResult {
	before, beforeRes, err := p.lastWebhook()
	accepted := checkResult{Name: "refresh accepted", Endpoint: "POST /v1/refresh", Status: beforeRes.Status, Latency: beforeRes.Latency}
	if err != nil {
		accepted.Err = err.Error()
		return []checkResult{accepted}
	}

	res, err := p.doJSON(http.MethodPost, "/v1/refresh", map[string]any{}, p.cfg.APIKey)
	accepted.Status = res.Status
	accepted.Latency += res.Latency
	if err != nil {
		accepted.Err = err.Error()
		return []checkResult{accepted}
	}
	if res.Status != http.StatusAccepted {
		accepted.Err = fmt.Sprintf("want 202, got %d", res.Status)
		return []checkResult{accepted}
	}

	sig := checkResult{Name: "refresh hmac", Endpoint: "POST /v1/refresh"}
	deadline := time.Now().Add(2 * time.Second)
	for {
		last, sigRes, err := p.lastWebhook()
		sig.Status = sigRes.Status
		sig.Latency += sigRes.Latency
		if err != nil {
			sig.Err = err.Error()
			break
		}
		if last.Count > before.Count {
			if !verifyHMAC(p.cfg.WebhookSecret, last.Signature, []byte(last.Body)) {
				sig.Err = "X-Sift-Signature did not verify as HMAC-SHA256"
			}
			break
		}
		if time.Now().After(deadline) {
			sig.Err = "mock webhook did not receive a signed refresh"
			break
		}
		time.Sleep(50 * time.Millisecond)
	}

	limitedRes, err := p.doJSON(http.MethodPost, "/v1/refresh", map[string]any{}, p.cfg.APIKey)
	limited := checkResult{Name: "refresh cooldown", Endpoint: "POST /v1/refresh", Status: limitedRes.Status, Latency: limitedRes.Latency}
	if err != nil {
		limited.Err = err.Error()
		return []checkResult{accepted, sig, limited}
	}
	if limitedRes.Status != http.StatusTooManyRequests {
		limited.Err = fmt.Sprintf("want 429, got %d", limitedRes.Status)
		return []checkResult{accepted, sig, limited}
	}
	if limitedRes.Header.Get("Retry-After") == "" {
		limited.Err = "missing Retry-After header"
	}
	return []checkResult{accepted, sig, limited}
}

func (p *probeClient) getInstructions() (string, httpResult, error) {
	res, err := p.do(http.MethodGet, "/v1/instructions", nil, p.cfg.APIKey)
	if err != nil {
		return "", res, err
	}
	if res.Status != http.StatusOK {
		return "", res, nil
	}
	var body struct {
		Instructions string `json:"instructions"`
	}
	if err := json.Unmarshal(res.Body, &body); err != nil {
		return "", res, fmt.Errorf("instructions response is not JSON")
	}
	return body.Instructions, res, nil
}

func (p *probeClient) restoreInstructions(original string) checkResult {
	res, err := p.doJSON(http.MethodPut, "/v1/instructions", map[string]any{"instructions": original}, p.cfg.APIKey)
	out := checkResult{Status: res.Status, Latency: res.Latency}
	if err != nil {
		out.Err = err.Error()
		return out
	}
	if res.Status != http.StatusOK {
		out.Err = fmt.Sprintf("want 200, got %d", res.Status)
	}
	return out
}

func (p *probeClient) lastWebhook() (webhookLast, httpResult, error) {
	start := time.Now()
	req, err := http.NewRequest(http.MethodGet, p.cfg.WebhookCaptureURL+"/last", nil)
	if err != nil {
		return webhookLast{}, httpResult{}, err
	}
	resp, err := p.client.Do(req)
	latency := time.Since(start)
	if err != nil {
		return webhookLast{}, httpResult{Latency: latency}, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxWebhookBody))
	result := httpResult{Status: resp.StatusCode, Header: resp.Header, Body: body, Latency: latency}
	if err != nil {
		return webhookLast{}, result, err
	}
	if resp.StatusCode != http.StatusOK {
		return webhookLast{}, result, fmt.Errorf("webhook capture want 200, got %d", resp.StatusCode)
	}
	var last webhookLast
	if err := json.Unmarshal(body, &last); err != nil {
		return webhookLast{}, result, fmt.Errorf("webhook capture response is not JSON")
	}
	return last, result, nil
}

func (p *probeClient) probeURL(suffix string) string {
	return "https://probe.sift.invalid/" + url.PathEscape(p.cfg.UserID) + "/" + p.runID + "/" + suffix
}

func probePost(rawURL, summary string, curatedAt time.Time) map[string]any {
	return map[string]any{
		"platform":      "x",
		"url":           rawURL,
		"author_name":   "Sift Probe",
		"author_handle": "@siftprobe",
		"summary":       summary,
		"published_at":  curatedAt.UTC().Format(time.RFC3339),
		"curated_at":    curatedAt.UTC().Format(time.RFC3339),
	}
}

func (p *probeClient) doJSON(method, path string, body any, apiKey string) (httpResult, error) {
	raw, err := json.Marshal(body)
	if err != nil {
		return httpResult{}, err
	}
	return p.do(method, path, raw, apiKey)
}

func (p *probeClient) do(method, path string, body []byte, apiKey string) (httpResult, error) {
	var reader io.Reader
	if body != nil {
		reader = bytes.NewReader(body)
	}
	req, err := http.NewRequest(method, p.cfg.BaseURL+path, reader)
	if err != nil {
		return httpResult{}, err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if apiKey != "" {
		req.Header.Set("Authorization", "Bearer "+apiKey)
	}

	start := time.Now()
	resp, err := p.client.Do(req)
	latency := time.Since(start)
	if err != nil {
		return httpResult{Latency: latency}, err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return httpResult{Status: resp.StatusCode, Header: resp.Header, Latency: latency}, err
	}
	return httpResult{Status: resp.StatusCode, Header: resp.Header, Body: raw, Latency: latency}, nil
}
