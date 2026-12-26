package store

import (
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
)

func TestMemoryPingReady(t *testing.T) {
	t.Parallel()

	if err := NewMemory().Ping(t.Context()); err != nil {
		t.Fatalf("memory ping: %v", err)
	}
}

func TestMemoryRefreshCooldown(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	now := time.Date(2026, 12, 26, 2, 0, 0, 0, time.UTC)
	if err := mem.BeginRefresh(t.Context(), "joel", now, 5*time.Minute); err != nil {
		t.Fatal(err)
	}
	err := mem.BeginRefresh(t.Context(), "joel", now.Add(2*time.Minute), 5*time.Minute)
	if err == nil {
		t.Fatal("expected cooldown error")
	}
	cd, ok := err.(*CooldownError)
	if !ok {
		t.Fatalf("error type %T", err)
	}
	if cd.RetryAfter != 3*time.Minute {
		t.Fatalf("retry_after = %s, want 3m", cd.RetryAfter)
	}
	if err := mem.BeginRefresh(t.Context(), "joel", now.Add(5*time.Minute), 5*time.Minute); err != nil {
		t.Fatal(err)
	}
}

func TestMemoryPutInstructionsPreservesRefreshTimestamp(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	now := time.Date(2026, 12, 26, 2, 0, 0, 0, time.UTC)
	if err := mem.BeginRefresh(t.Context(), "joel", now, time.Minute); err != nil {
		t.Fatal(err)
	}
	got, err := mem.PutInstructions(t.Context(), "joel", "keep it calm", now.Add(time.Second))
	if err != nil {
		t.Fatal(err)
	}
	if got.LastRefreshRequestedAt == nil || !got.LastRefreshRequestedAt.Equal(now) {
		t.Fatalf("last_refresh_requested_at = %v, want %s", got.LastRefreshRequestedAt, now)
	}
	if got.Instructions != "keep it calm" {
		t.Fatalf("instructions = %q", got.Instructions)
	}
}

func TestMemoryAbortRefreshClearsClaimedTimestamp(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	now := time.Date(2026, 12, 26, 2, 0, 0, 0, time.UTC)
	if err := mem.BeginRefresh(t.Context(), "joel", now, 5*time.Minute); err != nil {
		t.Fatal(err)
	}
	if err := mem.AbortRefresh(t.Context(), "joel", now); err != nil {
		t.Fatal(err)
	}
	if err := mem.BeginRefresh(t.Context(), "joel", now.Add(time.Second), 5*time.Minute); err != nil {
		t.Fatalf("retry after abort should succeed: %v", err)
	}
}

func TestMemoryUserIsolation(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	ts := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)
	if err := mem.UpsertPosts(t.Context(), "joel", []model.Post{{ID: "aaa", Summary: "joel post", CuratedAt: ts, Tags: []string{}}}); err != nil {
		t.Fatal(err)
	}
	if _, err := mem.PutInstructions(t.Context(), "joel", "joel only", ts); err != nil {
		t.Fatal(err)
	}

	posts, _, err := mem.ListPosts(t.Context(), "other", 10, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(posts) != 0 {
		t.Fatalf("other user saw %d posts", len(posts))
	}
	inst, err := mem.GetInstructions(t.Context(), "other")
	if err != nil {
		t.Fatal(err)
	}
	if inst.Instructions != "" {
		t.Fatalf("other user saw instructions %q", inst.Instructions)
	}
}

func TestMemoryListPostsStableTieBreak(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	ts := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)
	posts := []model.Post{
		{ID: "aaa", Summary: "a", CuratedAt: ts, Tags: []string{}},
		{ID: "ccc", Summary: "c", CuratedAt: ts, Tags: []string{}},
		{ID: "bbb", Summary: "b", CuratedAt: ts, Tags: []string{}},
	}
	if err := mem.UpsertPosts(t.Context(), "joel", posts); err != nil {
		t.Fatal(err)
	}
	page, next, err := mem.ListPosts(t.Context(), "joel", 2, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(page) != 2 || page[0].ID != "ccc" || page[1].ID != "bbb" {
		t.Fatalf("page = %+v", page)
	}
	if next == nil || next.ID != "bbb" {
		t.Fatalf("next = %+v", next)
	}
}
