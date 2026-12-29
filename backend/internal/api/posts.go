package api

import (
	"fmt"
	"net/http"
	"net/url"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/yobrosoft/sift/backend/internal/model"
	"github.com/yobrosoft/sift/backend/internal/urlcanon"
)

const (
	maxBatchSize = 100
	// maxBodyRunes caps post body at 10,000 characters. Worst-case UTF-8 is about
	// 40 KB per post, which stays within the 1 MiB request cap (maxBodyBytes) and
	// Firestore's 1 MiB document limit even when a batch includes other fields.
	maxBodyRunes = 10000
	maxMediaURLs = 4
	maxURLLength = 2048
)

type upsertPostsRequest struct {
	Posts []postInput `json:"posts"`
}

type postInput struct {
	Platform        string     `json:"platform"`
	URL             string     `json:"url"`
	AuthorName      string     `json:"author_name"`
	AuthorHandle    string     `json:"author_handle"`
	Title           string     `json:"title"`
	Summary         string     `json:"summary"`
	Body            string     `json:"body"`
	ThumbnailURL    string     `json:"thumbnail_url"`
	AuthorAvatarURL string     `json:"author_avatar_url"`
	MediaURLs       []string   `json:"media_urls"`
	Tags            []string   `json:"tags"`
	PublishedAt     *time.Time `json:"published_at"`
	CuratedAt       *time.Time `json:"curated_at"`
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
		post, err := normalizePost(in, now, s.postTTL)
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

func normalizePost(in postInput, now time.Time, postTTL time.Duration) (model.Post, error) {
	platform := strings.ToLower(strings.TrimSpace(in.Platform))
	if _, ok := model.AllowedPlatforms[platform]; !ok {
		return model.Post{}, fmt.Errorf("platform must be one of x, youtube, rss, instagram, tiktok, web, hackernews, jack")
	}

	// Cap raw and trimmed post.url before Canonicalize so oversized inputs
	// (for example a 900 KB URL) fail fast instead of being parsed.
	if len(in.URL) > maxURLLength {
		return model.Post{}, fmt.Errorf("url cannot exceed %d bytes", maxURLLength)
	}
	postURL := strings.TrimSpace(in.URL)
	if len(postURL) > maxURLLength {
		return model.Post{}, fmt.Errorf("url cannot exceed %d bytes", maxURLLength)
	}

	canonical, err := urlcanon.Canonicalize(postURL)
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

	body := strings.TrimSpace(in.Body)
	if utf8.RuneCountInString(body) > maxBodyRunes {
		return model.Post{}, fmt.Errorf("body cannot exceed %d characters", maxBodyRunes)
	}

	thumbnailURL := strings.TrimSpace(in.ThumbnailURL)
	if err := validateOptionalHTTPURL(thumbnailURL, "thumbnail_url"); err != nil {
		return model.Post{}, err
	}

	authorAvatarURL := strings.TrimSpace(in.AuthorAvatarURL)
	if err := validateOptionalHTTPURL(authorAvatarURL, "author_avatar_url"); err != nil {
		return model.Post{}, err
	}

	mediaURLs, err := normalizeMediaURLs(in.MediaURLs)
	if err != nil {
		return model.Post{}, err
	}

	ttlBase := curatedAt
	if curatedAt.Before(now) {
		ttlBase = now
	}
	expiresAt := ttlBase.Add(postTTL).UTC()
	return model.Post{
		ID:              urlcanon.ID(canonical),
		Platform:        platform,
		URL:             canonical,
		AuthorName:      authorName,
		AuthorHandle:    authorHandle,
		Title:           strings.TrimSpace(in.Title),
		Summary:         summary,
		Body:            body,
		ThumbnailURL:    thumbnailURL,
		AuthorAvatarURL: authorAvatarURL,
		MediaURLs:       mediaURLs,
		Tags:            tags,
		PublishedAt:     in.PublishedAt.UTC(),
		CuratedAt:       curatedAt,
		ExpiresAt:       model.TimePtr(expiresAt),
	}, nil
}

func normalizeMediaURLs(in []string) ([]string, error) {
	if len(in) == 0 {
		return nil, nil
	}
	if len(in) > maxMediaURLs {
		return nil, fmt.Errorf("media_urls cannot exceed %d items", maxMediaURLs)
	}
	out := make([]string, 0, len(in))
	for _, raw := range in {
		mediaURL := strings.TrimSpace(raw)
		if mediaURL == "" {
			return nil, fmt.Errorf("media_urls entries must be non-empty absolute http or https URLs with a host")
		}
		if err := validateOptionalHTTPURL(mediaURL, "media_urls"); err != nil {
			return nil, err
		}
		out = append(out, mediaURL)
	}
	return out, nil
}

func validateOptionalHTTPURL(raw, field string) error {
	if raw == "" {
		return nil
	}
	if len(raw) > maxURLLength {
		return fmt.Errorf("%s cannot exceed %d bytes", field, maxURLLength)
	}
	u, err := url.Parse(raw)
	if err != nil {
		return fmt.Errorf("%s must be an absolute http or https URL with a host", field)
	}
	scheme := strings.ToLower(u.Scheme)
	if (scheme != "http" && scheme != "https") || u.Hostname() == "" {
		return fmt.Errorf("%s must be an absolute http or https URL with a host", field)
	}
	if u.User != nil {
		return fmt.Errorf("%s must not include credentials", field)
	}
	return nil
}
