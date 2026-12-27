package store

import (
	"context"
	"errors"
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
)

var ErrRefreshCooldown = errors.New("refresh cooldown active")

// CooldownError reports how long the caller must wait before another refresh.
type CooldownError struct {
	RetryAfter time.Duration
}

func (e *CooldownError) Error() string {
	return ErrRefreshCooldown.Error()
}

func (e *CooldownError) Unwrap() error {
	return ErrRefreshCooldown
}

// FeedCursor identifies the last post returned by a feed page.
type FeedCursor struct {
	CuratedAt time.Time
	ID        string
}

// Store persists curator data under users/{user_id}.
type Store interface {
	ListPosts(ctx context.Context, userID string, limit int, cursor *FeedCursor) ([]model.Post, *FeedCursor, error)
	UpsertPosts(ctx context.Context, userID string, posts []model.Post) error
	GetInstructions(ctx context.Context, userID string) (model.Instructions, error)
	PutInstructions(ctx context.Context, userID string, instructions string, updatedAt time.Time) (model.Instructions, error)
	GetLeads(ctx context.Context, userID string) (model.Leads, error)
	PutLeads(ctx context.Context, userID string, leads []model.Lead, updatedAt time.Time) (model.Leads, error)
	BeginRefresh(ctx context.Context, userID string, now time.Time, cooldown time.Duration) error
	AbortRefresh(ctx context.Context, userID string, claimedAt time.Time) error
	CreateSession(ctx context.Context, session Session) error
	GetRefreshSession(ctx context.Context, tokenHash string) (Session, error)
	RotateRefreshSession(ctx context.Context, tokenHash string, now time.Time, next Session) (Session, error)
	RevokeRefreshSession(ctx context.Context, tokenHash string, now time.Time) error
	RevokeSessionFamily(ctx context.Context, familyID string, now time.Time) error
	ResolveOrCreateAppleUser(ctx context.Context, appleSub, claimUserID string) (string, error)
	LookupAppleUser(ctx context.Context, appleSub string) (string, bool, error)
	Ping(ctx context.Context) error
	Close() error
}
