import Lean.Data.Json
import Feed.Model

open Lean
open Feed

structure OracleState where
  world : World := emptyWorld

def jsonInt (j : Json) (key : String) : Except String Int := do
  let v ← j.getObjVal? key
  v.getInt?

def jsonNat (j : Json) (key : String) : Except String Nat := do
  let v ← j.getObjVal? key
  v.getNat?

def jsonStr (j : Json) (key : String) : Except String String := do
  let v ← j.getObjVal? key
  v.getStr?

def optIntJson : Option Int → Json
  | none => Json.null
  | some n => toJson n

def optCursorJson : Option Cursor → Json
  | none => Json.null
  | some c =>
    Json.mkObj [
      ("curated_at_ns", toJson c.curatedAt),
      ("id", Json.str c.id)
    ]

def expiresJson : ExpiresAt → Json
  | none => Json.null
  | some n => toJson n

def postJson (p : Post) : Json :=
  Json.mkObj [
    ("id", Json.str p.id),
    ("curated_at_ns", toJson p.curatedAt),
    ("expires_at_ns", expiresJson p.expiresAt)
  ]

def okObj (fields : List (String × Json)) : Json :=
  Json.mkObj (("ok", Json.bool true) :: fields)

def errObj (msg : String) : Json :=
  Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]

def parseExpires (j : Json) : Except String ExpiresAt :=
  match j.getObjVal? "expires_at_ns" with
  | .error _ => .ok none
  | .ok v =>
    if v.isNull then
      .ok none
    else
      match v.getInt? with
      | .ok n => .ok (some n)
      | .error e => .error e

def parsePost (j : Json) : Except String Post := do
  let id ← jsonStr j "id"
  let curated ← jsonInt j "curated_at_ns"
  let expires ← parseExpires j
  pure { id := id, curatedAt := curated, expiresAt := expires }

def parsePosts (j : Json) : Except String (List Post) := do
  let arr ← (← j.getObjVal? "posts").getArr?
  arr.toList.mapM parsePost

def parseCursor (j : Json) : Except String (Option Cursor) :=
  match j.getObjVal? "cursor" with
  | .error _ => .ok none
  | .ok v =>
    if v.isNull then
      .ok none
    else
      match jsonInt v "curated_at_ns", jsonStr v "id" with
      | .ok curated, .ok id => .ok (some { curatedAt := curated, id := id })
      | _, _ => .error "cursor requires curated_at_ns and id"

def pageJson (page : Page) : List (String × Json) :=
  [
    ("items", Json.arr (page.items.map postJson).toArray),
    ("next_cursor", optCursorJson page.next)
  ]

def handle (st : OracleState) (j : Json) : OracleState × Json :=
  match jsonStr j "op" with
  | .error e => (st, errObj e)
  | .ok op =>
    match op with
    | "reset" =>
      ({ world := emptyWorld }, okObj [])
    | "compute_expires_at" =>
      match jsonInt j "curated_at_ns", jsonInt j "now_ns", jsonInt j "ttl_ns" with
      | .ok curated, .ok now, .ok ttl =>
        let exp := computeExpiresAt curated now ttl
        (st, okObj [
          ("expires_at_ns", toJson exp),
          ("expired", Json.bool (isExpired now (some exp))),
          ("visible", Json.bool (postVisible now { id := "", curatedAt := curated, expiresAt := some exp }))
        ])
      | _, _, _ =>
        (st, errObj "compute_expires_at requires curated_at_ns, now_ns, ttl_ns")
    | "is_expired" =>
      match jsonInt j "now_ns", parseExpires j with
      | .ok now, .ok exp =>
        (st, okObj [
          ("expired", Json.bool (isExpired now exp)),
          ("visible", Json.bool (!isExpired now exp))
        ])
      | _, _ =>
        (st, errObj "is_expired requires now_ns")
    | "upsert" =>
      match jsonStr j "user_id", parsePosts j with
      | .ok user, .ok posts =>
        ({ world := upsertPosts st.world user posts }, okObj [])
      | _, _ =>
        (st, errObj "upsert requires user_id and posts")
    | "ingest" =>
      match jsonStr j "user_id", jsonStr j "id", jsonInt j "curated_at_ns",
          jsonInt j "now_ns", jsonInt j "ttl_ns" with
      | .ok user, .ok id, .ok curated, .ok now, .ok ttl =>
        let post := ingestPost id curated now ttl
        ({ world := upsert st.world user post },
          okObj [("post", postJson post)])
      | _, _, _, _, _ =>
        (st, errObj "ingest requires user_id, id, curated_at_ns, now_ns, ttl_ns")
    | "list_feed" =>
      match jsonStr j "user_id", jsonInt j "now_ns", jsonNat j "limit", parseCursor j with
      | .ok user, .ok now, .ok limit, .ok cursor =>
        let page := listFeed st.world user now limit cursor
        (st, okObj (pageJson page))
      | _, _, _, _ =>
        (st, errObj "list_feed requires user_id, now_ns, limit")
    | "paginate" =>
      match jsonStr j "user_id", jsonInt j "now_ns", jsonNat j "limit", parseCursor j with
      | .ok user, .ok now, .ok limit, .ok cursor =>
        let pages := paginatePages st.world user now limit
          ((lookup st.world user).length + 1) cursor
        let items := pages.flatten
        (st, okObj [
          ("pages", Json.arr (pages.map (fun items => Json.arr (items.map postJson).toArray)).toArray),
          ("items", Json.arr (items.map postJson).toArray)
        ])
      | _, _, _, _ =>
        (st, errObj "paginate requires user_id, now_ns, limit")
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
