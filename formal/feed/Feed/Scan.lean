import Feed.Theorems

namespace Feed

/-! ### Remaining suffix on a canonically ordered list -/

theorem afterCursorPost_trans {p q : Post} {c : Cursor}
    (hp : afterCursorPost p c = true) (hpq : feedBefore p q = true) :
    afterCursorPost q c = true := by
  have hp' := (afterCursorPost_iff p c).1 hp
  have hpq' := (feedBefore_iff p q).1 hpq
  refine (afterCursorPost_iff q c).2 ?_
  rcases hp' with hp' | ⟨hp', hpid⟩
  · rcases hpq' with hpq' | ⟨hpq', _⟩
    · exact Or.inl (Int.lt_trans hpq' hp')
    · exact Or.inl (hpq' ▸ hp')
  · rcases hpq' with hpq' | ⟨hpq', hqid⟩
    · exact Or.inl (hp' ▸ hpq')
    · exact Or.inr ⟨hpq'.symm.trans hp', Std.lt_trans hqid hpid⟩

theorem afterCursor_of_feedBefore_after {p q : Post} {c : Cursor}
    (hp : afterCursorPost p c = true) (hle : feedLe p q = true)
    (huniq : p.id ≠ q.id) :
    afterCursorPost q c = true :=
  afterCursorPost_trans hp (feedBefore_of_feedLe_of_id_ne hle huniq)

theorem not_after_of_before_cursor {p last : Post} {c : Cursor}
    (hp : afterCursorPost p c = false)
    (hl : afterCursorPost last c = true) :
    afterCursorPost p (postCursor last) = false := by
  cases h : afterCursorPost p (postCursor last)
  · rfl
  · have hpl : feedBefore last p = true := (feedBefore_iff_afterCursor last p).2 h
    have : afterCursorPost p c = true := afterCursorPost_trans hl hpl
    simp [hp] at this

theorem remainingAfter_none (ordered : List Post) :
    remainingAfter ordered none = ordered :=
  rfl

theorem mem_remainingAfter_after
    {ordered : List Post} {c : Cursor} {p : Post}
    (hord : ordered.Pairwise (fun a b => feedLe a b = true))
    (huniq : UniqueIds ordered)
    (hp : p ∈ remainingAfter ordered (some c)) :
    afterCursorPost p c = true := by
  induction ordered with
  | nil =>
    simp [remainingAfter] at hp
  | cons q qs ih =>
    have htail : qs.Pairwise (fun a b => feedLe a b = true) := hord.of_cons
    have huniqTail : UniqueIds qs := huniq.of_cons
    by_cases hq : afterCursorPost q c = true
    · have hdrop : remainingAfter (q :: qs) (some c) = q :: qs := by
        simp [remainingAfter, List.dropWhile, hq]
      simp [hdrop] at hp
      rcases hp with hp | hp
      · subst hp
        exact hq
      · have hqle : feedLe q p = true := (List.pairwise_cons.1 hord).1 p hp
        have hqid : q.id ≠ p.id := (List.pairwise_cons.1 huniq).1 p hp
        exact afterCursor_of_feedBefore_after hq hqle hqid
    · have hdrop : remainingAfter (q :: qs) (some c) = remainingAfter qs (some c) := by
        simp [remainingAfter, List.dropWhile, hq]
      simp [hdrop] at hp
      exact ih htail huniqTail hp

theorem remainingAfter_suffix_of_sorted
    {ordered : List Post} {c : Cursor}
    (hord : ordered.Pairwise (fun a b => feedLe a b = true))
    (huniq : UniqueIds ordered) :
    remainingAfter ordered (some c) <:+ ordered := by
  induction ordered with
  | nil => simp [remainingAfter]
  | cons q qs ih =>
    have htail : qs.Pairwise (fun a b => feedLe a b = true) := hord.of_cons
    have huniqTail : UniqueIds qs := huniq.of_cons
    by_cases hq : afterCursorPost q c = true
    · have : remainingAfter (q :: qs) (some c) = q :: qs := by
        simp [remainingAfter, List.dropWhile, hq]
      simp [this]
    · have : remainingAfter (q :: qs) (some c) = remainingAfter qs (some c) := by
        simp [remainingAfter, List.dropWhile, hq]
      simp [this]
      exact (ih htail huniqTail).trans (List.suffix_cons q qs)

theorem dropWhile_not_after_last_eq_drop
    (rem : List Post)
    (hord : rem.Pairwise (fun a b => feedLe a b = true))
    (huniq : UniqueIds rem)
    (k : Nat) (hk : k ≤ rem.length) (hkpos : 0 < k) :
    rem.dropWhile (fun p => !(afterCursorPost p (postCursor (rem[k - 1]'(by omega))))) =
      rem.drop k := by
  induction rem generalizing k with
  | nil =>
    cases k with
    | zero => cases hkpos
    | succ k => simp at hk
  | cons q qs ih =>
    cases k with
    | zero => cases hkpos
    | succ k =>
      have hlen : k ≤ qs.length := by
        simp at hk
        omega
      cases k with
      | zero =>
        -- drop the head, then every later post is after the head
        have hhead : afterCursorPost q (postCursor q) = false := afterCursorPost_irrefl q
        simp [List.dropWhile, hhead]
        cases qs with
        | nil => simp
        | cons r rs =>
          have hle : feedLe q r = true :=
            (List.pairwise_cons.1 hord).1 r (by simp)
          have hid : q.id ≠ r.id :=
            (List.pairwise_cons.1 huniq).1 r (by simp)
          have hr : afterCursorPost r (postCursor q) = true :=
            after_of_feedBefore (feedBefore_of_feedLe_of_id_ne hle hid)
          simp [List.dropWhile, hr]
      | succ k' =>
        have hlast : (q :: qs)[k' + 1]'(by omega) = qs[k']'(by omega) := rfl
        have hheadNot : afterCursorPost q (postCursor (qs[k']'(by omega))) = false := by
          have hle : feedLe q (qs[k']'(by omega)) = true :=
            (List.pairwise_cons.1 hord).1 _ (List.getElem_mem _)
          exact not_after_of_feedLe hle
        simp [List.dropWhile, hheadNot, hlast]
        have htail := ih hord.of_cons huniq.of_cons (k' + 1) (by omega) (by omega)
        simpa [hlast] using htail

theorem dropped_prefix_not_after
    {ordered : List Post} {c : Cursor}
    (hord : ordered.Pairwise (fun a b => feedLe a b = true))
    (huniq : UniqueIds ordered) :
    ∀ p ∈ ordered.take (ordered.length - (remainingAfter ordered (some c)).length),
      afterCursorPost p c = false := by
  induction ordered with
  | nil =>
    intro p hp
    simp [remainingAfter] at hp
  | cons q qs ih =>
    have htail : qs.Pairwise (fun a b => feedLe a b = true) := hord.of_cons
    have huniqTail : UniqueIds qs := huniq.of_cons
    by_cases hq : afterCursorPost q c = true
    · have : remainingAfter (q :: qs) (some c) = q :: qs := by
        simp [remainingAfter, List.dropWhile, hq]
      intro p hp
      simp [this] at hp
    · have hrem : remainingAfter (q :: qs) (some c) = remainingAfter qs (some c) := by
        simp [remainingAfter, List.dropWhile, hq]
      intro p hp
      have hlen :
          (q :: qs).length - (remainingAfter (q :: qs) (some c)).length =
            qs.length - (remainingAfter qs (some c)).length + 1 := by
        simp [hrem]
        have hsuf := remainingAfter_suffix_of_sorted htail huniqTail (c := c)
        have : (remainingAfter qs (some c)).length ≤ qs.length := hsuf.length_le
        omega
      have htake :
          (q :: qs).take ((q :: qs).length - (remainingAfter (q :: qs) (some c)).length) =
            q :: qs.take (qs.length - (remainingAfter qs (some c)).length) := by
        rw [hlen]
        simp [List.take_succ_cons]
      rw [htake] at hp
      cases hp with
      | head => exact Bool.eq_false_iff.2 hq
      | tail _ hp' => exact ih htail huniqTail p hp'

theorem remainingAfter_drop_batch
    {ordered batch : List Post} {cursor : Option Cursor} {n : Nat}
    (hord : ordered.Pairwise (fun a b => feedLe a b = true))
    (huniq : UniqueIds ordered)
    (hbatch : batch = fetchBatch ordered cursor n)
    (hne : batch ≠ []) :
    remainingAfter ordered (some (postCursor (batch.getLast hne))) =
      (remainingAfter ordered cursor).drop batch.length := by
  let rem := remainingAfter ordered cursor
  have hbatch' : batch = rem.take n := by
    simp [hbatch, fetchBatch, rem]
  have hremSuffix : rem <:+ ordered := by
    cases cursor with
    | none => simp [rem, remainingAfter]
    | some c => exact remainingAfter_suffix_of_sorted hord huniq
  have hremOrd : rem.Pairwise (fun a b => feedLe a b = true) :=
    hord.sublist hremSuffix.sublist
  have hremUniq : UniqueIds rem := huniq.sublist hremSuffix.sublist
  have hkpos : 0 < batch.length := Nat.pos_of_ne_zero (fun h0 => hne (List.length_eq_zero_iff.1 h0))
  have hk : batch.length ≤ rem.length := by
    simp [hbatch', List.length_take]
    exact Nat.min_le_right _ _
  have hlast : batch.getLast hne = rem[batch.length - 1]'(by omega) := by
    simp [List.getLast_eq_getElem, hbatch', List.getElem_take]
  have hdropRem :
      rem.dropWhile (fun p => !(afterCursorPost p (postCursor (batch.getLast hne)))) =
        rem.drop batch.length := by
    simpa [hlast] using
      dropWhile_not_after_last_eq_drop rem hremOrd hremUniq batch.length hk hkpos
  cases cursor with
  | none =>
    simpa [remainingAfter, rem] using hdropRem
  | some c =>
    -- Prefix before `rem` is not after `c`, and last is after `c`, so prefix is not after last.
    have hpref : ∀ p ∈ ordered.take (ordered.length - rem.length),
        afterCursorPost p c = false :=
      dropped_prefix_not_after hord huniq
    have hlastAfter : afterCursorPost (batch.getLast hne) c = true :=
      mem_remainingAfter_after hord huniq (by
        have hmem : batch.getLast hne ∈ batch := List.getLast_mem hne
        have : batch.getLast hne ∈ rem.take n := by
          rw [← hbatch']
          exact hmem
        exact List.mem_of_mem_take this)
    have hprefLast : ∀ p ∈ ordered.take (ordered.length - rem.length),
        (!(afterCursorPost p (postCursor (batch.getLast hne)))) = true := by
      intro p hp
      have := not_after_of_before_cursor (hpref p hp) hlastAfter
      simp [this]
    have hremDrop : rem = ordered.drop (ordered.length - rem.length) :=
      List.suffix_iff_eq_drop.1 hremSuffix
    have hsplit : ordered =
        ordered.take (ordered.length - rem.length) ++ rem := by
      calc
        ordered =
            ordered.take (ordered.length - rem.length) ++
              ordered.drop (ordered.length - rem.length) :=
          (List.take_append_drop _ _).symm
        _ = ordered.take (ordered.length - rem.length) ++ rem := by
          rw [← hremDrop]
    change
        (ordered.dropWhile fun p => !(afterCursorPost p (postCursor (batch.getLast hne)))) =
          rem.drop batch.length
    rw [hsplit, List.dropWhile_append_of_pos hprefLast]
    exact hdropRem

/-! ### collectFromBatch -/

theorem collectFromBatch_visible
    (now : Int) (need : Nat) (acc batch : List Post)
    (hacc : ∀ p ∈ acc, postVisible now p = true) :
    ∀ p ∈ (collectFromBatch now need acc batch).1, postVisible now p = true := by
  induction batch generalizing acc with
  | nil =>
    intro p hp
    simpa [collectFromBatch] using hacc p hp
  | cons q qs ih =>
    intro p hp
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
        · exact hacc p hp
        · simp at hp
          subst hp
          exact hv
      · rw [ite_eq_right hneed] at hp
        exact ih (acc ++ [q]) (by
          intro r hr
          rcases List.mem_append.1 hr with hr | hr
          · exact hacc r hr
          · simp at hr
            subst hr
            exact hv) p hp
    · rw [ite_eq_right hv] at hp
      exact ih acc hacc p hp

end Feed
