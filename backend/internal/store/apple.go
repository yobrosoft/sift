package store

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strings"
	"time"

	"github.com/yobrosoft/sift/backend/internal/auth"
)

var ErrAppleSubjectRequired = errors.New("apple subject is required")

// AppleIdentity is stored at apple_identities/{sha256(apple_sub)}.
type AppleIdentity struct {
	AppleSub  string    `json:"apple_sub" firestore:"apple_sub"`
	UserID    string    `json:"user_id" firestore:"user_id"`
	CreatedAt time.Time `json:"created_at" firestore:"created_at"`
}

// AppleIdentityClaim records the first successful claim of a reserved user id.
type AppleIdentityClaim struct {
	AppleSubHash string    `json:"apple_sub_hash" firestore:"apple_sub_hash"`
	UserID       string    `json:"user_id" firestore:"user_id"`
	CreatedAt    time.Time `json:"created_at" firestore:"created_at"`
}

// AppleSubHash returns the hex SHA-256 of appleSub for use as a document id.
func AppleSubHash(appleSub string) string {
	sum := sha256.Sum256([]byte(appleSub))
	return hex.EncodeToString(sum[:])
}

// AutoProvisionedAppleUserID returns a deterministic safe user id for appleSub.
func AutoProvisionedAppleUserID(appleSub string) string {
	sum := sha256.Sum256([]byte("sift-apple:" + appleSub))
	return "u_" + hex.EncodeToString(sum[:])[:24]
}

func normalizeAppleProvision(appleSub, claimUserID string) (string, string, error) {
	appleSub = strings.TrimSpace(appleSub)
	if appleSub == "" {
		return "", "", ErrAppleSubjectRequired
	}
	claimUserID = strings.TrimSpace(claimUserID)
	if claimUserID != "" {
		if err := auth.ValidateUserID(claimUserID); err != nil {
			return "", "", err
		}
	}
	return appleSub, claimUserID, nil
}
