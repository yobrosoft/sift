package auth

import (
	"strings"
	"testing"
)

func TestParseAppleUserMap(t *testing.T) {
	t.Parallel()

	got, err := ParseAppleUserMap(" 001234.abcd=joel , 005678.efgh=nicole ")
	if err != nil {
		t.Fatal(err)
	}
	if got["001234.abcd"] != "joel" || got["005678.efgh"] != "nicole" {
		t.Fatalf("map = %#v", got)
	}

	empty, err := ParseAppleUserMap("  ")
	if err != nil {
		t.Fatal(err)
	}
	if empty != nil {
		t.Fatalf("empty map = %#v", empty)
	}
}

func TestParseAppleUserMapRejectsMalformed(t *testing.T) {
	t.Parallel()

	secret := "super-secret-apple-sub"
	cases := []string{
		"not-a-pair",
		"=joel",
		"sub=",
		"sub=joel,",
		"sub=joel,sub=nicole",
		"sub=joel/admin",
		secret + "=joel,broken",
	}
	for _, raw := range cases {
		_, err := ParseAppleUserMap(raw)
		if err == nil {
			t.Fatalf("expected error for %q", raw)
		}
		if strings.Contains(err.Error(), secret) {
			t.Fatal("parse error leaked a map value")
		}
	}
}
