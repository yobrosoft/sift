package store

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"cloud.google.com/go/firestore"
	"github.com/yobrosoft/sift/backend/internal/model"
	"google.golang.org/api/iterator"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// Firestore is the production Store backed by Cloud Firestore.
type Firestore struct {
	client *firestore.Client
	now    func() time.Time
}

func NewFirestore(ctx context.Context, projectID, databaseID string) (*Firestore, error) {
	if projectID == "" {
		return nil, fmt.Errorf("firestore project id is required")
	}
	var (
		client *firestore.Client
		err    error
	)
	if databaseID == "" || databaseID == firestore.DefaultDatabaseID {
		client, err = firestore.NewClient(ctx, projectID)
	} else {
		client, err = firestore.NewClientWithDatabase(ctx, projectID, databaseID)
	}
	if err != nil {
		return nil, fmt.Errorf("create firestore client: %w", err)
	}
	return &Firestore{client: client, now: time.Now}, nil
}

func (s *Firestore) posts(userID string) *firestore.CollectionRef {
	return s.client.Collection("users").Doc(userID).Collection("posts")
}

func (s *Firestore) instructionsDoc(userID string) *firestore.DocumentRef {
	return s.client.Collection("users").Doc(userID).Collection("config").Doc("instructions")
}

func (s *Firestore) leadsDoc(userID string) *firestore.DocumentRef {
	return s.client.Doc(leadsDocumentPath(userID))
}

// SetNow overrides the clock used to hide expired posts and leads.
func (s *Firestore) SetNow(now func() time.Time) {
	if now == nil {
		s.now = time.Now
		return
	}
	s.now = now
}

func (s *Firestore) sessionDoc(tokenHash string) *firestore.DocumentRef {
	return s.client.Collection("sessions").Doc(tokenHash)
}

func (s *Firestore) appleIdentityDoc(appleSubHash string) *firestore.DocumentRef {
	return s.client.Collection("apple_identities").Doc(appleSubHash)
}

func (s *Firestore) appleClaimDoc(userID string) *firestore.DocumentRef {
	return s.client.Collection("apple_identity_claims").Doc(userID)
}

func (s *Firestore) ListPosts(ctx context.Context, userID string, limit int, cursor *FeedCursor) ([]model.Post, *FeedCursor, error) {
	now := clockNow(s.now)
	return collectVisibleFeedPage(limit, now, cursor, func(scan *FeedCursor, n int) ([]model.Post, error) {
		return s.listPostsBatch(ctx, userID, n, scan)
	})
}

func (s *Firestore) listPostsBatch(ctx context.Context, userID string, limit int, cursor *FeedCursor) ([]model.Post, error) {
	q := s.posts(userID).
		OrderBy("curated_at", firestore.Desc).
		OrderBy(firestore.DocumentID, firestore.Desc).
		Limit(limit)
	if cursor != nil {
		q = q.StartAfter(cursor.CuratedAt, cursor.ID)
	}

	iter := q.Documents(ctx)
	defer iter.Stop()

	posts := make([]model.Post, 0, limit)
	for {
		snap, err := iter.Next()
		if err == iterator.Done {
			break
		}
		if err != nil {
			return nil, fmt.Errorf("list posts: %w", err)
		}
		var p model.Post
		if err := snap.DataTo(&p); err != nil {
			return nil, fmt.Errorf("decode post %s: %w", snap.Ref.ID, err)
		}
		if p.ID == "" {
			p.ID = snap.Ref.ID
		}
		if p.Tags == nil {
			p.Tags = []string{}
		}
		posts = append(posts, p)
	}
	return posts, nil
}

func (s *Firestore) UpsertPosts(ctx context.Context, userID string, posts []model.Post) error {
	if len(posts) == 0 {
		return nil
	}
	col := s.posts(userID)
	err := s.client.RunTransaction(ctx, func(ctx context.Context, tx *firestore.Transaction) error {
		for _, p := range posts {
			if p.Tags == nil {
				p.Tags = []string{}
			}
			if err := tx.Set(col.Doc(p.ID), p); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return fmt.Errorf("upsert posts: %w", err)
	}
	return nil
}

func (s *Firestore) GetInstructions(ctx context.Context, userID string) (model.Instructions, error) {
	snap, err := s.instructionsDoc(userID).Get(ctx)
	if err != nil {
		if status.Code(err) == codes.NotFound {
			return model.Instructions{}, nil
		}
		return model.Instructions{}, fmt.Errorf("get instructions: %w", err)
	}
	if !snap.Exists() {
		return model.Instructions{}, nil
	}
	var inst model.Instructions
	if err := snap.DataTo(&inst); err != nil {
		return model.Instructions{}, fmt.Errorf("decode instructions: %w", err)
	}
	return inst, nil
}

func (s *Firestore) PutInstructions(ctx context.Context, userID string, instructions string, updatedAt time.Time) (model.Instructions, error) {
	var out model.Instructions
	err := s.client.RunTransaction(ctx, func(ctx context.Context, tx *firestore.Transaction) error {
		doc := s.instructionsDoc(userID)
		snap, err := tx.Get(doc)
		current := model.Instructions{}
		if err != nil && status.Code(err) != codes.NotFound {
			return err
		}
		if err == nil && snap.Exists() {
			if err := snap.DataTo(&current); err != nil {
				return err
			}
		}
		current.Instructions = instructions
		current.UpdatedAt = model.TimePtr(updatedAt)
		if err := tx.Set(doc, current); err != nil {
			return err
		}
		out = current
		return nil
	})
	if err != nil {
		return model.Instructions{}, fmt.Errorf("put instructions: %w", err)
	}
	return out, nil
}

func (s *Firestore) GetLeads(ctx context.Context, userID string) (model.Leads, error) {
	snap, err := s.leadsDoc(userID).Get(ctx)
	if err != nil {
		if status.Code(err) == codes.NotFound {
			return model.Leads{Leads: []model.Lead{}}, nil
		}
		return model.Leads{}, fmt.Errorf("get leads: %w", err)
	}
	if !snap.Exists() {
		return model.Leads{Leads: []model.Lead{}}, nil
	}
	var doc model.Leads
	if err := snap.DataTo(&doc); err != nil {
		return model.Leads{}, fmt.Errorf("decode leads: %w", err)
	}
	return activeLeadsDocument(doc, clockNow(s.now)), nil
}

func (s *Firestore) PutLeads(ctx context.Context, userID string, leads []model.Lead, updatedAt time.Time) (model.Leads, error) {
	doc := storedLeadsDocument(leads, updatedAt)
	if _, err := s.leadsDoc(userID).Set(ctx, doc); err != nil {
		return model.Leads{}, fmt.Errorf("put leads: %w", err)
	}
	return activeLeadsDocument(doc, clockNow(s.now)), nil
}

func (s *Firestore) BeginRefresh(ctx context.Context, userID string, now time.Time, cooldown time.Duration) error {
	return s.client.RunTransaction(ctx, func(ctx context.Context, tx *firestore.Transaction) error {
		doc := s.instructionsDoc(userID)
		snap, err := tx.Get(doc)
		current := model.Instructions{}
		if err != nil && status.Code(err) != codes.NotFound {
			return err
		}
		if err == nil && snap.Exists() {
			if err := snap.DataTo(&current); err != nil {
				return err
			}
		}
		if current.LastRefreshRequestedAt != nil {
			elapsed := now.Sub(*current.LastRefreshRequestedAt)
			if elapsed < cooldown {
				return &CooldownError{RetryAfter: cooldown - elapsed}
			}
		}
		current.LastRefreshRequestedAt = model.TimePtr(now)
		return tx.Set(doc, current)
	})
}

func (s *Firestore) AbortRefresh(ctx context.Context, userID string, claimedAt time.Time) error {
	return s.client.RunTransaction(ctx, func(ctx context.Context, tx *firestore.Transaction) error {
		doc := s.instructionsDoc(userID)
		snap, err := tx.Get(doc)
		if err != nil {
			if status.Code(err) == codes.NotFound {
				return nil
			}
			return err
		}
		if !snap.Exists() {
			return nil
		}
		var current model.Instructions
		if err := snap.DataTo(&current); err != nil {
			return err
		}
		if current.LastRefreshRequestedAt == nil || !current.LastRefreshRequestedAt.Equal(claimedAt) {
			return nil
		}
		current.LastRefreshRequestedAt = nil
		return tx.Set(doc, current)
	})
}

func (s *Firestore) CreateSession(ctx context.Context, session Session) error {
	if _, err := s.sessionDoc(session.TokenHash).Set(ctx, session); err != nil {
		return fmt.Errorf("create session: %w", err)
	}
	return nil
}

func (s *Firestore) GetRefreshSession(ctx context.Context, tokenHash string) (Session, error) {
	snap, err := s.sessionDoc(tokenHash).Get(ctx)
	if err != nil {
		if status.Code(err) == codes.NotFound {
			return Session{}, ErrRefreshNotFound
		}
		return Session{}, fmt.Errorf("get refresh session: %w", err)
	}
	if !snap.Exists() {
		return Session{}, ErrRefreshNotFound
	}
	var current Session
	if err := snap.DataTo(&current); err != nil {
		return Session{}, fmt.Errorf("decode refresh session: %w", err)
	}
	return current, nil
}

func (s *Firestore) RotateRefreshSession(ctx context.Context, tokenHash string, now time.Time, next Session) (Session, error) {
	var current Session
	var replay bool
	err := s.client.RunTransaction(ctx, func(ctx context.Context, tx *firestore.Transaction) error {
		replay = false
		snap, err := tx.Get(s.sessionDoc(tokenHash))
		if err != nil {
			if status.Code(err) == codes.NotFound {
				return ErrRefreshNotFound
			}
			return err
		}
		if !snap.Exists() {
			return ErrRefreshNotFound
		}
		if err := snap.DataTo(&current); err != nil {
			return err
		}
		if current.revoked() {
			if err := s.revokeFamilyTx(tx, current.FamilyID, now); err != nil {
				return err
			}
			replay = true
			return nil
		}
		if !current.ExpiresAt.After(now) {
			return ErrRefreshExpired
		}

		revokedAt := now.UTC()
		current.RevokedAt = &revokedAt
		current.ReplacedByHash = next.TokenHash
		if err := tx.Set(snap.Ref, current); err != nil {
			return err
		}

		next.UserID = current.UserID
		next.AppleSub = current.AppleSub
		next.FamilyID = current.FamilyID
		if err := tx.Set(s.sessionDoc(next.TokenHash), next); err != nil {
			return err
		}
		return nil
	})
	if err != nil {
		if errors.Is(err, ErrRefreshNotFound) || errors.Is(err, ErrRefreshExpired) || errors.Is(err, ErrRefreshReplay) {
			return Session{}, err
		}
		return Session{}, fmt.Errorf("rotate refresh session: %w", err)
	}
	if replay {
		return Session{}, ErrRefreshReplay
	}
	return current, nil
}

func (s *Firestore) RevokeRefreshSession(ctx context.Context, tokenHash string, now time.Time) error {
	err := s.client.RunTransaction(ctx, func(ctx context.Context, tx *firestore.Transaction) error {
		snap, err := tx.Get(s.sessionDoc(tokenHash))
		if err != nil {
			if status.Code(err) == codes.NotFound {
				return nil
			}
			return err
		}
		if !snap.Exists() {
			return nil
		}
		var current Session
		if err := snap.DataTo(&current); err != nil {
			return err
		}
		if current.FamilyID == "" {
			if current.RevokedAt != nil {
				return nil
			}
			revokedAt := now.UTC()
			current.RevokedAt = &revokedAt
			return tx.Set(snap.Ref, current)
		}
		return s.revokeFamilyTx(tx, current.FamilyID, now)
	})
	if err != nil {
		return fmt.Errorf("revoke refresh session: %w", err)
	}
	return nil
}

func (s *Firestore) RevokeSessionFamily(ctx context.Context, familyID string, now time.Time) error {
	if familyID == "" {
		return nil
	}
	err := s.client.RunTransaction(ctx, func(ctx context.Context, tx *firestore.Transaction) error {
		return s.revokeFamilyTx(tx, familyID, now)
	})
	if err != nil {
		return fmt.Errorf("revoke session family: %w", err)
	}
	return nil
}

func (s *Firestore) revokeFamilyTx(tx *firestore.Transaction, familyID string, now time.Time) error {
	iter := tx.Documents(s.client.Collection("sessions").Where("family_id", "==", familyID))
	defer iter.Stop()

	var snaps []*firestore.DocumentSnapshot
	for {
		snap, err := iter.Next()
		if err == iterator.Done {
			break
		}
		if err != nil {
			return err
		}
		snaps = append(snaps, snap)
	}

	revokedAt := now.UTC()
	for _, snap := range snaps {
		var session Session
		if err := snap.DataTo(&session); err != nil {
			return err
		}
		if session.RevokedAt != nil {
			continue
		}
		session.RevokedAt = &revokedAt
		if err := tx.Set(snap.Ref, session); err != nil {
			return err
		}
	}
	return nil
}

func (s *Firestore) ResolveOrCreateAppleUser(ctx context.Context, appleSub, claimUserID string) (string, error) {
	appleSub, claimUserID, err := normalizeAppleProvision(appleSub, claimUserID)
	if err != nil {
		return "", err
	}

	hash := AppleSubHash(appleSub)
	var userID string
	err = s.client.RunTransaction(ctx, func(ctx context.Context, tx *firestore.Transaction) error {
		idRef := s.appleIdentityDoc(hash)
		snap, err := tx.Get(idRef)
		if err != nil && status.Code(err) != codes.NotFound {
			return err
		}
		if err == nil && snap.Exists() {
			var rec AppleIdentity
			if err := snap.DataTo(&rec); err != nil {
				return err
			}
			if rec.UserID == "" {
				return fmt.Errorf("apple identity %s is missing user_id", hash)
			}
			userID = rec.UserID
			return nil
		}

		now := time.Now().UTC()
		userID = AutoProvisionedAppleUserID(appleSub)
		if claimUserID != "" {
			claimRef := s.appleClaimDoc(claimUserID)
			claimSnap, err := tx.Get(claimRef)
			if err != nil && status.Code(err) != codes.NotFound {
				return err
			}
			if err != nil || !claimSnap.Exists() {
				if err := tx.Set(claimRef, AppleIdentityClaim{
					AppleSubHash: hash,
					UserID:       claimUserID,
					CreatedAt:    now,
				}); err != nil {
					return err
				}
				userID = claimUserID
			}
		}
		return tx.Set(idRef, AppleIdentity{
			AppleSub:  appleSub,
			UserID:    userID,
			CreatedAt: now,
		})
	})
	if err != nil {
		return "", fmt.Errorf("resolve apple user: %w", err)
	}
	return userID, nil
}

func (s *Firestore) LookupAppleUser(ctx context.Context, appleSub string) (string, bool, error) {
	appleSub = strings.TrimSpace(appleSub)
	if appleSub == "" {
		return "", false, ErrAppleSubjectRequired
	}
	snap, err := s.appleIdentityDoc(AppleSubHash(appleSub)).Get(ctx)
	if err != nil {
		if status.Code(err) == codes.NotFound {
			return "", false, nil
		}
		return "", false, fmt.Errorf("lookup apple user: %w", err)
	}
	if !snap.Exists() {
		return "", false, nil
	}
	var rec AppleIdentity
	if err := snap.DataTo(&rec); err != nil {
		return "", false, fmt.Errorf("decode apple identity: %w", err)
	}
	if rec.UserID == "" {
		return "", false, fmt.Errorf("apple identity is missing user_id")
	}
	return rec.UserID, true, nil
}

// Ping performs a lightweight Firestore read. A missing sentinel document still
// means the backend is reachable; auth, network, and timeout errors fail closed.
func (s *Firestore) Ping(ctx context.Context) error {
	if s.client == nil {
		return fmt.Errorf("firestore client is not initialized")
	}
	_, err := s.client.Doc("users/_sift_readyz").Get(ctx)
	if err != nil && status.Code(err) != codes.NotFound {
		return fmt.Errorf("firestore ping: %w", err)
	}
	return nil
}

func (s *Firestore) Close() error {
	if s.client == nil {
		return nil
	}
	return s.client.Close()
}
