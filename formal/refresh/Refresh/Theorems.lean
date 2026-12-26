import Refresh.Model

namespace Refresh

theorem lookup_upsert_eq (w : World) (user : UserId) (st : UserState) :
    lookup (upsert w user st) user = st := by
  simp [lookup, upsert]

theorem lookup_upsert_ne (w : World) (user other : UserId) (st : UserState)
    (h : other ≠ user) :
    lookup (upsert w user st) other = lookup w other := by
  simp [lookup, upsert, h]

/-! ### Cooldown enforcement -/

theorem tryStartRefresh_denied_before_cooldown
    (w : World) (user : UserId) (now cooldown last : Int)
    (hlast : (lookup w user).lastRefresh = some last)
    (hbefore : now < last + cooldown) :
    tryStartRefresh w user now cooldown =
      (w, .denied (cooldown - (now - last))) := by
  have helapsed : now - last < cooldown := by omega
  simp [tryStartRefresh, hlast, helapsed]

theorem tryStartRefresh_denied_keeps_state
    (w : World) (user : UserId) (now cooldown last : Int)
    (hlast : (lookup w user).lastRefresh = some last)
    (hbefore : now < last + cooldown) :
    (tryStartRefresh w user now cooldown).1 = w := by
  simp [tryStartRefresh_denied_before_cooldown w user now cooldown last hlast hbefore]

theorem tryStartRefresh_denied_retry_after
    (w : World) (user : UserId) (now cooldown last : Int)
    (hlast : (lookup w user).lastRefresh = some last)
    (hbefore : now < last + cooldown) :
    (tryStartRefresh w user now cooldown).2 = .denied (last + cooldown - now) := by
  have hretry : cooldown - (now - last) = last + cooldown - now := by omega
  simp [tryStartRefresh_denied_before_cooldown w user now cooldown last hlast hbefore, hretry]

theorem tryStartRefresh_allowed_when_unset
    (w : World) (user : UserId) (now cooldown : Int)
    (hunset : (lookup w user).lastRefresh = none) :
    tryStartRefresh w user now cooldown =
      (upsert w user { lastRefresh := some now }, .allowed) := by
  simp [tryStartRefresh, hunset]

theorem tryStartRefresh_allowed_at_or_after_expiry
    (w : World) (user : UserId) (now cooldown last : Int)
    (hlast : (lookup w user).lastRefresh = some last)
    (hexpired : last + cooldown ≤ now) :
    tryStartRefresh w user now cooldown =
      (upsert w user { lastRefresh := some now }, .allowed) := by
  have hnot : ¬ now - last < cooldown := by omega
  simp [tryStartRefresh, hlast, hnot]

theorem second_start_blocked_during_cooldown
    (w : World) (user : UserId) (startedAt now cooldown : Int)
    (hunset : (lookup w user).lastRefresh = none)
    (hwindow : now < startedAt + cooldown) :
    let w' := (tryStartRefresh w user startedAt cooldown).1
    (tryStartRefresh w' user now cooldown).2 =
      .denied (startedAt + cooldown - now) := by
  intro w'
  have hw' : w' = upsert w user { lastRefresh := some startedAt } := by
    simp [w', tryStartRefresh_allowed_when_unset w user startedAt cooldown hunset]
  have hlast : (lookup w' user).lastRefresh = some startedAt := by
    simp [hw', lookup_upsert_eq]
  simp [tryStartRefresh_denied_retry_after w' user now cooldown startedAt hlast hwindow]

theorem start_at_expiry_is_allowed
    (w : World) (user : UserId) (startedAt cooldown : Int)
    (hunset : (lookup w user).lastRefresh = none) :
    let w' := (tryStartRefresh w user startedAt cooldown).1
    (tryStartRefresh w' user (startedAt + cooldown) cooldown).2 = .allowed := by
  intro w'
  have hw' : w' = upsert w user { lastRefresh := some startedAt } := by
    simp [w', tryStartRefresh_allowed_when_unset w user startedAt cooldown hunset]
  have hlast : (lookup w' user).lastRefresh = some startedAt := by
    simp [hw', lookup_upsert_eq]
  have hexpired : startedAt + cooldown ≤ startedAt + cooldown := by omega
  simp [tryStartRefresh_allowed_at_or_after_expiry
    w' user (startedAt + cooldown) cooldown startedAt hlast hexpired]

/-! ### Rollback safety -/

theorem abortRefresh_matching_clears
    (w : World) (user : UserId) (claimedAt : Int)
    (hmatch : (lookup w user).lastRefresh = some claimedAt) :
    (lookup (abortRefresh w user claimedAt) user).lastRefresh = none := by
  simp [abortRefresh, hmatch, lookup_upsert_eq]

theorem abortRefresh_mismatch_preserves_world
    (w : World) (user : UserId) (claimedAt : Int)
    (hmismatch : (lookup w user).lastRefresh ≠ some claimedAt) :
    abortRefresh w user claimedAt = w := by
  cases hlast : (lookup w user).lastRefresh with
  | none =>
    simp [abortRefresh, hlast]
  | some last =>
    have hne : last ≠ claimedAt := by
      intro heq
      apply hmismatch
      simp [hlast, heq]
    simp [abortRefresh, hlast, hne]

theorem abortRefresh_never_clobbers_newer
    (w : World) (user : UserId) (claimedAt newer : Int)
    (hlast : (lookup w user).lastRefresh = some newer)
    (hnewer : newer ≠ claimedAt) :
    (lookup (abortRefresh w user claimedAt) user).lastRefresh = some newer := by
  have hmismatch : (lookup w user).lastRefresh ≠ some claimedAt := by
    simp [hlast, hnewer]
  simp [abortRefresh_mismatch_preserves_world w user claimedAt hmismatch, hlast]

theorem abortRefresh_after_start_from_unset
    (w : World) (user other : UserId) (now cooldown : Int)
    (hunset : (lookup w user).lastRefresh = none) :
    lookup
        (abortRefresh (tryStartRefresh w user now cooldown).1 user now)
        other =
      lookup w other := by
  have hstarted :
      (tryStartRefresh w user now cooldown).1 =
        upsert w user { lastRefresh := some now } := by
    simp [tryStartRefresh_allowed_when_unset w user now cooldown hunset]
  have hmatch :
      (lookup (tryStartRefresh w user now cooldown).1 user).lastRefresh = some now := by
    simp [hstarted, lookup_upsert_eq]
  have habort :
      abortRefresh (tryStartRefresh w user now cooldown).1 user now =
        upsert (tryStartRefresh w user now cooldown).1 user { lastRefresh := none } := by
    simp [abortRefresh, hmatch]
  by_cases hother : other = user
  · subst hother
    have hcleared :
        lookup
            (abortRefresh (tryStartRefresh w other now cooldown).1 other now)
            other =
          { lastRefresh := none } := by
      simp [habort, lookup_upsert_eq]
    have horig : lookup w other = { lastRefresh := none } := by
      cases hst : lookup w other with
      | mk last =>
        simp [hst] at hunset
        simp [hunset]
    exact hcleared.trans horig.symm
  · have h1 :
        lookup (abortRefresh (tryStartRefresh w user now cooldown).1 user now) other =
          lookup (tryStartRefresh w user now cooldown).1 other := by
      simp [habort, lookup_upsert_ne _ user other { lastRefresh := none } hother]
    have h2 :
        lookup (tryStartRefresh w user now cooldown).1 other = lookup w other := by
      simp [hstarted, lookup_upsert_ne w user other { lastRefresh := some now } hother]
    exact h1.trans h2

/-! ### Multi-user isolation -/

theorem tryStartRefresh_isolates
    (w : World) (user other : UserId) (now cooldown : Int)
    (hneq : other ≠ user) :
    lookup (tryStartRefresh w user now cooldown).1 other = lookup w other := by
  cases hlast : (lookup w user).lastRefresh with
  | none =>
    simp [tryStartRefresh, hlast, lookup_upsert_ne w user other _ hneq]
  | some last =>
    by_cases helapsed : now - last < cooldown
    · simp [tryStartRefresh, hlast, helapsed]
    · simp [tryStartRefresh, hlast, helapsed, lookup_upsert_ne w user other _ hneq]

theorem abortRefresh_isolates
    (w : World) (user other : UserId) (claimedAt : Int)
    (hneq : other ≠ user) :
    lookup (abortRefresh w user claimedAt) other = lookup w other := by
  cases hlast : (lookup w user).lastRefresh with
  | none =>
    simp [abortRefresh, hlast]
  | some last =>
    by_cases hmatch : last = claimedAt
    · simp [abortRefresh, hlast, hmatch, lookup_upsert_ne w user other _ hneq]
    · simp [abortRefresh, hlast, hmatch]

theorem userA_start_does_not_change_userB
    (w : World) (userA userB : UserId) (now cooldown : Int)
    (hneq : userA ≠ userB) :
    lookup (tryStartRefresh w userA now cooldown).1 userB = lookup w userB :=
  tryStartRefresh_isolates w userA userB now cooldown hneq.symm

theorem userA_abort_does_not_change_userB
    (w : World) (userA userB : UserId) (claimedAt : Int)
    (hneq : userA ≠ userB) :
    lookup (abortRefresh w userA claimedAt) userB = lookup w userB :=
  abortRefresh_isolates w userA userB claimedAt hneq.symm

/-! ### retry_at / cooldown_seconds consistency -/

theorem retryAt_none_when_unset
    (st : UserState) (now cooldown : Int)
    (hunset : st.lastRefresh = none) :
    retryAt st now cooldown = none := by
  simp [retryAt, hunset]

theorem retryAt_some_during_cooldown
    (last now cooldown : Int)
    (hbefore : now < last + cooldown) :
    retryAt { lastRefresh := some last } now cooldown = some (last + cooldown) := by
  simp [retryAt, hbefore]

theorem retryAt_none_at_or_after_expiry
    (last now cooldown : Int)
    (hexpired : last + cooldown ≤ now) :
    retryAt { lastRefresh := some last } now cooldown = none := by
  have hnot : ¬ now < last + cooldown := by omega
  simp [retryAt, hnot]

theorem denied_start_retry_at_matches_last_plus_cooldown
    (w : World) (user : UserId) (now cooldown last : Int)
    (hlast : (lookup w user).lastRefresh = some last)
    (hbefore : now < last + cooldown) :
    retryAt (lookup (tryStartRefresh w user now cooldown).1 user) now cooldown =
      some (last + cooldown) := by
  have hkeep := tryStartRefresh_denied_keeps_state w user now cooldown last hlast hbefore
  have hst : lookup w user = { lastRefresh := some last } := by
    cases hlu : lookup w user
    simp_all
  simp [hkeep, hst, retryAt_some_during_cooldown last now cooldown hbefore]

theorem denied_retry_after_plus_now_eq_retry_at
    (now cooldown last : Int) :
    now + (last + cooldown - now) = last + cooldown := by
  omega

theorem denied_retry_after_positive
    (now cooldown last : Int)
    (hbefore : now < last + cooldown) :
    0 < last + cooldown - now := by
  omega

theorem snapshot_retry_after_during_cooldown
    (last now cooldown : Int)
    (hbefore : now < last + cooldown) :
    snapshotRetryAfter { lastRefresh := some last } now cooldown =
      some (last + cooldown - now) := by
  have helapsed : now - last < cooldown := by omega
  have hretry : cooldown - (now - last) = last + cooldown - now := by omega
  simp [snapshotRetryAfter, helapsed, hretry]

theorem retryAt_some_implies_start_denied
    (w : World) (user : UserId) (now cooldown last expiry : Int)
    (hlast : (lookup w user).lastRefresh = some last)
    (hretry : retryAt (lookup w user) now cooldown = some expiry) :
    (tryStartRefresh w user now cooldown).2 =
      .denied (cooldown - (now - last)) := by
  have hbefore : now < last + cooldown := by
    simp [retryAt, hlast] at hretry
    by_cases h : now < last + cooldown
    · exact h
    · simp [h] at hretry
  simp [tryStartRefresh_denied_before_cooldown w user now cooldown last hlast hbefore]

theorem cooldownSeconds_at_least_one (cooldownNs : Int) :
    1 ≤ cooldownSeconds cooldownNs := by
  unfold cooldownSeconds
  by_cases hlt : cooldownNs / 1000000000 < 1
  · simp [hlt]
  · simp [hlt]
    omega

theorem retryAfterSeconds_at_least_one_when_positive
    (retryAfterNs : Int) (hpos : 0 < retryAfterNs) :
    1 ≤ retryAfterSeconds retryAfterNs := by
  unfold retryAfterSeconds
  by_cases hlt : retryAfterNs / 1000000000 < 1
  · simp [hpos, hlt]
  · simp [hpos, hlt]
    omega

theorem cooldown_seconds_default_five_minutes :
    cooldownSeconds (5 * 60 * 1000000000) = 300 := by
  decide

theorem retry_after_seconds_truncates_and_bumps :
    retryAfterSeconds 1500000000 = 1 ∧
      retryAfterSeconds 500000000 = 1 ∧
      retryAfterSeconds 0 = 0 := by
  decide

end Refresh
