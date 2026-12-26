package model

import (
	"encoding/json"
	"time"
)

const (
	PlatformX         = "x"
	PlatformYouTube   = "youtube"
	PlatformRSS       = "rss"
	PlatformInstagram = "instagram"
	PlatformTikTok    = "tiktok"
	PlatformWeb       = "web"
)

var AllowedPlatforms = map[string]struct{}{
	PlatformX:         {},
	PlatformYouTube:   {},
	PlatformRSS:       {},
	PlatformInstagram: {},
	PlatformTikTok:    {},
	PlatformWeb:       {},
}

// Post is a curator-approved item stored at users/{user_id}/posts/{url_sha256}.
type Post struct {
	ID           string    `json:"id" firestore:"id"`
	Platform     string    `json:"platform" firestore:"platform"`
	URL          string    `json:"url" firestore:"url"`
	AuthorName   string    `json:"author_name" firestore:"author_name"`
	AuthorHandle string    `json:"author_handle" firestore:"author_handle"`
	Title        string    `json:"title,omitempty" firestore:"title,omitempty"`
	Summary      string    `json:"summary" firestore:"summary"`
	ThumbnailURL string    `json:"thumbnail_url,omitempty" firestore:"thumbnail_url,omitempty"`
	Tags         []string  `json:"tags" firestore:"tags"`
	PublishedAt  time.Time `json:"published_at" firestore:"published_at"`
	CuratedAt    time.Time `json:"curated_at" firestore:"curated_at"`
}

func (p Post) MarshalJSON() ([]byte, error) {
	type alias Post
	return json.Marshal(struct {
		alias
		PublishedAt string `json:"published_at"`
		CuratedAt   string `json:"curated_at"`
	}{
		alias:       alias(p),
		PublishedAt: formatTime(p.PublishedAt),
		CuratedAt:   formatTime(p.CuratedAt),
	})
}

// Instructions is stored at users/{user_id}/config/instructions.
type Instructions struct {
	Instructions           string     `json:"instructions" firestore:"instructions"`
	UpdatedAt              *time.Time `json:"updated_at" firestore:"updated_at,omitempty"`
	LastRefreshRequestedAt *time.Time `json:"last_refresh_requested_at" firestore:"last_refresh_requested_at,omitempty"`
}

func (i Instructions) MarshalJSON() ([]byte, error) {
	return json.Marshal(struct {
		Instructions           string  `json:"instructions"`
		UpdatedAt              *string `json:"updated_at"`
		LastRefreshRequestedAt *string `json:"last_refresh_requested_at"`
	}{
		Instructions:           i.Instructions,
		UpdatedAt:              formatTimePtr(i.UpdatedAt),
		LastRefreshRequestedAt: formatTimePtr(i.LastRefreshRequestedAt),
	})
}

func formatTime(t time.Time) string {
	if t.IsZero() {
		return ""
	}
	return t.UTC().Format(time.RFC3339)
}

func formatTimePtr(t *time.Time) *string {
	if t == nil || t.IsZero() {
		return nil
	}
	s := t.UTC().Format(time.RFC3339)
	return &s
}

func TimePtr(t time.Time) *time.Time {
	u := t.UTC()
	return &u
}
