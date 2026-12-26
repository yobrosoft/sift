package auth

import "testing"

func TestValidateUserID(t *testing.T) {
	t.Parallel()

	for _, id := range []string{"joel", "u_0123456789abcdef01234567", "nicole"} {
		if err := ValidateUserID(id); err != nil {
			t.Fatalf("ValidateUserID(%q) = %v", id, err)
		}
	}
	for _, id := range []string{"", "joel/admin", ".", "..", "joel..admin", "__reserved__", string([]byte{0xff})} {
		if err := ValidateUserID(id); err == nil {
			t.Fatalf("ValidateUserID(%q) succeeded, want error", id)
		}
	}
}
