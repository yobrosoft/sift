import Feed.Invariants

namespace Feed

theorem collectFromBatch_subseq
    (now : Int) (need : Nat) (acc batch : List Post) :
    (collectFromBatch now need acc batch).1.Sublist (acc ++ batch) := by
  induction batch generalizing acc with
  | nil =>
    simp [collectFromBatch]
  | cons q qs ih =>
    change
        (if postVisible now q then
            let acc' := acc ++ [q]
            if acc'.length ≥ need then (acc', true)
            else collectFromBatch now need acc' qs
          else collectFromBatch now need acc qs).1.Sublist (acc ++ q :: qs)
    by_cases hv : postVisible now q = true
    · rw [ite_eq_left hv]
      by_cases hneed : (acc ++ [q]).length ≥ need
      · rw [ite_eq_left hneed]
        simp
      · rw [ite_eq_right hneed]
        have := ih (acc ++ [q])
        simpa [List.append_assoc] using this
    · rw [ite_eq_right hv]
      have := ih acc
      refine this.trans ?_
      exact List.Sublist.append_left (List.sublist_cons_self q qs) acc

theorem feedPage_items_sublist {visible : List Post} {limit : Nat} :
    (feedPage visible limit).items.Sublist visible := by
  unfold feedPage
  split
  · cases hlast : (visible.take limit).getLast? <;> simp [hlast]
    · exact List.take_sublist _ _
    · exact List.take_sublist _ _
  · exact List.Sublist.refl _

theorem remainingAfter_sublist (ordered : List Post) (cursor : Option Cursor) :
    (remainingAfter ordered cursor).Sublist ordered := by
  cases cursor with
  | none => simp [remainingAfter]
  | some c => exact List.dropWhile_sublist _

theorem fetch_append_drop (ordered : List Post) (cursor : Option Cursor) (n : Nat) :
    fetchBatch ordered cursor n ++ (remainingAfter ordered cursor).drop n =
      remainingAfter ordered cursor :=
  List.take_append_drop n _

theorem collectLoop_sublist_of_inv
    (limit : Nat) (now : Int) (ordered : List Post) (fuel : Nat)
    (start : Option Cursor) (st : ScanState) (pref : List Post)
    (hord : ordered.Pairwise (fun a b => feedLe a b = true))
    (huniq : UniqueIds ordered)
    (hsplit : pref ++ remainingAfter ordered st.cursor = remainingAfter ordered start)
    (hvis : st.visible.Sublist pref) :
    (collectLoop limit now ordered fuel st).items.Sublist
      (remainingAfter ordered start) := by
  induction fuel generalizing st pref with
  | zero =>
    have : st.visible.Sublist (remainingAfter ordered start) := by
      rw [← hsplit]
      exact hvis.trans (List.sublist_append_left _ _)
    simpa [collectLoop, scanCappedPage_items] using this
  | succ fuel ih =>
    unfold collectLoop
    dsimp
    have hbatch :
        (fetchBatch ordered st.cursor (limit + 1)).Sublist
          (remainingAfter ordered st.cursor) :=
      List.take_sublist _ _
    have hcolPref :
        (collectFromBatch now (limit + 1) st.visible
            (fetchBatch ordered st.cursor (limit + 1))).1.Sublist
          (pref ++ remainingAfter ordered st.cursor) :=
      (collectFromBatch_subseq now (limit + 1) st.visible
          (fetchBatch ordered st.cursor (limit + 1))).trans
        (List.Sublist.append hvis hbatch)
    have hcolStart :
        (collectFromBatch now (limit + 1) st.visible
            (fetchBatch ordered st.cursor (limit + 1))).1.Sublist
          (remainingAfter ordered start) := by
      simpa [hsplit] using hcolPref
    have hcolBatch :
        (collectFromBatch now (limit + 1) st.visible
            (fetchBatch ordered st.cursor (limit + 1))).1.Sublist
          (pref ++ fetchBatch ordered st.cursor (limit + 1)) :=
      (collectFromBatch_subseq now (limit + 1) st.visible
          (fetchBatch ordered st.cursor (limit + 1))).trans
        (List.Sublist.append hvis (List.Sublist.refl _))
    split
    · exact (feedPage_items_sublist).trans hcolStart
    · match hlast : (fetchBatch ordered st.cursor (limit + 1)).getLast? with
      | none =>
        simpa [hlast] using hcolStart
      | some lastPost =>
        simp
        split
        · rename_i hfull
          have hne : fetchBatch ordered st.cursor (limit + 1) ≠ [] := by
            intro hnil
            simp [hnil] at hlast
          have hlastEq :
              lastPost =
                (fetchBatch ordered st.cursor (limit + 1)).getLast hne := by
            exact Option.some.inj
              (hlast.symm.trans (List.getLast?_eq_some_getLast hne))
          have hdrop :=
            remainingAfter_drop_batch (ordered := ordered)
              (batch := fetchBatch ordered st.cursor (limit + 1))
              (cursor := st.cursor) (n := limit + 1) hord huniq rfl hne
          have hsplit' :
              (pref ++ fetchBatch ordered st.cursor (limit + 1)) ++
                  remainingAfter ordered (some (postCursor lastPost)) =
                remainingAfter ordered start := by
            rw [hlastEq, hdrop]
            have hlen :
                (fetchBatch ordered st.cursor (limit + 1)).length = limit + 1 :=
              hfull
            have hmin :
                min (limit + 1) (remainingAfter ordered st.cursor).length =
                  limit + 1 := by
              have : (fetchBatch ordered st.cursor (limit + 1)).length =
                  min (limit + 1) (remainingAfter ordered st.cursor).length := by
                simp [fetchBatch, List.length_take]
              omega
            have happ :=
              List.take_append_drop (limit + 1) (remainingAfter ordered st.cursor)
            calc
              (pref ++ fetchBatch ordered st.cursor (limit + 1)) ++
                    (remainingAfter ordered st.cursor).drop
                      (fetchBatch ordered st.cursor (limit + 1)).length
                  =
                pref ++
                  (fetchBatch ordered st.cursor (limit + 1) ++
                    (remainingAfter ordered st.cursor).drop (limit + 1)) := by
                simp [List.append_assoc, hlen]
              _ = pref ++ remainingAfter ordered st.cursor := by
                simp [fetchBatch, happ]
              _ = remainingAfter ordered start := hsplit
          exact ih _ (pref ++ fetchBatch ordered st.cursor (limit + 1)) hsplit' hcolBatch
        · exact hcolStart

theorem listFeed_items_sublist_remaining
    (w : World) (user : UserId) (now : Int) (limit : Nat) (cursor : Option Cursor)
    (huniq : UniqueIds (lookup w user)) :
    (listFeed w user now limit cursor).items.Sublist
      (remainingAfter (orderedPosts (lookup w user)) cursor) := by
  unfold listFeed collectVisibleFeedPage
  split
  · exact List.nil_sublist _
  · exact collectLoop_sublist_of_inv limit now _ maxFeedScanBatches cursor
      { cursor := cursor, visible := [], lastScanned := none, lastBatchFull := false }
      [] (orderedPosts_pairwise _) (uniqueIds_ordered huniq) (by simp) (List.nil_sublist _)

theorem listFeed_after_cursor
    (w : World) (user : UserId) (now : Int) (limit : Nat) (c : Cursor)
    (huniq : UniqueIds (lookup w user))
    {p : Post} (hp : p ∈ (listFeed w user now limit (some c)).items) :
    afterCursorPost p c = true :=
  mem_remainingAfter_after (orderedPosts_pairwise _) (uniqueIds_ordered huniq)
    ((listFeed_items_sublist_remaining w user now limit (some c) huniq).subset hp)

theorem listFeed_strict_order
    (w : World) (user : UserId) (now : Int) (limit : Nat) (cursor : Option Cursor)
    (huniq : UniqueIds (lookup w user)) :
    (listFeed w user now limit cursor).items.Pairwise
      (fun a b => feedBefore a b = true) := by
  have hbefore :=
    pairwise_feedBefore_of_unique (orderedPosts_pairwise (lookup w user))
      (uniqueIds_ordered huniq)
  have hsub :=
    (listFeed_items_sublist_remaining w user now limit cursor huniq).trans
      (remainingAfter_sublist (orderedPosts (lookup w user)) cursor)
  exact hbefore.sublist hsub

end Feed
