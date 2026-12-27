package api

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"math/rand"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/auth"
	"github.com/yobrosoft/sift/backend/internal/model"
	"github.com/yobrosoft/sift/backend/internal/store"
)

const (
	feedDiffTTL           = 24 * time.Hour
	feedDiffTraceCount    = 80
	feedDiffStepsPerTrace = 18
	feedScanBatches       = 10
)

type feedOracleItem struct {
	ID          string `json:"id"`
	CuratedAtNs int64  `json:"curated_at_ns"`
	ExpiresAtNs *int64 `json:"expires_at_ns"`
}

type feedOracleCursor struct {
	CuratedAtNs int64  `json:"curated_at_ns"`
	ID          string `json:"id"`
}

type feedOracleResponse struct {
	OK          bool               `json:"ok"`
	Error       string             `json:"error"`
	ExpiresAtNs *int64             `json:"expires_at_ns"`
	Expired     *bool              `json:"expired"`
	Visible     *bool              `json:"visible"`
	Items       []feedOracleItem   `json:"items"`
	NextCursor  *feedOracleCursor  `json:"next_cursor"`
	Pages       [][]feedOracleItem `json:"pages"`
	Post        *feedOracleItem    `json:"post"`
}

type feedOracleClient struct {
	mu     sync.Mutex
	cmd    *exec.Cmd
	stdin  io.WriteCloser
	stdout *bufio.Reader
}

func TestFeedTTLAndPaginationDifferential(t *testing.T) {
	oracle := startRequiredOrSkipFeedOracle(t)
	defer oracle.close()

	t.Run("legacy_and_boundary", func(t *testing.T) {
		runFeedEdgeCases(t, oracle)
	})
	t.Run("scan_cap_forward_cursor", func(t *testing.T) {
		runFeedScanCapCase(t, oracle)
	})
	t.Run("randomized_traces", func(t *testing.T) {
		rng := rand.New(rand.NewSource(42))
		for i := 0; i < feedDiffTraceCount; i++ {
			if err := runFeedTrace(t, oracle, rng, nil, feedDiffStepsPerTrace); err != nil {
				t.Fatalf("trace %d: %v", i, err)
			}
		}
	})
}

func FuzzFeedTTLAndPaginationAgainstLeanOracle(f *testing.F) {
	f.Add([]byte{1, 2, 3, 4, 5, 8, 13, 21, 34})
	f.Add([]byte{0, 0, 1, 255, 7, 9, 11, 13, 17, 19})
	f.Fuzz(func(t *testing.T, data []byte) {
		oracle := startRequiredOrSkipFeedOracle(t)
		defer oracle.close()
		rng := rand.New(rand.NewSource(int64(len(data))*1_000_003 + 29))
		steps := 6 + len(data)%16
		if err := runFeedTrace(t, oracle, rng, data, steps); err != nil {
			t.Fatalf("fuzz trace: %v", err)
		}
	})
}

func startRequiredOrSkipFeedOracle(t *testing.T) *feedOracleClient {
	t.Helper()
	path := findFeedOracle()
	if path == "" {
		if os.Getenv("SIFT_REQUIRE_LEAN_ORACLE") == "1" {
			t.Fatal("SIFT_REQUIRE_LEAN_ORACLE=1 but feed oracle binary was not found; set SIFT_FEED_ORACLE or build formal/feed")
		}
		t.Skip("Lean feed oracle not built; skipping differential check")
	}
	client, err := startFeedOracle(path)
	if err != nil {
		t.Fatalf("start feed oracle: %v", err)
	}
	return client
}

func findFeedOracle() string {
	if p := strings.TrimSpace(os.Getenv("SIFT_FEED_ORACLE")); p != "" {
		if fileExists(p) {
			return p
		}
	}
	wd, err := os.Getwd()
	if err != nil {
		return ""
	}
	for dir := wd; ; dir = filepath.Dir(dir) {
		candidate := filepath.Join(dir, "formal", "feed", ".lake", "build", "bin", "feed-oracle")
		if fileExists(candidate) {
			return candidate
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return ""
		}
	}
}

func startFeedOracle(path string) (*feedOracleClient, error) {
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
	return &feedOracleClient{cmd: cmd, stdin: stdin, stdout: bufio.NewReader(stdout)}, nil
}

func (c *feedOracleClient) close() {
	if c == nil {
		return
	}
	_ = c.stdin.Close()
	_ = c.cmd.Wait()
}

func (c *feedOracleClient) call(req map[string]any) (feedOracleResponse, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	raw, err := json.Marshal(req)
	if err != nil {
		return feedOracleResponse{}, err
	}
	if _, err := c.stdin.Write(append(raw, '\n')); err != nil {
		return feedOracleResponse{}, err
	}
	line, err := c.stdout.ReadBytes('\n')
	if err != nil {
		return feedOracleResponse{}, err
	}
	var resp feedOracleResponse
	if err := json.Unmarshal(bytes.TrimSpace(line), &resp); err != nil {
		return feedOracleResponse{}, fmt.Errorf("decode feed oracle response %q: %w", line, err)
	}
	if !resp.OK {
		return resp, fmt.Errorf("feed oracle error: %s", resp.Error)
	}
	return resp, nil
}

type feedDiffHarness struct {
	mem     *store.Memory
	clock   *fakeClock
	servers map[string]*httptest.Server
	oracle  *feedOracleClient
	users   []string
	ttl     time.Duration
}

func newFeedDiffHarness(t *testing.T, oracle *feedOracleClient) *feedDiffHarness {
	t.Helper()
	clock := &fakeClock{t: time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)}
	mem := store.NewMemory()
	mem.SetNow(clock.Now)
	users := []string{"joel", "ada", "grace"}
	servers := make(map[string]*httptest.Server, len(users))
	for _, user := range users {
		apiServer := NewServer(Options{
			Store: mem,
			Auth: auth.Middleware{
				APIKey: testAPIKey,
				UserID: user,
			},
			Logger:           slog.New(slog.NewTextHandler(io.Discard, nil)),
			Clock:            clock,
			PostTTL:          feedDiffTTL,
			FeedDefaultLimit: 20,
			FeedMaxLimit:     100,
		})
		srv := httptest.NewServer(apiServer)
		t.Cleanup(srv.Close)
		servers[user] = srv
	}
	return &feedDiffHarness{
		mem:     mem,
		clock:   clock,
		servers: servers,
		oracle:  oracle,
		users:   users,
		ttl:     feedDiffTTL,
	}
}

func runFeedEdgeCases(t *testing.T, oracle *feedOracleClient) {
	t.Helper()
	h := newFeedDiffHarness(t, oracle)
	if _, err := oracle.call(map[string]any{"op": "reset"}); err != nil {
		t.Fatal(err)
	}
	now := h.clock.Now().UTC()
	live := now.Add(time.Hour)
	expired := now
	zero := time.Time{}
	posts := []model.Post{
		{ID: "live", Summary: "live", CuratedAt: now, PublishedAt: now, Tags: []string{}, ExpiresAt: &live},
		{ID: "boundary", Summary: "boundary", CuratedAt: now.Add(-time.Minute), PublishedAt: now, Tags: []string{}, ExpiresAt: &expired},
		{ID: "legacy-nil", Summary: "legacy-nil", CuratedAt: now.Add(-2 * time.Minute), PublishedAt: now, Tags: []string{}},
		{ID: "legacy-zero", Summary: "legacy-zero", CuratedAt: now.Add(-3 * time.Minute), PublishedAt: now, Tags: []string{}, ExpiresAt: &zero},
	}
	if err := h.mem.UpsertPosts(context.Background(), "joel", posts); err != nil {
		t.Fatal(err)
	}
	if err := h.syncOraclePosts("joel", posts); err != nil {
		t.Fatal(err)
	}
	if err := h.compareFeed("joel", 10, nil); err != nil {
		t.Fatal(err)
	}

	if err := h.ingestHTTP("joel", "https://example.com/backdated", "backdated", now.Add(-48*time.Hour)); err != nil {
		t.Fatal(err)
	}
	if err := h.ingestHTTP("joel", "https://example.com/future", "future", now.Add(2*time.Hour)); err != nil {
		t.Fatal(err)
	}
	if err := h.compareFeed("joel", 20, nil); err != nil {
		t.Fatal(err)
	}
}

func runFeedScanCapCase(t *testing.T, oracle *feedOracleClient) {
	t.Helper()
	h := newFeedDiffHarness(t, oracle)
	if _, err := oracle.call(map[string]any{"op": "reset"}); err != nil {
		t.Fatal(err)
	}
	now := h.clock.Now().UTC()
	expired := now
	live := now.Add(time.Hour)
	limit := 2
	batchSize := limit + 1
	expiredCount := (feedScanBatches + 3) * batchSize
	base := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	posts := make([]model.Post, 0, expiredCount+1)
	for i := 0; i < expiredCount; i++ {
		posts = append(posts, model.Post{
			ID:          "expired-" + strconv.Itoa(expiredCount-i),
			Summary:     "expired",
			CuratedAt:   base.Add(time.Duration(expiredCount-i) * time.Second),
			PublishedAt: base,
			Tags:        []string{},
			ExpiresAt:   &expired,
		})
	}
	posts = append(posts, model.Post{
		ID:          "live-tail",
		Summary:     "live-tail",
		CuratedAt:   base,
		PublishedAt: base,
		Tags:        []string{},
		ExpiresAt:   &live,
	})
	if err := h.mem.UpsertPosts(context.Background(), "joel", posts); err != nil {
		t.Fatal(err)
	}
	if err := h.syncOraclePosts("joel", posts); err != nil {
		t.Fatal(err)
	}
	if err := h.comparePaginatedFeed("joel", limit); err != nil {
		t.Fatal(err)
	}
}

func runFeedTrace(t *testing.T, oracle *feedOracleClient, rng *rand.Rand, data []byte, steps int) error {
	t.Helper()
	h := newFeedDiffHarness(t, oracle)
	if _, err := oracle.call(map[string]any{"op": "reset"}); err != nil {
		return err
	}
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
		op := int(nextByte()) % 8
		now := h.clock.Now().UTC()
		switch op {
		case 0:
			h.clock.Advance(time.Duration(int(nextByte())%5) * time.Minute)
		case 1:
			curated := now.Add(-time.Duration(int(nextByte())%90) * time.Minute)
			url := fmt.Sprintf("https://example.com/%s/%d/%d", user, step, nextByte())
			if err := h.ingestHTTP(user, url, "trace-"+strconv.Itoa(step), curated); err != nil {
				return fmt.Errorf("step %d ingest: %w", step, err)
			}
		case 2:
			curated := now.Add(time.Duration(int(nextByte())%30) * time.Minute)
			url := fmt.Sprintf("https://example.com/future/%s/%d", user, step)
			if err := h.ingestHTTP(user, url, "future-"+strconv.Itoa(step), curated); err != nil {
				return fmt.Errorf("step %d future ingest: %w", step, err)
			}
		case 3:
			post := model.Post{
				ID:          fmt.Sprintf("legacy-%s-%d", user, step),
				Summary:     "legacy",
				CuratedAt:   now.Add(-time.Duration(int(nextByte())%40) * time.Minute),
				PublishedAt: now,
				Tags:        []string{},
			}
			if int(nextByte())%2 == 0 {
				zero := time.Time{}
				post.ExpiresAt = &zero
			}
			if err := h.mem.UpsertPosts(context.Background(), user, []model.Post{post}); err != nil {
				return err
			}
			if err := h.syncOraclePosts(user, []model.Post{post}); err != nil {
				return err
			}
		case 4:
			limit := 1 + int(nextByte())%5
			if err := h.compareFeed(user, limit, nil); err != nil {
				return fmt.Errorf("step %d list: %w", step, err)
			}
		case 5:
			limit := 1 + int(nextByte())%4
			if err := h.comparePaginatedFeed(user, limit); err != nil {
				return fmt.Errorf("step %d paginate: %w", step, err)
			}
		case 6:
			other := h.users[(int(nextByte())+1)%len(h.users)]
			if err := h.compareFeed(other, 3, nil); err != nil {
				return fmt.Errorf("step %d other user: %w", step, err)
			}
		default:
			if err := h.compareExpiryHelpers(now); err != nil {
				return fmt.Errorf("step %d expiry: %w", step, err)
			}
		}
	}
	for _, user := range h.users {
		if err := h.comparePaginatedFeed(user, 2); err != nil {
			return err
		}
	}
	return nil
}

func (h *feedDiffHarness) ingestHTTP(user, rawURL, summary string, curatedAt time.Time) error {
	body := map[string]any{
		"posts": []map[string]any{samplePost(rawURL, summary, curatedAt)},
	}
	resp, err := h.doJSON(user, http.MethodPost, "/v1/posts", body)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("upsert status=%d body=%s", resp.StatusCode, raw)
	}
	var out upsertPostsResponse
	if err := json.Unmarshal(raw, &out); err != nil {
		return err
	}
	if len(out.Posts) != 1 || out.Posts[0].ExpiresAt == nil {
		return fmt.Errorf("upsert missing expires_at: %+v", out.Posts)
	}
	now := h.clock.Now().UTC().Truncate(time.Second)
	oracleResp, err := h.oracle.call(map[string]any{
		"op":            "compute_expires_at",
		"curated_at_ns": out.Posts[0].CuratedAt.UTC().UnixNano(),
		"now_ns":        now.UnixNano(),
		"ttl_ns":        h.ttl.Nanoseconds(),
	})
	if err != nil {
		return err
	}
	if oracleResp.ExpiresAtNs == nil || *oracleResp.ExpiresAtNs != out.Posts[0].ExpiresAt.UTC().UnixNano() {
		return fmt.Errorf("expires_at go=%d oracle=%v", out.Posts[0].ExpiresAt.UTC().UnixNano(), oracleResp.ExpiresAtNs)
	}
	if oracleResp.Visible == nil || !*oracleResp.Visible {
		return fmt.Errorf("newly ingested post reported expired by oracle")
	}
	_, err = h.oracle.call(map[string]any{
		"op":            "ingest",
		"user_id":       user,
		"id":            out.Posts[0].ID,
		"curated_at_ns": out.Posts[0].CuratedAt.UTC().UnixNano(),
		"now_ns":        now.UnixNano(),
		"ttl_ns":        h.ttl.Nanoseconds(),
	})
	return err
}

func (h *feedDiffHarness) syncOraclePosts(user string, posts []model.Post) error {
	payload := make([]map[string]any, 0, len(posts))
	for _, p := range posts {
		item := map[string]any{
			"id":            p.ID,
			"curated_at_ns": p.CuratedAt.UTC().UnixNano(),
		}
		switch {
		case p.ExpiresAt == nil:
			item["expires_at_ns"] = nil
		case p.ExpiresAt.IsZero():
			item["expires_at_ns"] = 0
		default:
			item["expires_at_ns"] = p.ExpiresAt.UTC().UnixNano()
		}
		payload = append(payload, item)
	}
	_, err := h.oracle.call(map[string]any{
		"op":      "upsert",
		"user_id": user,
		"posts":   payload,
	})
	return err
}

func (h *feedDiffHarness) compareExpiryHelpers(now time.Time) error {
	cases := []struct {
		expires *time.Time
	}{
		{nil},
		{func() *time.Time { z := time.Time{}; return &z }()},
		{func() *time.Time { t := now; return &t }()},
		{func() *time.Time { t := now.Add(time.Second); return &t }()},
	}
	for _, tc := range cases {
		req := map[string]any{"op": "is_expired", "now_ns": now.UnixNano()}
		if tc.expires == nil {
			req["expires_at_ns"] = nil
		} else if tc.expires.IsZero() {
			req["expires_at_ns"] = 0
		} else {
			req["expires_at_ns"] = tc.expires.UTC().UnixNano()
		}
		resp, err := h.oracle.call(req)
		if err != nil {
			return err
		}
		visible := postVisibleGo(tc.expires, now)
		if resp.Visible == nil || *resp.Visible != visible {
			return fmt.Errorf("visible mismatch expires=%v go=%v oracle=%v", tc.expires, visible, resp.Visible)
		}
	}
	return nil
}

func postVisibleGo(expires *time.Time, now time.Time) bool {
	if expires == nil || expires.IsZero() {
		return true
	}
	return expires.After(now)
}

func (h *feedDiffHarness) compareFeed(user string, limit int, cursor *store.FeedCursor) error {
	path := fmt.Sprintf("/v1/feed?limit=%d", limit)
	if cursor != nil {
		path += "&cursor=" + encodeCursor(*cursor)
	}
	resp, err := h.doJSON(user, http.MethodGet, path, nil)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		return fmt.Errorf("feed status=%d body=%s", resp.StatusCode, body)
	}
	var listed feedResponse
	if err := json.NewDecoder(resp.Body).Decode(&listed); err != nil {
		return err
	}

	req := map[string]any{
		"op":      "list_feed",
		"user_id": user,
		"now_ns":  h.clock.Now().UTC().UnixNano(),
		"limit":   limit,
	}
	if cursor != nil {
		req["cursor"] = map[string]any{
			"curated_at_ns": cursor.CuratedAt.UTC().UnixNano(),
			"id":            cursor.ID,
		}
	}
	oracleResp, err := h.oracle.call(req)
	if err != nil {
		return err
	}
	if err := compareFeedItems(listed.Posts, oracleResp.Items); err != nil {
		return err
	}
	return compareFeedCursor(listed.NextCursor, oracleResp.NextCursor)
}

func (h *feedDiffHarness) comparePaginatedFeed(user string, limit int) error {
	var cursor *store.FeedCursor
	seen := map[string]struct{}{}
	for page := 0; page < 64; page++ {
		path := fmt.Sprintf("/v1/feed?limit=%d", limit)
		if cursor != nil {
			path += "&cursor=" + encodeCursor(*cursor)
		}
		resp, err := h.doJSON(user, http.MethodGet, path, nil)
		if err != nil {
			return err
		}
		var listed feedResponse
		if err := json.NewDecoder(resp.Body).Decode(&listed); err != nil {
			resp.Body.Close()
			return err
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			return fmt.Errorf("paginate status=%d", resp.StatusCode)
		}

		req := map[string]any{
			"op":      "list_feed",
			"user_id": user,
			"now_ns":  h.clock.Now().UTC().UnixNano(),
			"limit":   limit,
		}
		if cursor != nil {
			req["cursor"] = map[string]any{
				"curated_at_ns": cursor.CuratedAt.UTC().UnixNano(),
				"id":            cursor.ID,
			}
		}
		oracleResp, err := h.oracle.call(req)
		if err != nil {
			return err
		}
		if err := compareFeedItems(listed.Posts, oracleResp.Items); err != nil {
			return fmt.Errorf("page %d: %w", page, err)
		}
		if err := compareFeedCursor(listed.NextCursor, oracleResp.NextCursor); err != nil {
			return fmt.Errorf("page %d cursor: %w", page, err)
		}
		for _, p := range listed.Posts {
			if _, dup := seen[p.ID]; dup {
				return fmt.Errorf("duplicate post %s across pages", p.ID)
			}
			seen[p.ID] = struct{}{}
			if !postVisibleGo(p.ExpiresAt, h.clock.Now()) {
				return fmt.Errorf("expired post %s returned", p.ID)
			}
		}
		if listed.NextCursor == nil {
			return nil
		}
		next, err := decodeCursor(*listed.NextCursor)
		if err != nil {
			return err
		}
		if cursor != nil && next.ID == cursor.ID && next.CuratedAt.Equal(cursor.CuratedAt) {
			return fmt.Errorf("cursor did not advance")
		}
		cursor = next
	}
	return fmt.Errorf("pagination exceeded 64 pages")
}

func compareFeedItems(got []model.Post, want []feedOracleItem) error {
	if len(got) != len(want) {
		return fmt.Errorf("item count go=%d oracle=%d", len(got), len(want))
	}
	for i := range got {
		if got[i].ID != want[i].ID {
			return fmt.Errorf("item %d id go=%s oracle=%s", i, got[i].ID, want[i].ID)
		}
		if got[i].CuratedAt.UTC().UnixNano() != want[i].CuratedAtNs {
			return fmt.Errorf("item %d curated_at go=%d oracle=%d", i, got[i].CuratedAt.UTC().UnixNano(), want[i].CuratedAtNs)
		}
	}
	return nil
}

func compareFeedCursor(got *string, want *feedOracleCursor) error {
	if got == nil || *got == "" {
		if want != nil {
			return fmt.Errorf("next_cursor go=nil oracle=%+v", want)
		}
		return nil
	}
	if want == nil {
		return fmt.Errorf("next_cursor go=%s oracle=nil", *got)
	}
	decoded, err := decodeCursor(*got)
	if err != nil {
		return err
	}
	if decoded.ID != want.ID || decoded.CuratedAt.UTC().UnixNano() != want.CuratedAtNs {
		return fmt.Errorf("next_cursor go=%s/%d oracle=%s/%d", decoded.ID, decoded.CuratedAt.UTC().UnixNano(), want.ID, want.CuratedAtNs)
	}
	return nil
}

func (h *feedDiffHarness) doJSON(user, method, path string, body any) (*http.Response, error) {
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
