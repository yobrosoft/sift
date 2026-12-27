package store

import (
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
)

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

// collectVisibleFeedPage scans ordered posts in bounded batches, skipping expired
// items, until limit+1 visible posts are collected or the source is exhausted.
// next_cursor is derived from the last returned visible post.
func collectVisibleFeedPage(limit int, now time.Time, start *FeedCursor, fetch func(cursor *FeedCursor, n int) ([]model.Post, error)) ([]model.Post, *FeedCursor, error) {
	if limit <= 0 {
		return []model.Post{}, nil, nil
	}
	batchSize := limit + 1
	visible := make([]model.Post, 0, batchSize)
	cursor := start
	for {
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
		if len(batch) < batchSize {
			page, next := feedPage(visible, limit)
			return page, next, nil
		}
		last := batch[len(batch)-1]
		cursor = &FeedCursor{CuratedAt: last.CuratedAt, ID: last.ID}
	}
}
