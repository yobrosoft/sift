package auth

import (
	"errors"
	"strings"
	"unicode/utf8"
)

var ErrInvalidUserID = errors.New("user id is not a valid Firestore document id")

// ValidateUserID reports whether userID is a safe Sift user id and Firestore document id.
func ValidateUserID(userID string) error {
	if userID == "" || !utf8.ValidString(userID) {
		return ErrInvalidUserID
	}
	if len(userID) > 1500 {
		return ErrInvalidUserID
	}
	if strings.Contains(userID, "/") || userID == "." || userID == ".." || strings.Contains(userID, "..") {
		return ErrInvalidUserID
	}
	if strings.HasPrefix(userID, "__") && strings.HasSuffix(userID, "__") {
		return ErrInvalidUserID
	}
	return nil
}
