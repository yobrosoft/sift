package store

import (
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
)

// maxFeedScanBatches caps serial store reads per ListPosts call so a long
// expired tail cannot scan the rest of the collection.
const maxFeedScanBatches = 10

func clockNow(now func() time.Time) time.Time {
	if now == nil {
		return time.Now()
	}
	return now()
}

// postVisible reports whether a post should appear in GET /v1/feed.
// Legacy posts with a missing or zero expires_at stay visible.
func postVisible(p model.Post, now time.Time) bool {
	if p.ExpiresAt == nil || p.ExpiresAt.IsZero() {
		return true
	}
	return p.ExpiresAt.After(now)
}

func feedPage(posts []model.Post, limit int) ([]model.Post, *FeedCursor) {
	if len(posts) > limit {
		posts = posts[:limit]
		last := posts[len(posts)-1]
		return posts, &FeedCursor{CuratedAt: last.CuratedAt, ID: last.ID}
	}
	return posts, nil
}

func postCursor(p model.Post) *FeedCursor {
	return &FeedCursor{CuratedAt: p.CuratedAt, ID: p.ID}
}

// collectVisibleFeedPage scans ordered posts in bounded batches, skipping expired
// items, until limit+1 visible posts are collected, the source is exhausted, or
// maxFeedScanBatches is reached. next_cursor is the last returned visible post
// when a full page is found, or the last scanned doc when the batch cap stops
// the scan while more documents may remain.
func collectVisibleFeedPage(limit int, now time.Time, start *FeedCursor, fetch func(cursor *FeedCursor, n int) ([]model.Post, error)) ([]model.Post, *FeedCursor, error) {
	if limit <= 0 {
		return []model.Post{}, nil, nil
	}
	batchSize := limit + 1
	visible := make([]model.Post, 0, batchSize)
	cursor := start
	var lastScanned *FeedCursor
	lastBatchFull := false

	for batches := 0; batches < maxFeedScanBatches; batches++ {
		batch, err := fetch(cursor, batchSize)
		if err != nil {
			return nil, nil, err
		}
		for _, p := range batch {
			if !postVisible(p, now) {
				continue
			}
			visible = append(visible, p)
			if len(visible) >= batchSize {
				page, next := feedPage(visible, limit)
				return page, next, nil
			}
		}
		if len(batch) == 0 {
			return visible, nil, nil
		}
		lastScanned = postCursor(batch[len(batch)-1])
		cursor = lastScanned
		lastBatchFull = len(batch) == batchSize
		if !lastBatchFull {
			return visible, nil, nil
		}
	}

	if lastBatchFull && lastScanned != nil {
		return visible, lastScanned, nil
	}
	return visible, nil, nil
}
