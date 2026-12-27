package api

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math/rand"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/auth"
)

const (
	authDiffTraceCount    = 60
	authDiffStepsPerTrace = 18
)

type authOracleResponse struct {
	OK          bool    `json:"ok"`
	Error       string  `json:"error"`
	Issued      *bool   `json:"issued"`
	Allowed     *bool   `json:"allowed"`
	Found       *bool   `json:"found"`
	UserID      string  `json:"user_id"`
	FamilyID    string  `json:"family_id"`
	ExpiresAtNs *int64  `json:"expires_at_ns"`
	RevokedAtNs *int64  `json:"revoked_at_ns"`
	ReplacedBy  *string `json:"replaced_by"`
	Revoked     *bool   `json:"revoked"`
	Live        *bool   `json:"live"`
	CanRefresh  *bool   `json:"can_refresh"`
}

type authOracleClient struct {
	mu     sync.Mutex
	cmd    *exec.Cmd
	stdin  io.WriteCloser
	stdout *bufio.Reader
}

type trackedAuthToken struct {
	plain  string
	id     string
	hash   string
	user   string
	family string
	sub    string
}

type authDiffHarness struct {
	t      *testing.T
	env    *appleAuthEnv
	oracle *authOracleClient
	tokens []*trackedAuthToken
	nextID int
	subs   []string
}

func TestAuthDifferentialRandomizedTraces(t *testing.T) {
	oracle := startRequiredOrSkipAuthOracle(t)
	defer oracle.close()

	t.Run("rotated_logout_and_reuse", func(t *testing.T) {
		runAuthEdgeCases(t, oracle)
	})
	t.Run("randomized_traces", func(t *testing.T) {
		rng := rand.New(rand.NewSource(42))
		for i := 0; i < authDiffTraceCount; i++ {
			if err := runAuthTrace(t, oracle, rng, nil, authDiffStepsPerTrace); err != nil {
				t.Fatalf("trace %d: %v", i, err)
			}
		}
	})
}

func FuzzAuthDifferential(f *testing.F) {
	f.Add([]byte{1, 2, 3, 4, 5, 8, 13, 21, 34})
	f.Add([]byte{0, 0, 1, 255, 7, 9, 11, 13, 17, 19})
	f.Fuzz(func(t *testing.T, data []byte) {
		oracle := startRequiredOrSkipAuthOracle(t)
		defer oracle.close()
		rng := rand.New(rand.NewSource(int64(len(data))*1_000_003 + 41))
		steps := 8 + len(data)%16
		if err := runAuthTrace(t, oracle, rng, data, steps); err != nil {
			t.Fatalf("fuzz trace: %v", err)
		}
	})
}

func startRequiredOrSkipAuthOracle(t *testing.T) *authOracleClient {
	t.Helper()
	path := findAuthOracle()
	if path == "" {
		if os.Getenv("SIFT_REQUIRE_LEAN_ORACLE") == "1" {
			t.Fatal("SIFT_REQUIRE_LEAN_ORACLE=1 but auth oracle binary was not found; set SIFT_AUTH_ORACLE or build formal/auth")
		}
		t.Skip("Lean auth oracle not built; skipping differential check")
	}
	client, err := startAuthOracle(path)
	if err != nil {
		t.Fatalf("start auth oracle: %v", err)
	}
	return client
}

func findAuthOracle() string {
	if p := strings.TrimSpace(os.Getenv("SIFT_AUTH_ORACLE")); p != "" {
		if fileExists(p) {
			return p
		}
	}
	wd, err := os.Getwd()
	if err != nil {
		return ""
	}
	for dir := wd; ; dir = filepath.Dir(dir) {
		candidate := filepath.Join(dir, "formal", "auth", ".lake", "build", "bin", "auth-oracle")
		if fileExists(candidate) {
			return candidate
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return ""
		}
	}
}

func startAuthOracle(path string) (*authOracleClient, error) {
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
	return &authOracleClient{cmd: cmd, stdin: stdin, stdout: bufio.NewReader(stdout)}, nil
}

func (c *authOracleClient) close() {
	if c == nil {
		return
	}
	_ = c.stdin.Close()
	_ = c.cmd.Wait()
}

func (c *authOracleClient) call(req map[string]any) (authOracleResponse, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	raw, err := json.Marshal(req)
	if err != nil {
		return authOracleResponse{}, err
	}
	if _, err := c.stdin.Write(append(raw, '\n')); err != nil {
		return authOracleResponse{}, err
	}
	line, err := c.stdout.ReadBytes('\n')
	if err != nil {
		return authOracleResponse{}, err
	}
	var resp authOracleResponse
	if err := json.Unmarshal(bytes.TrimSpace(line), &resp); err != nil {
		return authOracleResponse{}, fmt.Errorf("decode oracle response %q: %w", line, err)
	}
	if !resp.OK {
		return resp, fmt.Errorf("oracle error: %s", resp.Error)
	}
	return resp, nil
}

func newAuthDiffHarness(t *testing.T, oracle *authOracleClient) *authDiffHarness {
	t.Helper()
	env := newAppleAuthEnv(t, true)
	if _, err := oracle.call(map[string]any{"op": "reset"}); err != nil {
		t.Fatal(err)
	}
	return &authDiffHarness{
		t:      t,
		env:    env,
		oracle: oracle,
		subs:   []string{"001234.abcd", "005678.efgh"},
	}
}

func runAuthEdgeCases(t *testing.T, oracle *authOracleClient) {
	t.Helper()
	h := newAuthDiffHarness(t, oracle)
	if err := h.login("001234.abcd"); err != nil {
		t.Fatal(err)
	}
	first := h.tokens[0]
	if err := h.refresh(first); err != nil {
		t.Fatal(err)
	}
	second := h.tokens[len(h.tokens)-1]
	if err := h.logout(first); err != nil {
		t.Fatal(err)
	}
	if err := h.refresh(second); err != nil {
		t.Fatal(err)
	}
	if err := h.login("005678.efgh"); err != nil {
		t.Fatal(err)
	}
	nicole := h.tokens[len(h.tokens)-1]
	if err := h.refresh(nicole); err != nil {
		t.Fatal(err)
	}
	if err := h.compareAll(); err != nil {
		t.Fatal(err)
	}

	h = newAuthDiffHarness(t, oracle)
	if err := h.login("001234.abcd"); err != nil {
		t.Fatal(err)
	}
	live := h.tokens[0]
	if err := h.refresh(live); err != nil {
		t.Fatal(err)
	}
	if err := h.refresh(live); err != nil { // reuse of rotated token
		t.Fatal(err)
	}
	succ := h.tokens[len(h.tokens)-1]
	if err := h.refresh(succ); err != nil {
		t.Fatal(err)
	}
}

func runAuthTrace(t *testing.T, oracle *authOracleClient, rng *rand.Rand, data []byte, steps int) error {
	t.Helper()
	h := newAuthDiffHarness(t, oracle)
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
		op := int(nextByte()) % 10
		switch op {
		case 0:
			sub := h.subs[int(nextByte())%len(h.subs)]
			if err := h.login(sub); err != nil {
				return fmt.Errorf("step %d login: %w", step, err)
			}
		case 1:
			if err := h.refresh(h.pickToken(nextByte, false)); err != nil {
				return fmt.Errorf("step %d refresh: %w", step, err)
			}
		case 2:
			if err := h.refresh(h.pickToken(nextByte, true)); err != nil {
				return fmt.Errorf("step %d reuse/refresh: %w", step, err)
			}
		case 3:
			if err := h.refreshUnknown(); err != nil {
				return fmt.Errorf("step %d unknown refresh: %w", step, err)
			}
		case 4:
			if err := h.logout(h.pickToken(nextByte, false)); err != nil {
				return fmt.Errorf("step %d logout active: %w", step, err)
			}
		case 5:
			if err := h.logout(h.pickToken(nextByte, true)); err != nil {
				return fmt.Errorf("step %d logout rotated: %w", step, err)
			}
		case 6:
			if err := h.logoutUnknown(); err != nil {
				return fmt.Errorf("step %d unknown logout: %w", step, err)
			}
		case 7:
			delta := time.Duration(int(nextByte())%5+1) * time.Hour
			h.env.clock.Advance(delta)
		case 8:
			h.env.clock.Advance(auth.RefreshTokenTTL + time.Second)
		default:
			if err := h.compareAll(); err != nil {
				return fmt.Errorf("step %d snapshot: %w", step, err)
			}
		}
		if err := h.compareAll(); err != nil {
			return fmt.Errorf("step %d post-op snapshot: %w", step, err)
		}
	}
	return nil
}

func (h *authDiffHarness) pickToken(nextByte func() byte, preferRotated bool) *trackedAuthToken {
	if len(h.tokens) == 0 {
		return nil
	}
	if preferRotated {
		var rotated []*trackedAuthToken
		for _, tok := range h.tokens {
			sess, err := h.env.store.GetRefreshSession(context.Background(), tok.hash)
			if err == nil && sess.ReplacedByHash != "" {
				rotated = append(rotated, tok)
			}
		}
		if len(rotated) > 0 {
			return rotated[int(nextByte())%len(rotated)]
		}
	}
	return h.tokens[int(nextByte())%len(h.tokens)]
}

func (h *authDiffHarness) nowNs() int64 {
	return h.env.clock.Now().UTC().UnixNano()
}

func (h *authDiffHarness) ttlNs() int64 {
	return auth.RefreshTokenTTL.Nanoseconds()
}

func (h *authDiffHarness) login(sub string) error {
	resp := h.env.post(h.t, "/v1/auth/apple", map[string]string{"identity_token": h.env.appleToken(h.t, sub)}, "")
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		return fmt.Errorf("login status=%d body=%s", resp.StatusCode, body)
	}
	var body tokenResponse
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		return err
	}
	return h.recordIssued(body, sub)
}

func (h *authDiffHarness) recordIssued(body tokenResponse, sub string) error {
	hash := auth.HashRefreshToken(body.RefreshToken)
	sess, err := h.env.store.GetRefreshSession(context.Background(), hash)
	if err != nil {
		return err
	}
	h.nextID++
	tok := &trackedAuthToken{
		plain:  body.RefreshToken,
		id:     fmt.Sprintf("tok-%d", h.nextID),
		hash:   hash,
		user:   sess.UserID,
		family: sess.FamilyID,
		sub:    sub,
	}
	h.tokens = append(h.tokens, tok)
	oracle, err := h.oracle.call(map[string]any{
		"op":        "issue",
		"user_id":   tok.user,
		"family_id": tok.family,
		"token_id":  tok.id,
		"now_ns":    h.nowNs(),
		"ttl_ns":    h.ttlNs(),
	})
	if err != nil {
		return err
	}
	if oracle.Issued == nil || !*oracle.Issued {
		return fmt.Errorf("oracle issue failed for %s", tok.id)
	}
	return h.compareToken(tok)
}

func (h *authDiffHarness) refresh(tok *trackedAuthToken) error {
	plain := "missing-refresh-token"
	id := "missing"
	if tok != nil {
		plain = tok.plain
		id = tok.id
	}
	h.nextID++
	newID := fmt.Sprintf("tok-%d", h.nextID)

	resp := h.env.post(h.t, "/v1/auth/refresh", map[string]string{"refresh_token": plain}, "")
	bodyBytes, _ := io.ReadAll(resp.Body)

	oracle, err := h.oracle.call(map[string]any{
		"op":           "refresh",
		"token_id":     id,
		"new_token_id": newID,
		"now_ns":       h.nowNs(),
		"ttl_ns":       h.ttlNs(),
	})
	if err != nil {
		return err
	}
	allowed := oracle.Allowed != nil && *oracle.Allowed
	switch {
	case allowed:
		if resp.StatusCode != http.StatusOK {
			return fmt.Errorf("refresh status=%d want 200 body=%s", resp.StatusCode, bodyBytes)
		}
		var body tokenResponse
		if err := json.Unmarshal(bodyBytes, &body); err != nil {
			return err
		}
		hash := auth.HashRefreshToken(body.RefreshToken)
		sess, err := h.env.store.GetRefreshSession(context.Background(), hash)
		if err != nil {
			return err
		}
		if oracle.UserID != "" && oracle.UserID != sess.UserID {
			return fmt.Errorf("refresh user go=%s oracle=%s", sess.UserID, oracle.UserID)
		}
		if oracle.FamilyID != "" && oracle.FamilyID != sess.FamilyID {
			return fmt.Errorf("refresh family go=%s oracle=%s", sess.FamilyID, oracle.FamilyID)
		}
		sub := ""
		user := sess.UserID
		if tok != nil {
			sub = tok.sub
			user = tok.user
		}
		h.tokens = append(h.tokens, &trackedAuthToken{
			plain:  body.RefreshToken,
			id:     newID,
			hash:   hash,
			user:   user,
			family: sess.FamilyID,
			sub:    sub,
		})
	default:
		if resp.StatusCode != http.StatusUnauthorized {
			return fmt.Errorf("refresh status=%d want 401 body=%s", resp.StatusCode, bodyBytes)
		}
	}
	return h.compareAll()
}

func (h *authDiffHarness) refreshUnknown() error {
	return h.refresh(nil)
}

func (h *authDiffHarness) logout(tok *trackedAuthToken) error {
	plain := "missing-refresh-token"
	id := "missing"
	if tok != nil {
		plain = tok.plain
		id = tok.id
	}
	resp := h.env.post(h.t, "/v1/auth/logout", map[string]string{"refresh_token": plain}, "")
	if resp.StatusCode != http.StatusNoContent {
		body, _ := io.ReadAll(resp.Body)
		return fmt.Errorf("logout status=%d body=%s", resp.StatusCode, body)
	}
	if _, err := h.oracle.call(map[string]any{
		"op":       "logout",
		"token_id": id,
		"now_ns":   h.nowNs(),
	}); err != nil {
		return err
	}
	return h.compareAll()
}

func (h *authDiffHarness) logoutUnknown() error {
	return h.logout(nil)
}

func (h *authDiffHarness) compareAll() error {
	for _, tok := range h.tokens {
		if err := h.compareToken(tok); err != nil {
			return err
		}
	}
	return nil
}

func (h *authDiffHarness) compareToken(tok *trackedAuthToken) error {
	now := h.env.clock.Now().UTC()
	sess, err := h.env.store.GetRefreshSession(context.Background(), tok.hash)
	if err != nil {
		return fmt.Errorf("store lookup %s: %w", tok.id, err)
	}
	snap, err := h.oracle.call(map[string]any{
		"op":       "snapshot",
		"token_id": tok.id,
		"now_ns":   now.UnixNano(),
	})
	if err != nil {
		return err
	}
	if snap.Found == nil || !*snap.Found {
		return fmt.Errorf("oracle missing token %s", tok.id)
	}
	if snap.UserID != sess.UserID {
		return fmt.Errorf("token %s user go=%s oracle=%s", tok.id, sess.UserID, snap.UserID)
	}
	if snap.FamilyID != sess.FamilyID {
		return fmt.Errorf("token %s family go=%s oracle=%s", tok.id, sess.FamilyID, snap.FamilyID)
	}
	if snap.ExpiresAtNs == nil || *snap.ExpiresAtNs != sess.ExpiresAt.UTC().UnixNano() {
		return fmt.Errorf("token %s expires go=%d oracle=%v", tok.id, sess.ExpiresAt.UTC().UnixNano(), snap.ExpiresAtNs)
	}
	goRevoked := sess.RevokedAt != nil || sess.ReplacedByHash != ""
	if snap.Revoked == nil || *snap.Revoked != goRevoked {
		return fmt.Errorf("token %s revoked go=%v oracle=%v", tok.id, goRevoked, snap.Revoked)
	}
	goReplaced := sess.ReplacedByHash != ""
	oracleReplaced := snap.ReplacedBy != nil && *snap.ReplacedBy != ""
	if goReplaced != oracleReplaced {
		return fmt.Errorf("token %s replaced go=%v oracle=%v", tok.id, goReplaced, snap.ReplacedBy)
	}
	if goReplaced {
		succ := h.tokenByHash(sess.ReplacedByHash)
		if succ == nil {
			return fmt.Errorf("token %s replaced by unknown hash", tok.id)
		}
		if snap.ReplacedBy == nil || *snap.ReplacedBy != succ.id {
			return fmt.Errorf("token %s replaced_by go=%s oracle=%v", tok.id, succ.id, snap.ReplacedBy)
		}
	}
	goLive := !goRevoked && sess.ExpiresAt.After(now)
	if snap.CanRefresh == nil || *snap.CanRefresh != goLive {
		return fmt.Errorf("token %s can_refresh go=%v oracle=%v", tok.id, goLive, snap.CanRefresh)
	}
	return nil
}

func (h *authDiffHarness) tokenByHash(hash string) *trackedAuthToken {
	for _, tok := range h.tokens {
		if tok.hash == hash {
			return tok
		}
	}
	return nil
}
