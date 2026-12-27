import Lean.Data.Json
import Auth.Model

open Lean
open Auth

structure OracleState where
  world : World := emptyWorld

def jsonInt (j : Json) (key : String) : Except String Int := do
  let v ← j.getObjVal? key
  v.getInt?

def jsonStr (j : Json) (key : String) : Except String String := do
  let v ← j.getObjVal? key
  v.getStr?

def optIntJson : Option Int → Json
  | none => Json.null
  | some n => toJson n

def optStrJson : Option String → Json
  | none => Json.null
  | some s => Json.str s

def sessionJson (s : Session) (now : Int) : Json :=
  Json.mkObj [
    ("token_id", Json.str s.token),
    ("user_id", Json.str s.user),
    ("family_id", Json.str s.family),
    ("expires_at_ns", toJson s.expiresAt),
    ("revoked_at_ns", optIntJson s.revokedAt),
    ("replaced_by", optStrJson s.replacedBy),
    ("revoked", Json.bool (isRevoked s)),
    ("live", Json.bool (isLive s now)),
    ("can_refresh", Json.bool (isLive s now))
  ]

def okObj (fields : List (String × Json)) : Json :=
  Json.mkObj (("ok", Json.bool true) :: fields)

def errObj (msg : String) : Json :=
  Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]

def snapshotToken (w : World) (tok : TokenId) (now : Int) : List (String × Json) :=
  match findSession w tok with
  | none =>
    [ ("found", Json.bool false),
      ("can_refresh", Json.bool false),
      ("live", Json.bool false),
      ("revoked", Json.bool false) ]
  | some s =>
    [ ("found", Json.bool true),
      ("user_id", Json.str s.user),
      ("family_id", Json.str s.family),
      ("expires_at_ns", toJson s.expiresAt),
      ("revoked_at_ns", optIntJson s.revokedAt),
      ("replaced_by", optStrJson s.replacedBy),
      ("revoked", Json.bool (isRevoked s)),
      ("live", Json.bool (isLive s now)),
      ("can_refresh", Json.bool (canRefresh w tok now)) ]

def handle (st : OracleState) (j : Json) : OracleState × Json :=
  match jsonStr j "op" with
  | .error e => (st, errObj e)
  | .ok op =>
    match op with
    | "reset" =>
      ({ world := emptyWorld }, okObj [])
    | "issue" =>
      match jsonStr j "user_id", jsonStr j "family_id", jsonStr j "token_id",
          jsonInt j "now_ns", jsonInt j "ttl_ns" with
      | .ok user, .ok fam, .ok tok, .ok now, .ok ttl =>
        let (world', result) := issue st.world user fam tok now ttl
        match result with
        | .ok =>
          ({ world := world' },
            okObj (("issued", Json.bool true) :: snapshotToken world' tok now))
        | .duplicate =>
          (st, okObj (("issued", Json.bool false) :: snapshotToken st.world tok now))
      | _, _, _, _, _ =>
        (st, errObj "issue requires user_id, family_id, token_id, now_ns, ttl_ns")
    | "refresh" =>
      match jsonStr j "token_id", jsonStr j "new_token_id",
          jsonInt j "now_ns", jsonInt j "ttl_ns" with
      | .ok tok, .ok newTok, .ok now, .ok ttl =>
        let (world', result) := refresh st.world tok newTok now ttl
        match result with
        | .ok user fam =>
          ({ world := world' },
            okObj (
              ("allowed", Json.bool true) ::
              ("user_id", Json.str user) ::
              ("family_id", Json.str fam) ::
              snapshotToken world' newTok now))
        | .unauthorized =>
          ({ world := world' },
            okObj (
              ("allowed", Json.bool false) ::
              snapshotToken world' tok now))
      | _, _, _, _ =>
        (st, errObj "refresh requires token_id, new_token_id, now_ns, ttl_ns")
    | "logout" =>
      match jsonStr j "token_id", jsonInt j "now_ns" with
      | .ok tok, .ok now =>
        let world' := logout st.world tok now
        ({ world := world' }, okObj (snapshotToken world' tok now))
      | _, _ =>
        (st, errObj "logout requires token_id, now_ns")
    | "snapshot" =>
      match jsonStr j "token_id", jsonInt j "now_ns" with
      | .ok tok, .ok now =>
        (st, okObj (snapshotToken st.world tok now))
      | _, _ =>
        (st, errObj "snapshot requires token_id, now_ns")
    | "family" =>
      match jsonStr j "family_id", jsonInt j "now_ns" with
      | .ok fam, .ok now =>
        let members := familySessions st.world fam
        (st, okObj [
          ("family_id", Json.str fam),
          ("family_revoked", Json.bool (familyRevoked st.world fam)),
          ("tokens", Json.arr (members.map (fun s => sessionJson s now)).toArray)
        ])
      | _, _ =>
        (st, errObj "family requires family_id, now_ns")
    | other =>
      (st, errObj s!"unknown op: {other}")

partial def loop (stdin stdout : IO.FS.Stream) (st : OracleState) : IO Unit := do
  let line ← stdin.getLine
  if line.isEmpty then
    pure ()
  else
    let trimmed := line.trimAscii.toString
    if trimmed.isEmpty then
      loop stdin stdout st
    else
      match Json.parse trimmed with
      | .error e =>
        stdout.putStrLn (errObj e).compress
        stdout.flush
        loop stdin stdout st
      | .ok j =>
        let (st', out) := handle st j
        stdout.putStrLn out.compress
        stdout.flush
        loop stdin stdout st'

def main : IO Unit := do
  let stdin ← IO.getStdin
  let stdout ← IO.getStdout
  loop stdin stdout {}
