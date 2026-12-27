package store

import (
	"context"
	"os"
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
)

func TestFirestoreLeadsIsolationAndTTL(t *testing.T) {
	if os.Getenv("FIRESTORE_EMULATOR_HOST") == "" {
		t.Skip("FIRESTORE_EMULATOR_HOST is not set")
	}

	ctx := context.Background()
	projectID := os.Getenv("SIFT_GCP_PROJECT")
	if projectID == "" {
		projectID = "sift-test"
	}
	fs, err := NewFirestore(ctx, projectID, "")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = fs.Close() })

	now := time.Date(2026, 12, 27, 6, 48, 0, 0, time.UTC)
	fs.SetNow(func() time.Time { return now })

	if _, err := fs.PutLeads(ctx, "joel", []model.Lead{
		sampleLead("live", model.LeadKindXHandle, "@ada", 0.9, now.Add(time.Hour)),
		sampleLead("expired", model.LeadKindTopicQuery, "crdt", 0.4, now),
	}, now); err != nil {
		t.Fatal(err)
	}
	if _, err := fs.PutLeads(ctx, "nicole", []model.Lead{
		sampleLead("nicole", model.LeadKindXHandle, "@grace", 0.8, now.Add(time.Hour)),
	}, now); err != nil {
		t.Fatal(err)
	}

	joel, err := fs.GetLeads(ctx, "joel")
	if err != nil {
		t.Fatal(err)
	}
	if len(joel.Leads) != 1 || joel.Leads[0].Value != "@ada" {
		t.Fatalf("joel firestore leads = %+v", joel.Leads)
	}

	nicole, err := fs.GetLeads(ctx, "nicole")
	if err != nil {
		t.Fatal(err)
	}
	if len(nicole.Leads) != 1 || nicole.Leads[0].Value != "@grace" {
		t.Fatalf("nicole firestore leads = %+v", nicole.Leads)
	}

	if _, err := fs.PutLeads(ctx, "nicole", nil, now.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	joel, err = fs.GetLeads(ctx, "joel")
	if err != nil {
		t.Fatal(err)
	}
	if len(joel.Leads) != 1 || joel.Leads[0].Value != "@ada" {
		t.Fatalf("nicole firestore overwrite leaked into joel: %+v", joel.Leads)
	}

	fs.SetNow(func() time.Time { return now.Add(time.Hour) })
	joel, err = fs.GetLeads(ctx, "joel")
	if err != nil {
		t.Fatal(err)
	}
	if len(joel.Leads) != 0 {
		t.Fatalf("firestore leads after ttl = %+v, want none", joel.Leads)
	}
}
