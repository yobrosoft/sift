/-
Refresh-token issuance, rotation, reuse detection, expiry, and logout.

Semantics match the Go backend:
- API `issueSession` / `handleAppleAuth`
- API `handleAuthRefresh` and store `RotateRefreshSession`
- API `handleAuthLogout` and store `RevokeRefreshSession` (family revocation)
- Store `RevokeSessionFamily` on reuse of a rotated or revoked token

Timestamps and durations are integer nanoseconds, matching Go `time.Time` /
`time.Duration` arithmetic used by the store. A token is live at `now` when
`now < expiresAt`, matching `ExpiresAt.After(now)`.
-/

namespace Auth

abbrev TokenId := String
abbrev UserId := String
abbrev FamilyId := String

structure Session where
  token : TokenId
  user : UserId
  family : FamilyId
  expiresAt : Int
  revokedAt : Option Int
  replacedBy : Option TokenId
  deriving DecidableEq, Repr, Inhabited

/-- Store `Session.revoked`: `revoked_at` set or `replaced_by_hash` non-empty. -/
def isRevoked (s : Session) : Bool :=
  s.revokedAt.isSome || s.replacedBy.isSome

/-- Live refresh credential: not revoked and `now < expiresAt`. -/
def isLive (s : Session) (now : Int) : Bool :=
  !isRevoked s && decide (now < s.expiresAt)

/--
Finite session map. `lookup` is the store; `known` enumerates issued token ids
for family snapshots. Token ids are unique because lookup is a function.
-/
structure World where
  known : List TokenId
  lookup : TokenId → Option Session

def emptyWorld : World :=
  { known := [], lookup := fun _ => none }

def findSession (w : World) (tok : TokenId) : Option Session :=
  w.lookup tok

def tokenUsed (w : World) (tok : TokenId) : Bool :=
  (findSession w tok).isSome

def upsert (w : World) (s : Session) : World :=
  { known := if tokenUsed w s.token then w.known else s.token :: w.known
    lookup := fun tok => if tok = s.token then some s else w.lookup tok }

def stampRevoked (s : Session) (now : Int) : Session :=
  if s.revokedAt.isNone then { s with revokedAt := some now } else s

/--
Store `revokeFamilyLocked` / `revokeFamilyTx`: stamp `revoked_at` on every
session in `fam` whose `revoked_at` is still unset. Already-rotated tokens keep
their original timestamp and `replaced_by`.
-/
def revokeFamily (w : World) (fam : FamilyId) (now : Int) : World :=
  { known := w.known
    lookup := fun tok =>
      match w.lookup tok with
      | none => none
      | some s =>
        if s.family = fam then some (stampRevoked s now) else some s }

def familySessions (w : World) (fam : FamilyId) : List Session :=
  w.known.filterMap fun tok =>
    match w.lookup tok with
    | some s => if s.family = fam then some s else none
    | none => none

inductive IssueResult where
  | ok
  | duplicate
  deriving DecidableEq, Repr

inductive RefreshResult where
  | ok (user : UserId) (family : FamilyId)
  | unauthorized
  deriving DecidableEq, Repr

/--
API login / `CreateSession`: mint a live refresh token in `family` for `user`.
Duplicate token ids are rejected so the oracle stays a function of unique ids.
-/
def issue (w : World) (user : UserId) (fam : FamilyId) (tok : TokenId)
    (now ttl : Int) : World × IssueResult :=
  if tokenUsed w tok then
    (w, .duplicate)
  else
    (upsert w {
        token := tok
        user := user
        family := fam
        expiresAt := now + ttl
        revokedAt := none
        replacedBy := none
      },
      .ok)

/--
API `handleAuthRefresh` + store `RotateRefreshSession`:
- unknown token → unauthorized, world unchanged
- revoked or replaced token → revoke the whole family, unauthorized
- expired live token → unauthorized, world unchanged
- otherwise rotate: supersede `tok`, mint `newTok` in the same user/family
-/
def refresh (w : World) (tok newTok : TokenId) (now ttl : Int) :
    World × RefreshResult :=
  match findSession w tok with
  | none => (w, .unauthorized)
  | some cur =>
    if isRevoked cur then
      (revokeFamily w cur.family now, .unauthorized)
    else if !(decide (now < cur.expiresAt)) then
      (w, .unauthorized)
    else if tokenUsed w newTok || decide (newTok = tok) then
      (w, .unauthorized)
    else
      let superseded : Session :=
        { cur with revokedAt := some now, replacedBy := some newTok }
      let next : Session := {
        token := newTok
        user := cur.user
        family := cur.family
        expiresAt := now + ttl
        revokedAt := none
        replacedBy := none
      }
      (upsert (upsert w superseded) next, .ok cur.user cur.family)

/--
API logout / store `RevokeRefreshSession`: unknown tokens are a no-op success;
any known token, including an already-rotated or revoked one, revokes its family.
-/
def logout (w : World) (tok : TokenId) (now : Int) : World :=
  match findSession w tok with
  | none => w
  | some cur => revokeFamily w cur.family now

def canRefresh (w : World) (tok : TokenId) (now : Int) : Bool :=
  match findSession w tok with
  | none => false
  | some cur => isLive cur now

def familyRevoked (w : World) (fam : FamilyId) : Bool :=
  (familySessions w fam).all isRevoked

end Auth
