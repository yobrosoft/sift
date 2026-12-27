package store

import (
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
)

func sampleLead(id, kind, value string, weight float64, expires time.Time) model.Lead {
	return model.Lead{ID: id, Kind: kind, Value: value, Weight: weight, ExpiresAt: expires}
}

func TestMemoryLeadsReplaceAndRead(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 27, 6, 48, 0, 0, time.UTC)
	mem := NewMemory()
	mem.SetNow(func() time.Time { return now })

	empty, err := mem.GetLeads(t.Context(), "joel")
	if err != nil {
		t.Fatal(err)
	}
	if len(empty.Leads) != 0 || empty.UpdatedAt != nil {
		t.Fatalf("empty leads = %+v", empty)
	}

	first := []model.Lead{
		sampleLead("xHandle:@ada", model.LeadKindXHandle, "@ada", 0.9, now.Add(24*time.Hour)),
		sampleLead("topicQuery:lean 4", model.LeadKindTopicQuery, "lean 4", 0.4, now.Add(24*time.Hour)),
	}
	saved, err := mem.PutLeads(t.Context(), "joel", first, now)
	if err != nil {
		t.Fatal(err)
	}
	if len(saved.Leads) != 2 || saved.UpdatedAt == nil || !saved.UpdatedAt.Equal(now) {
		t.Fatalf("saved = %+v", saved)
	}

	first[0].Value = "@mutated"
	got, err := mem.GetLeads(t.Context(), "joel")
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Leads) != 2 || got.Leads[0].Value != "@ada" {
		t.Fatalf("stored leads mutated by caller: %+v", got.Leads)
	}

	replaced, err := mem.PutLeads(t.Context(), "joel", []model.Lead{
		sampleLead("xHandle:@bob", model.LeadKindXHandle, "@bob", 0.7, now.Add(time.Hour)),
	}, now.Add(time.Minute))
	if err != nil {
		t.Fatal(err)
	}
	if len(replaced.Leads) != 1 || replaced.Leads[0].Value != "@bob" {
		t.Fatalf("replaced = %+v", replaced.Leads)
	}
}

func TestMemoryLeadsUserIsolation(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 27, 6, 48, 0, 0, time.UTC)
	mem := NewMemory()
	mem.SetNow(func() time.Time { return now })

	if _, err := mem.PutLeads(t.Context(), "joel", []model.Lead{
		sampleLead("xHandle:@ada", model.LeadKindXHandle, "@ada", 1, now.Add(time.Hour)),
	}, now); err != nil {
		t.Fatal(err)
	}
	if _, err := mem.PutLeads(t.Context(), "nicole", []model.Lead{
		sampleLead("xHandle:@grace", model.LeadKindXHandle, "@grace", 1, now.Add(time.Hour)),
	}, now); err != nil {
		t.Fatal(err)
	}

	joel, err := mem.GetLeads(t.Context(), "joel")
	if err != nil {
		t.Fatal(err)
	}
	if len(joel.Leads) != 1 || joel.Leads[0].Value != "@ada" {
		t.Fatalf("joel leads = %+v", joel.Leads)
	}
	nicole, err := mem.GetLeads(t.Context(), "nicole")
	if err != nil {
		t.Fatal(err)
	}
	if len(nicole.Leads) != 1 || nicole.Leads[0].Value != "@grace" {
		t.Fatalf("nicole leads = %+v", nicole.Leads)
	}

	if _, err := mem.PutLeads(t.Context(), "nicole", []model.Lead{}, now.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	joel, err = mem.GetLeads(t.Context(), "joel")
	if err != nil {
		t.Fatal(err)
	}
	if len(joel.Leads) != 1 || joel.Leads[0].Value != "@ada" {
		t.Fatalf("nicole overwrite leaked into joel: %+v", joel.Leads)
	}
}

func TestMemoryLeadsFilterExpiredOnRead(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 27, 6, 48, 0, 0, time.UTC)
	mem := NewMemory()
	mem.SetNow(func() time.Time { return now })

	if _, err := mem.PutLeads(t.Context(), "joel", []model.Lead{
		sampleLead("live", model.LeadKindXHandle, "@ada", 0.8, now.Add(time.Hour)),
		sampleLead("expired", model.LeadKindTopicQuery, "crdt", 0.9, now),
		sampleLead("zero", model.LeadKindXHandle, "@bob", 0.7, time.Time{}),
	}, now); err != nil {
		t.Fatal(err)
	}

	got, err := mem.GetLeads(t.Context(), "joel")
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Leads) != 1 || got.Leads[0].ID != "live" {
		t.Fatalf("active leads = %+v", got.Leads)
	}

	mem.SetNow(func() time.Time { return now.Add(time.Hour) })
	got, err = mem.GetLeads(t.Context(), "joel")
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Leads) != 0 {
		t.Fatalf("leads after ttl = %+v, want none", got.Leads)
	}
}

func TestLeadsDocumentHelpersUsedByMemoryAndFirestore(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 27, 6, 48, 0, 0, time.UTC)
	stored := storedLeadsDocument([]model.Lead{
		sampleLead("live", model.LeadKindXHandle, "@ada", 0.8, now.Add(time.Hour)),
		sampleLead("expired", model.LeadKindTopicQuery, "crdt", 0.5, now.Add(-time.Second)),
	}, now)
	if stored.UpdatedAt == nil || !stored.UpdatedAt.Equal(now) {
		t.Fatalf("updated_at = %v", stored.UpdatedAt)
	}

	active := activeLeadsDocument(stored, now)
	if len(active.Leads) != 1 || active.Leads[0].ID != "live" {
		t.Fatalf("firestore/memory active filter = %+v", active.Leads)
	}

	active.Leads[0].Value = "@mutated"
	if stored.Leads[0].Value != "@ada" {
		t.Fatal("activeLeadsDocument mutated stored firestore/memory document")
	}

	empty := storedLeadsDocument(nil, now)
	if empty.Leads == nil || len(empty.Leads) != 0 {
		t.Fatalf("nil leads stored as %#v, want empty slice", empty.Leads)
	}
}

func TestFirestoreLeadsPathIsUserScoped(t *testing.T) {
	t.Parallel()

	if got := leadsDocumentPath("joel"); got != "users/joel/config/leads" {
		t.Fatalf("path = %q", got)
	}
	if got := leadsDocumentPath("nicole"); got != "users/nicole/config/leads" {
		t.Fatalf("path = %q", got)
	}
	if leadsDocumentPath("joel") == leadsDocumentPath("nicole") {
		t.Fatal("lead documents must be isolated by user_id")
	}
}
