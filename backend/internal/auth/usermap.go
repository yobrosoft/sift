package auth

import (
	"errors"
	"strings"
)

var ErrAppleUserMap = errors.New("SIFT_APPLE_USER_MAP is malformed")

// ParseAppleUserMap parses comma-separated <apple_sub>=<user_id> entries.
// An empty input yields a nil map. Malformed entries fail closed.
func ParseAppleUserMap(raw string) (map[string]string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil, nil
	}
	out := make(map[string]string)
	for _, part := range strings.Split(raw, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			return nil, ErrAppleUserMap
		}
		sub, userID, ok := strings.Cut(part, "=")
		if !ok {
			return nil, ErrAppleUserMap
		}
		sub = strings.TrimSpace(sub)
		userID = strings.TrimSpace(userID)
		if sub == "" || userID == "" || strings.Contains(userID, "/") {
			return nil, ErrAppleUserMap
		}
		if _, exists := out[sub]; exists {
			return nil, ErrAppleUserMap
		}
		out[sub] = userID
	}
	return out, nil
}
