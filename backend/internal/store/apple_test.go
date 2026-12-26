package store

import (
	"sync"
	"testing"
)

func TestMemoryAppleClaimThenIsolatedUser(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	first, err := mem.ResolveOrCreateAppleUser(t.Context(), "sub-a", "joel")
	if err != nil {
		t.Fatal(err)
	}
	if first != "joel" {
		t.Fatalf("first user_id = %q, want joel", first)
	}

	second, err := mem.ResolveOrCreateAppleUser(t.Context(), "sub-b", "joel")
	if err != nil {
		t.Fatal(err)
	}
	wantSecond := AutoProvisionedAppleUserID("sub-b")
	if second != wantSecond {
		t.Fatalf("second user_id = %q, want %q", second, wantSecond)
	}
	if second == "joel" {
		t.Fatal("second apple subject stole the claimed user id")
	}

	again, err := mem.ResolveOrCreateAppleUser(t.Context(), "sub-a", "joel")
	if err != nil {
		t.Fatal(err)
	}
	if again != "joel" {
		t.Fatalf("repeat user_id = %q, want joel", again)
	}

	got, found, err := mem.LookupAppleUser(t.Context(), "sub-a")
	if err != nil || !found || got != "joel" {
		t.Fatalf("lookup = %q found=%v err=%v", got, found, err)
	}
}

func TestMemoryAppleConcurrentClaim(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	const n = 16
	subs := make([]string, n)
	ids := make([]string, n)
	errs := make([]error, n)

	var start sync.WaitGroup
	var done sync.WaitGroup
	start.Add(1)
	done.Add(n)
	for i := 0; i < n; i++ {
		subs[i] = "concurrent-sub-" + string(rune('a'+i))
		go func(i int) {
			defer done.Done()
			start.Wait()
			ids[i], errs[i] = mem.ResolveOrCreateAppleUser(t.Context(), subs[i], "joel")
		}(i)
	}
	start.Done()
	done.Wait()

	claimed := 0
	seen := make(map[string]string, n)
	for i := 0; i < n; i++ {
		if errs[i] != nil {
			t.Fatal(errs[i])
		}
		if ids[i] == "joel" {
			claimed++
		} else if ids[i] != AutoProvisionedAppleUserID(subs[i]) {
			t.Fatalf("sub %q got unexpected user_id %q", subs[i], ids[i])
		}
		if prev, ok := seen[ids[i]]; ok {
			t.Fatalf("user_id %q assigned to both %q and %q", ids[i], prev, subs[i])
		}
		seen[ids[i]] = subs[i]
	}
	if claimed != 1 {
		t.Fatalf("claimed joel %d times, want 1", claimed)
	}
}

func TestMemoryAppleLookupMissingAndRemoved(t *testing.T) {
	t.Parallel()

	mem := NewMemory()
	if _, found, err := mem.LookupAppleUser(t.Context(), "missing"); err != nil || found {
		t.Fatalf("missing lookup found=%v err=%v", found, err)
	}
	if _, err := mem.ResolveOrCreateAppleUser(t.Context(), "sub-a", ""); err != nil {
		t.Fatal(err)
	}
	mem.RemoveAppleIdentity("sub-a")
	if _, found, err := mem.LookupAppleUser(t.Context(), "sub-a"); err != nil || found {
		t.Fatalf("removed lookup found=%v err=%v", found, err)
	}
}
