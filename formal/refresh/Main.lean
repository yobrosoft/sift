import Lean.Data.Json
import Refresh.Model

open Lean
open Refresh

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

def userSnapshot (st : UserState) (now cooldown : Int) : List (String × Json) :=
  let retry := snapshotRetryAfter st now cooldown
  [
    ("last_refresh_ns", optIntJson st.lastRefresh),
    ("retry_at_ns", optIntJson (retryAt st now cooldown)),
    ("retry_after_ns", optIntJson retry),
    ("retry_after_seconds",
      match retry with
      | none => Json.null
      | some ns => toJson (retryAfterSeconds ns)),
    ("cooldown_seconds", toJson (cooldownSeconds cooldown)),
    ("cooldown_active", toJson (retryAt st now cooldown).isSome)
  ]

def okObj (fields : List (String × Json)) : Json :=
  Json.mkObj (("ok", Json.bool true) :: fields)

def errObj (msg : String) : Json :=
  Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]

def handle (st : OracleState) (j : Json) : OracleState × Json :=
  match jsonStr j "op" with
  | .error e => (st, errObj e)
  | .ok op =>
    match op with
    | "reset" =>
      ({ world := emptyWorld }, okObj [])
    | "try_start" =>
      match jsonStr j "user_id", jsonInt j "now_ns", jsonInt j "cooldown_ns" with
      | .ok user, .ok now, .ok cooldown =>
        let (world', result) := tryStartRefresh st.world user now cooldown
        let snap := userSnapshot (lookup world' user) now cooldown
        match result with
        | .allowed =>
          ({ world := world' },
            okObj (("allowed", Json.bool true) :: ("denied", Json.bool false) :: snap))
        | .denied retryAfter =>
          ({ world := world' },
            okObj (
              ("allowed", Json.bool false) ::
              ("denied", Json.bool true) ::
              ("retry_after_ns", toJson retryAfter) ::
              ("retry_after_seconds", toJson (retryAfterSeconds retryAfter)) ::
              snap.filter (fun p => p.1 != "retry_after_ns" && p.1 != "retry_after_seconds")))
      | _, _, _ =>
        (st, errObj "try_start requires user_id, now_ns, cooldown_ns")
    | "abort" =>
      match jsonStr j "user_id", jsonInt j "claimed_at_ns" with
      | .ok user, .ok claimed =>
        let world' := abortRefresh st.world user claimed
        ({ world := world' },
          okObj [
            ("last_refresh_ns", optIntJson (lookup world' user).lastRefresh)
          ])
      | _, _ =>
        (st, errObj "abort requires user_id, claimed_at_ns")
    | "snapshot" =>
      match jsonStr j "user_id", jsonInt j "now_ns", jsonInt j "cooldown_ns" with
      | .ok user, .ok now, .ok cooldown =>
        (st, okObj (userSnapshot (lookup st.world user) now cooldown))
      | _, _, _ =>
        (st, errObj "snapshot requires user_id, now_ns, cooldown_ns")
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
