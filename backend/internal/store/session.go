package store

import (
	"errors"
	"time"
)

var (
	ErrRefreshNotFound = errors.New("refresh token not found")
	ErrRefreshExpired  = errors.New("refresh token expired")
	ErrRefreshReplay   = errors.New("refresh token replay")
)

// Session is a hashed refresh-token record stored at sessions/{token_hash}.
type Session struct {
	TokenHash      string     `json:"token_hash" firestore:"token_hash"`
	UserID         string     `json:"user_id" firestore:"user_id"`
	AppleSub       string     `json:"apple_sub" firestore:"apple_sub"`
	FamilyID       string     `json:"family_id" firestore:"family_id"`
	CreatedAt      time.Time  `json:"created_at" firestore:"created_at"`
	ExpiresAt      time.Time  `json:"expires_at" firestore:"expires_at"`
	RevokedAt      *time.Time `json:"revoked_at,omitempty" firestore:"revoked_at,omitempty"`
	ReplacedByHash string     `json:"replaced_by_hash,omitempty" firestore:"replaced_by_hash,omitempty"`
}

func (s Session) revoked() bool {
	return s.RevokedAt != nil || s.ReplacedByHash != ""
}

func cloneSession(s Session) Session {
	out := s
	if s.RevokedAt != nil {
		t := s.RevokedAt.UTC()
		out.RevokedAt = &t
	}
	return out
}
