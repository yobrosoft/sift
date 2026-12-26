package api

import (
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
	"github.com/yobrosoft/sift/backend/internal/store"
	"github.com/yobrosoft/sift/backend/internal/webhook"
)

type putInstructionsRequest struct {
	Instructions   string `json:"instructions"`
	TriggerRefresh bool   `json:"trigger_refresh"`
}

type refreshOutcome struct {
	Status            string `json:"status"`
	RetryAfterSeconds int    `json:"retry_after_seconds,omitempty"`
	Error             string `json:"error,omitempty"`
	httpStatus        int
}

type putInstructionsResponse struct {
	Instructions           string          `json:"instructions"`
	UpdatedAt              *string         `json:"updated_at"`
	LastRefreshRequestedAt *string         `json:"last_refresh_requested_at"`
	Refresh                *refreshOutcome `json:"refresh,omitempty"`
}

func instructionsResponse(inst model.Instructions, refresh *refreshOutcome) putInstructionsResponse {
	return putInstructionsResponse{
		Instructions:           inst.Instructions,
		UpdatedAt:              formatTimePtr(inst.UpdatedAt),
		LastRefreshRequestedAt: formatTimePtr(inst.LastRefreshRequestedAt),
		Refresh:                refresh,
	}
}

func formatTimePtr(t *time.Time) *string {
	if t == nil || t.IsZero() {
		return nil
	}
	s := t.UTC().Format(time.RFC3339)
	return &s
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

	var refresh *refreshOutcome
	if req.TriggerRefresh {
		outcome := s.attemptRefresh(r, userID, "instructions")
		if outcome.Status == "cooldown" {
			w.Header().Set("Retry-After", strconv.Itoa(outcome.RetryAfterSeconds))
		}
		refresh = &outcome
		if latest, err := s.store.GetInstructions(r.Context(), userID); err == nil {
			inst = latest
		}
	}

	writeJSON(w, http.StatusOK, instructionsResponse(inst, refresh))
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

	outcome := s.attemptRefresh(r, userID, "manual")
	if outcome.Status != "requested" {
		if outcome.Status == "cooldown" {
			w.Header().Set("Retry-After", strconv.Itoa(outcome.RetryAfterSeconds))
			writeJSON(w, http.StatusTooManyRequests, map[string]any{
				"error":               "refresh cooldown active",
				"retry_after_seconds": outcome.RetryAfterSeconds,
			})
			return
		}
		writeError(w, outcome.httpStatus, outcome.Error)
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

func (s *Server) attemptRefresh(r *http.Request, userID, trigger string) refreshOutcome {
	if !s.webhook.Configured() {
		return refreshOutcome{
			Status:     "unconfigured",
			Error:      "refresh webhook is not configured; set SIFT_REFRESH_WEBHOOK_URL and SIFT_REFRESH_WEBHOOK_SECRET",
			httpStatus: http.StatusServiceUnavailable,
		}
	}

	now := s.clock.Now().UTC().Truncate(time.Second)
	if err := s.store.BeginRefresh(r.Context(), userID, now, s.refreshCooldown); err != nil {
		var cooldown *store.CooldownError
		if errors.As(err, &cooldown) {
			retry := int(cooldown.RetryAfter.Seconds())
			if cooldown.RetryAfter > 0 && retry < 1 {
				retry = 1
			}
			return refreshOutcome{
				Status:            "cooldown",
				RetryAfterSeconds: retry,
				Error:             "refresh cooldown active",
				httpStatus:        http.StatusTooManyRequests,
			}
		}
		s.logger.Error("begin refresh", "error", err, "user_id", userID)
		return refreshOutcome{
			Status:     "failed",
			Error:      "failed to record refresh request",
			httpStatus: http.StatusInternalServerError,
		}
	}

	payload := webhook.Payload{
		UserID:      userID,
		RequestedAt: now.Format(time.RFC3339),
		Trigger:     trigger,
	}
	if err := s.webhook.NotifyRefresh(r.Context(), payload); err != nil {
		s.logger.Error("refresh webhook", "error", err, "user_id", userID)
		if abortErr := s.store.AbortRefresh(r.Context(), userID, now); abortErr != nil {
			s.logger.Error("abort refresh", "error", abortErr, "user_id", userID)
		}
		return refreshOutcome{
			Status:     "failed",
			Error:      "failed to notify curator webhook",
			httpStatus: http.StatusBadGateway,
		}
	}
	return refreshOutcome{Status: "requested", httpStatus: http.StatusAccepted}
}

func formatOptionalTime(t *time.Time) any {
	if t == nil || t.IsZero() {
		return nil
	}
	return t.UTC().Format(time.RFC3339)
}
