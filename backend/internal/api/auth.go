package api

import (
	"context"
	"errors"
	"net/http"
	"strings"

	"github.com/yobrosoft/sift/backend/internal/auth"
	"github.com/yobrosoft/sift/backend/internal/store"
)

var errAppleUserForbidden = errors.New("apple user is not allowed")

type appleAuthRequest struct {
	IdentityToken string `json:"identity_token"`
}

type refreshAuthRequest struct {
	RefreshToken string `json:"refresh_token"`
}

type tokenResponse struct {
	AccessToken  string `json:"access_token"`
	TokenType    string `json:"token_type"`
	ExpiresIn    int    `json:"expires_in"`
	RefreshToken string `json:"refresh_token"`
	UserID       string `json:"user_id"`
}

func (s *Server) appleAuthConfigured() bool {
	return s.appleVerifier != nil && s.jwtSigningKey != ""
}

func (s *Server) appleAutoProvisionActive() bool {
	return s.appleAutoProvision
}

func (s *Server) handleAppleAuth(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	if !s.appleAuthConfigured() {
		writeError(w, http.StatusServiceUnavailable, "apple sign-in is not configured")
		return
	}

	var req appleAuthRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.IdentityToken) == "" {
		writeError(w, http.StatusBadRequest, "identity_token is required")
		return
	}

	now := s.clock.Now().UTC()
	sub, err := s.appleVerifier.Verify(r.Context(), req.IdentityToken, now)
	if err != nil {
		writeError(w, http.StatusUnauthorized, "invalid identity token")
		return
	}
	userID, err := s.resolveAppleUser(r.Context(), sub)
	if err != nil {
		if errors.Is(err, errAppleUserForbidden) {
			writeError(w, http.StatusForbidden, "forbidden")
			return
		}
		s.logger.Error("resolve apple user")
		writeError(w, http.StatusInternalServerError, "failed to create session")
		return
	}

	resp, err := s.issueSession(r, userID, sub, "")
	if err != nil {
		s.logger.Error("create session", "user_id", userID)
		writeError(w, http.StatusInternalServerError, "failed to create session")
		return
	}
	writeJSON(w, http.StatusOK, resp)
}

func (s *Server) resolveAppleUser(ctx context.Context, appleSub string) (string, error) {
	if userID, ok := s.appleUsers[appleSub]; ok {
		return userID, nil
	}
	if !s.appleAutoProvisionActive() {
		return "", errAppleUserForbidden
	}
	return s.store.ResolveOrCreateAppleUser(ctx, appleSub, s.appleAutoClaimUserID)
}

func (s *Server) handleAuthRefresh(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	if s.jwtSigningKey == "" {
		writeError(w, http.StatusServiceUnavailable, "token refresh is not configured")
		return
	}

	var req refreshAuthRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.RefreshToken) == "" {
		writeError(w, http.StatusBadRequest, "refresh_token is required")
		return
	}

	plain, hash, err := auth.NewRefreshToken()
	if err != nil {
		s.logger.Error("generate refresh token")
		writeError(w, http.StatusInternalServerError, "failed to refresh session")
		return
	}
	now := s.clock.Now().UTC()
	incomingHash := auth.HashRefreshToken(req.RefreshToken)
	current, err := s.store.GetRefreshSession(r.Context(), incomingHash)
	if err != nil {
		if errors.Is(err, store.ErrRefreshNotFound) {
			writeError(w, http.StatusUnauthorized, "unauthorized")
			return
		}
		s.logger.Error("lookup refresh session")
		writeError(w, http.StatusInternalServerError, "failed to refresh session")
		return
	}
	if current.RevokedAt != nil || current.ReplacedByHash != "" {
		if err := s.store.RevokeSessionFamily(r.Context(), current.FamilyID, now); err != nil {
			s.logger.Error("revoke session family")
		}
		writeError(w, http.StatusUnauthorized, "unauthorized")
		return
	}
	if !current.ExpiresAt.After(now) {
		writeError(w, http.StatusUnauthorized, "unauthorized")
		return
	}
	allowed, err := s.appleSessionAllowed(r.Context(), current)
	if err != nil {
		s.logger.Error("revalidate apple session")
		writeError(w, http.StatusInternalServerError, "failed to refresh session")
		return
	}
	if !allowed {
		if err := s.store.RevokeSessionFamily(r.Context(), current.FamilyID, now); err != nil {
			s.logger.Error("revoke session family")
		}
		writeError(w, http.StatusUnauthorized, "unauthorized")
		return
	}

	session, err := s.store.RotateRefreshSession(r.Context(), incomingHash, now, store.Session{
		TokenHash: hash,
		CreatedAt: now,
		ExpiresAt: now.Add(auth.RefreshTokenTTL),
	})
	if err != nil {
		if errors.Is(err, store.ErrRefreshNotFound) || errors.Is(err, store.ErrRefreshExpired) || errors.Is(err, store.ErrRefreshReplay) {
			writeError(w, http.StatusUnauthorized, "unauthorized")
			return
		}
		s.logger.Error("rotate refresh session")
		writeError(w, http.StatusInternalServerError, "failed to refresh session")
		return
	}

	access, err := auth.IssueAccessToken(session.UserID, s.jwtSigningKey, now)
	if err != nil {
		s.logger.Error("issue access token", "user_id", session.UserID)
		writeError(w, http.StatusInternalServerError, "failed to refresh session")
		return
	}
	writeJSON(w, http.StatusOK, tokenResponse{
		AccessToken:  access,
		TokenType:    "Bearer",
		ExpiresIn:    int(auth.AccessTokenTTL.Seconds()),
		RefreshToken: plain,
		UserID:       session.UserID,
	})
}

func (s *Server) appleSessionAllowed(ctx context.Context, session store.Session) (bool, error) {
	if session.AppleSub == "" {
		return false, nil
	}
	if userID, ok := s.appleUsers[session.AppleSub]; ok {
		return userID == session.UserID, nil
	}
	if !s.appleAutoProvisionActive() {
		return false, nil
	}
	resolved, found, err := s.store.LookupAppleUser(ctx, session.AppleSub)
	if err != nil {
		return false, err
	}
	return found && resolved == session.UserID, nil
}

func (s *Server) handleAuthLogout(w http.ResponseWriter, r *http.Request) {
	var req refreshAuthRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	if strings.TrimSpace(req.RefreshToken) == "" {
		writeError(w, http.StatusBadRequest, "refresh_token is required")
		return
	}
	if err := s.store.RevokeRefreshSession(r.Context(), auth.HashRefreshToken(req.RefreshToken), s.clock.Now().UTC()); err != nil {
		s.logger.Error("revoke refresh session")
		writeError(w, http.StatusInternalServerError, "failed to logout")
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) issueSession(r *http.Request, userID, appleSub, familyID string) (tokenResponse, error) {
	now := s.clock.Now().UTC()
	if familyID == "" {
		id, err := auth.NewFamilyID()
		if err != nil {
			return tokenResponse{}, err
		}
		familyID = id
	}
	plain, hash, err := auth.NewRefreshToken()
	if err != nil {
		return tokenResponse{}, err
	}
	if err := s.store.CreateSession(r.Context(), store.Session{
		TokenHash: hash,
		UserID:    userID,
		AppleSub:  appleSub,
		FamilyID:  familyID,
		CreatedAt: now,
		ExpiresAt: now.Add(auth.RefreshTokenTTL),
	}); err != nil {
		return tokenResponse{}, err
	}
	access, err := auth.IssueAccessToken(userID, s.jwtSigningKey, now)
	if err != nil {
		return tokenResponse{}, err
	}
	return tokenResponse{
		AccessToken:  access,
		TokenType:    "Bearer",
		ExpiresIn:    int(auth.AccessTokenTTL.Seconds()),
		RefreshToken: plain,
		UserID:       userID,
	}, nil
}
