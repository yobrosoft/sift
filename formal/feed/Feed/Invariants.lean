import Feed.Scan

namespace Feed

theorem mem_fetchBatch
    {ordered : List Post} {cursor : Option Cursor} {n : Nat} {p : Post}
    (hp : p ∈ fetchBatch ordered cursor n) :
    p ∈ remainingAfter ordered cursor :=
  List.mem_of_mem_take hp

theorem mem_remainingAfter
    {ordered : List Post} {cursor : Option Cursor} {p : Post}
    (hp : p ∈ remainingAfter ordered cursor) :
    p ∈ ordered := by
  cases cursor with
  | none => simpa [remainingAfter] using hp
  | some c => exact List.dropWhile_subset _ hp

theorem mem_ordered_of_fetch
    {posts : List Post} {cursor : Option Cursor} {n : Nat} {p : Post}
    (hp : p ∈ fetchBatch (orderedPosts posts) cursor n) :
    p ∈ posts :=
  (mem_orderedPosts).1 (mem_remainingAfter (mem_fetchBatch hp))

theorem collectFromBatch_mem
    (now : Int) (need : Nat) (acc batch : List Post) {p : Post}
    (hp : p ∈ (collectFromBatch now need acc batch).1) :
    p ∈ acc ∨ p ∈ batch := by
  induction batch generalizing acc with
  | nil =>
    simp [collectFromBatch] at hp
    exact Or.inl hp
  | cons q qs ih =>
    change
        p ∈
          (if postVisible now q then
              let acc' := acc ++ [q]
              if acc'.length ≥ need then (acc', true)
              else collectFromBatch now need acc' qs
            else collectFromBatch now need acc qs).1 at hp
    by_cases hv : postVisible now q = true
    · rw [ite_eq_left hv] at hp
      by_cases hneed : (acc ++ [q]).length ≥ need
      · rw [ite_eq_left hneed] at hp
        rcases List.mem_append.1 hp with hp | hp
        · exact Or.inl hp
        · simp at hp
          subst hp
          exact Or.inr (by simp)
      · rw [ite_eq_right hneed] at hp
        rcases ih (acc ++ [q]) hp with hp | hp
        · rcases List.mem_append.1 hp with hp | hp
          · exact Or.inl hp
          · simp at hp
            subst hp
            exact Or.inr (by simp)
        · exact Or.inr (List.mem_cons_of_mem _ hp)
    · rw [ite_eq_right hv] at hp
      rcases ih acc hp with hp | hp
      · exact Or.inl hp
      · exact Or.inr (List.mem_cons_of_mem _ hp)

theorem feedPage_items_mem {visible : List Post} {limit : Nat} {p : Post}
    (hp : p ∈ (feedPage visible limit).items) :
    p ∈ visible := by
  unfold feedPage at hp
  split at hp
  · cases hlast : (visible.take limit).getLast? <;> simp [hlast] at hp
    · exact List.mem_of_mem_take hp
    · exact List.mem_of_mem_take hp
  · exact hp

theorem scanCappedPage_items (st : ScanState) :
    (scanCappedPage st).items = st.visible := by
  unfold scanCappedPage
  split
  · split <;> rfl
  · rfl

theorem collectLoop_visible
    (limit : Nat) (now : Int) (ordered : List Post) (fuel : Nat) (st : ScanState)
    (hvis : ∀ p ∈ st.visible, postVisible now p = true) :
    ∀ p ∈ (collectLoop limit now ordered fuel st).items, postVisible now p = true := by
  induction fuel generalizing st with
  | zero =>
    intro p hp
    have : p ∈ st.visible := by
      simpa [collectLoop, scanCappedPage_items] using hp
    exact hvis p this
  | succ fuel ih =>
    intro p hp
    unfold collectLoop at hp
    have hcol :
        ∀ r ∈ (collectFromBatch now (limit + 1) st.visible
            (fetchBatch ordered st.cursor (limit + 1))).1,
          postVisible now r = true :=
      collectFromBatch_visible now (limit + 1) st.visible
        (fetchBatch ordered st.cursor (limit + 1)) hvis
    by_cases hhit :
        (collectFromBatch now (limit + 1) st.visible
          (fetchBatch ordered st.cursor (limit + 1))).2 = true
    · rw [ite_eq_left hhit] at hp
      exact hcol p (feedPage_items_mem hp)
    · rw [ite_eq_right hhit] at hp
      match hlast : (fetchBatch ordered st.cursor (limit + 1)).getLast? with
      | none =>
        simp [hlast] at hp
        exact hcol p hp
      | some lastPost =>
        simp [hlast] at hp
        split at hp
        · exact ih
            { cursor := some (postCursor lastPost)
              visible :=
                (collectFromBatch now (limit + 1) st.visible
                  (fetchBatch ordered st.cursor (limit + 1))).1
              lastScanned := some (postCursor lastPost)
              lastBatchFull := true }
            hcol p hp
        · exact hcol p hp

theorem collectLoop_mem
    (limit : Nat) (now : Int) (ordered : List Post) (fuel : Nat) (st : ScanState)
    (hst : ∀ p ∈ st.visible, p ∈ ordered) :
    ∀ p ∈ (collectLoop limit now ordered fuel st).items, p ∈ ordered := by
  induction fuel generalizing st with
  | zero =>
    intro p hp
    have : p ∈ st.visible := by
      simpa [collectLoop, scanCappedPage_items] using hp
    exact hst p this
  | succ fuel ih =>
    intro p hp
    unfold collectLoop at hp
    have hcol :
        ∀ r ∈ (collectFromBatch now (limit + 1) st.visible
            (fetchBatch ordered st.cursor (limit + 1))).1,
          r ∈ ordered := by
      intro r hr
      rcases collectFromBatch_mem now (limit + 1) st.visible
          (fetchBatch ordered st.cursor (limit + 1)) hr with hr | hr
      · exact hst r hr
      · exact mem_remainingAfter (mem_fetchBatch hr)
    by_cases hhit :
        (collectFromBatch now (limit + 1) st.visible
          (fetchBatch ordered st.cursor (limit + 1))).2 = true
    · rw [ite_eq_left hhit] at hp
      exact hcol p (feedPage_items_mem hp)
    · rw [ite_eq_right hhit] at hp
      match hlast : (fetchBatch ordered st.cursor (limit + 1)).getLast? with
      | none =>
        simp [hlast] at hp
        exact hcol p hp
      | some lastPost =>
        simp [hlast] at hp
        split at hp
        · exact ih
            { cursor := some (postCursor lastPost)
              visible :=
                (collectFromBatch now (limit + 1) st.visible
                  (fetchBatch ordered st.cursor (limit + 1))).1
              lastScanned := some (postCursor lastPost)
              lastBatchFull := true }
            hcol p hp
        · exact hcol p hp

theorem listFeed_no_expired
    (w : World) (user : UserId) (now : Int) (limit : Nat) (cursor : Option Cursor)
    {p : Post} (hp : p ∈ (listFeed w user now limit cursor).items) :
    postVisible now p = true ∧ isExpired now p.expiresAt = false := by
  have hpage :
      p ∈
        (collectVisibleFeedPage limit now (orderedPosts (lookup w user)) cursor).items := by
    simpa [listFeed] using hp
  have hvis : postVisible now p = true := by
    unfold collectVisibleFeedPage at hpage
    split at hpage
    · simp at hpage
    · exact collectLoop_visible limit now _ maxFeedScanBatches
        { cursor := cursor, visible := [], lastScanned := none, lastBatchFull := false }
        (by intro q hq; cases hq) p hpage
  refine ⟨hvis, ?_⟩
  simpa [postVisible] using hvis

theorem listFeed_items_owned
    (w : World) (user : UserId) (now : Int) (limit : Nat) (cursor : Option Cursor)
    {p : Post} (hp : p ∈ (listFeed w user now limit cursor).items) :
    p ∈ lookup w user := by
  have hpage :
      p ∈
        (collectVisibleFeedPage limit now (orderedPosts (lookup w user)) cursor).items := by
    simpa [listFeed] using hp
  have hmem : p ∈ orderedPosts (lookup w user) := by
    unfold collectVisibleFeedPage at hpage
    split at hpage
    · simp at hpage
    · exact collectLoop_mem limit now _ maxFeedScanBatches
        { cursor := cursor, visible := [], lastScanned := none, lastBatchFull := false }
        (by intro q hq; cases hq) p hpage
  exact (mem_orderedPosts).1 hmem

theorem listFeed_user_isolation
    (w : World) (userA userB : UserId) (now : Int) (limit : Nat) (cursor : Option Cursor)
    (_hne : userB ≠ userA) {p : Post}
    (hp : p ∈ (listFeed w userA now limit cursor).items) :
    p ∈ lookup w userA ∧
      listFeed w userA now limit cursor =
        listFeed { posts := fun u => if u = userB then [] else lookup w u } userA now limit cursor := by
  refine ⟨listFeed_items_owned w userA now limit cursor hp, ?_⟩
  have hne : userA ≠ userB := Ne.symm _hne
  simp [listFeed, lookup, hne]

theorem listFeed_unaffected_by_other_user
    (w : World) (userA userB : UserId) (postsB : List Post)
    (now : Int) (limit : Nat) (cursor : Option Cursor)
    (hne : userB ≠ userA) :
    listFeed (replaceUser w userB postsB) userA now limit cursor =
      listFeed w userA now limit cursor := by
  have : lookup (replaceUser w userB postsB) userA = lookup w userA :=
    lookup_replace_ne w userB userA postsB hne.symm
  simp [listFeed, this]

end Feed
