package api

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math/rand"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/auth"
	"github.com/yobrosoft/sift/backend/internal/store"
	"github.com/yobrosoft/sift/backend/internal/webhook"
)

const (
	diffCooldown      = 5 * time.Minute
	diffTraceCount    = 240
	diffStepsPerTrace = 36
)

type oracleResponse struct {
	OK                bool   `json:"ok"`
	Error             string `json:"error"`
	Allowed           *bool  `json:"allowed"`
	Denied            *bool  `json:"denied"`
	LastRefreshNs     *int64 `json:"last_refresh_ns"`
	RetryAtNs         *int64 `json:"retry_at_ns"`
	RetryAfterNs      *int64 `json:"retry_after_ns"`
	RetryAfterSeconds *int64 `json:"retry_after_seconds"`
	CooldownSeconds   int    `json:"cooldown_seconds"`
	CooldownActive    bool   `json:"cooldown_active"`
}

type oracleClient struct {
	mu     sync.Mutex
	cmd    *exec.Cmd
	stdin  io.WriteCloser
	stdout *bufio.Reader
}

func TestRefreshDifferentialRandomizedTraces(t *testing.T) {
	oracle := startRequiredOrSkipOracle(t)
	defer oracle.close()

	rng := rand.New(rand.NewSource(42))
	for i := 0; i < diffTraceCount; i++ {
		if err := runRefreshTrace(t, oracle, rng, diffStepsPerTrace); err != nil {
			t.Fatalf("trace %d: %v", i, err)
		}
	}
}

func FuzzRefreshDifferential(f *testing.F) {
	f.Add([]byte{1, 2, 3, 4, 5, 8, 13, 21, 34})
	f.Add([]byte{0, 0, 1, 255, 7, 9, 11, 13, 17, 19})
	f.Fuzz(func(t *testing.T, data []byte) {
		oracle := startRequiredOrSkipOracle(t)
		defer oracle.close()
		rng := rand.New(rand.NewSource(int64(len(data))*1_000_003 + 17))
		steps := 8 + len(data)%24
		if err := runRefreshTraceBytes(t, oracle, rng, data, steps); err != nil {
			t.Fatalf("fuzz trace: %v", err)
		}
	})
}

func startRequiredOrSkipOracle(t *testing.T) *oracleClient {
	t.Helper()
	path := findRefreshOracle()
	if path == "" {
		if os.Getenv("SIFT_REQUIRE_LEAN_ORACLE") == "1" {
			t.Fatal("SIFT_REQUIRE_LEAN_ORACLE=1 but refresh oracle binary was not found; set SIFT_REFRESH_ORACLE or build formal/refresh")
		}
		t.Skip("Lean refresh oracle not built; skipping differential check")
	}
	client, err := startOracle(path)
	if err != nil {
		t.Fatalf("start oracle: %v", err)
	}
	return client
}

func findRefreshOracle() string {
	if p := strings.TrimSpace(os.Getenv("SIFT_REFRESH_ORACLE")); p != "" {
		if fileExists(p) {
			return p
		}
	}
	wd, err := os.Getwd()
	if err != nil {
		return ""
	}
	for dir := wd; ; dir = filepath.Dir(dir) {
		candidate := filepath.Join(dir, "formal", "refresh", ".lake", "build", "bin", "refresh-oracle")
		if fileExists(candidate) {
			return candidate
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return ""
		}
	}
}

func fileExists(path string) bool {
	st, err := os.Stat(path)
	return err == nil && !st.IsDir()
}

func startOracle(path string) (*oracleClient, error) {
	cmd := exec.Command(path)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	return &oracleClient{cmd: cmd, stdin: stdin, stdout: bufio.NewReader(stdout)}, nil
}

func (c *oracleClient) close() {
	if c == nil {
		return
	}
	_ = c.stdin.Close()
	_ = c.cmd.Wait()
}

func (c *oracleClient) call(req map[string]any) (oracleResponse, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	raw, err := json.Marshal(req)
	if err != nil {
		return oracleResponse{}, err
	}
	if _, err := c.stdin.Write(append(raw, '\n')); err != nil {
		return oracleResponse{}, err
	}
	line, err := c.stdout.ReadBytes('\n')
	if err != nil {
		return oracleResponse{}, err
	}
	var resp oracleResponse
	if err := json.Unmarshal(bytes.TrimSpace(line), &resp); err != nil {
		return oracleResponse{}, fmt.Errorf("decode oracle response %q: %w", line, err)
	}
	if !resp.OK {
		return resp, fmt.Errorf("oracle error: %s", resp.Error)
	}
	return resp, nil
}

type diffHarness struct {
	mem      *store.Memory
	clock    *fakeClock
	hook     *webhookCapture
	hookSrv  *httptest.Server
	servers  map[string]*httptest.Server
	oracle   *oracleClient
	users    []string
	cooldown time.Duration
}

func newDiffHarness(t *testing.T, oracle *oracleClient) *diffHarness {
	t.Helper()
	clock := &fakeClock{t: time.Date(2026, 12, 26, 2, 0, 0, 0, time.UTC)}
	mem := store.NewMemory()
	capture := &webhookCapture{}
	hookSrv := httptest.NewServer(capture.handler())
	t.Cleanup(hookSrv.Close)

	users := []string{"joel", "ada", "grace"}
	servers := make(map[string]*httptest.Server, len(users))
	for _, user := range users {
		apiServer := NewServer(Options{
			Store: mem,
			Auth: auth.Middleware{
				APIKey: testAPIKey,
				UserID: user,
			},
			Webhook:         webhook.Client{URL: hookSrv.URL, Secret: "webhook-secret", HTTPClient: hookSrv.Client()},
			Logger:          slog.New(slog.NewTextHandler(io.Discard, nil)),
			Clock:           clock,
			RefreshCooldown: diffCooldown,
		})
		srv := httptest.NewServer(apiServer)
		t.Cleanup(srv.Close)
		servers[user] = srv
	}

	return &diffHarness{
		mem:      mem,
		clock:    clock,
		hook:     capture,
		hookSrv:  hookSrv,
		servers:  servers,
		oracle:   oracle,
		users:    users,
		cooldown: diffCooldown,
	}
}

func runRefreshTrace(t *testing.T, oracle *oracleClient, rng *rand.Rand, steps int) error {
	t.Helper()
	return runRefreshTraceBytes(t, oracle, rng, nil, steps)
}

func runRefreshTraceBytes(t *testing.T, oracle *oracleClient, rng *rand.Rand, data []byte, steps int) error {
	t.Helper()
	h := newDiffHarness(t, oracle)
	if _, err := oracle.call(map[string]any{"op": "reset"}); err != nil {
		return err
	}
	claimed := map[string][]time.Time{}
	byteIdx := 0
	nextByte := func() byte {
		if len(data) == 0 {
			return byte(rng.Intn(256))
		}
		b := data[byteIdx%len(data)]
		byteIdx++
		return b
	}

	for step := 0; step < steps; step++ {
		user := h.users[int(nextByte())%len(h.users)]
		op := int(nextByte()) % 9
		now := h.clock.Now().UTC().Truncate(time.Second)

		switch op {
		case 0: // monotonic clock advance, including zero and cooldown edges
			delta := time.Duration(int(nextByte())%int(diffCooldown.Seconds()+3)) * time.Second
			h.clock.Advance(delta)
		case 1: // edge: land exactly on last+cooldown-1s / last+cooldown / last+1ns via whole seconds
			inst, err := h.mem.GetInstructions(context.Background(), user)
			if err != nil {
				return err
			}
			if inst.LastRefreshRequestedAt != nil {
				choice := int(nextByte()) % 3
				target := inst.LastRefreshRequestedAt.Add(diffCooldown)
				switch choice {
				case 0:
					target = target.Add(-time.Second)
				case 2:
					target = target.Add(time.Second)
				}
				h.setClock(target)
			} else {
				h.clock.Advance(time.Second)
			}
		case 2: // store TryStartRefresh / BeginRefresh
			if err := h.compareBeginRefresh(user, now); err != nil {
				return fmt.Errorf("step %d begin %s: %w", step, user, err)
			}
			claimed[user] = append(claimed[user], now)
		case 3: // store AbortRefresh with matching or stale token
			token := now
			if hist := claimed[user]; len(hist) > 0 {
				token = hist[int(nextByte())%len(hist)]
			}
			if int(nextByte())%4 == 0 {
				token = token.Add(-time.Second)
			}
			if err := h.compareAbort(user, token, now); err != nil {
				return fmt.Errorf("step %d abort %s: %w", step, user, err)
			}
		case 4: // POST /v1/refresh success path
			if err := h.compareHTTPRefresh(user, now, false); err != nil {
				return fmt.Errorf("step %d post refresh %s: %w", step, user, err)
			}
			claimed[user] = append(claimed[user], now)
		case 5: // POST /v1/refresh webhook failure rollback
			if err := h.compareHTTPRefresh(user, now, true); err != nil {
				return fmt.Errorf("step %d failed refresh %s: %w", step, user, err)
			}
			claimed[user] = append(claimed[user], now)
		case 6: // PUT /v1/instructions with refresh trigger
			if err := h.comparePUTRefresh(user, now, int(nextByte())%5 == 0); err != nil {
				return fmt.Errorf("step %d put refresh %s: %w", step, user, err)
			}
			claimed[user] = append(claimed[user], now)
		case 7: // non-monotonic clock rewind
			back := time.Duration(int(nextByte())%5) * time.Second
			h.setClock(h.clock.Now().Add(-back))
		default: // snapshot / GET metadata
			if err := h.compareSnapshotAll(now); err != nil {
				return fmt.Errorf("step %d snapshot: %w", step, err)
			}
		}

		if err := h.compareSnapshotAll(h.clock.Now().UTC()); err != nil {
			return fmt.Errorf("step %d post-op snapshot: %w", step, err)
		}
	}
	return nil
}

func (h *diffHarness) setClock(ts time.Time) {
	h.clock.mu.Lock()
	h.clock.t = ts.UTC()
	h.clock.mu.Unlock()
}

func (h *diffHarness) compareBeginRefresh(user string, now time.Time) error {
	err := h.mem.BeginRefresh(context.Background(), user, now, h.cooldown)
	resp, oerr := h.oracle.call(map[string]any{
		"op":          "try_start",
		"user_id":     user,
		"now_ns":      now.UnixNano(),
		"cooldown_ns": h.cooldown.Nanoseconds(),
	})
	if oerr != nil {
		return oerr
	}
	allowed := err == nil
	if resp.Allowed == nil || *resp.Allowed != allowed {
		return fmt.Errorf("allow mismatch go=%v oracle=%v err=%v", allowed, resp.Allowed, err)
	}
	if !allowed {
		var cd *store.CooldownError
		if !errors.As(err, &cd) {
			return fmt.Errorf("expected cooldown error, got %v", err)
		}
		if resp.RetryAfterNs == nil || *resp.RetryAfterNs != cd.RetryAfter.Nanoseconds() {
			return fmt.Errorf("retry_after_ns go=%d oracle=%v", cd.RetryAfter.Nanoseconds(), resp.RetryAfterNs)
		}
		wantSec := int(cd.RetryAfter.Seconds())
		if cd.RetryAfter > 0 && wantSec < 1 {
			wantSec = 1
		}
		if resp.RetryAfterSeconds == nil || int(*resp.RetryAfterSeconds) != wantSec {
			return fmt.Errorf("retry_after_seconds go=%d oracle=%v", wantSec, resp.RetryAfterSeconds)
		}
	}
	return h.compareUserState(user, h.clock.Now().UTC())
}

func (h *diffHarness) compareAbort(user string, claimedAt, now time.Time) error {
	if err := h.mem.AbortRefresh(context.Background(), user, claimedAt); err != nil {
		return err
	}
	if _, err := h.oracle.call(map[string]any{
		"op":            "abort",
		"user_id":       user,
		"claimed_at_ns": claimedAt.UnixNano(),
	}); err != nil {
		return err
	}
	return h.compareUserState(user, now)
}

func (h *diffHarness) compareHTTPRefresh(user string, now time.Time, webhookFail bool) error {
	if webhookFail {
		h.hook.mu.Lock()
		h.hook.status = http.StatusInternalServerError
		h.hook.mu.Unlock()
	} else {
		h.hook.mu.Lock()
		h.hook.status = http.StatusAccepted
		h.hook.mu.Unlock()
	}

	before, err := h.oracle.call(map[string]any{
		"op":          "snapshot",
		"user_id":     user,
		"now_ns":      now.UnixNano(),
		"cooldown_ns": h.cooldown.Nanoseconds(),
	})
	if err != nil {
		return err
	}

	resp, err := h.doJSON(user, http.MethodPost, "/v1/refresh", map[string]any{})
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)

	wouldAllow := before.LastRefreshNs == nil || now.UnixNano()-*before.LastRefreshNs >= h.cooldown.Nanoseconds()
	oracleResp, err := h.oracle.call(map[string]any{
		"op":          "try_start",
		"user_id":     user,
		"now_ns":      now.UnixNano(),
		"cooldown_ns": h.cooldown.Nanoseconds(),
	})
	if err != nil {
		return err
	}
	if oracleResp.Allowed == nil || *oracleResp.Allowed != wouldAllow {
		return fmt.Errorf("oracle allow %v want %v", oracleResp.Allowed, wouldAllow)
	}

	switch {
	case !wouldAllow:
		if resp.StatusCode != http.StatusTooManyRequests {
			return fmt.Errorf("cooldown status=%d body=%s", resp.StatusCode, body)
		}
		var payload map[string]any
		if err := json.Unmarshal(body, &payload); err != nil {
			return err
		}
		if err := h.compareCooldownPayload(payload, oracleResp, now); err != nil {
			return err
		}
	case webhookFail:
		if resp.StatusCode != http.StatusBadGateway {
			return fmt.Errorf("webhook fail status=%d body=%s", resp.StatusCode, body)
		}
		if _, err := h.oracle.call(map[string]any{
			"op":            "abort",
			"user_id":       user,
			"claimed_at_ns": now.UnixNano(),
		}); err != nil {
			return err
		}
	default:
		if resp.StatusCode != http.StatusAccepted {
			return fmt.Errorf("refresh status=%d body=%s", resp.StatusCode, body)
		}
		var payload map[string]any
		if err := json.Unmarshal(body, &payload); err != nil {
			return err
		}
		if err := h.compareAcceptedPayload(user, payload, now); err != nil {
			return err
		}
	}
	return h.compareUserState(user, h.clock.Now().UTC())
}

func (h *diffHarness) comparePUTRefresh(user string, now time.Time, webhookFail bool) error {
	if webhookFail {
		h.hook.mu.Lock()
		h.hook.status = http.StatusInternalServerError
		h.hook.mu.Unlock()
	} else {
		h.hook.mu.Lock()
		h.hook.status = http.StatusAccepted
		h.hook.mu.Unlock()
	}

	before, err := h.oracle.call(map[string]any{
		"op":          "snapshot",
		"user_id":     user,
		"now_ns":      now.UnixNano(),
		"cooldown_ns": h.cooldown.Nanoseconds(),
	})
	if err != nil {
		return err
	}
	wouldAllow := before.LastRefreshNs == nil || now.UnixNano()-*before.LastRefreshNs >= h.cooldown.Nanoseconds()

	resp, err := h.doJSON(user, http.MethodPut, "/v1/instructions", map[string]any{
		"instructions":    "differential refresh trigger",
		"trigger_refresh": true,
	})
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		return fmt.Errorf("put status=%d body=%s", resp.StatusCode, body)
	}
	var payload struct {
		RetryAt         *string `json:"retry_at"`
		CooldownSeconds int     `json:"cooldown_seconds"`
		Refresh         *struct {
			Status            string  `json:"status"`
			RetryAt           *string `json:"retry_at"`
			CooldownSeconds   int     `json:"cooldown_seconds"`
			RetryAfterSeconds int     `json:"retry_after_seconds"`
		} `json:"refresh"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&payload); err != nil {
		return err
	}

	oracleResp, err := h.oracle.call(map[string]any{
		"op":          "try_start",
		"user_id":     user,
		"now_ns":      now.UnixNano(),
		"cooldown_ns": h.cooldown.Nanoseconds(),
	})
	if err != nil {
		return err
	}
	if payload.Refresh == nil {
		return fmt.Errorf("missing refresh object")
	}
	if payload.CooldownSeconds != oracleResp.CooldownSeconds {
		return fmt.Errorf("put cooldown_seconds go=%d oracle=%d", payload.CooldownSeconds, oracleResp.CooldownSeconds)
	}

	switch {
	case !wouldAllow:
		if payload.Refresh.Status != "cooldown" {
			return fmt.Errorf("put refresh status=%s want cooldown", payload.Refresh.Status)
		}
		if oracleResp.RetryAfterSeconds == nil || payload.Refresh.RetryAfterSeconds != int(*oracleResp.RetryAfterSeconds) {
			return fmt.Errorf("put retry_after_seconds go=%d oracle=%v", payload.Refresh.RetryAfterSeconds, oracleResp.RetryAfterSeconds)
		}
		if err := compareRetryAtPtr(payload.Refresh.RetryAt, oracleResp.RetryAtNs); err != nil {
			return fmt.Errorf("put refresh retry_at: %w", err)
		}
	case webhookFail:
		if payload.Refresh.Status != "failed" {
			return fmt.Errorf("put refresh status=%s want failed", payload.Refresh.Status)
		}
		if _, err := h.oracle.call(map[string]any{
			"op":            "abort",
			"user_id":       user,
			"claimed_at_ns": now.UnixNano(),
		}); err != nil {
			return err
		}
	default:
		if payload.Refresh.Status != "requested" {
			return fmt.Errorf("put refresh status=%s want requested", payload.Refresh.Status)
		}
	}
	return h.compareUserState(user, h.clock.Now().UTC())
}

func (h *diffHarness) compareAcceptedPayload(user string, payload map[string]any, now time.Time) error {
	snap, err := h.oracle.call(map[string]any{
		"op":          "snapshot",
		"user_id":     user,
		"now_ns":      now.UnixNano(),
		"cooldown_ns": h.cooldown.Nanoseconds(),
	})
	if err != nil {
		return err
	}
	if got, _ := payload["cooldown_seconds"].(float64); int(got) != snap.CooldownSeconds {
		return fmt.Errorf("202 cooldown_seconds go=%v oracle=%d", payload["cooldown_seconds"], snap.CooldownSeconds)
	}
	return compareRetryAtAny(payload["retry_at"], snap.RetryAtNs)
}

func (h *diffHarness) compareCooldownPayload(payload map[string]any, denied oracleResponse, now time.Time) error {
	if denied.RetryAfterSeconds == nil {
		return fmt.Errorf("oracle missing retry_after_seconds")
	}
	if got, _ := payload["retry_after_seconds"].(float64); int(got) != int(*denied.RetryAfterSeconds) {
		return fmt.Errorf("429 retry_after_seconds go=%v oracle=%d", payload["retry_after_seconds"], *denied.RetryAfterSeconds)
	}
	if got, _ := payload["cooldown_seconds"].(float64); int(got) != denied.CooldownSeconds {
		return fmt.Errorf("429 cooldown_seconds go=%v oracle=%d", payload["cooldown_seconds"], denied.CooldownSeconds)
	}
	// 429 retry_at is last+cooldown, which equals now+retry_after.
	return compareRetryAtAny(payload["retry_at"], denied.RetryAtNs)
}

func (h *diffHarness) compareSnapshotAll(now time.Time) error {
	for _, user := range h.users {
		if err := h.compareUserState(user, now); err != nil {
			return err
		}
	}
	return nil
}

func (h *diffHarness) compareUserState(user string, now time.Time) error {
	inst, err := h.mem.GetInstructions(context.Background(), user)
	if err != nil {
		return err
	}
	snap, err := h.oracle.call(map[string]any{
		"op":          "snapshot",
		"user_id":     user,
		"now_ns":      now.UnixNano(),
		"cooldown_ns": h.cooldown.Nanoseconds(),
	})
	if err != nil {
		return err
	}

	var goLast *int64
	if inst.LastRefreshRequestedAt != nil && !inst.LastRefreshRequestedAt.IsZero() {
		ns := inst.LastRefreshRequestedAt.UTC().UnixNano()
		goLast = &ns
	}
	if !equalInt64Ptr(goLast, snap.LastRefreshNs) {
		return fmt.Errorf("user %s last_refresh go=%v oracle=%v", user, ptrVal(goLast), ptrVal(snap.LastRefreshNs))
	}

	wantRetryAt := apiRetryAt(inst.LastRefreshRequestedAt, now, h.cooldown)
	if err := compareRetryAtPtr(wantRetryAt, snap.RetryAtNs); err != nil {
		return fmt.Errorf("user %s retry_at: %w", user, err)
	}
	if snap.CooldownSeconds != cooldownSecondsGo(h.cooldown) {
		return fmt.Errorf("user %s cooldown_seconds oracle=%d want=%d", user, snap.CooldownSeconds, cooldownSecondsGo(h.cooldown))
	}

	got := h.doGETInstructions(user)
	if got.CooldownSeconds != snap.CooldownSeconds {
		return fmt.Errorf("GET cooldown_seconds go=%d oracle=%d", got.CooldownSeconds, snap.CooldownSeconds)
	}
	if err := compareRetryAtPtr(got.RetryAt, snap.RetryAtNs); err != nil {
		return fmt.Errorf("GET retry_at user %s: %w", user, err)
	}
	return nil
}

func (h *diffHarness) doGETInstructions(user string) struct {
	RetryAt         *string `json:"retry_at"`
	CooldownSeconds int     `json:"cooldown_seconds"`
} {
	resp, err := h.doJSON(user, http.MethodGet, "/v1/instructions", nil)
	if err != nil {
		panic(err)
	}
	defer resp.Body.Close()
	var body struct {
		RetryAt         *string `json:"retry_at"`
		CooldownSeconds int     `json:"cooldown_seconds"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		panic(err)
	}
	return body
}

func (h *diffHarness) doJSON(user, method, path string, body any) (*http.Response, error) {
	var reader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		reader = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(method, h.servers[user].URL+path, reader)
	if err != nil {
		return nil, err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	req.Header.Set("Authorization", "Bearer "+testAPIKey)
	return http.DefaultClient.Do(req)
}

func apiRetryAt(last *time.Time, now time.Time, cooldown time.Duration) *string {
	if last == nil || last.IsZero() {
		return nil
	}
	until := last.UTC().Add(cooldown)
	if !now.Before(until) {
		return nil
	}
	formatted := until.Format(time.RFC3339)
	return &formatted
}

func cooldownSecondsGo(cooldown time.Duration) int {
	sec := int(cooldown.Seconds())
	if sec < 1 {
		return 1
	}
	return sec
}

func compareRetryAtPtr(got *string, oracleNs *int64) error {
	if oracleNs == nil {
		if got != nil {
			return fmt.Errorf("retry_at go=%v oracle=null", *got)
		}
		return nil
	}
	want := time.Unix(0, *oracleNs).UTC().Format(time.RFC3339)
	if got == nil || *got != want {
		return fmt.Errorf("retry_at go=%v oracle=%s", got, want)
	}
	return nil
}

func compareRetryAtAny(got any, oracleNs *int64) error {
	if oracleNs == nil {
		if got != nil {
			return fmt.Errorf("retry_at go=%v oracle=null", got)
		}
		return nil
	}
	want := time.Unix(0, *oracleNs).UTC().Format(time.RFC3339)
	s, _ := got.(string)
	if s != want {
		return fmt.Errorf("retry_at go=%v oracle=%s", got, want)
	}
	return nil
}

func equalInt64Ptr(a, b *int64) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return *a == *b
}

func ptrVal(v *int64) any {
	if v == nil {
		return nil
	}
	return *v
}
