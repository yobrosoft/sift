import Auth.Model

namespace Auth

/-! ### Lookup helpers -/

theorem findSession_empty (tok : TokenId) :
    findSession emptyWorld tok = none := by
  simp [findSession, emptyWorld]

theorem findSession_upsert_eq (w : World) (s : Session) :
    findSession (upsert w s) s.token = some s := by
  simp [findSession, upsert]

theorem findSession_upsert_ne (w : World) (s : Session) (tok : TokenId)
    (h : tok ≠ s.token) :
    findSession (upsert w s) tok = findSession w tok := by
  simp [findSession, upsert, h]

theorem tokenUsed_upsert_eq (w : World) (s : Session) :
    tokenUsed (upsert w s) s.token = true := by
  simp [tokenUsed, findSession_upsert_eq]

theorem stampRevoked_sets (s : Session) (now : Int)
    (h : s.revokedAt.isNone = true) :
    stampRevoked s now = { s with revokedAt := some now } := by
  simp [stampRevoked, h]

theorem stampRevoked_keeps (s : Session) (now : Int)
    (h : s.revokedAt.isNone = false) :
    stampRevoked s now = s := by
  simp [stampRevoked, h]

theorem isRevoked_stamp (s : Session) (now : Int) :
    isRevoked (stampRevoked s now) = true := by
  unfold stampRevoked isRevoked
  by_cases h : s.revokedAt.isNone = true
  · simp [h]
  · simp [h]
    cases hs : s.revokedAt <;> simp_all

theorem isRevoked_of_revokedAt (s : Session) (now : Int) :
    isRevoked { s with revokedAt := some now } = true := by
  simp [isRevoked]

theorem live_false_of_revoked (s : Session) (now : Int)
    (h : isRevoked s = true) :
    isLive s now = false := by
  simp [isLive, h]

theorem canRefresh_false_of_lookup_revoked
    (w : World) (tok : TokenId) (now : Int) (s : Session)
    (hfind : findSession w tok = some s)
    (hrev : isRevoked s = true) :
    canRefresh w tok now = false := by
  simp [canRefresh, hfind, live_false_of_revoked s now hrev]

theorem lookup_eq_find (w : World) (tok : TokenId) :
    w.lookup tok = findSession w tok := rfl

theorem findSession_revoke_other_family
    (w : World) (fam : FamilyId) (now : Int) (tok : TokenId) (s : Session)
    (hfind : findSession w tok = some s)
    (hfam : s.family ≠ fam) :
    findSession (revokeFamily w fam now) tok = some s := by
  simp [findSession] at hfind ⊢
  simp [revokeFamily, hfind, hfam]

theorem findSession_revoke_same_family
    (w : World) (fam : FamilyId) (now : Int) (tok : TokenId) (s : Session)
    (hfind : findSession w tok = some s)
    (hfam : s.family = fam) :
    findSession (revokeFamily w fam now) tok = some (stampRevoked s now) := by
  simp [findSession] at hfind ⊢
  simp [revokeFamily, hfind, hfam]

theorem findSession_revoke_none
    (w : World) (fam : FamilyId) (now : Int) (tok : TokenId)
    (hfind : findSession w tok = none) :
    findSession (revokeFamily w fam now) tok = none := by
  simp [findSession] at hfind ⊢
  simp [revokeFamily, hfind]

/-! ### Issuance -/

theorem issue_ok_upserts
    (w : World) (user : UserId) (fam : FamilyId) (tok : TokenId) (now ttl : Int)
    (hfresh : tokenUsed w tok = false) :
    issue w user fam tok now ttl =
      (upsert w {
          token := tok, user := user, family := fam,
          expiresAt := now + ttl, revokedAt := none, replacedBy := none
        },
        .ok) := by
  simp [issue, hfresh]

theorem issue_duplicate_keeps_world
    (w : World) (user : UserId) (fam : FamilyId) (tok : TokenId) (now ttl : Int)
    (hused : tokenUsed w tok = true) :
    issue w user fam tok now ttl = (w, .duplicate) := by
  simp [issue, hused]

theorem issue_makes_live
    (w : World) (user : UserId) (fam : FamilyId) (tok : TokenId) (now ttl : Int)
    (hfresh : tokenUsed w tok = false)
    (httl : 0 < ttl) :
    canRefresh (issue w user fam tok now ttl).1 tok now = true := by
  have hlt : now < now + ttl := Int.lt_add_of_pos_right now httl
  rw [issue_ok_upserts w user fam tok now ttl hfresh]
  simp [canRefresh, findSession, upsert, isLive, isRevoked, hlt]

theorem issue_records_user_and_family
    (w : World) (user : UserId) (fam : FamilyId) (tok : TokenId) (now ttl : Int)
    (hfresh : tokenUsed w tok = false) :
    findSession (issue w user fam tok now ttl).1 tok =
      some {
        token := tok, user := user, family := fam,
        expiresAt := now + ttl, revokedAt := none, replacedBy := none
      } := by
  rw [issue_ok_upserts w user fam tok now ttl hfresh]
  simp [findSession, upsert]

theorem issue_isolates_other_token
    (w : World) (user : UserId) (fam : FamilyId) (tok other : TokenId)
    (now ttl : Int)
    (hfresh : tokenUsed w tok = false)
    (hneq : other ≠ tok) :
    findSession (issue w user fam tok now ttl).1 other = findSession w other := by
  rw [issue_ok_upserts w user fam tok now ttl hfresh]
  exact findSession_upsert_ne w _ other hneq

/-! ### Rotation -/

theorem refresh_unknown
    (w : World) (tok newTok : TokenId) (now ttl : Int)
    (h : findSession w tok = none) :
    refresh w tok newTok now ttl = (w, .unauthorized) := by
  simp [refresh, h]

theorem refresh_reuse_revokes_family
    (w : World) (tok newTok : TokenId) (now ttl : Int) (cur : Session)
    (hfind : findSession w tok = some cur)
    (hrev : isRevoked cur = true) :
    refresh w tok newTok now ttl =
      (revokeFamily w cur.family now, .unauthorized) := by
  simp [refresh, hfind, hrev]

theorem refresh_expired_keeps_world
    (w : World) (tok newTok : TokenId) (now ttl : Int) (cur : Session)
    (hfind : findSession w tok = some cur)
    (hlive : isRevoked cur = false)
    (hexp : ¬ now < cur.expiresAt) :
    refresh w tok newTok now ttl = (w, .unauthorized) := by
  simp [refresh, hfind, hlive, hexp]

theorem refresh_ok_rotates
    (w : World) (tok newTok : TokenId) (now ttl : Int) (cur : Session)
    (hfind : findSession w tok = some cur)
    (hlive : isRevoked cur = false)
    (hnotexp : now < cur.expiresAt)
    (hfresh : tokenUsed w newTok = false)
    (hneq : newTok ≠ tok) :
    refresh w tok newTok now ttl =
      (upsert
          (upsert w { cur with revokedAt := some now, replacedBy := some newTok })
          { token := newTok, user := cur.user, family := cur.family,
            expiresAt := now + ttl, revokedAt := none, replacedBy := none },
        .ok cur.user cur.family) := by
  have hused : ¬ (tokenUsed w newTok = true ∨ newTok = tok) := by
    intro h
    cases h with
    | inl ht => simp [hfresh] at ht
    | inr he => exact hneq he
  simp [refresh, hfind, hlive, hnotexp, hused]

def supersededOf (cur : Session) (now : Int) (newTok : TokenId) : Session :=
  { cur with revokedAt := some now, replacedBy := some newTok }

def successorOf (cur : Session) (newTok : TokenId) (now ttl : Int) : Session :=
  { token := newTok, user := cur.user, family := cur.family,
    expiresAt := now + ttl, revokedAt := none, replacedBy := none }

theorem rotation_invalidates_superseded
    (w : World) (tok newTok : TokenId) (now ttl later : Int) (cur : Session)
    (hfind : findSession w tok = some cur)
    (hlive : isRevoked cur = false)
    (hnotexp : now < cur.expiresAt)
    (hfresh : tokenUsed w newTok = false)
    (hneq : newTok ≠ tok)
    (hcurtok : cur.token = tok) :
    canRefresh (refresh w tok newTok now ttl).1 tok later = false := by
  let superseded := supersededOf cur now newTok
  let next := successorOf cur newTok now ttl
  have href := refresh_ok_rotates w tok newTok now ttl cur hfind hlive hnotexp hfresh hneq
  have hne : tok ≠ newTok := Ne.symm hneq
  have htok : superseded.token = tok := by simp [superseded, supersededOf, hcurtok]
  have hlookup :
      findSession (upsert (upsert w superseded) next) tok = some superseded := by
    calc
      findSession (upsert (upsert w superseded) next) tok
          = findSession (upsert w superseded) tok :=
            findSession_upsert_ne _ next tok hne
      _ = findSession (upsert w superseded) superseded.token := by simp [htok]
      _ = some superseded := findSession_upsert_eq _ _
  have hrev : isRevoked superseded = true := by simp [superseded, supersededOf, isRevoked]
  have hworld : (refresh w tok newTok now ttl).1 = upsert (upsert w superseded) next := by
    simp [href, superseded, next, supersededOf, successorOf]
  rw [hworld]
  exact canRefresh_false_of_lookup_revoked _ tok later superseded hlookup hrev

theorem rotation_mints_live_successor
    (w : World) (tok newTok : TokenId) (now ttl : Int) (cur : Session)
    (hfind : findSession w tok = some cur)
    (hlive : isRevoked cur = false)
    (hnotexp : now < cur.expiresAt)
    (hfresh : tokenUsed w newTok = false)
    (hneq : newTok ≠ tok)
    (httl : 0 < ttl) :
    canRefresh (refresh w tok newTok now ttl).1 newTok now = true := by
  have href := refresh_ok_rotates w tok newTok now ttl cur hfind hlive hnotexp hfresh hneq
  have hlt : now < now + ttl := Int.lt_add_of_pos_right now httl
  rw [href]
  simp [canRefresh, findSession, upsert, isLive, isRevoked, hlt]

theorem rotation_preserves_user_and_family
    (w : World) (tok newTok : TokenId) (now ttl : Int) (cur : Session)
    (hfind : findSession w tok = some cur)
    (hlive : isRevoked cur = false)
    (hnotexp : now < cur.expiresAt)
    (hfresh : tokenUsed w newTok = false)
    (hneq : newTok ≠ tok) :
    (findSession (refresh w tok newTok now ttl).1 newTok).map (fun s => (s.user, s.family)) =
      some (cur.user, cur.family) := by
  have href := refresh_ok_rotates w tok newTok now ttl cur hfind hlive hnotexp hfresh hneq
  rw [href]
  simp [findSession, upsert]

theorem rotation_isolates_other_token
    (w : World) (tok newTok otherTok : TokenId) (now ttl : Int) (cur : Session)
    (hfind : findSession w tok = some cur)
    (hlive : isRevoked cur = false)
    (hnotexp : now < cur.expiresAt)
    (hfresh : tokenUsed w newTok = false)
    (hneq : newTok ≠ tok)
    (hotherTok : otherTok ≠ tok)
    (hotherNew : otherTok ≠ newTok)
    (hcurtok : cur.token = tok) :
    findSession (refresh w tok newTok now ttl).1 otherTok = findSession w otherTok := by
  let superseded := supersededOf cur now newTok
  let next := successorOf cur newTok now ttl
  have href := refresh_ok_rotates w tok newTok now ttl cur hfind hlive hnotexp hfresh hneq
  have hsup : superseded.token = tok := by simp [superseded, supersededOf, hcurtok]
  have hworld : (refresh w tok newTok now ttl).1 = upsert (upsert w superseded) next := by
    simp [href, superseded, next, supersededOf, successorOf]
  have h1 :
      findSession (upsert (upsert w superseded) next) otherTok =
        findSession (upsert w superseded) otherTok :=
    findSession_upsert_ne _ next otherTok hotherNew
  have h2 :
      findSession (upsert w superseded) otherTok = findSession w otherTok := by
    have : otherTok ≠ superseded.token := by
      intro heq
      exact hotherTok (heq.trans hsup)
    exact findSession_upsert_ne w superseded otherTok this
  rw [hworld, h1, h2]

theorem rotation_isolates_other_family
    (w : World) (tok newTok otherTok : TokenId) (now ttl : Int)
    (cur other : Session)
    (hfind : findSession w tok = some cur)
    (hother : findSession w otherTok = some other)
    (hlive : isRevoked cur = false)
    (hnotexp : now < cur.expiresAt)
    (hfresh : tokenUsed w newTok = false)
    (hneq : newTok ≠ tok)
    (hotherTok : otherTok ≠ tok)
    (hotherNew : otherTok ≠ newTok)
    (hcurtok : cur.token = tok) :
    findSession (refresh w tok newTok now ttl).1 otherTok = some other := by
  have hkeep :=
    rotation_isolates_other_token w tok newTok otherTok now ttl cur hfind hlive
      hnotexp hfresh hneq hotherTok hotherNew hcurtok
  simpa [hother] using hkeep

/-! ### Reuse detection -/

theorem reuse_cannot_mint
    (w : World) (tok newTok : TokenId) (now ttl : Int) (cur : Session)
    (hfind : findSession w tok = some cur)
    (hrev : isRevoked cur = true) :
    (refresh w tok newTok now ttl).2 = .unauthorized := by
  simp [refresh_reuse_revokes_family w tok newTok now ttl cur hfind hrev]

theorem rotated_world_lookup_old
    (w : World) (oldTok succTok : TokenId) (now ttl : Int) (cur : Session)
    (hfind : findSession w oldTok = some cur)
    (hlive : isRevoked cur = false)
    (hnotexp : now < cur.expiresAt)
    (hfresh : tokenUsed w succTok = false)
    (hneq : succTok ≠ oldTok)
    (hcurtok : cur.token = oldTok) :
    findSession (refresh w oldTok succTok now ttl).1 oldTok =
      some (supersededOf cur now succTok) := by
  let superseded := supersededOf cur now succTok
  let next := successorOf cur succTok now ttl
  have href := refresh_ok_rotates w oldTok succTok now ttl cur hfind hlive hnotexp hfresh hneq
  have hworld : (refresh w oldTok succTok now ttl).1 = upsert (upsert w superseded) next := by
    simp [href, superseded, next, supersededOf, successorOf]
  have hne : oldTok ≠ succTok := Ne.symm hneq
  have htok : superseded.token = oldTok := by simp [superseded, supersededOf, hcurtok]
  rw [hworld]
  calc
    findSession (upsert (upsert w superseded) next) oldTok
        = findSession (upsert w superseded) oldTok :=
          findSession_upsert_ne _ next oldTok hne
    _ = findSession (upsert w superseded) superseded.token := by simp [htok]
    _ = some superseded := findSession_upsert_eq _ _

theorem rotated_world_lookup_succ
    (w : World) (oldTok succTok : TokenId) (now ttl : Int) (cur : Session)
    (hfind : findSession w oldTok = some cur)
    (hlive : isRevoked cur = false)
    (hnotexp : now < cur.expiresAt)
    (hfresh : tokenUsed w succTok = false)
    (hneq : succTok ≠ oldTok) :
    findSession (refresh w oldTok succTok now ttl).1 succTok =
      some (successorOf cur succTok now ttl) := by
  have href := refresh_ok_rotates w oldTok succTok now ttl cur hfind hlive hnotexp hfresh hneq
  rw [href]
  simp [findSession, upsert, successorOf]

theorem reuse_revokes_successor
    (w : World) (oldTok newTok succTok : TokenId) (now ttl reuseAt later : Int)
    (cur : Session)
    (hfind : findSession w oldTok = some cur)
    (hlive : isRevoked cur = false)
    (hnotexp : now < cur.expiresAt)
    (hfresh : tokenUsed w succTok = false)
    (hneq : succTok ≠ oldTok)
    (hcurtok : cur.token = oldTok) :
    let w1 := (refresh w oldTok succTok now ttl).1
    canRefresh (refresh w1 oldTok newTok reuseAt ttl).1 succTok later = false := by
  intro w1
  let superseded := supersededOf cur now succTok
  let next := successorOf cur succTok now ttl
  have hfindOld : findSession w1 oldTok = some superseded :=
    rotated_world_lookup_old w oldTok succTok now ttl cur hfind hlive hnotexp hfresh hneq hcurtok
  have hrevOld : isRevoked superseded = true := by simp [superseded, supersededOf, isRevoked]
  have hreuse :=
    refresh_reuse_revokes_family w1 oldTok newTok reuseAt ttl superseded hfindOld hrevOld
  have hfindSucc : findSession w1 succTok = some next :=
    rotated_world_lookup_succ w oldTok succTok now ttl cur hfind hlive hnotexp hfresh hneq
  have hfam : next.family = superseded.family := by
    simp [next, superseded, successorOf, supersededOf]
  have hlookup :=
    findSession_revoke_same_family w1 superseded.family reuseAt succTok next hfindSucc hfam
  have hrev : isRevoked (stampRevoked next reuseAt) = true := isRevoked_stamp next reuseAt
  have hworld : (refresh w1 oldTok newTok reuseAt ttl).1 =
      revokeFamily w1 superseded.family reuseAt := by
    simp [hreuse]
  rw [hworld]
  exact canRefresh_false_of_lookup_revoked _ succTok later _ hlookup hrev

theorem reuse_revokes_every_family_member
    (w : World) (tok newTok member : TokenId) (now ttl later : Int)
    (cur s : Session)
    (hfind : findSession w tok = some cur)
    (hrev : isRevoked cur = true)
    (hmember : findSession w member = some s)
    (hfam : s.family = cur.family) :
    canRefresh (refresh w tok newTok now ttl).1 member later = false := by
  have href := refresh_reuse_revokes_family w tok newTok now ttl cur hfind hrev
  have hlookup :=
    findSession_revoke_same_family w cur.family now member s hmember hfam
  have hr : isRevoked (stampRevoked s now) = true := isRevoked_stamp s now
  have hworld : (refresh w tok newTok now ttl).1 = revokeFamily w cur.family now := by
    simp [href]
  rw [hworld]
  exact canRefresh_false_of_lookup_revoked _ member later _ hlookup hr

/-! ### Logout family revocation -/

theorem logout_unknown_noop
    (w : World) (tok : TokenId) (now : Int)
    (h : findSession w tok = none) :
    logout w tok now = w := by
  simp [logout, h]

theorem logout_revokes_family
    (w : World) (tok : TokenId) (now : Int) (cur : Session)
    (hfind : findSession w tok = some cur) :
    logout w tok now = revokeFamily w cur.family now := by
  simp [logout, hfind]

theorem logout_prevents_refresh
    (w : World) (tok : TokenId) (now later : Int) (cur : Session)
    (hfind : findSession w tok = some cur) :
    canRefresh (logout w tok now) tok later = false := by
  have hlog := logout_revokes_family w tok now cur hfind
  have hlookup :=
    findSession_revoke_same_family w cur.family now tok cur hfind rfl
  have hr : isRevoked (stampRevoked cur now) = true := isRevoked_stamp cur now
  rw [hlog]
  exact canRefresh_false_of_lookup_revoked _ tok later _ hlookup hr

theorem logout_revokes_family_member
    (w : World) (tok member : TokenId) (now later : Int) (cur s : Session)
    (hfind : findSession w tok = some cur)
    (hmember : findSession w member = some s)
    (hfam : s.family = cur.family) :
    canRefresh (logout w tok now) member later = false := by
  have hlog := logout_revokes_family w tok now cur hfind
  have hlookup :=
    findSession_revoke_same_family w cur.family now member s hmember hfam
  have hr : isRevoked (stampRevoked s now) = true := isRevoked_stamp s now
  rw [hlog]
  exact canRefresh_false_of_lookup_revoked _ member later _ hlookup hr

theorem logout_rotated_token_revokes_successor
    (w : World) (oldTok succTok : TokenId) (now ttl logoutAt later : Int)
    (cur : Session)
    (hfind : findSession w oldTok = some cur)
    (hlive : isRevoked cur = false)
    (hnotexp : now < cur.expiresAt)
    (hfresh : tokenUsed w succTok = false)
    (hneq : succTok ≠ oldTok)
    (hcurtok : cur.token = oldTok) :
    let w1 := (refresh w oldTok succTok now ttl).1
    canRefresh (logout w1 oldTok logoutAt) succTok later = false := by
  intro w1
  let superseded := supersededOf cur now succTok
  let next := successorOf cur succTok now ttl
  have hfindOld : findSession w1 oldTok = some superseded :=
    rotated_world_lookup_old w oldTok succTok now ttl cur hfind hlive hnotexp hfresh hneq hcurtok
  have hfindSucc : findSession w1 succTok = some next :=
    rotated_world_lookup_succ w oldTok succTok now ttl cur hfind hlive hnotexp hfresh hneq
  have hfam : next.family = superseded.family := by
    simp [next, superseded, successorOf, supersededOf]
  exact logout_revokes_family_member w1 oldTok succTok logoutAt later
    superseded next hfindOld hfindSucc hfam

theorem logout_isolates_other_family
    (w : World) (tok otherTok : TokenId) (now : Int) (cur other : Session)
    (hfind : findSession w tok = some cur)
    (hother : findSession w otherTok = some other)
    (hfam : other.family ≠ cur.family) :
    findSession (logout w tok now) otherTok = some other := by
  have hlog := logout_revokes_family w tok now cur hfind
  have hkeep :=
    findSession_revoke_other_family w cur.family now otherTok other hother hfam
  simpa [hlog] using hkeep

theorem logout_isolates_other_user
    (w : World) (tok otherTok : TokenId) (now : Int) (cur other : Session)
    (hfind : findSession w tok = some cur)
    (hother : findSession w otherTok = some other)
    (_huser : other.user ≠ cur.user)
    (hfam : other.family ≠ cur.family) :
    findSession (logout w tok now) otherTok = some other :=
  logout_isolates_other_family w tok otherTok now cur other hfind hother hfam

theorem userA_logout_does_not_change_userB_token
    (w : World) (tokA tokB : TokenId) (now : Int) (sessA sessB : Session)
    (hA : findSession w tokA = some sessA)
    (hB : findSession w tokB = some sessB)
    (_huser : sessA.user ≠ sessB.user)
    (hfam : sessA.family ≠ sessB.family) :
    findSession (logout w tokA now) tokB = some sessB :=
  logout_isolates_other_family w tokA tokB now sessA sessB hA hB hfam.symm

/-! ### Revoked families stay dead -/

theorem revoked_family_token_cannot_refresh
    (w : World) (fam : FamilyId) (stamp later : Int) (tok : TokenId) (s : Session)
    (hfind : findSession w tok = some s)
    (hfam : s.family = fam) :
    canRefresh (revokeFamily w fam stamp) tok later = false := by
  have hlookup := findSession_revoke_same_family w fam stamp tok s hfind hfam
  have hr : isRevoked (stampRevoked s stamp) = true := isRevoked_stamp s stamp
  exact canRefresh_false_of_lookup_revoked _ tok later _ hlookup hr

theorem logout_then_family_cannot_refresh
    (w : World) (tok member : TokenId) (now later : Int) (cur s : Session)
    (hfind : findSession w tok = some cur)
    (hmember : findSession w member = some s)
    (hfam : s.family = cur.family) :
    canRefresh (logout w tok now) member later = false :=
  logout_revokes_family_member w tok member now later cur s hfind hmember hfam

theorem expiry_does_not_revoke_family
    (w : World) (tok newTok otherTok : TokenId) (now ttl : Int)
    (cur other : Session)
    (hfind : findSession w tok = some cur)
    (hlive : isRevoked cur = false)
    (hexp : ¬ now < cur.expiresAt)
    (hother : findSession w otherTok = some other) :
    findSession (refresh w tok newTok now ttl).1 otherTok = some other := by
  simp [refresh_expired_keeps_world w tok newTok now ttl cur hfind hlive hexp, hother]

theorem unknown_refresh_isolates
    (w : World) (tok newTok otherTok : TokenId) (now ttl : Int)
    (h : findSession w tok = none) :
    findSession (refresh w tok newTok now ttl).1 otherTok = findSession w otherTok := by
  simp [refresh_unknown w tok newTok now ttl h]

theorem reuse_isolates_other_family
    (w : World) (tok newTok otherTok : TokenId) (now ttl : Int)
    (cur other : Session)
    (hfind : findSession w tok = some cur)
    (hrev : isRevoked cur = true)
    (hother : findSession w otherTok = some other)
    (hfam : other.family ≠ cur.family) :
    findSession (refresh w tok newTok now ttl).1 otherTok = some other := by
  have href := refresh_reuse_revokes_family w tok newTok now ttl cur hfind hrev
  have hkeep :=
    findSession_revoke_other_family w cur.family now otherTok other hother hfam
  simpa [href] using hkeep

end Auth
