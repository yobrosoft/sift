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

func TestMemoryRefreshRotationAndReplay(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	now := time.Date(2026, 12, 26, 2, 0, 0, 0, time.UTC)
	first := Session{
		TokenHash: "hash-1",
		UserID:    "joel",
		AppleSub:  "001234.abcd",
		FamilyID:  "family-1",
		CreatedAt: now,
		ExpiresAt: now.Add(24 * time.Hour),
	}
	if err := mem.CreateSession(t.Context(), first); err != nil {
		t.Fatal(err)
	}

	rotated, err := mem.RotateRefreshSession(t.Context(), "hash-1", now.Add(time.Minute), Session{
		TokenHash: "hash-2",
		CreatedAt: now.Add(time.Minute),
		ExpiresAt: now.Add(24 * time.Hour),
	})
	if err != nil {
		t.Fatal(err)
	}
	if rotated.UserID != "joel" || rotated.AppleSub != "001234.abcd" {
		t.Fatalf("rotated session = %+v", rotated)
	}
	successor, ok := mem.sessions["hash-2"]
	if !ok || successor.AppleSub != "001234.abcd" || successor.UserID != "joel" {
		t.Fatalf("successor = %+v, ok=%v", successor, ok)
	}

	_, err = mem.RotateRefreshSession(t.Context(), "hash-1", now.Add(2*time.Minute), Session{
		TokenHash: "hash-3",
		CreatedAt: now.Add(2 * time.Minute),
		ExpiresAt: now.Add(24 * time.Hour),
	})
	if err != ErrRefreshReplay {
		t.Fatalf("replay err = %v, want %v", err, ErrRefreshReplay)
	}
	_, err = mem.RotateRefreshSession(t.Context(), "hash-2", now.Add(3*time.Minute), Session{
		TokenHash: "hash-4",
		CreatedAt: now.Add(3 * time.Minute),
		ExpiresAt: now.Add(24 * time.Hour),
	})
	if err != ErrRefreshReplay {
		t.Fatalf("successor after replay err = %v, want %v", err, ErrRefreshReplay)
	}
}

func TestMemoryRefreshLogoutAndExpiry(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	now := time.Date(2026, 12, 26, 2, 0, 0, 0, time.UTC)
	if err := mem.CreateSession(t.Context(), Session{
		TokenHash: "hash-live",
		UserID:    "joel",
		FamilyID:  "family-live",
		CreatedAt: now,
		ExpiresAt: now.Add(time.Hour),
	}); err != nil {
		t.Fatal(err)
	}
	if err := mem.RevokeRefreshSession(t.Context(), "hash-live", now.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	if err := mem.RevokeRefreshSession(t.Context(), "missing", now); err != nil {
		t.Fatal(err)
	}
	_, err := mem.RotateRefreshSession(t.Context(), "hash-live", now.Add(2*time.Minute), Session{
		TokenHash: "hash-next",
		CreatedAt: now.Add(2 * time.Minute),
		ExpiresAt: now.Add(time.Hour),
	})
	if err != ErrRefreshReplay {
		t.Fatalf("revoked err = %v, want replay", err)
	}

	if err := mem.CreateSession(t.Context(), Session{
		TokenHash: "hash-expired",
		UserID:    "joel",
		FamilyID:  "family-expired",
		CreatedAt: now,
		ExpiresAt: now.Add(time.Minute),
	}); err != nil {
		t.Fatal(err)
	}
	_, err = mem.RotateRefreshSession(t.Context(), "hash-expired", now.Add(2*time.Minute), Session{
		TokenHash: "hash-expired-next",
		CreatedAt: now.Add(2 * time.Minute),
		ExpiresAt: now.Add(time.Hour),
	})
	if err != ErrRefreshExpired {
		t.Fatalf("expired err = %v, want %v", err, ErrRefreshExpired)
	}
}

func TestMemoryLogoutRotatedTokenRevokesFamily(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	now := time.Date(2026, 12, 26, 2, 0, 0, 0, time.UTC)
	if err := mem.CreateSession(t.Context(), Session{
		TokenHash: "hash-1",
		UserID:    "joel",
		FamilyID:  "family-rotate",
		CreatedAt: now,
		ExpiresAt: now.Add(24 * time.Hour),
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := mem.RotateRefreshSession(t.Context(), "hash-1", now.Add(time.Minute), Session{
		TokenHash: "hash-2",
		CreatedAt: now.Add(time.Minute),
		ExpiresAt: now.Add(24 * time.Hour),
	}); err != nil {
		t.Fatal(err)
	}

	if err := mem.RevokeRefreshSession(t.Context(), "hash-1", now.Add(2*time.Minute)); err != nil {
		t.Fatal(err)
	}
	successor, err := mem.GetRefreshSession(t.Context(), "hash-2")
	if err != nil {
		t.Fatal(err)
	}
	if successor.RevokedAt == nil {
		t.Fatal("logout with rotated token left successor live")
	}
	_, err = mem.RotateRefreshSession(t.Context(), "hash-2", now.Add(3*time.Minute), Session{
		TokenHash: "hash-3",
		CreatedAt: now.Add(3 * time.Minute),
		ExpiresAt: now.Add(24 * time.Hour),
	})
	if err != ErrRefreshReplay {
		t.Fatalf("successor after rotated logout err = %v, want replay", err)
	}

	if err := mem.CreateSession(t.Context(), Session{
		TokenHash: "hash-other",
		UserID:    "nicole",
		FamilyID:  "family-other",
		CreatedAt: now,
		ExpiresAt: now.Add(24 * time.Hour),
	}); err != nil {
		t.Fatal(err)
	}
	other, err := mem.GetRefreshSession(t.Context(), "hash-other")
	if err != nil {
		t.Fatal(err)
	}
	if other.RevokedAt != nil {
		t.Fatal("logout revoked a different family")
	}
}

func TestMemoryPersistsRichPostContent(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	ts := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)
	media := []string{"https://cdn.example.com/a.png"}
	post := model.Post{
		ID:              "hn1",
		Platform:        model.PlatformHackerNews,
		URL:             "https://news.ycombinator.com/item?id=1",
		AuthorName:      "Ada",
		AuthorHandle:    "ada",
		Summary:         "takeaway",
		Body:            "full post text",
		AuthorAvatarURL: "https://cdn.example.com/ada.png",
		MediaURLs:       media,
		Tags:            []string{"hn"},
		PublishedAt:     ts,
		CuratedAt:       ts,
	}
	if err := mem.UpsertPosts(t.Context(), "joel", []model.Post{post}); err != nil {
		t.Fatal(err)
	}

	media[0] = "https://cdn.example.com/mutated.png"
	page, _, err := mem.ListPosts(t.Context(), "joel", 10, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(page) != 1 {
		t.Fatalf("posts = %d, want 1", len(page))
	}
	got := page[0]
	if got.Platform != model.PlatformHackerNews || got.Body != "full post text" {
		t.Fatalf("stored post = %+v", got)
	}
	if got.AuthorAvatarURL != "https://cdn.example.com/ada.png" {
		t.Fatalf("author_avatar_url = %q", got.AuthorAvatarURL)
	}
	if len(got.MediaURLs) != 1 || got.MediaURLs[0] != "https://cdn.example.com/a.png" {
		t.Fatalf("media_urls = %#v", got.MediaURLs)
	}

	legacy := model.Post{ID: "legacy", Summary: "old post", CuratedAt: ts.Add(time.Minute), Tags: []string{}}
	if err := mem.UpsertPosts(t.Context(), "joel", []model.Post{legacy}); err != nil {
		t.Fatal(err)
	}
	page, _, err = mem.ListPosts(t.Context(), "joel", 10, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(page) != 2 {
		t.Fatalf("posts = %d, want 2", len(page))
	}
	if page[0].ID != "legacy" || page[0].Body != "" || page[0].AuthorAvatarURL != "" || page[0].MediaURLs != nil {
		t.Fatalf("legacy post = %+v", page[0])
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

func TestMemoryListPostsFiltersExpiredAndPaginates(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	mem := NewMemory()
	mem.SetNow(func() time.Time { return now })

	live := now.Add(time.Hour)
	expired := now
	base := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)
	posts := []model.Post{
		{ID: "p6", Summary: "live-newest", CuratedAt: base.Add(5 * time.Minute), Tags: []string{}, ExpiresAt: &live},
		{ID: "p5", Summary: "expired-a", CuratedAt: base.Add(4 * time.Minute), Tags: []string{}, ExpiresAt: &expired},
		{ID: "p4", Summary: "live-mid", CuratedAt: base.Add(3 * time.Minute), Tags: []string{}, ExpiresAt: &live},
		{ID: "p3", Summary: "expired-b", CuratedAt: base.Add(2 * time.Minute), Tags: []string{}, ExpiresAt: &expired},
		{ID: "p2", Summary: "live-older", CuratedAt: base.Add(time.Minute), Tags: []string{}, ExpiresAt: &live},
		{ID: "p1", Summary: "legacy-oldest", CuratedAt: base, Tags: []string{}},
	}
	if err := mem.UpsertPosts(t.Context(), "joel", posts); err != nil {
		t.Fatal(err)
	}

	page, next, err := mem.ListPosts(t.Context(), "joel", 2, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(page) != 2 || page[0].ID != "p6" || page[1].ID != "p4" {
		t.Fatalf("page1 = %+v", page)
	}
	if next == nil || next.ID != "p4" {
		t.Fatalf("next = %+v, want p4", next)
	}

	page, next, err = mem.ListPosts(t.Context(), "joel", 2, next)
	if err != nil {
		t.Fatal(err)
	}
	if len(page) != 2 || page[0].ID != "p2" || page[1].ID != "p1" {
		t.Fatalf("page2 = %+v", page)
	}
	if next != nil {
		t.Fatalf("next = %+v, want nil", next)
	}
}
