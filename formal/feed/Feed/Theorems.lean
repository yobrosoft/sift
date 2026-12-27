import Feed.Model

namespace Feed

/-! ### Order helpers -/

theorem feedBefore_iff (a b : Post) :
    feedBefore a b = true ↔
      b.curatedAt < a.curatedAt ∨ (a.curatedAt = b.curatedAt ∧ b.id < a.id) := by
  simp [feedBefore, gt_iff_lt]

theorem afterCursorPost_iff (p : Post) (c : Cursor) :
    afterCursorPost p c = true ↔
      p.curatedAt < c.curatedAt ∨ (p.curatedAt = c.curatedAt ∧ p.id < c.id) := by
  simp [afterCursorPost]

theorem afterCursor_iff (a b : Cursor) :
    afterCursor a b = true ↔
      a.curatedAt < b.curatedAt ∨ (a.curatedAt = b.curatedAt ∧ a.id < b.id) := by
  simp [afterCursor]

theorem feedBefore_irrefl (p : Post) : feedBefore p p = false := by
  simp [feedBefore, Std.lt_irrefl]

theorem feedBefore_asymm {a b : Post} (h : feedBefore a b = true) :
    feedBefore b a = false := by
  have h' := (feedBefore_iff a b).1 h
  cases hb : feedBefore b a
  · rfl
  · have hb' := (feedBefore_iff b a).1 hb
    rcases h' with hgt | ⟨heq, hid⟩
    · rcases hb' with hgt' | ⟨heq', _⟩
      · exact (Int.lt_asymm hgt hgt').elim
      · exact (Int.ne_of_gt hgt) heq'.symm |>.elim
    · rcases hb' with hgt' | ⟨_, hid'⟩
      · exact (Int.ne_of_gt hgt') heq.symm |>.elim
      · exact (Std.not_gt_of_lt hid hid').elim

theorem feedBefore_trans {a b c : Post}
    (hab : feedBefore a b = true) (hbc : feedBefore b c = true) :
    feedBefore a c = true := by
  have hab' := (feedBefore_iff a b).1 hab
  have hbc' := (feedBefore_iff b c).1 hbc
  refine (feedBefore_iff a c).2 ?_
  rcases hab' with hab' | ⟨hab', habid⟩
  · rcases hbc' with hbc' | ⟨hbc', _⟩
    · exact Or.inl (Int.lt_trans hbc' hab')
    · exact Or.inl (hbc' ▸ hab')
  · rcases hbc' with hbc' | ⟨hbc', hbcid⟩
    · exact Or.inl (hab' ▸ hbc')
    · exact Or.inr ⟨hab'.trans hbc', Std.lt_trans hbcid habid⟩

theorem feedBefore_iff_afterCursor (a b : Post) :
    feedBefore a b = true ↔ afterCursorPost b (postCursor a) = true := by
  constructor
  · intro h
    have h' := (feedBefore_iff a b).1 h
    refine (afterCursorPost_iff b (postCursor a)).2 ?_
    rcases h' with h' | ⟨h', hid⟩
    · exact Or.inl h'
    · exact Or.inr ⟨h'.symm, hid⟩
  · intro h
    have h' := (afterCursorPost_iff b (postCursor a)).1 h
    refine (feedBefore_iff a b).2 ?_
    rcases h' with h' | ⟨h', hid⟩
    · exact Or.inl h'
    · exact Or.inr ⟨h'.symm, hid⟩

theorem afterCursorPost_irrefl (p : Post) :
    afterCursorPost p (postCursor p) = false := by
  cases h : afterCursorPost p (postCursor p)
  · rfl
  · have : feedBefore p p = true := (feedBefore_iff_afterCursor p p).2 h
    simp [feedBefore_irrefl] at this

theorem feedLe_eq_true (a b : Post) : feedLe a b = true ↔ feedBefore b a = false := by
  simp [feedLe]

theorem feedLe_refl (p : Post) : feedLe p p = true := by
  simp [feedLe, feedBefore_irrefl]

theorem feedLe_total (a b : Post) : (feedLe a b || feedLe b a) = true := by
  cases hab : feedBefore a b
  · cases hba : feedBefore b a
    · simp [feedLe, hab, hba]
    · simp [feedLe, hab, hba]
  · have : feedBefore b a = false := feedBefore_asymm hab
    simp [feedLe, hab, this]

theorem feedLe_trans {a b c : Post}
    (hab : feedLe a b = true) (hbc : feedLe b c = true) :
    feedLe a c = true := by
  have nab : feedBefore b a = false := (feedLe_eq_true a b).1 hab
  have nbc : feedBefore c b = false := (feedLe_eq_true b c).1 hbc
  refine (feedLe_eq_true a c).2 ?_
  cases hca : feedBefore c a
  · rfl
  · -- c before a, and not b before a, so c before b, contradicting hbc
    have hcb : feedBefore c b = true := by
      have hca' := (feedBefore_iff c a).1 hca
      refine (feedBefore_iff c b).2 ?_
      rcases hca' with hca' | ⟨hca', hcaid⟩
      · rcases Int.lt_trichotomy b.curatedAt a.curatedAt with ht | ht | ht
        · exact Or.inl (Int.lt_trans ht hca')
        · exact Or.inl (ht ▸ hca')
        · have : feedBefore b a = true := (feedBefore_iff b a).2 (Or.inl ht)
          simp [nab] at this
      · rcases Int.lt_trichotomy b.curatedAt a.curatedAt with ht | ht | ht
        · exact Or.inl (hca' ▸ ht)
        · rcases Std.lt_trichotomy b.id a.id with hid | hid | hid
          · exact Or.inr ⟨hca'.trans ht.symm, Std.lt_trans hid hcaid⟩
          · exact Or.inr ⟨hca'.trans ht.symm, hid.symm ▸ hcaid⟩
          · have : feedBefore b a = true :=
              (feedBefore_iff b a).2 (Or.inr ⟨ht, hid⟩)
            simp [nab] at this
        · have : feedBefore b a = true := (feedBefore_iff b a).2 (Or.inl ht)
          simp [nab] at this
    simp [nbc] at hcb

theorem not_after_of_feedLe {a b : Post} (h : feedLe a b = true) :
    afterCursorPost a (postCursor b) = false := by
  cases ha : afterCursorPost a (postCursor b)
  · rfl
  · have : feedBefore b a = true := (feedBefore_iff_afterCursor b a).2 ha
    have : feedBefore b a = false := (feedLe_eq_true a b).1 h
    simp_all

theorem after_of_feedBefore {a b : Post} (h : feedBefore a b = true) :
    afterCursorPost b (postCursor a) = true :=
  (feedBefore_iff_afterCursor a b).1 h

theorem feedBefore_of_feedLe_of_id_ne {a b : Post}
    (hle : feedLe a b = true) (hne : a.id ≠ b.id) :
    feedBefore a b = true := by
  have hnba : feedBefore b a = false := (feedLe_eq_true a b).1 hle
  refine (feedBefore_iff a b).2 ?_
  rcases Int.lt_trichotomy a.curatedAt b.curatedAt with ht | ht | ht
  · have : feedBefore b a = true := (feedBefore_iff b a).2 (Or.inl ht)
    simp [hnba] at this
  · rcases Std.lt_trichotomy a.id b.id with hid | hid | hid
    · have : feedBefore b a = true := (feedBefore_iff b a).2 (Or.inr ⟨ht.symm, hid⟩)
      simp [hnba] at this
    · exact (hne hid).elim
    · exact Or.inr ⟨ht, hid⟩
  · exact Or.inl ht

/-! ### Sort -/

theorem orderedPosts_pairwise (posts : List Post) :
    (orderedPosts posts).Pairwise (fun a b => feedLe a b = true) := by
  simpa [orderedPosts] using
    List.pairwise_mergeSort (le := feedLe)
      (fun a b c hab hbc => feedLe_trans hab hbc)
      (fun a b => feedLe_total a b) posts

theorem mem_orderedPosts {p : Post} {posts : List Post} :
    p ∈ orderedPosts posts ↔ p ∈ posts :=
  List.mem_mergeSort

theorem orderedPosts_length (posts : List Post) :
    (orderedPosts posts).length = posts.length :=
  List.length_mergeSort posts

def UniqueIds (posts : List Post) : Prop :=
  posts.Pairwise (fun a b => a.id ≠ b.id)

theorem uniqueIds_ordered {posts : List Post} (h : UniqueIds posts) :
    UniqueIds (orderedPosts posts) :=
  (List.mergeSort_perm posts feedLe).pairwise_iff (fun hne => Ne.symm hne) |>.2 h

theorem pairwise_feedBefore_of_unique
    {posts : List Post}
    (hord : posts.Pairwise (fun a b => feedLe a b = true))
    (huniq : UniqueIds posts) :
    posts.Pairwise (fun a b => feedBefore a b = true) := by
  have hboth := hord.and huniq
  exact hboth.imp fun h => feedBefore_of_feedLe_of_id_ne h.1 h.2

/-! ### Expiry / ingestion -/

theorem maxInt_ge_left (a b : Int) : a ≤ maxInt a b := by
  unfold maxInt
  split <;> omega

theorem maxInt_ge_right (a b : Int) : b ≤ maxInt a b := by
  unfold maxInt
  split <;> omega

theorem computeExpiresAt_gt_now (curatedAt now ttl : Int) (httl : 0 < ttl) :
    now < computeExpiresAt curatedAt now ttl := by
  have : now ≤ maxInt curatedAt now := maxInt_ge_right curatedAt now
  unfold computeExpiresAt
  omega

theorem computeExpiresAt_ne_zero_of_pos_ttl
    (curatedAt now ttl : Int) (httl : 0 < ttl)
    (hnow : 0 ≤ now) :
    computeExpiresAt curatedAt now ttl ≠ 0 := by
  have := computeExpiresAt_gt_now curatedAt now ttl httl
  omega

theorem isExpired_some_gt (now exp : Int) (h : now < exp) (hne : exp ≠ 0) :
    isExpired now (some exp) = false := by
  simp [isExpired, hne]
  omega

theorem ingested_expires_gt_now
    (_id : PostId) (curatedAt now ttl : Int) (httl : 0 < ttl) :
    now < computeExpiresAt curatedAt now ttl :=
  computeExpiresAt_gt_now curatedAt now ttl httl

theorem ingested_never_born_expired
    (id : PostId) (curatedAt now ttl : Int) (httl : 0 < ttl) :
    isExpired now (ingestPost id curatedAt now ttl).expiresAt = false := by
  have hgt := computeExpiresAt_gt_now curatedAt now ttl httl
  simp [ingestPost]
  by_cases hzero : computeExpiresAt curatedAt now ttl = 0
  · simp [isExpired, hzero]
  · simp [isExpired, hzero]
    omega

theorem ingested_live_at_now
    (id : PostId) (curatedAt now ttl : Int) (httl : 0 < ttl) :
    postVisible now (ingestPost id curatedAt now ttl) = true := by
  simp [postVisible, ingested_never_born_expired id curatedAt now ttl httl]

theorem legacy_unset_not_expired (now : Int) : isExpired now none = false := rfl

theorem legacy_zero_not_expired (now : Int) : isExpired now (some 0) = false := by
  simp [isExpired]

theorem expired_when_le_now (now exp : Int) (hne : exp ≠ 0) (hle : exp ≤ now) :
    isExpired now (some exp) = true := by
  simp [isExpired, hne, hle]

theorem boundary_expires_eq_now_is_expired (now : Int) (hne : now ≠ 0) :
    isExpired now (some now) = true :=
  expired_when_le_now now now hne (Int.le_refl now)

/-! ### Store isolation -/

theorem lookup_replace_eq (w : World) (user : UserId) (posts : List Post) :
    lookup (replaceUser w user posts) user = posts := by
  simp [lookup, replaceUser]

theorem lookup_replace_ne (w : World) (user other : UserId) (posts : List Post)
    (h : other ≠ user) :
    lookup (replaceUser w user posts) other = lookup w other := by
  simp [lookup, replaceUser, h]

theorem upsert_isolates (w : World) (user other : UserId) (p : Post)
    (h : other ≠ user) :
    lookup (upsert w user p) other = lookup w other :=
  lookup_replace_ne w user other _ h

theorem listFeed_isolates_store
    (w : World) (user other : UserId) (p : Post)
    (now : Int) (limit : Nat) (cursor : Option Cursor)
    (h : other ≠ user) :
    listFeed (upsert w user p) other now limit cursor =
      listFeed w other now limit cursor := by
  have hlook := upsert_isolates w user other p h
  simp [listFeed, hlook]

end Feed

