/-
Per-user refresh cooldown and webhook-failure rollback.

Semantics match the Go backend:
- `store.Memory.BeginRefresh` / `store.Firestore.BeginRefresh`
- `store.Memory.AbortRefresh` / `store.Firestore.AbortRefresh`
- API `retryAt`, `cooldownSeconds`, and cooldown `retry_after_seconds`

Timestamps and durations are integer nanoseconds, matching Go `time.Time` /
`time.Duration` arithmetic used by the store.
-/

namespace Refresh

abbrev UserId := String

structure UserState where
  lastRefresh : Option Int
  deriving DecidableEq, Repr, Inhabited

structure World where
  get : UserId → UserState

def emptyUser : UserState := { lastRefresh := none }

def emptyWorld : World := { get := fun _ => emptyUser }

def lookup (w : World) (user : UserId) : UserState :=
  w.get user

def upsert (w : World) (user : UserId) (st : UserState) : World :=
  { get := fun other => if other = user then st else w.get other }

inductive StartResult where
  | allowed
  | denied (retryAfterNs : Int)
  deriving DecidableEq, Repr

/-- Store `BeginRefresh`: allow when there is no timestamp, or elapsed >= cooldown. -/
def tryStartRefresh (w : World) (user : UserId) (now cooldown : Int) : World × StartResult :=
  match (lookup w user).lastRefresh with
  | none =>
    (upsert w user { lastRefresh := some now }, .allowed)
  | some last =>
    let elapsed := now - last
    if elapsed < cooldown then
      (w, .denied (cooldown - elapsed))
    else
      (upsert w user { lastRefresh := some now }, .allowed)

/--
Store `AbortRefresh`: clear the timestamp only when it still equals `claimedAt`.
A newer concurrent refresh is left untouched. Matching Go, rollback writes `none`
rather than reconstructing an overwritten earlier timestamp.
-/
def abortRefresh (w : World) (user : UserId) (claimedAt : Int) : World :=
  match (lookup w user).lastRefresh with
  | some last =>
    if last = claimedAt then
      upsert w user { lastRefresh := none }
    else
      w
  | none =>
    w

/--
API `retryAt`: `none` when there is no timestamp or `now` is at/after
`last + cooldown`; otherwise `some (last + cooldown)`.
-/
def retryAt (st : UserState) (now cooldown : Int) : Option Int :=
  match st.lastRefresh with
  | none => none
  | some last =>
    let expiry := last + cooldown
    if now < expiry then some expiry else none

/-- API `cooldownSeconds`: truncate toward zero, then clamp to a minimum of 1. -/
def cooldownSeconds (cooldownNs : Int) : Int :=
  let sec := cooldownNs / 1000000000
  if sec < 1 then 1 else sec

/--
API cooldown `retry_after_seconds`: truncate toward zero, then bump a positive
sub-second remainder up to 1.
-/
def retryAfterSeconds (retryAfterNs : Int) : Int :=
  let sec := retryAfterNs / 1000000000
  if retryAfterNs > 0 ∧ sec < 1 then 1 else sec

def snapshotRetryAfter (st : UserState) (now cooldown : Int) : Option Int :=
  match st.lastRefresh with
  | none => none
  | some last =>
    let elapsed := now - last
    if elapsed < cooldown then some (cooldown - elapsed) else none

end Refresh
