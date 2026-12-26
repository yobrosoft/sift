package api

import (
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/yobrosoft/sift/backend/internal/store"
	"github.com/yobrosoft/sift/backend/internal/webhook"
)

type putInstructionsRequest struct {
	Instructions   string `json:"instructions"`
	TriggerRefresh bool   `json:"trigger_refresh"`
}

func (s *Server) handleGetInstructions(w http.ResponseWriter, r *http.Request) {
	userID, ok := s.userID(r)
	if !ok {
		writeError(w, http.StatusInternalServerError, "missing user context")
		return
	}

	inst, err := s.store.GetInstructions(r.Context(), userID)
	if err != nil {
		s.logger.Error("get instructions", "error", err, "user_id", userID)
		writeError(w, http.StatusInternalServerError, "failed to read instructions")
		return
	}
	writeJSON(w, http.StatusOK, inst)
}

func (s *Server) handlePutInstructions(w http.ResponseWriter, r *http.Request) {
	userID, ok := s.userID(r)
	if !ok {
		writeError(w, http.StatusInternalServerError, "missing user context")
		return
	}

	var req putInstructionsRequest
	if !decodeJSON(w, r, &req) {
		return
	}

	now := s.clock.Now().UTC().Truncate(time.Second)
	inst, err := s.store.PutInstructions(r.Context(), userID, req.Instructions, now)
	if err != nil {
		s.logger.Error("put instructions", "error", err, "user_id", userID)
		writeError(w, http.StatusInternalServerError, "failed to save instructions")
		return
	}

	if req.TriggerRefresh {
		if !s.runRefresh(w, r, userID, "instructions") {
			return
		}
		inst, err = s.store.GetInstructions(r.Context(), userID)
		if err != nil {
			s.logger.Error("reload instructions", "error", err, "user_id", userID)
			writeError(w, http.StatusInternalServerError, "failed to read instructions")
			return
		}
	}

	writeJSON(w, http.StatusOK, inst)
}

func (s *Server) handleRefresh(w http.ResponseWriter, r *http.Request) {
	userID, ok := s.userID(r)
	if !ok {
		writeError(w, http.StatusInternalServerError, "missing user context")
		return
	}
	if r.Body != nil {
		r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	}

	if !s.runRefresh(w, r, userID, "manual") {
		return
	}

	inst, err := s.store.GetInstructions(r.Context(), userID)
	if err != nil {
		s.logger.Error("read refresh state", "error", err, "user_id", userID)
		writeError(w, http.StatusInternalServerError, "refresh requested but state could not be read")
		return
	}

	writeJSON(w, http.StatusAccepted, map[string]any{
		"status":                    "refresh_requested",
		"last_refresh_requested_at": formatOptionalTime(inst.LastRefreshRequestedAt),
	})
}

func (s *Server) runRefresh(w http.ResponseWriter, r *http.Request, userID, trigger string) bool {
	if !s.webhook.Configured() {
		writeError(w, http.StatusServiceUnavailable, "refresh webhook is not configured; set SIFT_REFRESH_WEBHOOK_URL and SIFT_REFRESH_WEBHOOK_SECRET")
		return false
	}

	now := s.clock.Now().UTC().Truncate(time.Second)
	if err := s.store.BeginRefresh(r.Context(), userID, now, s.refreshCooldown); err != nil {
		var cooldown *store.CooldownError
		if errors.As(err, &cooldown) {
			retry := int(cooldown.RetryAfter.Seconds())
			if cooldown.RetryAfter > 0 && retry < 1 {
				retry = 1
			}
			w.Header().Set("Retry-After", strconv.Itoa(retry))
			writeJSON(w, http.StatusTooManyRequests, map[string]any{
				"error":               "refresh cooldown active",
				"retry_after_seconds": retry,
			})
			return false
		}
		s.logger.Error("begin refresh", "error", err, "user_id", userID)
		writeError(w, http.StatusInternalServerError, "failed to record refresh request")
		return false
	}

	payload := webhook.Payload{
		UserID:      userID,
		RequestedAt: now.Format(time.RFC3339),
		Trigger:     trigger,
	}
	if err := s.webhook.NotifyRefresh(r.Context(), payload); err != nil {
		s.logger.Error("refresh webhook", "error", err, "user_id", userID)
		writeError(w, http.StatusBadGateway, "failed to notify curator webhook")
		return false
	}
	return true
}

func formatOptionalTime(t *time.Time) any {
	if t == nil || t.IsZero() {
		return nil
	}
	return t.UTC().Format(time.RFC3339)
}
