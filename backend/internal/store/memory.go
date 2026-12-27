package store

import (
	"context"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
)

// Memory is an in-process Store for tests and local development without GCP.
type Memory struct {
	mu              sync.Mutex
	users           map[string]*memoryUser
	sessions        map[string]Session
	appleIdentities map[string]AppleIdentity
	appleClaims     map[string]AppleIdentityClaim
	now             func() time.Time
}

type memoryUser struct {
	posts           map[string]model.Post
	instructions    model.Instructions
	hasInstructions bool
	leads           model.Leads
	hasLeads        bool
}

func NewMemory() *Memory {
	return &Memory{
		users:           make(map[string]*memoryUser),
		sessions:        make(map[string]Session),
		appleIdentities: make(map[string]AppleIdentity),
		appleClaims:     make(map[string]AppleIdentityClaim),
		now:             time.Now,
	}
}

// SetNow overrides the clock used to hide expired posts.
func (m *Memory) SetNow(now func() time.Time) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if now == nil {
		m.now = time.Now
		return
	}
	m.now = now
}

func (m *Memory) userLocked(userID string) *memoryUser {
	u, ok := m.users[userID]
	if !ok {
		u = &memoryUser{posts: make(map[string]model.Post)}
		m.users[userID] = u
	}
	return u
}

func (m *Memory) ListPosts(_ context.Context, userID string, limit int, cursor *FeedCursor) ([]model.Post, *FeedCursor, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	u := m.userLocked(userID)
	posts := make([]model.Post, 0, len(u.posts))
	for _, p := range u.posts {
		posts = append(posts, clonePost(p))
	}
	sort.Slice(posts, func(i, j int) bool {
		if posts[i].CuratedAt.Equal(posts[j].CuratedAt) {
			return posts[i].ID > posts[j].ID
		}
		return posts[i].CuratedAt.After(posts[j].CuratedAt)
	})

	now := clockNow(m.now)
	return collectVisibleFeedPage(limit, now, cursor, func(scan *FeedCursor, n int) ([]model.Post, error) {
		start := 0
		if scan != nil {
			for start < len(posts) && !afterCursor(posts[start], scan) {
				start++
			}
		}
		end := start + n
		if end > len(posts) {
			end = len(posts)
		}
		return posts[start:end], nil
	})
}

func afterCursor(p model.Post, cursor *FeedCursor) bool {
	if p.CuratedAt.Before(cursor.CuratedAt) {
		return true
	}
	if p.CuratedAt.Equal(cursor.CuratedAt) && p.ID < cursor.ID {
		return true
	}
	return false
}

func (m *Memory) UpsertPosts(_ context.Context, userID string, posts []model.Post) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	u := m.userLocked(userID)
	for _, p := range posts {
		u.posts[p.ID] = clonePost(p)
	}
	return nil
}

func (m *Memory) GetInstructions(_ context.Context, userID string) (model.Instructions, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	u := m.userLocked(userID)
	if !u.hasInstructions {
		return model.Instructions{}, nil
	}
	return cloneInstructions(u.instructions), nil
}

func (m *Memory) PutInstructions(_ context.Context, userID string, instructions string, updatedAt time.Time) (model.Instructions, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	u := m.userLocked(userID)
	u.instructions.Instructions = instructions
	u.instructions.UpdatedAt = model.TimePtr(updatedAt)
	u.hasInstructions = true
	return cloneInstructions(u.instructions), nil
}

func (m *Memory) GetLeads(_ context.Context, userID string) (model.Leads, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	u := m.userLocked(userID)
	if !u.hasLeads {
		return model.Leads{Leads: []model.Lead{}}, nil
	}
	return activeLeadsDocument(u.leads, clockNow(m.now)), nil
}

func (m *Memory) PutLeads(_ context.Context, userID string, leads []model.Lead, updatedAt time.Time) (model.Leads, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	u := m.userLocked(userID)
	u.leads = storedLeadsDocument(leads, updatedAt)
	u.hasLeads = true
	return activeLeadsDocument(u.leads, clockNow(m.now)), nil
}

func (m *Memory) BeginRefresh(_ context.Context, userID string, now time.Time, cooldown time.Duration) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	u := m.userLocked(userID)
	if u.instructions.LastRefreshRequestedAt != nil {
		elapsed := now.Sub(*u.instructions.LastRefreshRequestedAt)
		if elapsed < cooldown {
			return &CooldownError{RetryAfter: cooldown - elapsed}
		}
	}
	u.instructions.LastRefreshRequestedAt = model.TimePtr(now)
	u.hasInstructions = true
	return nil
}

func (m *Memory) AbortRefresh(_ context.Context, userID string, claimedAt time.Time) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	u := m.userLocked(userID)
	if u.instructions.LastRefreshRequestedAt != nil && u.instructions.LastRefreshRequestedAt.Equal(claimedAt) {
		u.instructions.LastRefreshRequestedAt = nil
	}
	return nil
}

func (m *Memory) CreateSession(_ context.Context, session Session) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.sessions[session.TokenHash] = cloneSession(session)
	return nil
}

func (m *Memory) GetRefreshSession(_ context.Context, tokenHash string) (Session, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	current, ok := m.sessions[tokenHash]
	if !ok {
		return Session{}, ErrRefreshNotFound
	}
	return cloneSession(current), nil
}

func (m *Memory) RotateRefreshSession(_ context.Context, tokenHash string, now time.Time, next Session) (Session, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	current, ok := m.sessions[tokenHash]
	if !ok {
		return Session{}, ErrRefreshNotFound
	}
	if current.revoked() {
		m.revokeFamilyLocked(current.FamilyID, now)
		return Session{}, ErrRefreshReplay
	}
	if !current.ExpiresAt.After(now) {
		return Session{}, ErrRefreshExpired
	}

	now = now.UTC()
	current.RevokedAt = &now
	current.ReplacedByHash = next.TokenHash
	m.sessions[tokenHash] = current

	next.UserID = current.UserID
	next.AppleSub = current.AppleSub
	next.FamilyID = current.FamilyID
	m.sessions[next.TokenHash] = cloneSession(next)
	return cloneSession(current), nil
}

func (m *Memory) RevokeRefreshSession(_ context.Context, tokenHash string, now time.Time) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	current, ok := m.sessions[tokenHash]
	if !ok {
		return nil
	}
	if current.FamilyID == "" {
		if current.RevokedAt == nil {
			now = now.UTC()
			current.RevokedAt = &now
			m.sessions[tokenHash] = current
		}
		return nil
	}
	m.revokeFamilyLocked(current.FamilyID, now)
	return nil
}

func (m *Memory) RevokeSessionFamily(_ context.Context, familyID string, now time.Time) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.revokeFamilyLocked(familyID, now)
	return nil
}

func (m *Memory) revokeFamilyLocked(familyID string, now time.Time) {
	now = now.UTC()
	for hash, session := range m.sessions {
		if session.FamilyID != familyID || session.RevokedAt != nil {
			continue
		}
		session.RevokedAt = &now
		m.sessions[hash] = session
	}
}

func (m *Memory) ResolveOrCreateAppleUser(_ context.Context, appleSub, claimUserID string) (string, error) {
	appleSub, claimUserID, err := normalizeAppleProvision(appleSub, claimUserID)
	if err != nil {
		return "", err
	}

	m.mu.Lock()
	defer m.mu.Unlock()

	hash := AppleSubHash(appleSub)
	if rec, ok := m.appleIdentities[hash]; ok {
		return rec.UserID, nil
	}

	now := time.Now().UTC()
	userID := AutoProvisionedAppleUserID(appleSub)
	if claimUserID != "" {
		if _, claimed := m.appleClaims[claimUserID]; !claimed {
			m.appleClaims[claimUserID] = AppleIdentityClaim{
				AppleSubHash: hash,
				UserID:       claimUserID,
				CreatedAt:    now,
			}
			userID = claimUserID
		}
	}
	m.appleIdentities[hash] = AppleIdentity{
		AppleSub:  appleSub,
		UserID:    userID,
		CreatedAt: now,
	}
	return userID, nil
}

func (m *Memory) LookupAppleUser(_ context.Context, appleSub string) (string, bool, error) {
	appleSub = strings.TrimSpace(appleSub)
	if appleSub == "" {
		return "", false, ErrAppleSubjectRequired
	}

	m.mu.Lock()
	defer m.mu.Unlock()

	rec, ok := m.appleIdentities[AppleSubHash(appleSub)]
	if !ok {
		return "", false, nil
	}
	return rec.UserID, true, nil
}

// RemoveAppleIdentity deletes a stored Apple mapping. Tests use this to simulate revocation.
func (m *Memory) RemoveAppleIdentity(appleSub string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.appleIdentities, AppleSubHash(strings.TrimSpace(appleSub)))
}

// RemapAppleIdentity overwrites the user id for an existing Apple mapping.
func (m *Memory) RemapAppleIdentity(appleSub, userID string) {
	m.mu.Lock()
	defer m.mu.Unlock()

	hash := AppleSubHash(strings.TrimSpace(appleSub))
	rec, ok := m.appleIdentities[hash]
	if !ok {
		return
	}
	rec.UserID = userID
	m.appleIdentities[hash] = rec
}

func (m *Memory) Ping(context.Context) error { return nil }

func (m *Memory) Close() error { return nil }

func clonePost(p model.Post) model.Post {
	if p.Tags != nil {
		tags := make([]string, len(p.Tags))
		copy(tags, p.Tags)
		p.Tags = tags
	} else {
		p.Tags = []string{}
	}
	if p.MediaURLs != nil {
		media := make([]string, len(p.MediaURLs))
		copy(media, p.MediaURLs)
		p.MediaURLs = media
	}
	if p.ExpiresAt != nil {
		p.ExpiresAt = model.TimePtr(*p.ExpiresAt)
	}
	return p
}

func cloneInstructions(in model.Instructions) model.Instructions {
	out := in
	if in.UpdatedAt != nil {
		out.UpdatedAt = model.TimePtr(*in.UpdatedAt)
	}
	if in.LastRefreshRequestedAt != nil {
		out.LastRefreshRequestedAt = model.TimePtr(*in.LastRefreshRequestedAt)
	}
	return out
}
