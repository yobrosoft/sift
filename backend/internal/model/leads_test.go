package model

import (
	"encoding/json"
	"reflect"
	"testing"
	"time"
)

func TestAllowedLeadKindsRejectsUnknown(t *testing.T) {
	t.Parallel()

	if _, ok := AllowedLeadKinds[LeadKindXHandle]; !ok {
		t.Fatal("AllowedLeadKinds missing xHandle")
	}
	if _, ok := AllowedLeadKinds[LeadKindTopicQuery]; !ok {
		t.Fatal("AllowedLeadKinds missing topicQuery")
	}
	for _, kind := range []string{"rssFeed", "githubRepo", "youtubeChannel", "engagement", ""} {
		if _, ok := AllowedLeadKinds[kind]; ok {
			t.Fatalf("AllowedLeadKinds should reject %q", kind)
		}
	}
}

func TestLeadsJSONEmptyAndTimestamps(t *testing.T) {
	t.Parallel()

	raw, err := json.Marshal(Leads{})
	if err != nil {
		t.Fatal(err)
	}
	var decoded map[string]any
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatal(err)
	}
	leads, ok := decoded["leads"].([]any)
	if !ok || len(leads) != 0 {
		t.Fatalf("leads = %#v, want empty array", decoded["leads"])
	}
	if decoded["updated_at"] != nil {
		t.Fatalf("updated_at = %#v, want null", decoded["updated_at"])
	}

	expires := time.Date(2027, 1, 2, 1, 0, 0, 0, time.UTC)
	updated := time.Date(2026, 12, 27, 6, 48, 0, 0, time.UTC)
	raw, err = json.Marshal(Leads{
		Leads: []Lead{{
			ID:        "xHandle:@ada",
			Kind:      LeadKindXHandle,
			Value:     "@ada",
			Weight:    0.85,
			ExpiresAt: expires,
		}},
		UpdatedAt: &updated,
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatal(err)
	}
	if decoded["updated_at"] != "2026-12-27T06:48:00Z" {
		t.Fatalf("updated_at = %#v", decoded["updated_at"])
	}
	items := decoded["leads"].([]any)
	item := items[0].(map[string]any)
	if item["expires_at"] != "2027-01-02T01:00:00Z" {
		t.Fatalf("expires_at = %#v", item["expires_at"])
	}
}

func TestLeadFirestoreTagsMatchJSON(t *testing.T) {
	t.Parallel()

	want := map[string]string{
		"ID":        `json:"id" firestore:"id"`,
		"Kind":      `json:"kind" firestore:"kind"`,
		"Value":     `json:"value" firestore:"value"`,
		"Weight":    `json:"weight" firestore:"weight"`,
		"ExpiresAt": `json:"expires_at" firestore:"expires_at"`,
	}
	typ := reflect.TypeOf(Lead{})
	for name, tag := range want {
		field, ok := typ.FieldByName(name)
		if !ok {
			t.Fatalf("Lead missing field %s", name)
		}
		if string(field.Tag) != tag {
			t.Fatalf("%s tag = %q, want %q", name, field.Tag, tag)
		}
	}
}

func TestFilterActiveLeadsDropsExpiredAndZeroExpiry(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 27, 6, 48, 0, 0, time.UTC)
	got := FilterActiveLeads([]Lead{
		{ID: "live", ExpiresAt: now.Add(time.Hour)},
		{ID: "expired", ExpiresAt: now},
		{ID: "zero"},
		{ID: "later", ExpiresAt: now.Add(time.Minute)},
	}, now)
	if len(got) != 2 || got[0].ID != "live" || got[1].ID != "later" {
		t.Fatalf("active leads = %+v", got)
	}
}
