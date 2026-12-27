package store

import (
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
)

func TestCollectVisibleFeedPageScansPastExpiredBatches(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	live := now.Add(time.Hour)
	expired := now
	base := time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC)
	ordered := []model.Post{
		{ID: "p6", CuratedAt: base.Add(5 * time.Minute), ExpiresAt: &live},
		{ID: "p5", CuratedAt: base.Add(4 * time.Minute), ExpiresAt: &expired},
		{ID: "p4", CuratedAt: base.Add(3 * time.Minute), ExpiresAt: &live},
		{ID: "p3", CuratedAt: base.Add(2 * time.Minute), ExpiresAt: &expired},
		{ID: "p2", CuratedAt: base.Add(time.Minute), ExpiresAt: &live},
		{ID: "p1", CuratedAt: base},
	}

	fetches := 0
	fetch := func(cursor *FeedCursor, n int) ([]model.Post, error) {
		fetches++
		start := 0
		if cursor != nil {
			for start < len(ordered) && !afterCursor(ordered[start], cursor) {
				start++
			}
		}
		end := start + n
		if end > len(ordered) {
			end = len(ordered)
		}
		return ordered[start:end], nil
	}

	page, next, err := collectVisibleFeedPage(2, now, nil, fetch)
	if err != nil {
		t.Fatal(err)
	}
	if fetches < 2 {
		t.Fatalf("fetches = %d, want multiple bounded scans when expired posts sit in the first batch", fetches)
	}
	if len(page) != 2 || page[0].ID != "p6" || page[1].ID != "p4" {
		t.Fatalf("page1 = %+v", page)
	}
	if next == nil || next.ID != "p4" {
		t.Fatalf("next = %+v, want last returned visible post p4", next)
	}

	page, next, err = collectVisibleFeedPage(2, now, next, fetch)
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

func TestPostVisibleKeepsLegacyAndHidesExpired(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	future := now.Add(time.Second)
	zero := time.Time{}

	if !postVisible(model.Post{}, now) {
		t.Fatal("legacy post with missing expires_at should stay visible")
	}
	if !postVisible(model.Post{ExpiresAt: &zero}, now) {
		t.Fatal("legacy post with zero expires_at should stay visible")
	}
	if !postVisible(model.Post{ExpiresAt: &future}, now) {
		t.Fatal("non-expired post should stay visible")
	}
	if postVisible(model.Post{ExpiresAt: &now}, now) {
		t.Fatal("post with expires_at == now should be hidden")
	}
}
