package api

import (
	"net/http"

	"github.com/yobrosoft/sift/backend/internal/model"
)

type feedResponse struct {
	Posts      []model.Post `json:"posts"`
	NextCursor *string      `json:"next_cursor"`
}

func (s *Server) handleFeed(w http.ResponseWriter, r *http.Request) {
	userID, ok := s.userID(r)
	if !ok {
		writeError(w, http.StatusInternalServerError, "missing user context")
		return
	}

	limit, err := parseLimit(r.URL.Query().Get("limit"), s.feedDefaultLimit, s.feedMaxLimit)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	cursor, err := decodeCursor(r.URL.Query().Get("cursor"))
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid cursor")
		return
	}

	posts, next, err := s.store.ListPosts(r.Context(), userID, limit, cursor)
	if err != nil {
		s.logger.Error("list posts", "error", err, "user_id", userID)
		writeError(w, http.StatusInternalServerError, "failed to list feed")
		return
	}
	if posts == nil {
		posts = []model.Post{}
	}

	resp := feedResponse{Posts: posts}
	if next != nil {
		encoded := encodeCursor(*next)
		resp.NextCursor = &encoded
	}
	writeJSON(w, http.StatusOK, resp)
}
