import Feed.Pagination

namespace Feed

def liveRemaining (ordered : List Post) (now : Int) (cursor : Option Cursor) : List Post :=
  (remainingAfter ordered cursor).filter (fun p => postVisible now p)

theorem collectFromBatch_nohit
    (now : Int) (need : Nat) (acc batch : List Post)
    (h : (collectFromBatch now need acc batch).2 = false) :
    (collectFromBatch now need acc batch).1 =
      acc ++ batch.filter (fun p => postVisible now p) := by
  induction batch generalizing acc with
  | nil =>
    simp [collectFromBatch]
  | cons q qs ih =>
    change
        (if postVisible now q then
            let acc' := acc ++ [q]
            if acc'.length ≥ need then (acc', true)
            else collectFromBatch now need acc' qs
          else collectFromBatch now need acc qs).2 = false at h
    change
        (if postVisible now q then
            let acc' := acc ++ [q]
            if acc'.length ≥ need then (acc', true)
            else collectFromBatch now need acc' qs
          else collectFromBatch now need acc qs).1 =
          acc ++ (q :: qs).filter (fun p => postVisible now p)
    by_cases hv : postVisible now q = true
    · rw [ite_eq_left hv] at h ⊢
      by_cases hneed : (acc ++ [q]).length ≥ need
      · rw [ite_eq_left hneed] at h
        cases h
      · rw [ite_eq_right hneed] at h ⊢
        have := ih (acc ++ [q]) h
        simp [hv, this, List.append_assoc]
    · have hv' : postVisible now q = false := Bool.eq_false_iff.2 hv
      rw [ite_eq_right hv] at h ⊢
      have := ih acc h
      simp [hv', this]

theorem mem_remainingAfter_of_after
    {ordered : List Post} {c : Cursor} {p : Post}
    (hord : ordered.Pairwise (fun a b => feedLe a b = true))
    (huniq : UniqueIds ordered)
    (hp : p ∈ ordered)
    (hafter : afterCursorPost p c = true) :
    p ∈ remainingAfter ordered (some c) := by
  induction ordered with
  | nil =>
    cases hp
  | cons q qs ih =>
    have htail : qs.Pairwise (fun a b => feedLe a b = true) := hord.of_cons
    have huniqTail : UniqueIds qs := huniq.of_cons
    by_cases hq : afterCursorPost q c = true
    · have : remainingAfter (q :: qs) (some c) = q :: qs := by
        simp [remainingAfter, List.dropWhile, hq]
      simpa [this] using hp
    · have hrem : remainingAfter (q :: qs) (some c) = remainingAfter qs (some c) := by
        simp [remainingAfter, List.dropWhile, hq]
      rw [hrem]
      rcases List.mem_cons.1 hp with hp | hp
      · subst hp
        exact (hq hafter).elim
      · exact ih htail huniqTail hp

theorem remainingAfter_length_lt_of_mem
    {ordered : List Post} {cursor : Option Cursor} {p : Post}
    (hord : ordered.Pairwise (fun a b => feedLe a b = true))
    (huniq : UniqueIds ordered)
    (hp : p ∈ remainingAfter ordered cursor) :
    (remainingAfter ordered (some (postCursor p))).length <
      (remainingAfter ordered cursor).length := by
  let rem := remainingAfter ordered cursor
  have hidx : rem.idxOf p < rem.length := List.idxOf_lt_length_of_mem hp
  have hbatch : rem.take (rem.idxOf p + 1) ≠ [] := by
    intro hnil
    have hlen0 : (rem.take (rem.idxOf p + 1)).length = 0 := by simp [hnil]
    have : min (rem.idxOf p + 1) rem.length = 0 := by
      simpa [List.length_take] using hlen0
    omega
  have hlenTake : (rem.take (rem.idxOf p + 1)).length = rem.idxOf p + 1 := by
    simp [List.length_take, Nat.min_eq_left (Nat.succ_le_of_lt hidx)]
  have hlast :
      (rem.take (rem.idxOf p + 1)).getLast hbatch = p := by
    have hget : rem[rem.idxOf p] = p := List.getElem_idxOf hidx
    simp [List.getLast_eq_getElem, hlenTake, List.getElem_take, hget]
  have hfetch :
      rem.take (rem.idxOf p + 1) =
        fetchBatch ordered cursor (rem.idxOf p + 1) := by
    simp [fetchBatch, rem]
  have hdrop :=
    remainingAfter_drop_batch (ordered := ordered)
      (batch := rem.take (rem.idxOf p + 1))
      (cursor := cursor) (n := rem.idxOf p + 1)
      hord huniq hfetch.symm hbatch
  rw [hlast, hlenTake] at hdrop
  change (remainingAfter ordered (some (postCursor p))).length < rem.length
  rw [hdrop]
  simp [List.length_drop]
  have hgoal :
      rem.length - (rem.idxOf p + 1) < rem.length :=
    Nat.sub_lt (Nat.zero_lt_of_lt hidx) (Nat.succ_pos _)
  exact hgoal

theorem feedPage_next_mem {visible : List Post} {limit : Nat} {c : Cursor}
    (h : (feedPage visible limit).next = some c) :
    ∃ p ∈ visible, postCursor p = c := by
  unfold feedPage at h
  split at h
  · cases hlast : (visible.take limit).getLast? with
    | none =>
      simp [hlast] at h
    | some last =>
      simp [hlast] at h
      cases h
      exact ⟨last, List.mem_of_mem_take (List.mem_of_getLast? hlast), rfl⟩
  · simp at h

theorem scanCappedPage_next_mem {st : ScanState} {c : Cursor}
    (h : (scanCappedPage st).next = some c) :
    st.lastScanned = some c := by
  unfold scanCappedPage at h
  split at h
  · split at h
    · cases h
      assumption
    · cases h
  · cases h

theorem collectLoop_next_cursor_post
    (limit : Nat) (now : Int) (ordered : List Post) (fuel : Nat) (st : ScanState)
    (hord : ordered.Pairwise (fun a b => feedLe a b = true))
    (huniq : UniqueIds ordered)
    {c : Cursor}
    (hnext : (collectLoop limit now ordered fuel st).next = some c) :
    (∃ p ∈ remainingAfter ordered st.cursor, postCursor p = c) ∨
      (∃ p ∈ st.visible, postCursor p = c) ∨
      st.lastScanned = some c := by
  induction fuel generalizing st with
  | zero =>
    exact Or.inr (Or.inr (scanCappedPage_next_mem (by simpa [collectLoop] using hnext)))
  | succ fuel ih =>
    unfold collectLoop at hnext
    dsimp at hnext
    split at hnext
    · have ⟨p, hp, hpc⟩ := feedPage_next_mem hnext
      rcases collectFromBatch_mem now (limit + 1) st.visible
          (fetchBatch ordered st.cursor (limit + 1)) hp with hp | hp
      · exact Or.inr (Or.inl ⟨p, hp, hpc⟩)
      · exact Or.inl ⟨p, mem_fetchBatch hp, hpc⟩
    · match hlast : (fetchBatch ordered st.cursor (limit + 1)).getLast? with
      | none =>
        simp [hlast] at hnext
      | some lastPost =>
        simp [hlast] at hnext
        split at hnext
        · have ih' := ih _ hnext
          rcases ih' with hrem | hvis | hscan
          · rcases hrem with ⟨p, hp, hpc⟩
            have hpRem : p ∈ remainingAfter ordered st.cursor := by
              have hpOrd : p ∈ ordered := mem_remainingAfter hp
              have hlastMem : lastPost ∈ remainingAfter ordered st.cursor :=
                mem_fetchBatch (List.mem_of_getLast? hlast)
              -- p is after lastPost, and lastPost is still in the current remaining suffix
              cases hcur : st.cursor with
              | none =>
                simpa [remainingAfter] using hpOrd
              | some cur =>
                have hlastAfter : afterCursorPost lastPost cur = true :=
                  mem_remainingAfter_after hord huniq (by simpa [hcur] using hlastMem)
                have hpAfterLast : afterCursorPost p (postCursor lastPost) = true :=
                  mem_remainingAfter_after hord huniq hp
                have : afterCursorPost p cur = true :=
                  afterCursorPost_trans hlastAfter
                    ((feedBefore_iff lastPost p).2 (by
                      have := (afterCursorPost_iff p (postCursor lastPost)).1 hpAfterLast
                      rcases this with ht | ⟨ht, hid⟩
                      · exact Or.inl ht
                      · exact Or.inr ⟨ht.symm, hid⟩))
                -- remainingAfter some cur is the suffix of posts after cur
                have hpAfter : afterCursorPost p cur = true :=
                  afterCursorPost_trans hlastAfter
                    ((feedBefore_iff lastPost p).2 (by
                      have := (afterCursorPost_iff p (postCursor lastPost)).1 hpAfterLast
                      rcases this with ht | ⟨ht, hid⟩
                      · exact Or.inl ht
                      · exact Or.inr ⟨ht.symm, hid⟩))
                simpa [hcur] using
                  mem_remainingAfter_of_after hord huniq hpOrd hpAfter
            exact Or.inl ⟨p, hpRem, hpc⟩
          · rcases hvis with ⟨p, hp, hpc⟩
            rcases collectFromBatch_mem now (limit + 1) st.visible
                (fetchBatch ordered st.cursor (limit + 1)) hp with hp | hp
            · exact Or.inr (Or.inl ⟨p, hp, hpc⟩)
            · exact Or.inl ⟨p, mem_fetchBatch hp, hpc⟩
          · simp at hscan
            cases hscan
            exact Or.inl ⟨lastPost, mem_fetchBatch (List.mem_of_getLast? hlast), rfl⟩
        · simp at hnext

theorem listFeed_next_progress
    (w : World) (user : UserId) (now : Int) (limit : Nat) (cursor : Option Cursor)
    (huniq : UniqueIds (lookup w user))
    {c : Cursor}
    (hnext : (listFeed w user now limit cursor).next = some c) :
    (remainingAfter (orderedPosts (lookup w user)) (some c)).length <
      (remainingAfter (orderedPosts (lookup w user)) cursor).length := by
  have hord := orderedPosts_pairwise (lookup w user)
  have huniq' := uniqueIds_ordered huniq
  unfold listFeed collectVisibleFeedPage at hnext
  split at hnext
  · simp at hnext
  · have hmem :=
      collectLoop_next_cursor_post limit now _ maxFeedScanBatches
        { cursor := cursor, visible := [], lastScanned := none, lastBatchFull := false }
        hord huniq' hnext
    rcases hmem with hrem | hvis | hscan
    · rcases hrem with ⟨p, hp, hpc⟩
      subst hpc
      exact remainingAfter_length_lt_of_mem hord huniq' hp
    · rcases hvis with ⟨_, hp, _⟩
      cases hp
    · cases hscan

theorem afterCursor_of_after_posts {a b : Post}
    (h : feedBefore a b = true) :
    afterCursor (postCursor b) (postCursor a) = true := by
  have := (feedBefore_iff a b).1 h
  refine (afterCursor_iff (postCursor b) (postCursor a)).2 ?_
  rcases this with ht | ⟨ht, hid⟩
  · exact Or.inl ht
  · exact Or.inr ⟨ht.symm, hid⟩

theorem listFeed_next_after_input_cursor
    (w : World) (user : UserId) (now : Int) (limit : Nat) (start c : Cursor)
    (huniq : UniqueIds (lookup w user))
    (hnext : (listFeed w user now limit (some start)).next = some c) :
    afterCursor c start = true := by
  have hord := orderedPosts_pairwise (lookup w user)
  have huniq' := uniqueIds_ordered huniq
  unfold listFeed collectVisibleFeedPage at hnext
  split at hnext
  · simp at hnext
  · have hmem :=
      collectLoop_next_cursor_post limit now _ maxFeedScanBatches
        { cursor := some start, visible := [], lastScanned := none, lastBatchFull := false }
        hord huniq' hnext
    rcases hmem with hrem | hvis | hscan
    · rcases hrem with ⟨p, hp, hpc⟩
      subst hpc
      have := mem_remainingAfter_after hord huniq' hp
      have hp' := (afterCursorPost_iff p start).1 this
      refine (afterCursor_iff (postCursor p) start).2 ?_
      simpa [postCursor] using hp'
    · rcases hvis with ⟨_, hp, _⟩
      cases hp
    · cases hscan

theorem paginatePages_live
    (w : World) (user : UserId) (now : Int) (limit fuel : Nat) (cursor : Option Cursor)
    {page : List Post} {p : Post}
    (hpage : page ∈ paginatePages w user now limit fuel cursor)
    (hp : p ∈ page) :
    postVisible now p = true := by
  induction fuel generalizing cursor page with
  | zero =>
    simp [paginatePages] at hpage
  | succ fuel ih =>
    simp [paginatePages] at hpage
    split at hpage
    · simp at hpage
      subst hpage
      exact (listFeed_no_expired w user now limit cursor hp).1
    · rcases List.mem_cons.1 hpage with hpage | hpage
      · subst hpage
        exact (listFeed_no_expired w user now limit cursor hp).1
      · exact ih _ hpage hp

theorem paginateItems_live
    (w : World) (user : UserId) (now : Int) (limit : Nat) (cursor : Option Cursor)
    {p : Post}
    (hp : p ∈ paginateItems w user now limit cursor) :
    postVisible now p = true := by
  simp [paginateItems, List.mem_flatten] at hp
  rcases hp with ⟨page, hpage, hp⟩
  exact paginatePages_live w user now limit _ cursor hpage hp

theorem paginatePages_length_le
    (w : World) (user : UserId) (now : Int) (limit fuel : Nat) (cursor : Option Cursor) :
    (paginatePages w user now limit fuel cursor).length ≤ fuel := by
  induction fuel generalizing cursor with
  | zero => simp [paginatePages]
  | succ fuel ih =>
    simp [paginatePages]
    split
    · simp
    · exact Nat.succ_le_succ (ih _)

end Feed


