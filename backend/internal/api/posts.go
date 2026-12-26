package api

import (
	"fmt"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
	"github.com/yobrosoft/sift/backend/internal/urlcanon"
)

const maxBatchSize = 100

type upsertPostsRequest struct {
	Posts []postInput `json:"posts"`
}

type postInput struct {
	Platform     string     `json:"platform"`
	URL          string     `json:"url"`
	AuthorName   string     `json:"author_name"`
	AuthorHandle string     `json:"author_handle"`
	Title        string     `json:"title"`
	Summary      string     `json:"summary"`
	ThumbnailURL string     `json:"thumbnail_url"`
	Tags         []string   `json:"tags"`
	PublishedAt  *time.Time `json:"published_at"`
	CuratedAt    *time.Time `json:"curated_at"`
}

type upsertPostsResponse struct {
	Upserted int          `json:"upserted"`
	Posts    []model.Post `json:"posts"`
}

func (s *Server) handleUpsertPosts(w http.ResponseWriter, r *http.Request) {
	userID, ok := s.userID(r)
	if !ok {
		writeError(w, http.StatusInternalServerError, "missing user context")
		return
	}

	var req upsertPostsRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if len(req.Posts) == 0 {
		writeError(w, http.StatusBadRequest, "posts must be a non-empty array")
		return
	}
	if len(req.Posts) > maxBatchSize {
		writeError(w, http.StatusBadRequest, fmt.Sprintf("posts batch cannot exceed %d items", maxBatchSize))
		return
	}

	now := s.clock.Now().UTC().Truncate(time.Second)
	byID := make(map[string]model.Post, len(req.Posts))
	order := make([]string, 0, len(req.Posts))

	for i, in := range req.Posts {
		post, err := normalizePost(in, now)
		if err != nil {
			writeError(w, http.StatusBadRequest, fmt.Sprintf("posts[%d]: %s", i, err.Error()))
			return
		}
		if _, exists := byID[post.ID]; !exists {
			order = append(order, post.ID)
		}
		byID[post.ID] = post
	}

	posts := make([]model.Post, 0, len(order))
	for _, id := range order {
		posts = append(posts, byID[id])
	}

	if err := s.store.UpsertPosts(r.Context(), userID, posts); err != nil {
		s.logger.Error("upsert posts", "error", err, "user_id", userID)
		writeError(w, http.StatusInternalServerError, "failed to upsert posts")
		return
	}

	writeJSON(w, http.StatusOK, upsertPostsResponse{Upserted: len(posts), Posts: posts})
}

func normalizePost(in postInput, now time.Time) (model.Post, error) {
	platform := strings.ToLower(strings.TrimSpace(in.Platform))
	if _, ok := model.AllowedPlatforms[platform]; !ok {
		return model.Post{}, fmt.Errorf("platform must be one of x, youtube, rss, instagram, tiktok, web")
	}

	canonical, err := urlcanon.Canonicalize(in.URL)
	if err != nil {
		return model.Post{}, err
	}

	authorName := strings.TrimSpace(in.AuthorName)
	authorHandle := strings.TrimSpace(in.AuthorHandle)
	summary := strings.TrimSpace(in.Summary)
	if authorName == "" {
		return model.Post{}, fmt.Errorf("author_name is required")
	}
	if authorHandle == "" {
		return model.Post{}, fmt.Errorf("author_handle is required")
	}
	if summary == "" {
		return model.Post{}, fmt.Errorf("summary is required")
	}
	if in.PublishedAt == nil || in.PublishedAt.IsZero() {
		return model.Post{}, fmt.Errorf("published_at is required")
	}

	curatedAt := now
	if in.CuratedAt != nil && !in.CuratedAt.IsZero() {
		curatedAt = in.CuratedAt.UTC().Truncate(time.Second)
	}

	tags := in.Tags
	if tags == nil {
		tags = []string{}
	}

	thumbnailURL := strings.TrimSpace(in.ThumbnailURL)
	if err := validateThumbnailURL(thumbnailURL); err != nil {
		return model.Post{}, err
	}

	return model.Post{
		ID:           urlcanon.ID(canonical),
		Platform:     platform,
		URL:          canonical,
		AuthorName:   authorName,
		AuthorHandle: authorHandle,
		Title:        strings.TrimSpace(in.Title),
		Summary:      summary,
		ThumbnailURL: thumbnailURL,
		Tags:         tags,
		PublishedAt:  in.PublishedAt.UTC(),
		CuratedAt:    curatedAt,
	}, nil
}

func validateThumbnailURL(raw string) error {
	if raw == "" {
		return nil
	}
	u, err := url.Parse(raw)
	if err != nil {
		return fmt.Errorf("thumbnail_url must be an absolute http or https URL with a host")
	}
	scheme := strings.ToLower(u.Scheme)
	if (scheme != "http" && scheme != "https") || u.Hostname() == "" {
		return fmt.Errorf("thumbnail_url must be an absolute http or https URL with a host")
	}
	return nil
}
