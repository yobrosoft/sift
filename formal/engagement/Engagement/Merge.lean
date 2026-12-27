import Engagement.Model

namespace Engagement

/-! ### URL helpers -/

theorem urls_append (xs ys : List FeedItem) :
    urls (xs ++ ys) = urls xs ++ urls ys := by
  simp [urls]

theorem nodup_singleton_url (url : String) : [url].Nodup := by
  simp

theorem urls_map_replace
    (items : List FeedItem) (url : String) (chosen : FeedItem)
    (hchosen : chosen.canonicalURL = url) :
    urls (items.map fun cur => if cur.canonicalURL = url then chosen else cur) =
      urls items := by
  induction items with
  | nil => rfl
  | cons head tail ih =>
    change (if head.canonicalURL = url then chosen else head).canonicalURL ::
        urls (tail.map fun cur => if cur.canonicalURL = url then chosen else cur) =
      head.canonicalURL :: urls tail
    by_cases h : head.canonicalURL = url
    · simp [h, hchosen, ih]
    · simp [h, ih]

theorem preferItem_url (a b : FeedItem) (h : a.canonicalURL = b.canonicalURL) :
    (preferItem a b).canonicalURL = a.canonicalURL := by
  unfold preferItem
  by_cases h1 : (a.pinned && !b.pinned) = true
  · rw [ite_eq_left h1]
  · rw [ite_eq_right h1]
    by_cases h2 : (b.pinned && !a.pinned) = true
    · rw [ite_eq_left h2]; exact h.symm
    · rw [ite_eq_right h2]
      by_cases h3 : a.timestamp > b.timestamp
      · rw [ite_eq_left h3]
      · rw [ite_eq_right h3]
        by_cases h4 : b.timestamp > a.timestamp
        · rw [ite_eq_left h4]; exact h.symm
        · rw [ite_eq_right h4]
          by_cases h5 : a.canonicalURL ≥ b.canonicalURL
          · rw [ite_eq_left h5]
          · rw [ite_eq_right h5]; exact h.symm

/-! ### find / upsert -/

theorem url_mem_urls (items : List FeedItem) (url : String) :
    url ∈ urls items ↔ ∃ item, item ∈ items ∧ item.canonicalURL = url := by
  simp [urls]

theorem mem_urls_of_find_some
    (items : List FeedItem) (url : String) (item : FeedItem)
    (h : findItem items url = some item) :
    url ∈ urls items := by
  induction items with
  | nil => simp [findItem] at h
  | cons head tail ih =>
    simp [findItem, List.find?] at h
    by_cases heq : (head.canonicalURL == url) = true
    · have : head.canonicalURL = url := beq_iff_eq.mp heq
      exact (url_mem_urls (head :: tail) url).mpr ⟨head, List.mem_cons_self, this⟩
    · simp [heq] at h
      have htail := ih h
      obtain ⟨found, hmem, hurl⟩ := (url_mem_urls tail url).mp htail
      exact (url_mem_urls (head :: tail) url).mpr
        ⟨found, List.mem_cons_of_mem _ hmem, hurl⟩

theorem find_url_eq_of_find_some
    (items : List FeedItem) (url : String) (item : FeedItem)
    (h : findItem items url = some item) :
    item.canonicalURL = url := by
  induction items with
  | nil => simp [findItem] at h
  | cons head tail ih =>
    simp [findItem, List.find?] at h
    by_cases heq : (head.canonicalURL == url) = true
    · have hitem : head = item := by
        simp [heq] at h
        exact h
      have : head.canonicalURL = url := beq_iff_eq.mp heq
      rw [← hitem, this]
    · simp [heq] at h
      exact ih h

theorem findItem_none_not_mem
    (items : List FeedItem) (url : String)
    (h : findItem items url = none) :
    url ∉ urls items := by
  induction items with
  | nil => simp [urls]
  | cons head tail ih =>
    simp [findItem, List.find?] at h
    have hhead : (head.canonicalURL == url) = false := by
      cases hb : head.canonicalURL == url <;> simp_all
    have htail : findItem tail url = none := by
      simpa [findItem, List.find?, hhead] using h
    have hne : head.canonicalURL ≠ url := by
      intro heq
      simp [heq] at hhead
    intro hmem
    obtain ⟨found, hin, hurl⟩ := (url_mem_urls (head :: tail) url).mp hmem
    cases hin with
    | head => exact hne hurl
    | tail _ htailmem =>
      exact ih htail ((url_mem_urls tail url).mpr ⟨found, htailmem, hurl⟩)

theorem upsertItem_urls_fresh
    (item : FeedItem) (items : List FeedItem)
    (h : findItem items item.canonicalURL = none) :
    urls (upsertItem item items) = urls items ++ [item.canonicalURL] := by
  simp [upsertItem, h, urls]

theorem upsertItem_urls_existing
    (item existing : FeedItem) (items : List FeedItem)
    (h : findItem items item.canonicalURL = some existing) :
    urls (upsertItem item items) = urls items := by
  have hurl : existing.canonicalURL = item.canonicalURL :=
    find_url_eq_of_find_some items item.canonicalURL existing h
  simp [upsertItem, h]
  exact urls_map_replace items item.canonicalURL (preferItem existing item)
    (by simp [preferItem_url existing item hurl, hurl])

theorem nodup_upsert_fresh
    (item : FeedItem) (items : List FeedItem)
    (hn : (urls items).Nodup)
    (h : findItem items item.canonicalURL = none) :
    (urls (upsertItem item items)).Nodup := by
  rw [upsertItem_urls_fresh item items h]
  refine (List.nodup_append).mpr ⟨hn, nodup_singleton_url _, ?_⟩
  intro url hurl b hb
  have hb' : b = item.canonicalURL := by simpa using hb
  intro heq
  have : url = item.canonicalURL := heq.trans hb'
  exact findItem_none_not_mem items item.canonicalURL h (this ▸ hurl)

theorem nodup_upsert
    (item : FeedItem) (items : List FeedItem)
    (hn : (urls items).Nodup) :
    (urls (upsertItem item items)).Nodup := by
  cases hfind : findItem items item.canonicalURL with
  | none => exact nodup_upsert_fresh item items hn hfind
  | some existing =>
    simpa [upsertItem_urls_existing item existing items hfind] using hn

theorem foldl_upsert_nodup
    (items acc : List FeedItem)
    (hn : (urls acc).Nodup) :
    (urls (items.foldl (fun acc item => upsertItem item acc) acc)).Nodup := by
  induction items generalizing acc with
  | nil => simpa using hn
  | cons head tail ih =>
    exact ih (upsertItem head acc) (nodup_upsert head acc hn)

theorem dedupItems_nodup (items : List FeedItem) :
    (urls (dedupItems items)).Nodup :=
  foldl_upsert_nodup items [] (by simp [urls])

theorem mem_upsert_url
    (item : FeedItem) (items : List FeedItem) (url : String) :
    url ∈ urls (upsertItem item items) ↔
      url = item.canonicalURL ∨ url ∈ urls items := by
  cases hfind : findItem items item.canonicalURL with
  | none =>
    simp [upsertItem_urls_fresh item items hfind, or_comm]
  | some existing =>
    have hmem : item.canonicalURL ∈ urls items :=
      mem_urls_of_find_some items item.canonicalURL existing hfind
    rw [upsertItem_urls_existing item existing items hfind]
    constructor
    · intro hmem'; exact Or.inr hmem'
    · intro h
      cases h with
      | inl heq => simpa [heq] using hmem
      | inr hmem' => exact hmem'

theorem foldl_upsert_url
    (items acc : List FeedItem) (url : String) :
    url ∈ urls (items.foldl (fun acc item => upsertItem item acc) acc) ↔
      url ∈ urls acc ∨ url ∈ urls items := by
  induction items generalizing acc with
  | nil => simp [urls]
  | cons head tail ih =>
    change url ∈ urls (tail.foldl (fun acc item => upsertItem item acc) (upsertItem head acc)) ↔
      url ∈ urls acc ∨ url ∈ urls (head :: tail)
    rw [ih]
    constructor
    · intro h
      cases h with
      | inl hup =>
        have := (mem_upsert_url head acc url).mp hup
        cases this with
        | inl heq => exact Or.inr ((url_mem_urls (head :: tail) url).mpr ⟨head, List.mem_cons_self, heq.symm⟩)
        | inr hacc => exact Or.inl hacc
      | inr htail =>
        exact Or.inr ((url_mem_urls (head :: tail) url).mpr (by
          obtain ⟨found, hmem, hurl⟩ := (url_mem_urls tail url).mp htail
          exact ⟨found, List.mem_cons_of_mem _ hmem, hurl⟩))
    · intro h
      cases h with
      | inl hacc =>
        exact Or.inl ((mem_upsert_url head acc url).mpr (Or.inr hacc))
      | inr hitems =>
        obtain ⟨found, hmem, hurl⟩ := (url_mem_urls (head :: tail) url).mp hitems
        cases hmem with
        | head =>
          exact Or.inl ((mem_upsert_url head acc url).mpr (Or.inl hurl.symm))
        | tail _ htail =>
          exact Or.inr ((url_mem_urls tail url).mpr ⟨found, htail, hurl⟩)

theorem dedupItems_url_mem (items : List FeedItem) (url : String) :
    url ∈ urls (dedupItems items) ↔ url ∈ urls items := by
  simpa [dedupItems, urls] using foldl_upsert_url items [] url

/-! ### Recency sort -/

theorem mem_insertByRecency (item x : FeedItem) (items : List FeedItem) :
    x ∈ insertByRecency item items ↔ x = item ∨ x ∈ items := by
  induction items with
  | nil => simp [insertByRecency]
  | cons head tail ih =>
    unfold insertByRecency
    by_cases hbefore : recencyBefore item head = true
    · simp [hbefore]
    · simp [hbefore, ih]
      constructor
      · intro h
        cases h with
        | inl heq => exact Or.inr (Or.inl heq)
        | inr hrest =>
          cases hrest with
          | inl heq => exact Or.inl heq
          | inr hmem => exact Or.inr (Or.inr hmem)
      · intro h
        cases h with
        | inl heq => exact Or.inr (Or.inl heq)
        | inr hrest =>
          cases hrest with
          | inl heq => exact Or.inl heq
          | inr hmem => exact Or.inr (Or.inr hmem)

theorem url_mem_insertByRecency (item : FeedItem) (items : List FeedItem) (url : String) :
    url ∈ urls (insertByRecency item items) ↔
      url = item.canonicalURL ∨ url ∈ urls items := by
  induction items with
  | nil => simp [insertByRecency, urls]
  | cons head tail ih =>
    unfold insertByRecency
    by_cases hbefore : recencyBefore item head = true
    · simp [hbefore]
      constructor
      · intro h
        obtain ⟨found, hmem, hurl⟩ := (url_mem_urls (item :: head :: tail) url).mp h
        cases hmem with
        | head => exact Or.inl hurl.symm
        | tail _ hrest =>
          exact Or.inr ((url_mem_urls (head :: tail) url).mpr ⟨found, hrest, hurl⟩)
      · intro h
        cases h with
        | inl heq =>
          exact (url_mem_urls (item :: head :: tail) url).mpr
            ⟨item, List.mem_cons_self, heq.symm⟩
        | inr hrest =>
          obtain ⟨found, hmem, hurl⟩ := (url_mem_urls (head :: tail) url).mp hrest
          exact (url_mem_urls (item :: head :: tail) url).mpr
            ⟨found, List.mem_cons_of_mem _ hmem, hurl⟩
    · simp [hbefore]
      constructor
      · intro h
        obtain ⟨found, hmem, hurl⟩ :=
          (url_mem_urls (head :: insertByRecency item tail) url).mp h
        cases hmem with
        | head => exact Or.inr ((url_mem_urls (head :: tail) url).mpr
            ⟨head, List.mem_cons_self, hurl⟩)
        | tail _ hrest =>
          have := ih.mp ((url_mem_urls (insertByRecency item tail) url).mpr ⟨found, hrest, hurl⟩)
          cases this with
          | inl heq => exact Or.inl heq
          | inr hmem' =>
            obtain ⟨found', hin, hurl'⟩ := (url_mem_urls tail url).mp hmem'
            exact Or.inr ((url_mem_urls (head :: tail) url).mpr
              ⟨found', List.mem_cons_of_mem _ hin, hurl'⟩)
      · intro h
        cases h with
        | inl heq =>
          have htail : url ∈ urls (insertByRecency item tail) := ih.mpr (Or.inl heq)
          obtain ⟨found, hmem, hurl⟩ := (url_mem_urls (insertByRecency item tail) url).mp htail
          exact (url_mem_urls (head :: insertByRecency item tail) url).mpr
            ⟨found, List.mem_cons_of_mem _ hmem, hurl⟩
        | inr hrest =>
          obtain ⟨found, hmem, hurl⟩ := (url_mem_urls (head :: tail) url).mp hrest
          cases hmem with
          | head =>
            exact (url_mem_urls (head :: insertByRecency item tail) url).mpr
              ⟨head, List.mem_cons_self, hurl⟩
          | tail _ htail =>
            have hins : url ∈ urls (insertByRecency item tail) :=
              ih.mpr (Or.inr ((url_mem_urls tail url).mpr ⟨found, htail, hurl⟩))
            obtain ⟨found', hin, hurl'⟩ :=
              (url_mem_urls (insertByRecency item tail) url).mp hins
            exact (url_mem_urls (head :: insertByRecency item tail) url).mpr
              ⟨found', List.mem_cons_of_mem _ hin, hurl'⟩

theorem nodup_insertByRecency
    (item : FeedItem) (items : List FeedItem)
    (hn : (urls items).Nodup)
    (hnew : item.canonicalURL ∉ urls items) :
    (urls (insertByRecency item items)).Nodup := by
  induction items with
  | nil => simp [insertByRecency, urls]
  | cons head tail ih =>
    unfold insertByRecency
    by_cases hbefore : recencyBefore item head = true
    · simp [hbefore]
      change (item.canonicalURL :: urls (head :: tail)).Nodup
      refine List.nodup_cons.mpr ⟨hnew, hn⟩
    · have hntail : (urls tail).Nodup := (List.nodup_cons.mp hn).2
      have hhead : head.canonicalURL ∉ urls tail := (List.nodup_cons.mp hn).1
      have htailnew : item.canonicalURL ∉ urls tail := by
        intro hmem
        exact hnew ((url_mem_urls (head :: tail) item.canonicalURL).mpr
          (by
            obtain ⟨found, hin, hurl⟩ := (url_mem_urls tail item.canonicalURL).mp hmem
            exact ⟨found, List.mem_cons_of_mem _ hin, hurl⟩))
      have hne : head.canonicalURL ≠ item.canonicalURL := by
        intro heq
        exact hnew ((url_mem_urls (head :: tail) item.canonicalURL).mpr
          ⟨head, List.mem_cons_self, heq⟩)
      simp [hbefore]
      change (head.canonicalURL :: urls (insertByRecency item tail)).Nodup
      refine List.nodup_cons.mpr ⟨?_, ih hntail htailnew⟩
      intro hmem
      have := (url_mem_insertByRecency item tail head.canonicalURL).mp hmem
      cases this with
      | inl heq => exact hne heq
      | inr htail => exact hhead htail

theorem mem_sortByRecency (x : FeedItem) (items : List FeedItem) :
    x ∈ sortByRecency items ↔ x ∈ items := by
  induction items with
  | nil => simp [sortByRecency]
  | cons head tail ih =>
    change x ∈ insertByRecency head (sortByRecency tail) ↔ x ∈ head :: tail
    rw [mem_insertByRecency, ih]
    simp

theorem url_mem_sortByRecency (items : List FeedItem) (url : String) :
    url ∈ urls (sortByRecency items) ↔ url ∈ urls items := by
  induction items with
  | nil => simp [sortByRecency, urls]
  | cons head tail ih =>
    change url ∈ urls (insertByRecency head (sortByRecency tail)) ↔ url ∈ urls (head :: tail)
    rw [url_mem_insertByRecency, ih]
    constructor
    · intro h
      cases h with
      | inl heq =>
        exact (url_mem_urls (head :: tail) url).mpr ⟨head, List.mem_cons_self, heq.symm⟩
      | inr htail =>
        obtain ⟨found, hmem, hurl⟩ := (url_mem_urls tail url).mp htail
        exact (url_mem_urls (head :: tail) url).mpr ⟨found, List.mem_cons_of_mem _ hmem, hurl⟩
    · intro h
      obtain ⟨found, hmem, hurl⟩ := (url_mem_urls (head :: tail) url).mp h
      cases hmem with
      | head => exact Or.inl hurl.symm
      | tail _ htail =>
        exact Or.inr ((url_mem_urls tail url).mpr ⟨found, htail, hurl⟩)

theorem nodup_sortByRecency
    (items : List FeedItem) (hn : (urls items).Nodup) :
    (urls (sortByRecency items)).Nodup := by
  induction items with
  | nil => simp [sortByRecency, urls]
  | cons head tail ih =>
    have hntail : (urls tail).Nodup := (List.nodup_cons.mp hn).2
    have hhead : head.canonicalURL ∉ urls tail := (List.nodup_cons.mp hn).1
    have hsort : (urls (sortByRecency tail)).Nodup := ih hntail
    have hnew : head.canonicalURL ∉ urls (sortByRecency tail) := by
      intro hmem
      exact hhead ((url_mem_sortByRecency tail head.canonicalURL).mp hmem)
    simpa [sortByRecency, List.foldr] using
      nodup_insertByRecency head (sortByRecency tail) hsort hnew

/-! ### Filter, take, cap -/

theorem urls_filter_sublist (p : FeedItem → Bool) (items : List FeedItem) :
    List.Sublist (urls (items.filter p)) (urls items) := by
  induction items with
  | nil => simp [urls]
  | cons head tail ih =>
    by_cases hp : p head = true
    · simp [List.filter, hp]
      change List.Sublist (head.canonicalURL :: urls (tail.filter p))
        (head.canonicalURL :: urls tail)
      exact List.Sublist.cons_cons _ ih
    · have : p head = false := by
        cases hb : p head <;> simp_all
      simp [List.filter, this]
      change List.Sublist (urls (tail.filter p)) (head.canonicalURL :: urls tail)
      exact List.Sublist.cons _ ih

theorem nodup_filter
    (p : FeedItem → Bool) (items : List FeedItem)
    (hn : (urls items).Nodup) :
    (urls (items.filter p)).Nodup :=
  hn.sublist (urls_filter_sublist p items)

theorem urls_take (n : Nat) (items : List FeedItem) :
    urls (items.take n) = (urls items).take n := by
  simp [urls, List.map_take]

theorem nodup_take
    (n : Nat) (items : List FeedItem) (hn : (urls items).Nodup) :
    (urls (items.take n)).Nodup := by
  rw [urls_take]
  exact hn.sublist (List.take_sublist n (urls items))

theorem url_mem_filter
    (p : FeedItem → Bool) (items : List FeedItem) (url : String)
    (h : url ∈ urls (items.filter p)) :
    url ∈ urls items :=
  (urls_filter_sublist p items).subset h

theorem pinned_unpinned_disjoint
    (items : List FeedItem) (hn : (urls items).Nodup) (url : String)
    (hp : url ∈ urls (pinnedItems items)) :
    url ∉ urls (unpinnedItems items) := by
  induction items with
  | nil => simp [pinnedItems, urls] at hp
  | cons head tail ih =>
    have hnt : (urls tail).Nodup := (List.nodup_cons.mp hn).2
    have hhead : head.canonicalURL ∉ urls tail := (List.nodup_cons.mp hn).1
    by_cases hpinned : head.pinned = true
    · have hpin : url ∈ urls (head :: pinnedItems tail) := by
        simpa [pinnedItems, List.filter, hpinned] using hp
      have hunpin_eq : unpinnedItems (head :: tail) = unpinnedItems tail := by
        simp [unpinnedItems, List.filter, hpinned]
      rw [hunpin_eq]
      obtain ⟨found, hmem, hurl⟩ := (url_mem_urls (head :: pinnedItems tail) url).mp hpin
      cases hmem with
      | head =>
        intro hun
        have htailu : url ∈ urls tail :=
          url_mem_filter (fun item => !item.pinned) tail url hun
        exact hhead (hurl ▸ htailu)
      | tail _ htailmem =>
        have hptail : url ∈ urls (pinnedItems tail) :=
          (url_mem_urls (pinnedItems tail) url).mpr ⟨found, htailmem, hurl⟩
        exact ih hnt hptail
    · have hpin_eq : pinnedItems (head :: tail) = pinnedItems tail := by
        simp [pinnedItems, List.filter, hpinned]
      have hptail : url ∈ urls (pinnedItems tail) := by
        simpa [hpin_eq] using hp
      have hnot := ih hnt hptail
      intro hun
      have hun' : url ∈ urls (head :: unpinnedItems tail) := by
        simpa [unpinnedItems, List.filter, hpinned] using hun
      obtain ⟨found, hmem, hurl⟩ := (url_mem_urls (head :: unpinnedItems tail) url).mp hun'
      cases hmem with
      | head =>
        have htailp : url ∈ urls tail :=
          url_mem_filter (fun item => item.pinned) tail url hptail
        exact hhead (hurl ▸ htailp)
      | tail _ htailmem =>
        exact hnot ((url_mem_urls (unpinnedItems tail) url).mpr ⟨found, htailmem, hurl⟩)

theorem capFeed_length_le (cap : Nat) (items : List FeedItem) :
    (capFeed cap items).length ≤ cap := by
  unfold capFeed
  by_cases h : (sortByRecency (pinnedItems items)).length ≥ cap
  · simp [h, List.length_take]
  · simp [h, List.length_append, List.length_take]
    have hle : (sortByRecency (pinnedItems items)).length ≤ cap :=
      Nat.le_of_lt (Nat.lt_of_not_ge h)
    have hmin :=
      Nat.min_le_left (cap - (sortByRecency (pinnedItems items)).length)
        (sortByRecency (unpinnedItems items)).length
    omega

theorem capFeed_nodup
    (cap : Nat) (items : List FeedItem) (hn : (urls items).Nodup) :
    (urls (capFeed cap items)).Nodup := by
  unfold capFeed
  have hp : (urls (pinnedItems items)).Nodup :=
    nodup_filter (fun item => item.pinned) items hn
  have hu : (urls (unpinnedItems items)).Nodup :=
    nodup_filter (fun item => !item.pinned) items hn
  have hps : (urls (sortByRecency (pinnedItems items))).Nodup :=
    nodup_sortByRecency _ hp
  have hus : (urls (sortByRecency (unpinnedItems items))).Nodup :=
    nodup_sortByRecency _ hu
  by_cases h : (sortByRecency (pinnedItems items)).length ≥ cap
  · simp [h]
    exact nodup_take cap _ hps
  · simp [h]
    rw [urls_append]
    have htake := nodup_take (cap - (sortByRecency (pinnedItems items)).length)
      (sortByRecency (unpinnedItems items)) hus
    refine (List.nodup_append).mpr ⟨hps, htake, ?_⟩
    intro url hpin b hb
    have hpin' : url ∈ urls (pinnedItems items) :=
      (url_mem_sortByRecency (pinnedItems items) url).mp hpin
    have hbTake : b ∈ (urls (sortByRecency (unpinnedItems items))).take
        (cap - (sortByRecency (pinnedItems items)).length) := by
      simpa [urls_take] using hb
    have hunpin' : b ∈ urls (unpinnedItems items) :=
      (url_mem_sortByRecency (unpinnedItems items) b).mp
        (List.mem_of_mem_take hbTake)
    intro heq
    exact pinned_unpinned_disjoint items hn url hpin' (heq ▸ hunpin')

/-! ### Merge invariants -/

theorem mergePending_nodup (visible pending : List FeedItem) (cap : Nat) :
    (urls (mergePending visible pending cap)).Nodup :=
  capFeed_nodup cap (dedupItems (visible ++ pending))
    (dedupItems_nodup (visible ++ pending))

theorem mergePending_unique (visible pending : List FeedItem) (cap : Nat) :
    uniqueURLs (mergePending visible pending cap) = true := by
  simp [uniqueURLs, mergePending_nodup visible pending cap]

theorem mergePending_length_le (visible pending : List FeedItem) (cap : Nat) :
    (mergePending visible pending cap).length ≤ cap :=
  capFeed_length_le cap (dedupItems (visible ++ pending))

theorem mergePendingDefault_length_le (visible pending : List FeedItem) :
    (mergePendingDefault visible pending).length ≤ DEFAULT_FEED_CAP :=
  mergePending_length_le visible pending DEFAULT_FEED_CAP

theorem insertByRecency_length (item : FeedItem) (items : List FeedItem) :
    (insertByRecency item items).length = items.length + 1 := by
  induction items with
  | nil => simp [insertByRecency]
  | cons head tail ih =>
    unfold insertByRecency
    by_cases hbefore : recencyBefore item head = true
    · simp [hbefore]
    · simp [hbefore, ih]

theorem sortByRecency_length (items : List FeedItem) :
    (sortByRecency items).length = items.length := by
  induction items with
  | nil => simp [sortByRecency]
  | cons head tail ih =>
    change (insertByRecency head (sortByRecency tail)).length = tail.length + 1
    rw [insertByRecency_length, ih]

theorem mem_pinned_sort (item : FeedItem) (items : List FeedItem)
    (h : item ∈ pinnedItems items) :
    item ∈ sortByRecency (pinnedItems items) :=
  (mem_sortByRecency item (pinnedItems items)).mpr h

theorem capFeed_keeps_pinned
    (cap : Nat) (items : List FeedItem) (item : FeedItem)
    (hcap : (pinnedItems items).length ≤ cap)
    (hmem : item ∈ pinnedItems items) :
    item ∈ capFeed cap items := by
  unfold capFeed
  have hlen : (sortByRecency (pinnedItems items)).length = (pinnedItems items).length := by
    -- sort preserves membership; length equality needs a stronger lemma
    have hmem' := mem_pinned_sort item items hmem
    -- prove length via induction separately
    exact sortByRecency_length (pinnedItems items)
  by_cases hge : (sortByRecency (pinnedItems items)).length ≥ cap
  · have heq : (pinnedItems items).length = cap := by omega
    have : (sortByRecency (pinnedItems items)).length = cap := by omega
    simp [hge]
    -- take cap of a list of length cap is the whole list
    have htake : (sortByRecency (pinnedItems items)).take cap =
        sortByRecency (pinnedItems items) := by
      rw [← this]
      exact List.take_length
    simpa [htake] using mem_pinned_sort item items hmem
  · simp [hge]
    exact Or.inl (mem_pinned_sort item items hmem)

theorem mergePending_keeps_pinned
    (visible pending : List FeedItem) (cap : Nat) (item : FeedItem)
    (hcap : (pinnedItems (dedupItems (visible ++ pending))).length ≤ cap)
    (hmem : item ∈ pinnedItems (dedupItems (visible ++ pending))) :
    item ∈ mergePending visible pending cap :=
  capFeed_keeps_pinned cap (dedupItems (visible ++ pending)) item hcap hmem

/-! ### Newer unpinned items win eviction -/

def timestampLE (a b : FeedItem) : Prop :=
  a.timestamp ≤ b.timestamp

theorem recencyBefore_of_gt (a b : FeedItem) (h : a.timestamp > b.timestamp) :
    recencyBefore a b = true := by
  simp [recencyBefore, h]

theorem insertByRecency_head_or
    (item head : FeedItem) (tail : List FeedItem) :
    insertByRecency item (head :: tail) = item :: head :: tail ∨
      insertByRecency item (head :: tail) = head :: insertByRecency item tail := by
  unfold insertByRecency
  by_cases h : recencyBefore item head = true
  · exact Or.inl (by rw [ite_eq_left h])
  · refine Or.inr ?_
    rw [ite_eq_right h]
    cases tail <;> rfl

/--
If `p` is kept among the newest unpinned prefix and `q` is an unpinned item
with a strictly newer timestamp, then `q` is also kept. This is the eviction
policy: older non-pinned items are dropped first.
-/
theorem newer_unpinned_kept_of_older_kept
    (sortedUnpinned : List FeedItem) (keep : Nat) (p q : FeedItem)
    (hordered : List.Pairwise (fun a b => b.timestamp ≤ a.timestamp) sortedUnpinned)
    (hp : p ∈ sortedUnpinned.take keep)
    (hq : q ∈ sortedUnpinned)
    (hnewer : q.timestamp > p.timestamp) :
    q ∈ sortedUnpinned.take keep := by
  -- Find indices: a newer item cannot sit after an older kept item in a
  -- timestamp-descending list.
  induction sortedUnpinned generalizing keep with
  | nil => simp at hq
  | cons head tail ih =>
    have htail := (List.pairwise_cons.mp hordered).2
    have hhead := (List.pairwise_cons.mp hordered).1
    cases keep with
    | zero => simp at hp
    | succ keep =>
      simp [List.take] at hp ⊢
      cases hp with
      | inl hphead =>
        have hq' := List.mem_cons.mp hq
        cases hq' with
        | inl hqhead =>
          have : q.timestamp = p.timestamp := by simp [hphead, hqhead]
          omega
        | inr hqtail =>
          have : q.timestamp ≤ head.timestamp := hhead q hqtail
          have : p.timestamp = head.timestamp := by simp [hphead]
          omega
      | inr hptail =>
        have hq' := List.mem_cons.mp hq
        cases hq' with
        | inl hqhead => exact Or.inl hqhead
        | inr hqtail =>
          exact Or.inr (ih keep htail hptail hqtail)

theorem insertByRecency_pairwise
    (item : FeedItem) (items : List FeedItem)
    (h : List.Pairwise (fun a b => b.timestamp ≤ a.timestamp) items) :
    List.Pairwise (fun a b => b.timestamp ≤ a.timestamp) (insertByRecency item items) := by
  induction items with
  | nil => simp [insertByRecency]
  | cons head tail ih =>
    have htail := (List.pairwise_cons.mp h).2
    have hhead := (List.pairwise_cons.mp h).1
    unfold insertByRecency
    by_cases hbefore : recencyBefore item head = true
    · rw [ite_eq_left hbefore]
      refine List.pairwise_cons.mpr ⟨?_, h⟩
      intro x hx
      have hrec : recencyBefore item head = true := hbefore
      simp [recencyBefore] at hrec
      have hx' := List.mem_cons.mp hx
      cases hrec with
      | inl hgt =>
        cases hx' with
        | inl hxhead =>
          subst hxhead
          exact Int.le_of_lt hgt
        | inr hxtail =>
          have : x.timestamp ≤ head.timestamp := hhead x hxtail
          exact Int.le_trans this (Int.le_of_lt hgt)
      | inr heq =>
        cases hx' with
        | inl hxhead =>
          subst hxhead
          exact Int.le_of_eq heq.1.symm
        | inr hxtail =>
          have : x.timestamp ≤ head.timestamp := hhead x hxtail
          exact Int.le_trans this (Int.le_of_eq heq.1.symm)
    · rw [ite_eq_right hbefore]
      refine List.pairwise_cons.mpr ⟨?_, ih htail⟩
      intro x hx
      have hx' := (mem_insertByRecency item x tail).mp hx
      cases hx' with
      | inl heq =>
        have : ¬ (item.timestamp > head.timestamp ∨
            item.timestamp = head.timestamp ∧ item.canonicalURL > head.canonicalURL) := by
          simpa [recencyBefore] using hbefore
        have hts : x.timestamp = item.timestamp := by simp [heq]
        by_cases hlt : head.timestamp < item.timestamp
        · exact (this (Or.inl hlt)).elim
        · have : item.timestamp ≤ head.timestamp := Int.not_lt.mp hlt
          simpa [hts] using this
      | inr hmem => exact hhead x hmem

theorem sortByRecency_pairwise
    (items : List FeedItem) :
    List.Pairwise (fun a b => b.timestamp ≤ a.timestamp) (sortByRecency items) := by
  induction items with
  | nil => simp [sortByRecency]
  | cons head tail ih =>
    change List.Pairwise (fun a b => b.timestamp ≤ a.timestamp)
      (insertByRecency head (sortByRecency tail))
    exact insertByRecency_pairwise head (sortByRecency tail) ih

theorem capFeed_keeps_newer_unpinned
    (cap : Nat) (items : List FeedItem) (p q : FeedItem)
    (hp : p ∈ unpinnedItems (capFeed cap items))
    (hq : q ∈ unpinnedItems items)
    (hnewer : q.timestamp > p.timestamp) :
    q ∈ capFeed cap items := by
  unfold capFeed at hp ⊢
  by_cases hge : (sortByRecency (pinnedItems items)).length ≥ cap
  · simp [hge] at hp
    -- result is only pinned items, so unpinned p cannot be kept
    have hfalse : (!p.pinned) = true := (List.mem_filter.mp hp).2
    have hpmem : p ∈ (sortByRecency (pinnedItems items)).take cap :=
      (List.mem_filter.mp hp).1
    have hpinnedMem : p ∈ pinnedItems items :=
      (mem_sortByRecency p (pinnedItems items)).mp (List.mem_of_mem_take hpmem)
    have hpinned : p.pinned = true := (List.mem_filter.mp hpinnedMem).2
    simp [hpinned] at hfalse
  · simp [hge] at hp ⊢
    have hp' : p ∈ (sortByRecency (unpinnedItems items)).take
        (cap - (sortByRecency (pinnedItems items)).length) := by
      have hmem := (List.mem_filter.mp hp).1
      have happ := List.mem_append.mp hmem
      cases happ with
      | inl hpin =>
        have hpinned : p.pinned = true := by
          have := (mem_sortByRecency p (pinnedItems items)).mp hpin
          exact (List.mem_filter.mp this).2
        have hunpin : p.pinned = false := by
          simpa using (List.mem_filter.mp hp).2
        simp [hpinned] at hunpin
      | inr hun => exact hun
    have hqsort : q ∈ sortByRecency (unpinnedItems items) :=
      (mem_sortByRecency q (unpinnedItems items)).mpr hq
    have hord := sortByRecency_pairwise (unpinnedItems items)
    have hkeep :=
      newer_unpinned_kept_of_older_kept
        (sortByRecency (unpinnedItems items))
        (cap - (sortByRecency (pinnedItems items)).length)
        p q hord hp' hqsort hnewer
    exact Or.inr hkeep

theorem mergePending_keeps_newer_unpinned
    (visible pending : List FeedItem) (cap : Nat) (p q : FeedItem)
    (hp : p ∈ unpinnedItems (mergePending visible pending cap))
    (hq : q ∈ unpinnedItems (dedupItems (visible ++ pending)))
    (hnewer : q.timestamp > p.timestamp) :
    q ∈ mergePending visible pending cap :=
  capFeed_keeps_newer_unpinned cap (dedupItems (visible ++ pending)) p q hp hq hnewer

end Engagement
