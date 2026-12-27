package store

import (
	"strconv"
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

func TestCollectVisibleFeedPageCapsExpiredTailScan(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	expired := now
	live := now.Add(time.Hour)
	limit := 2
	batchSize := limit + 1
	expiredCount := (maxFeedScanBatches + 50) * batchSize

	ordered := make([]model.Post, 0, expiredCount+1)
	base := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	for i := 0; i < expiredCount; i++ {
		ordered = append(ordered, model.Post{
			ID:        "expired-" + strconv.Itoa(expiredCount-i),
			CuratedAt: base.Add(time.Duration(expiredCount-i) * time.Second),
			ExpiresAt: &expired,
		})
	}
	ordered = append(ordered, model.Post{
		ID:        "live-tail",
		CuratedAt: base,
		ExpiresAt: &live,
	})

	fetches := 0
	var lastFetchCursor *FeedCursor
	fetch := func(cursor *FeedCursor, n int) ([]model.Post, error) {
		fetches++
		lastFetchCursor = cursor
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

	page, next, err := collectVisibleFeedPage(limit, now, nil, fetch)
	if err != nil {
		t.Fatal(err)
	}
	if fetches > maxFeedScanBatches {
		t.Fatalf("fetches = %d, want <= %d", fetches, maxFeedScanBatches)
	}
	if fetches != maxFeedScanBatches {
		t.Fatalf("fetches = %d, want %d for a long expired tail", fetches, maxFeedScanBatches)
	}
	if len(page) != 0 {
		t.Fatalf("page = %+v, want no live posts within the scan cap", page)
	}
	if next == nil {
		t.Fatal("expected next_cursor from the last scanned doc when the expired tail continues")
	}
	if lastFetchCursor != nil && next.ID == lastFetchCursor.ID && next.CuratedAt.Equal(lastFetchCursor.CuratedAt) {
		t.Fatal("next_cursor pointed at the same scan start and would loop")
	}

	fetches = 0
	page, next, err = collectVisibleFeedPage(limit, now, next, fetch)
	if err != nil {
		t.Fatal(err)
	}
	if fetches > maxFeedScanBatches {
		t.Fatalf("follow-up fetches = %d, want <= %d", fetches, maxFeedScanBatches)
	}
	if next != nil && lastFetchCursor != nil && next.ID == lastFetchCursor.ID {
		t.Fatal("follow-up next_cursor did not advance")
	}
	if len(page) != 0 {
		t.Fatalf("follow-up page = %+v, want still scanning the expired tail", page)
	}
	if next == nil {
		t.Fatal("expected follow-up next_cursor to keep advancing through the expired tail")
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
