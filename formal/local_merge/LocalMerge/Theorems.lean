import LocalMerge.Model

namespace LocalMerge

/-! ### Order helpers -/

theorem mergeBefore_iff (a b : Ranked) :
    mergeBefore a b = true ↔
      b.post.curatedAt < a.post.curatedAt ∨
      (a.post.curatedAt = b.post.curatedAt ∧
        b.post.publishedAt < a.post.publishedAt) ∨
      (a.post.curatedAt = b.post.curatedAt ∧
        a.post.publishedAt = b.post.publishedAt ∧ a.post.id < b.post.id) ∨
      (a.post.curatedAt = b.post.curatedAt ∧
        a.post.publishedAt = b.post.publishedAt ∧
        a.post.id = b.post.id ∧ a.offset < b.offset) := by
  simp [mergeBefore, gt_iff_lt]

theorem mergeBefore_irrefl (p : Ranked) : mergeBefore p p = false := by
  simp [mergeBefore, Std.lt_irrefl]

theorem string_lt_asymm {a b : String} (h : a < b) : ¬ b < a :=
  Std.not_gt_of_lt h

theorem string_lt_irrefl (a : String) : ¬ a < a :=
  Std.lt_irrefl (a := a)

theorem mergeBefore_asymm {a b : Ranked} (h : mergeBefore a b = true) :
    mergeBefore b a = false := by
  have h' := (mergeBefore_iff a b).1 h
  cases hb : mergeBefore b a
  · rfl
  · have hb' := (mergeBefore_iff b a).1 hb
    rcases h' with hcur | hrest
    · rcases hb' with hcur' | hrest'
      · exact (Int.lt_asymm hcur hcur').elim
      · rcases hrest' with ⟨heq, _⟩ | ⟨heq, _, _⟩ | ⟨heq, _, _, _⟩
        · exact (Int.lt_irrefl _ (heq ▸ hcur)).elim
        · exact (Int.lt_irrefl _ (heq ▸ hcur)).elim
        · exact (Int.lt_irrefl _ (heq ▸ hcur)).elim
    · rcases hrest with ⟨heq, hpub⟩ | ⟨heq, hpub, hid⟩ | ⟨heq, hpub, hid, hoff⟩
      · rcases hb' with hcur' | hrest'
        · exact (Int.lt_irrefl _ (heq ▸ hcur')).elim
        · rcases hrest' with ⟨_, hpub'⟩ | ⟨_, hpub', _⟩ | ⟨_, hpub', _, _⟩
          · exact (Int.lt_asymm hpub hpub').elim
          · exact (Int.lt_irrefl _ (hpub' ▸ hpub)).elim
          · exact (Int.lt_irrefl _ (hpub' ▸ hpub)).elim
      · rcases hb' with hcur' | hrest'
        · exact (Int.lt_irrefl _ (heq ▸ hcur')).elim
        · rcases hrest' with ⟨_, hpub'⟩ | ⟨_, hpub', hid'⟩ | ⟨_, hpub', hid', _⟩
          · exact (Int.lt_irrefl _ (hpub ▸ hpub')).elim
          · exact (string_lt_asymm hid hid').elim
          · exact (string_lt_irrefl _ (hid' ▸ hid)).elim
      · rcases hb' with hcur' | hrest'
        · exact (Int.lt_irrefl _ (heq ▸ hcur')).elim
        · rcases hrest' with ⟨_, hpub'⟩ | ⟨_, hpub', hid'⟩ | ⟨_, hpub', hid', hoff'⟩
          · exact (Int.lt_irrefl _ (hpub ▸ hpub')).elim
          · exact (string_lt_irrefl _ (hid ▸ hid')).elim
          · exact (Nat.lt_asymm hoff hoff').elim

theorem mergeBefore_trans {a b c : Ranked}
    (hab : mergeBefore a b = true) (hbc : mergeBefore b c = true) :
    mergeBefore a c = true := by
  have hab' := (mergeBefore_iff a b).1 hab
  have hbc' := (mergeBefore_iff b c).1 hbc
  refine (mergeBefore_iff a c).2 ?_
  rcases hab' with habCur | habRest
  · rcases hbc' with hbcCur | hbcRest
    · exact Or.inl (Int.lt_trans hbcCur habCur)
    · rcases hbcRest with ⟨hbcEq, _⟩ | ⟨hbcEq, _, _⟩ | ⟨hbcEq, _, _, _⟩
      · exact Or.inl (hbcEq ▸ habCur)
      · exact Or.inl (hbcEq ▸ habCur)
      · exact Or.inl (hbcEq ▸ habCur)
  · rcases habRest with ⟨habEq, habPub⟩ | ⟨habEq, habPub, habId⟩ | ⟨habEq, habPub, habId, habOff⟩
    · rcases hbc' with hbcCur | hbcRest
      · exact Or.inl (habEq ▸ hbcCur)
      · rcases hbcRest with ⟨hbcEq, hbcPub⟩ | ⟨hbcEq, hbcPub, _⟩ | ⟨hbcEq, hbcPub, _, _⟩
        · exact Or.inr (Or.inl ⟨habEq.trans hbcEq, Int.lt_trans hbcPub habPub⟩)
        · exact Or.inr (Or.inl ⟨habEq.trans hbcEq, hbcPub ▸ habPub⟩)
        · exact Or.inr (Or.inl ⟨habEq.trans hbcEq, hbcPub ▸ habPub⟩)
    · rcases hbc' with hbcCur | hbcRest
      · exact Or.inl (habEq ▸ hbcCur)
      · rcases hbcRest with ⟨hbcEq, hbcPub⟩ | ⟨hbcEq, hbcPub, hbcId⟩ | ⟨hbcEq, hbcPub, hbcId, _⟩
        · exact Or.inr (Or.inl ⟨habEq.trans hbcEq, habPub ▸ hbcPub⟩)
        · exact Or.inr (Or.inr (Or.inl ⟨habEq.trans hbcEq, habPub.trans hbcPub, Std.lt_trans habId hbcId⟩))
        · exact Or.inr (Or.inr (Or.inl ⟨habEq.trans hbcEq, habPub.trans hbcPub, hbcId ▸ habId⟩))
    · rcases hbc' with hbcCur | hbcRest
      · exact Or.inl (habEq ▸ hbcCur)
      · rcases hbcRest with ⟨hbcEq, hbcPub⟩ | ⟨hbcEq, hbcPub, hbcId⟩ | ⟨hbcEq, hbcPub, hbcId, hbcOff⟩
        · exact Or.inr (Or.inl ⟨habEq.trans hbcEq, habPub ▸ hbcPub⟩)
        · exact Or.inr (Or.inr (Or.inl ⟨habEq.trans hbcEq, habPub.trans hbcPub, habId ▸ hbcId⟩))
        · exact Or.inr (Or.inr (Or.inr
            ⟨habEq.trans hbcEq, habPub.trans hbcPub, habId.trans hbcId, Nat.lt_trans habOff hbcOff⟩))

theorem mergeLe_eq_true (a b : Ranked) :
    mergeLe a b = true ↔ mergeBefore b a = false := by
  simp [mergeLe]

theorem mergeLe_refl (p : Ranked) : mergeLe p p = true := by
  simp [mergeLe, mergeBefore_irrefl]

theorem mergeLe_total (a b : Ranked) : (mergeLe a b || mergeLe b a) = true := by
  cases hab : mergeBefore a b
  · cases hba : mergeBefore b a
    · simp [mergeLe, hab, hba]
    · simp [mergeLe, hab, hba]
  · have : mergeBefore b a = false := mergeBefore_asymm hab
    simp [mergeLe, hab, this]

theorem mergeBefore_keys_eq {a b : Ranked}
    (hab : mergeBefore a b = false) (hba : mergeBefore b a = false) :
    a.post.curatedAt = b.post.curatedAt ∧
      a.post.publishedAt = b.post.publishedAt ∧
      a.post.id = b.post.id ∧ a.offset = b.offset := by
  rcases Int.lt_trichotomy a.post.curatedAt b.post.curatedAt with hc | hc | hc
  · have : mergeBefore b a = true := (mergeBefore_iff b a).2 (Or.inl hc)
    simp [hba] at this
  · rcases Int.lt_trichotomy a.post.publishedAt b.post.publishedAt with hp | hp | hp
    · have : mergeBefore b a = true :=
        (mergeBefore_iff b a).2 (Or.inr (Or.inl ⟨hc.symm, hp⟩))
      simp [hba] at this
    · rcases Std.lt_trichotomy a.post.id b.post.id with hi | hi | hi
      · have : mergeBefore a b = true :=
          (mergeBefore_iff a b).2 (Or.inr (Or.inr (Or.inl ⟨hc, hp, hi⟩)))
        simp [hab] at this
      · rcases Nat.lt_trichotomy a.offset b.offset with ho | ho | ho
        · have : mergeBefore a b = true :=
            (mergeBefore_iff a b).2 (Or.inr (Or.inr (Or.inr ⟨hc, hp, hi, ho⟩)))
          simp [hab] at this
        · exact ⟨hc, hp, hi, ho⟩
        · have : mergeBefore b a = true :=
            (mergeBefore_iff b a).2 (Or.inr (Or.inr (Or.inr ⟨hc.symm, hp.symm, hi.symm, ho⟩)))
          simp [hba] at this
      · have : mergeBefore b a = true :=
          (mergeBefore_iff b a).2 (Or.inr (Or.inr (Or.inl ⟨hc.symm, hp.symm, hi⟩)))
        simp [hba] at this
    · have : mergeBefore a b = true :=
        (mergeBefore_iff a b).2 (Or.inr (Or.inl ⟨hc, hp⟩))
      simp [hab] at this
  · have : mergeBefore a b = true := (mergeBefore_iff a b).2 (Or.inl hc)
    simp [hab] at this

theorem mergeBefore_congr_right {a b c : Ranked}
    (hkeys : a.post.curatedAt = b.post.curatedAt ∧
      a.post.publishedAt = b.post.publishedAt ∧
      a.post.id = b.post.id ∧ a.offset = b.offset)
    (h : mergeBefore c a = true) :
    mergeBefore c b = true := by
  have h' := (mergeBefore_iff c a).1 h
  refine (mergeBefore_iff c b).2 ?_
  rcases hkeys with ⟨hc, hp, hi, ho⟩
  rcases h' with hcur | hrest
  · exact Or.inl (hc ▸ hcur)
  · rcases hrest with ⟨heq, hpub⟩ | ⟨heq, hpub, hid⟩ | ⟨heq, hpub, hid, hoff⟩
    · exact Or.inr (Or.inl ⟨heq.trans hc, hp ▸ hpub⟩)
    · exact Or.inr (Or.inr (Or.inl ⟨heq.trans hc, hpub.trans hp, hi ▸ hid⟩))
    · exact Or.inr (Or.inr (Or.inr ⟨heq.trans hc, hpub.trans hp, hid.trans hi, ho ▸ hoff⟩))

theorem mergeLe_trans {a b c : Ranked}
    (hab : mergeLe a b = true) (hbc : mergeLe b c = true) :
    mergeLe a c = true := by
  have nab : mergeBefore b a = false := (mergeLe_eq_true a b).1 hab
  have nbc : mergeBefore c b = false := (mergeLe_eq_true b c).1 hbc
  refine (mergeLe_eq_true a c).2 ?_
  cases hca : mergeBefore c a
  · rfl
  · cases hab' : mergeBefore a b
    · have hkeys := mergeBefore_keys_eq hab' nab
      have : mergeBefore c b = true := mergeBefore_congr_right hkeys hca
      simp [nbc] at this
    · have : mergeBefore c b = true := mergeBefore_trans hca hab'
      simp [nbc] at this

theorem chronoLe_of_mergeLe {a b : Ranked} (h : mergeLe a b = true) :
    chronoLe a.post b.post = true := by
  have hnba : mergeBefore b a = false := (mergeLe_eq_true a b).1 h
  simp [chronoLe]
  rcases Int.lt_trichotomy a.post.curatedAt b.post.curatedAt with hc | hc | hc
  · have : mergeBefore b a = true := (mergeBefore_iff b a).2 (Or.inl hc)
    simp [hnba] at this
  · rcases Int.lt_trichotomy a.post.publishedAt b.post.publishedAt with hp | hp | hp
    · have : mergeBefore b a = true :=
        (mergeBefore_iff b a).2 (Or.inr (Or.inl ⟨hc.symm, hp⟩))
      simp [hnba] at this
    · rcases Std.lt_trichotomy a.post.id b.post.id with hi | hi | hi
      · exact Or.inr (Or.inr ⟨hc, hp, Std.le_of_lt hi⟩)
      · exact Or.inr (Or.inr ⟨hc, hp, Std.le_of_eq hi⟩)
      · have : mergeBefore b a = true :=
          (mergeBefore_iff b a).2 (Or.inr (Or.inr (Or.inl ⟨hc.symm, hp.symm, hi⟩)))
        simp [hnba] at this
    · exact Or.inr (Or.inl ⟨hc, hp⟩)
  · exact Or.inl hc

/-! ### Sort -/

theorem rankedPosts_map_post (posts : List Post) :
    (rankedPosts posts).map (·.post) = posts := by
  simp [rankedPosts, List.map_map]
  exact List.zipIdx_map_fst 0 posts

theorem sortRanked_pairwise (posts : List Post) :
    (sortRanked posts).Pairwise (fun a b => mergeLe a b = true) := by
  simpa [sortRanked] using
    List.pairwise_mergeSort (le := mergeLe)
      (fun a b c hab hbc => mergeLe_trans hab hbc)
      (fun a b => mergeLe_total a b) (rankedPosts posts)

theorem sortRanked_perm (posts : List Post) :
    (sortRanked posts).Perm (rankedPosts posts) :=
  List.mergeSort_perm (rankedPosts posts) mergeLe

theorem sortPosts_perm (posts : List Post) :
    (sortPosts posts).Perm posts := by
  have := (sortRanked_perm posts).map (·.post)
  simpa [sortPosts, rankedPosts_map_post] using this

theorem mem_sortPosts {p : Post} {posts : List Post} :
    p ∈ sortPosts posts ↔ p ∈ posts :=
  (sortPosts_perm posts).mem_iff

theorem sortPosts_length (posts : List Post) :
    (sortPosts posts).length = posts.length :=
  (sortPosts_perm posts).length_eq

theorem sortPosts_chrono (posts : List Post) :
    (sortPosts posts).Pairwise (fun a b => chronoLe a b = true) := by
  have h :=
    (sortRanked_pairwise posts).map (S := fun a b => chronoLe a b = true)
      (fun r : Ranked => r.post) (fun _ _ hab => chronoLe_of_mergeLe hab)
  simpa [sortPosts] using h

theorem uniqueIds_perm {xs ys : List Post} (h : xs.Perm ys) :
    UniqueIds xs ↔ UniqueIds ys := by
  simpa [UniqueIds, ids] using (h.map (·.id)).nodup_iff

theorem uniqueKeys_perm {xs ys : List Post} (h : xs.Perm ys) :
    UniqueKeys xs ↔ UniqueKeys ys := by
  simpa [UniqueKeys, keys] using (h.map canonicalKeyOf).nodup_iff

theorem uniqueIds_sort (posts : List Post) :
    UniqueIds (sortPosts posts) ↔ UniqueIds posts :=
  uniqueIds_perm (sortPosts_perm posts)

theorem uniqueKeys_sort (posts : List Post) :
    UniqueKeys (sortPosts posts) ↔ UniqueKeys posts :=
  uniqueKeys_perm (sortPosts_perm posts)

/-! ### Dedup -/

theorem collides_iff (seenIDs seenKeys : List String) (p : Post) :
    collides seenIDs seenKeys p = true ↔
      p.id ∈ seenIDs ∨ canonicalKeyOf p ∈ seenKeys := by
  simp [collides]

theorem keepUnseen_id_not_seen
    (seenIDs seenKeys : List String) (posts : List Post) {p : Post}
    (hp : p ∈ keepUnseen seenIDs seenKeys posts) :
    p.id ∉ seenIDs := by
  induction posts generalizing seenIDs seenKeys with
  | nil => simp [keepUnseen] at hp
  | cons q qs ih =>
    unfold keepUnseen at hp
    by_cases hskip : collides seenIDs seenKeys q = true
    · rw [ite_eq_left hskip] at hp
      exact ih seenIDs seenKeys hp
    · rw [ite_eq_right hskip] at hp
      cases hp with
      | head =>
        intro hmem
        have : collides seenIDs seenKeys p = true :=
          (collides_iff seenIDs seenKeys p).2 (Or.inl hmem)
        simp [this] at hskip
      | tail _ htail =>
        have := ih (q.id :: seenIDs) (canonicalKeyOf q :: seenKeys) htail
        exact fun hmem => this (List.mem_cons_of_mem _ hmem)

theorem keepUnseen_key_not_seen
    (seenIDs seenKeys : List String) (posts : List Post) {p : Post}
    (hp : p ∈ keepUnseen seenIDs seenKeys posts) :
    canonicalKeyOf p ∉ seenKeys := by
  induction posts generalizing seenIDs seenKeys with
  | nil => simp [keepUnseen] at hp
  | cons q qs ih =>
    unfold keepUnseen at hp
    by_cases hskip : collides seenIDs seenKeys q = true
    · rw [ite_eq_left hskip] at hp
      exact ih seenIDs seenKeys hp
    · rw [ite_eq_right hskip] at hp
      cases hp with
      | head =>
        intro hmem
        have : collides seenIDs seenKeys p = true :=
          (collides_iff seenIDs seenKeys p).2 (Or.inr hmem)
        simp [this] at hskip
      | tail _ htail =>
        have := ih (q.id :: seenIDs) (canonicalKeyOf q :: seenKeys) htail
        exact fun hmem => this (List.mem_cons_of_mem _ hmem)

theorem keepUnseen_unique_ids
    (seenIDs seenKeys : List String) (posts : List Post) :
    UniqueIds (keepUnseen seenIDs seenKeys posts) := by
  induction posts generalizing seenIDs seenKeys with
  | nil => simp [keepUnseen, UniqueIds, ids]
  | cons q qs ih =>
    unfold keepUnseen
    by_cases hskip : collides seenIDs seenKeys q = true
    · rw [ite_eq_left hskip]
      exact ih seenIDs seenKeys
    · rw [ite_eq_right hskip]
      change (q.id :: ids (keepUnseen (q.id :: seenIDs) (canonicalKeyOf q :: seenKeys) qs)).Nodup
      refine List.nodup_cons.mpr ⟨?_, ?_⟩
      · intro hmem
        obtain ⟨p, hp, hid⟩ := List.mem_map.mp hmem
        have hnot :=
          keepUnseen_id_not_seen (q.id :: seenIDs) (canonicalKeyOf q :: seenKeys) qs hp
        exact hnot (by simp [hid])
      · simpa [UniqueIds, ids] using
          ih (q.id :: seenIDs) (canonicalKeyOf q :: seenKeys)

theorem keepUnseen_unique_keys
    (seenIDs seenKeys : List String) (posts : List Post) :
    UniqueKeys (keepUnseen seenIDs seenKeys posts) := by
  induction posts generalizing seenIDs seenKeys with
  | nil => simp [keepUnseen, UniqueKeys, keys]
  | cons q qs ih =>
    unfold keepUnseen
    by_cases hskip : collides seenIDs seenKeys q = true
    · rw [ite_eq_left hskip]
      exact ih seenIDs seenKeys
    · rw [ite_eq_right hskip]
      change (canonicalKeyOf q ::
        keys (keepUnseen (q.id :: seenIDs) (canonicalKeyOf q :: seenKeys) qs)).Nodup
      refine List.nodup_cons.mpr ⟨?_, ?_⟩
      · intro hmem
        obtain ⟨p, hp, hkey⟩ := List.mem_map.mp hmem
        have hnot :=
          keepUnseen_key_not_seen (q.id :: seenIDs) (canonicalKeyOf q :: seenKeys) qs hp
        exact hnot (by simp [hkey])
      · simpa [UniqueKeys, keys] using
          ih (q.id :: seenIDs) (canonicalKeyOf q :: seenKeys)

theorem keepUnseen_sublist
    (seenIDs seenKeys : List String) (posts : List Post) :
    (keepUnseen seenIDs seenKeys posts).Sublist posts := by
  induction posts generalizing seenIDs seenKeys with
  | nil => simp [keepUnseen]
  | cons q qs ih =>
    unfold keepUnseen
    by_cases hskip : collides seenIDs seenKeys q = true
    · rw [ite_eq_left hskip]
      exact (ih seenIDs seenKeys).cons q
    · rw [ite_eq_right hskip]
      exact (ih (q.id :: seenIDs) (canonicalKeyOf q :: seenKeys)).cons_cons q

theorem dedup_unique_ids (posts : List Post) : UniqueIds (dedup posts) :=
  keepUnseen_unique_ids [] [] posts

theorem dedup_unique_keys (posts : List Post) : UniqueKeys (dedup posts) :=
  keepUnseen_unique_keys [] [] posts

theorem dedup_sublist (posts : List Post) : (dedup posts).Sublist posts :=
  keepUnseen_sublist [] [] posts

/-! ### Merge -/

theorem mergeUnsorted_ids (backend locals : List Post) :
    ids (mergeUnsorted backend locals) =
      ids backend ++ ids (keepUnseen (ids backend) (keys backend) locals) := by
  simp [mergeUnsorted, ids]

theorem mergeUnsorted_keys (backend locals : List Post) :
    keys (mergeUnsorted backend locals) =
      keys backend ++ keys (keepUnseen (ids backend) (keys backend) locals) := by
  simp [mergeUnsorted, keys]

theorem mergeUnsorted_unique_ids
    (backend locals : List Post) (h : UniqueIds backend) :
    UniqueIds (mergeUnsorted backend locals) := by
  simp [UniqueIds, mergeUnsorted_ids]
  refine (List.nodup_append).2 ⟨h, ?_, ?_⟩
  · simpa [UniqueIds, ids] using keepUnseen_unique_ids (ids backend) (keys backend) locals
  · intro id hid id' hid' heq
    subst heq
    obtain ⟨p, hp, rfl⟩ := List.mem_map.mp hid'
    exact keepUnseen_id_not_seen (ids backend) (keys backend) locals hp hid

theorem mergeUnsorted_unique_keys
    (backend locals : List Post) (h : UniqueKeys backend) :
    UniqueKeys (mergeUnsorted backend locals) := by
  simp [UniqueKeys, mergeUnsorted_keys]
  refine (List.nodup_append).2 ⟨h, ?_, ?_⟩
  · simpa [UniqueKeys, keys] using keepUnseen_unique_keys (ids backend) (keys backend) locals
  · intro key hkey key' hkey' heq
    subst heq
    obtain ⟨p, hp, rfl⟩ := List.mem_map.mp hkey'
    exact keepUnseen_key_not_seen (ids backend) (keys backend) locals hp hkey

theorem merge_unique_ids
    (backend locals : List Post) (h : UniqueIds backend) :
    UniqueIds (merge backend locals) :=
  (uniqueIds_sort _).2 (mergeUnsorted_unique_ids backend locals h)

theorem merge_unique_keys
    (backend locals : List Post) (h : UniqueKeys backend) :
    UniqueKeys (merge backend locals) :=
  (uniqueKeys_sort _).2 (mergeUnsorted_unique_keys backend locals h)

theorem merge_unique
    (backend locals : List Post) (h : UniqueIdsAndKeys backend) :
    UniqueIdsAndKeys (merge backend locals) :=
  ⟨merge_unique_ids backend locals h.1, merge_unique_keys backend locals h.2⟩

theorem mem_mergeUnsorted_backend
    {backend locals : List Post} {p : Post} (hp : p ∈ backend) :
    p ∈ mergeUnsorted backend locals :=
  List.mem_append_left _ hp

theorem mem_merge_backend
    {backend locals : List Post} {p : Post} (hp : p ∈ backend) :
    p ∈ merge backend locals :=
  (mem_sortPosts).2 (mem_mergeUnsorted_backend hp)

theorem merge_chrono (backend locals : List Post) :
    (merge backend locals).Pairwise (fun a b => chronoLe a b = true) :=
  sortPosts_chrono _

theorem merge_length_le (backend locals : List Post) :
    (merge backend locals).length ≤ backend.length + locals.length := by
  have hlen : (merge backend locals).length = (mergeUnsorted backend locals).length :=
    sortPosts_length _
  have hkeep : (keepUnseen (ids backend) (keys backend) locals).length ≤ locals.length :=
    (keepUnseen_sublist _ _ _).length_le
  simp [hlen, mergeUnsorted]
  omega

theorem local_dropped_of_backend_id
    (backend locals : List Post) {p : Post}
    (hid : p.id ∈ ids backend) :
    p ∉ keepUnseen (ids backend) (keys backend) locals := by
  intro hkept
  exact keepUnseen_id_not_seen (ids backend) (keys backend) locals hkept hid

theorem local_dropped_of_backend_key
    (backend locals : List Post) {p : Post}
    (hkey : canonicalKeyOf p ∈ keys backend) :
    p ∉ keepUnseen (ids backend) (keys backend) locals := by
  intro hkept
  exact keepUnseen_key_not_seen (ids backend) (keys backend) locals hkept hkey

/-! ### Filter -/

theorem filterPosts_sublist (posts : List Post) (filter : FeedFilter) :
    (filterPosts posts filter).Sublist posts :=
  List.filter_sublist

theorem filterPosts_unique_ids
    (posts : List Post) (filter : FeedFilter) (h : UniqueIds posts) :
    UniqueIds (filterPosts posts filter) := by
  have hsub := List.Sublist.map (fun p : Post => p.id) (filterPosts_sublist posts filter)
  exact hsub.nodup h

theorem filterPosts_unique_keys
    (posts : List Post) (filter : FeedFilter) (h : UniqueKeys posts) :
    UniqueKeys (filterPosts posts filter) := by
  have hsub := List.Sublist.map canonicalKeyOf (filterPosts_sublist posts filter)
  exact hsub.nodup h

theorem filterPosts_chrono
    (posts : List Post) (filter : FeedFilter)
    (h : posts.Pairwise (fun a b => chronoLe a b = true)) :
    (filterPosts posts filter).Pairwise (fun a b => chronoLe a b = true) :=
  h.filter _

theorem filter_all (posts : List Post) : filterPosts posts .all = posts := by
  simp [filterPosts, matchesFilter]

theorem mem_filterPosts {posts : List Post} {filter : FeedFilter} {p : Post} :
    p ∈ filterPosts posts filter ↔ p ∈ posts ∧ matchesFilter filter p = true :=
  List.mem_filter

/-! ### Pagination -/

theorem paginate_items_zero (posts : List Post) (offset : Nat) :
    (paginate posts offset 0).items = [] := by
  simp [paginate]

theorem paginate_items_pos (posts : List Post) (offset pageSize : Nat)
    (h : pageSize ≠ 0) :
    (paginate posts offset pageSize).items = (posts.drop offset).take pageSize := by
  simp [paginate, h]
  split <;> rfl

theorem paginate_length_le (posts : List Post) (offset pageSize : Nat) :
    (paginate posts offset pageSize).items.length ≤ pageSize := by
  by_cases h : pageSize = 0
  · simp [h, paginate]
  · simp [paginate_items_pos posts offset pageSize h, List.length_take]
    omega

theorem paginate_sublist (posts : List Post) (offset pageSize : Nat) :
    (paginate posts offset pageSize).items.Sublist posts := by
  by_cases h : pageSize = 0
  · simp [h, paginate]
  · rw [paginate_items_pos posts offset pageSize h]
    exact (List.take_sublist _ _).trans (List.drop_sublist _ _)

theorem paginate_unique_ids
    (posts : List Post) (offset pageSize : Nat) (h : UniqueIds posts) :
    UniqueIds (paginate posts offset pageSize).items := by
  have hsub := List.Sublist.map (fun p : Post => p.id) (paginate_sublist posts offset pageSize)
  exact hsub.nodup h

theorem paginate_unique_keys
    (posts : List Post) (offset pageSize : Nat) (h : UniqueKeys posts) :
    UniqueKeys (paginate posts offset pageSize).items := by
  have hsub := List.Sublist.map canonicalKeyOf (paginate_sublist posts offset pageSize)
  exact hsub.nodup h

theorem paginate_chrono
    (posts : List Post) (offset pageSize : Nat)
    (h : posts.Pairwise (fun a b => chronoLe a b = true)) :
    (paginate posts offset pageSize).items.Pairwise
      (fun a b => chronoLe a b = true) :=
  h.sublist (paginate_sublist posts offset pageSize)

theorem paginate_hasMore_iff_next
    (posts : List Post) (offset pageSize : Nat) :
    (paginate posts offset pageSize).hasMore = true ↔
      (paginate posts offset pageSize).nextOffset.isSome = true := by
  unfold paginate
  split
  · simp
  · rename_i hpage
    dsimp
    split <;> simp

theorem paginate_hasMore_false_of_exhausted
    (posts : List Post) (offset pageSize : Nat)
    (h : pageSize ≠ 0)
    (hex : offset + ((posts.drop offset).take pageSize).length ≥ posts.length) :
    (paginate posts offset pageSize).hasMore = false := by
  have hlt : ¬ offset + ((posts.drop offset).take pageSize).length < posts.length :=
    Nat.not_lt.mpr hex
  simp [paginate, h, List.length_take]
  split
  · rename_i hnext
    exact (hlt (by simpa [List.length_take] using hnext)).elim
  · rfl

theorem filterPaginate_items
    (posts : List Post) (filter : FeedFilter) (offset pageSize : Nat) :
    (filterPaginate posts filter offset pageSize).items =
      (paginate (filterPosts posts filter) offset pageSize).items :=
  rfl

theorem mergedPage_unique
    (backend locals : List Post) (filter : FeedFilter) (offset pageSize : Nat)
    (h : UniqueIdsAndKeys backend) :
    UniqueIdsAndKeys (mergedPage backend locals filter offset pageSize).items := by
  have hm := merge_unique backend locals h
  have hf : UniqueIdsAndKeys (filterPosts (merge backend locals) filter) :=
    ⟨filterPosts_unique_ids _ _ hm.1, filterPosts_unique_keys _ _ hm.2⟩
  exact ⟨paginate_unique_ids _ _ _ hf.1, paginate_unique_keys _ _ _ hf.2⟩

theorem mergedPage_chrono
    (backend locals : List Post) (filter : FeedFilter) (offset pageSize : Nat) :
    (mergedPage backend locals filter offset pageSize).items.Pairwise
      (fun a b => chronoLe a b = true) :=
  paginate_chrono _ _ _ (filterPosts_chrono _ _ (merge_chrono backend locals))

theorem mergedPage_length_le
    (backend locals : List Post) (filter : FeedFilter) (offset pageSize : Nat) :
    (mergedPage backend locals filter offset pageSize).items.length ≤ pageSize :=
  paginate_length_le _ _ _

theorem paginate_first_page_append
    (posts : List Post) (pageSize : Nat) (h : pageSize ≠ 0) :
    (paginate posts 0 pageSize).items ++ posts.drop pageSize = posts := by
  simp [paginate_items_pos posts 0 pageSize h, List.take_append_drop]

/-! ### Local cap -/

theorem capLocal_eq_take (posts : List Post) (cap : Nat) :
    capLocal posts cap = posts.take cap :=
  rfl

theorem capLocal_length_le (posts : List Post) (cap : Nat) :
    (capLocal posts cap).length ≤ cap := by
  simp [capLocal, List.length_take]
  omega

theorem capLocal_length_eq_min (posts : List Post) (cap : Nat) :
    (capLocal posts cap).length = min cap posts.length := by
  simp [capLocal, List.length_take]

theorem capLocal_sublist (posts : List Post) (cap : Nat) :
    (capLocal posts cap).Sublist posts :=
  List.take_sublist _ _

theorem capLocal_unique_ids
    (posts : List Post) (cap : Nat) (h : UniqueIds posts) :
    UniqueIds (capLocal posts cap) := by
  have hsub := List.Sublist.map (fun p : Post => p.id) (capLocal_sublist posts cap)
  exact hsub.nodup h

theorem capLocal_unique_keys
    (posts : List Post) (cap : Nat) (h : UniqueKeys posts) :
    UniqueKeys (capLocal posts cap) := by
  have hsub := List.Sublist.map canonicalKeyOf (capLocal_sublist posts cap)
  exact hsub.nodup h

theorem capLocal_chrono
    (posts : List Post) (cap : Nat)
    (h : posts.Pairwise (fun a b => chronoLe a b = true)) :
    (capLocal posts cap).Pairwise (fun a b => chronoLe a b = true) :=
  h.take

theorem capLocal_default_length (posts : List Post) :
    (capLocalDefault posts).length ≤ DEFAULT_LOCAL_CAP :=
  capLocal_length_le posts DEFAULT_LOCAL_CAP

theorem prependAndCap_length_le (newPosts existing : List Post) (cap : Nat) :
    (prependAndCap newPosts existing cap).length ≤ cap :=
  capLocal_length_le _ _

theorem prependAndCap_keeps_newest_prefix
    (newPosts existing : List Post) (cap : Nat)
    (h : newPosts.length ≤ cap) :
    (prependAndCap newPosts existing cap).take newPosts.length = newPosts := by
  simp [prependAndCap, capLocal, List.take_take]
  have hmin : min newPosts.length cap = newPosts.length := Nat.min_eq_left h
  simp [hmin]

theorem capLocal_retains_prefix
    (posts : List Post) (cap : Nat) {p : Post}
    (hp : p ∈ posts.take cap) :
    p ∈ capLocal posts cap :=
  hp

theorem capLocal_drops_suffix
    (posts : List Post) (cap : Nat) :
    capLocal posts cap ++ posts.drop cap = posts :=
  List.take_append_drop cap posts

/-! ### Appending lookup -/

theorem findAppendIndex_prefers_id
    (posts : List Post) (id : PostId) (key : String) (idx : Nat)
    (h : lastIndexById posts id = some idx) :
    findAppendIndex posts id key = some idx := by
  simp [findAppendIndex, h]

theorem findAppendIndex_falls_back_to_key
    (posts : List Post) (id : PostId) (key : String)
    (h : lastIndexById posts id = none) :
    findAppendIndex posts id key = lastIndexByKey posts key := by
  simp [findAppendIndex, h]

/-! ### iOS cursor pagination -/

theorem maxEmptyPageAdvances_eq : maxEmptyPageAdvances = 10 :=
  rfl

theorem normalizedCursor_none : normalizedCursor none = none :=
  rfl

theorem trimCursor_empty : trimCursor "" = "" := by
  simp [trimCursor, dropLeadingWhitespaceFuel]

theorem normalizedCursor_empty : normalizedCursor (some "") = none := by
  simp [normalizedCursor, trimCursor_empty]

theorem feedHasMore_iff (cursor : Option String) :
    feedHasMore cursor = true ↔ (normalizedCursor cursor).isSome = true := by
  simp [feedHasMore]

theorem feedHasMore_none : feedHasMore none = false :=
  rfl

theorem feedHasMore_empty : feedHasMore (some "") = false := by
  simp [feedHasMore, normalizedCursor_empty]

theorem visiblePosts_eq_filter (feed : LoadedFeed) :
    visiblePosts feed = filterPosts feed.posts feed.filter :=
  rfl

theorem visiblePosts_sublist (feed : LoadedFeed) :
    (visiblePosts feed).Sublist feed.posts :=
  filterPosts_sublist feed.posts feed.filter

theorem visiblePosts_preserves_order
    (feed : LoadedFeed)
    (h : feed.posts.Pairwise (fun a b => chronoLe a b = true)) :
    (visiblePosts feed).Pairwise (fun a b => chronoLe a b = true) :=
  filterPosts_chrono feed.posts feed.filter h

theorem applyBackendPage_filter_preserved
    (feed : LoadedFeed) (page : BackendPage) (locals : List Post) :
    (applyBackendPage feed page locals).filter = feed.filter :=
  rfl

theorem applyBackendPage_cursor_normalized
    (feed : LoadedFeed) (page : BackendPage) (locals : List Post) :
    (applyBackendPage feed page locals).nextCursor =
      normalizedCursor page.nextCursor :=
  rfl

theorem skipEmptyPages_nil (fuel : Nat) :
    skipEmptyPages fuel [] = none := by
  cases fuel <;> rfl

theorem advanceLoop_advances_le
    (locals : List Post) (visibleBefore fuel : Nat) (feed : LoadedFeed)
    (pages : List BackendPage) (advances : Nat) :
    (advanceLoop locals visibleBefore fuel feed pages advances).2 ≤
      advances + fuel := by
  induction fuel generalizing feed pages advances with
  | zero =>
    simp [advanceLoop]
  | succ fuel ih =>
    simp [advanceLoop]
    split
    · omega
    · match pages with
      | [] =>
        simp
      | page :: rest =>
        simp
        split
        · omega
        · split
          · omega
          · have := ih (applyBackendPage feed page locals) rest (advances + 1)
            omega

theorem advanceFeed_advances_le
    (feed : LoadedFeed) (pages : List BackendPage) (locals : List Post)
    (visibleBefore : Nat) :
    (advanceFeedUntilVisiblePostsGrow feed pages locals visibleBefore).2 ≤
      maxEmptyPageAdvances := by
  simpa [advanceFeedUntilVisiblePostsGrow] using
    advanceLoop_advances_le locals visibleBefore maxEmptyPageAdvances feed pages 0

end LocalMerge
