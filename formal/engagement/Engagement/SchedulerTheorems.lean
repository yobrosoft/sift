import Engagement.Scheduler

namespace Engagement

/-! ### Slot arithmetic -/

theorem affinity_stalest_le_budget (budget : Nat) :
    affinitySlots budget + stalestSlots budget ≤ budget := by
  unfold affinitySlots stalestSlots AFFINITY_SHARE STALEST_SHARE
  have hdiv :
      budget * 60 / 100 + budget * 25 / 100 ≤ (budget * 60 + budget * 25) / 100 :=
    Nat.div_add_div_le_add_div
  have hsum : budget * 60 + budget * 25 = budget * 85 := by
    rw [← Nat.mul_add]
  have hle : (budget * 85) / 100 ≤ budget := by
    have hmul : budget * 85 ≤ budget * 100 :=
      Nat.mul_le_mul_left budget (by decide : 85 ≤ 100)
    have hdiv' : budget * 85 / 100 ≤ budget * 100 / 100 := Nat.div_le_div_right hmul
    have hcancel : budget * 100 / 100 = budget := Nat.mul_div_cancel budget (by decide : 0 < 100)
    rw [hcancel] at hdiv'
    exact hdiv'
  rw [hsum] at hdiv
  exact Nat.le_trans hdiv hle

theorem slot_split_sum (budget : Nat) :
    affinitySlots budget + stalestSlots budget + explorationSlots budget = budget := by
  unfold explorationSlots
  have h := affinity_stalest_le_budget budget
  omega

/-! ### Clamp and decay bounds -/

theorem clampAffinity_le_max (score : Nat) : clampAffinity score ≤ AFFINITY_MAX := by
  unfold clampAffinity
  exact Nat.min_le_left AFFINITY_MAX (max AFFINITY_FLOOR score)

theorem clampAffinity_ge_floor (score : Nat) : AFFINITY_FLOOR ≤ clampAffinity score := by
  unfold clampAffinity AFFINITY_FLOOR
  exact Nat.le_min.mpr ⟨Nat.zero_le _, Nat.zero_le _⟩

theorem decayAffinity_ge_floor (score elapsed window step floor : Nat) :
    clampAffinity floor ≤ decayAffinity score elapsed window step floor := by
  unfold decayAffinity
  by_cases h0 : window = 0 ∨ elapsed = 0 ∨ step = 0
  · rw [ite_eq_left h0]
    exact Nat.le_max_left _ _
  · rw [ite_eq_right h0]
    by_cases hwin : elapsed / window = 0
    · rw [ite_eq_left hwin]
      exact Nat.le_max_left _ _
    · rw [ite_eq_right hwin]
      exact Nat.le_max_left _ _

theorem decayAffinity_le_max (score elapsed window step floor : Nat) :
    decayAffinity score elapsed window step floor ≤ AFFINITY_MAX := by
  unfold decayAffinity
  have hclamp : clampAffinity score ≤ AFFINITY_MAX := clampAffinity_le_max score
  have hfloor : clampAffinity floor ≤ AFFINITY_MAX := clampAffinity_le_max floor
  by_cases h0 : window = 0 ∨ elapsed = 0 ∨ step = 0
  · rw [ite_eq_left h0]
    exact Nat.max_le.mpr ⟨hfloor, hclamp⟩
  · rw [ite_eq_right h0]
    by_cases hwin : elapsed / window = 0
    · rw [ite_eq_left hwin]
      exact Nat.max_le.mpr ⟨hfloor, hclamp⟩
    · rw [ite_eq_right hwin]
      refine Nat.max_le.mpr ⟨hfloor, ?_⟩
      split
      · exact Nat.zero_le _
      · exact Nat.le_trans (Nat.sub_le _ _) hclamp

theorem decayAffinityDefault_bounds (score elapsed : Nat) :
    AFFINITY_FLOOR ≤ decayAffinityDefault score elapsed ∧
      decayAffinityDefault score elapsed ≤ AFFINITY_MAX := by
  constructor
  · have := decayAffinity_ge_floor score elapsed DECAY_WINDOW_S DECAY_STEP AFFINITY_FLOOR
    simp [decayAffinityDefault, AFFINITY_FLOOR]
  · exact decayAffinity_le_max score elapsed DECAY_WINDOW_S DECAY_STEP AFFINITY_FLOOR

/-! ### Sort length and membership -/

theorem length_insertBy (before : Source → Source → Bool) (source : Source) (sources : List Source) :
    (insertBy before source sources).length = sources.length + 1 := by
  induction sources with
  | nil => rfl
  | cons head tail ih =>
    unfold insertBy
    split <;> simp [ih]

theorem length_sortBy (before : Source → Source → Bool) (sources : List Source) :
    (sortBy before sources).length = sources.length := by
  induction sources with
  | nil => rfl
  | cons head tail ih =>
    change (insertBy before head (sortBy before tail)).length = tail.length + 1
    rw [length_insertBy, ih]

theorem mem_insertBy (before : Source → Source → Bool) (source item : Source) (sources : List Source) :
    item ∈ insertBy before source sources ↔ item = source ∨ item ∈ sources := by
  induction sources with
  | nil => simp [insertBy]
  | cons head tail ih =>
    unfold insertBy
    split
    · simp
    · simp [ih, or_left_comm]

theorem mem_sortBy (before : Source → Source → Bool) (item : Source) (sources : List Source) :
    item ∈ sortBy before sources ↔ item ∈ sources := by
  induction sources with
  | nil => simp [sortBy]
  | cons head tail ih =>
    change item ∈ insertBy before head (sortBy before tail) ↔ item ∈ head :: tail
    simp [mem_insertBy, ih]

theorem nodup_insertBy
    (before : Source → Source → Bool) (source : Source) (sources : List Source)
    (hnotin : source ∉ sources) (hnodup : sources.Nodup) :
    (insertBy before source sources).Nodup := by
  induction sources with
  | nil => simp [insertBy]
  | cons head tail ih =>
    have hhead : source ≠ head := by
      intro eq
      exact hnotin (by simp [eq])
    have htail : source ∉ tail := by
      intro h
      exact hnotin (List.mem_cons_of_mem _ h)
    have hnodupTail : tail.Nodup := (List.nodup_cons.mp hnodup).2
    have hheadTail : head ∉ tail := (List.nodup_cons.mp hnodup).1
    unfold insertBy
    split
    · exact List.nodup_cons.mpr ⟨hnotin, hnodup⟩
    · refine List.nodup_cons.mpr ⟨?_, ih htail hnodupTail⟩
      intro hmem
      have := (mem_insertBy before source head tail).mp hmem
      cases this with
      | inl eq => exact hhead eq.symm
      | inr h => exact hheadTail h

theorem nodup_sortBy
    (before : Source → Source → Bool) (sources : List Source) (hnodup : sources.Nodup) :
    (sortBy before sources).Nodup := by
  induction sources with
  | nil => simp [sortBy]
  | cons head tail ih =>
    have htail : tail.Nodup := (List.nodup_cons.mp hnodup).2
    have hhead : head ∉ tail := (List.nodup_cons.mp hnodup).1
    have hsorted : (sortBy before tail).Nodup := ih htail
    have hnotin : head ∉ sortBy before tail := by
      intro h
      exact hhead ((mem_sortBy before head tail).mp h)
    change (insertBy before head (sortBy before tail)).Nodup
    exact nodup_insertBy before head (sortBy before tail) hnotin hsorted

theorem length_takeSorted (count : Nat) (before : Source → Source → Bool) (sources : List Source) :
    (takeSorted count before sources).length = min count sources.length := by
  simp [takeSorted, List.length_take, length_sortBy]

theorem mem_takeSorted
    (count : Nat) (before : Source → Source → Bool) (item : Source) (sources : List Source)
    (h : item ∈ takeSorted count before sources) :
    item ∈ sources := by
  have hsort : item ∈ sortBy before sources := List.mem_of_mem_take h
  exact (mem_sortBy before item sources).mp hsort

theorem nodup_takeSorted
    (count : Nat) (before : Source → Source → Bool) (sources : List Source)
    (hnodup : sources.Nodup) :
    (takeSorted count before sources).Nodup :=
  List.Nodup.sublist (List.take_sublist _ _) (nodup_sortBy before sources hnodup)

/-! ### memId -/

theorem memId_iff (id : String) (sources : List Source) :
    memId id sources = true ↔ id ∈ sourceIds sources := by
  induction sources with
  | nil => simp [memId, sourceIds]
  | cons head tail ih =>
    constructor
    · intro h
      simp [memId] at h
      cases h with
      | inl heq => simp [sourceIds, heq]
      | inr htail =>
        have := ih.mp htail
        simp [sourceIds]
        exact Or.inr ((List.mem_map).mp this)
    · intro h
      simp [sourceIds] at h
      simp [memId]
      cases h with
      | inl heq => exact Or.inl heq.symm
      | inr htail => exact Or.inr (ih.mpr (List.mem_map.mpr htail))

/-! ### Eligibility and uniqueness -/

theorem uniqueEligibleAcc_eligible
    (seen : List String) (sources : List Source) (item : Source)
    (h : item ∈ uniqueEligibleAcc seen sources) :
    isEligible item = true := by
  induction sources generalizing seen with
  | nil => cases h
  | cons head tail ih =>
    unfold uniqueEligibleAcc at h
    split at h
    · rename_i helig
      simp at h
      cases h with
      | inl eq =>
        subst eq
        simp at helig
        exact helig.1
      | inr htail =>
        exact ih _ htail
    · exact ih _ h

theorem uniqueEligible_eligible (sources : List Source) (item : Source)
    (h : item ∈ uniqueEligible sources) :
    isEligible item = true :=
  uniqueEligibleAcc_eligible [] sources item h

theorem uniqueEligibleAcc_mem
    (seen : List String) (sources : List Source) (item : Source)
    (h : item ∈ uniqueEligibleAcc seen sources) :
    item ∈ sources := by
  induction sources generalizing seen with
  | nil => cases h
  | cons head tail ih =>
    unfold uniqueEligibleAcc at h
    split at h
    · simp at h
      cases h with
      | inl eq => simp [eq]
      | inr htail => exact List.mem_cons_of_mem _ (ih _ htail)
    · exact List.mem_cons_of_mem _ (ih _ h)

theorem uniqueEligible_mem (sources : List Source) (item : Source)
    (h : item ∈ uniqueEligible sources) :
    item ∈ sources :=
  uniqueEligibleAcc_mem [] sources item h

theorem uniqueEligibleAcc_ids_not_seen
    (seen : List String) (sources : List Source) (item : Source)
    (h : item ∈ uniqueEligibleAcc seen sources) :
    item.id ∉ seen := by
  induction sources generalizing seen with
  | nil => cases h
  | cons head tail ih =>
    unfold uniqueEligibleAcc at h
    split at h
    · rename_i hcond
      simp at hcond
      simp at h
      cases h with
      | inl eq =>
        subst eq
        exact hcond.2
      | inr htail =>
        have := ih (head.id :: seen) htail
        intro hseen
        exact this (List.mem_cons_of_mem _ hseen)
    · exact ih seen h

theorem uniqueEligibleAcc_nodup_ids
    (seen : List String) (sources : List Source) :
    (sourceIds (uniqueEligibleAcc seen sources)).Nodup := by
  induction sources generalizing seen with
  | nil => simp [uniqueEligibleAcc, sourceIds]
  | cons head tail ih =>
    unfold uniqueEligibleAcc
    split
    · refine List.nodup_cons.mpr ⟨?_, ih _⟩
      intro hmem
      have hmapped : head.id ∈ sourceIds (uniqueEligibleAcc (head.id :: seen) tail) := hmem
      rcases List.mem_map.mp hmapped with ⟨item, hitem, hid⟩
      have hnot := uniqueEligibleAcc_ids_not_seen (head.id :: seen) tail item hitem
      exact hnot (by simp [hid])
    · exact ih seen

theorem uniqueEligible_nodup_ids (sources : List Source) :
    (sourceIds (uniqueEligible sources)).Nodup :=
  uniqueEligibleAcc_nodup_ids [] sources

theorem nodup_of_nodup_ids (sources : List Source)
    (h : (sourceIds sources).Nodup) : sources.Nodup := by
  induction sources with
  | nil => simp
  | cons head tail ih =>
    have hids : (head.id :: sourceIds tail).Nodup := by
      simpa [sourceIds] using h
    have hcons := List.nodup_cons.mp hids
    refine List.nodup_cons.mpr ⟨?_, ih (by simpa [sourceIds] using hcons.2)⟩
    intro hmem
    exact hcons.1 (List.mem_map.mpr ⟨head, hmem, rfl⟩)

theorem uniqueEligible_nodup (sources : List Source) :
    (uniqueEligible sources).Nodup :=
  nodup_of_nodup_ids _ (uniqueEligible_nodup_ids sources)

theorem nodup_ids_two (ys : List Source) (hy : (sourceIds ys).Nodup)
    {a b : Source} (ha : a ∈ ys) (hb : b ∈ ys) (hne : a ≠ b) : a.id ≠ b.id := by
  induction ys with
  | nil => cases ha
  | cons head tail ih =>
    have hyids : (head.id :: sourceIds tail).Nodup := by
      simpa [sourceIds] using hy
    have hcons := List.nodup_cons.mp hyids
    simp at ha hb
    cases ha with
    | inl haeq =>
      cases hb with
      | inl hbeq => exact (hne (haeq.trans hbeq.symm)).elim
      | inr hbt =>
        intro hid
        have hmem : head.id ∈ sourceIds tail := by
          refine List.mem_map.mpr ⟨b, hbt, ?_⟩
          calc
            b.id = a.id := hid.symm
            _ = head.id := by simp [haeq]
        exact hcons.1 hmem
    | inr hat =>
      cases hb with
      | inl hbeq =>
        intro hid
        have hmem : head.id ∈ sourceIds tail := by
          refine List.mem_map.mpr ⟨a, hat, ?_⟩
          calc
            a.id = b.id := hid
            _ = head.id := by simp [hbeq]
        exact hcons.1 hmem
      | inr hbt =>
        exact ih (by simpa [sourceIds] using hcons.2) hat hbt

theorem nodup_ids_of_subset
    (xs ys : List Source)
    (hxs : xs.Nodup)
    (hsub : ∀ s, s ∈ xs → s ∈ ys)
    (hy : (sourceIds ys).Nodup) :
    (sourceIds xs).Nodup := by
  induction xs with
  | nil => simp [sourceIds]
  | cons head tail ih =>
    have htailN : tail.Nodup := (List.nodup_cons.mp hxs).2
    have hhead : head ∉ tail := (List.nodup_cons.mp hxs).1
    have htailSub : ∀ s, s ∈ tail → s ∈ ys := fun s hs => hsub s (List.mem_cons_of_mem _ hs)
    refine List.nodup_cons.mpr ⟨?_, ih htailN htailSub⟩
    intro hmem
    rcases List.mem_map.mp hmem with ⟨item, hitem, hid⟩
    have hneq : head ≠ item := by
      intro eq
      exact hhead (eq ▸ hitem)
    have hids : head.id ≠ item.id :=
      nodup_ids_two ys hy (hsub head (by simp)) (hsub item (List.mem_cons_of_mem _ hitem)) hneq
    exact hids hid.symm

/-! ### dropIds -/

theorem mem_dropIds (picked remaining : List Source) (item : Source) :
    item ∈ dropIds picked remaining ↔ item ∈ remaining ∧ memId item.id picked = false := by
  simp [dropIds, List.mem_filter]

theorem nodup_dropIds (picked remaining : List Source) (hnodup : remaining.Nodup) :
    (dropIds picked remaining).Nodup :=
  List.Nodup.sublist List.filter_sublist hnodup

theorem dropIds_subset (picked remaining : List Source) (item : Source)
    (h : item ∈ dropIds picked remaining) : item ∈ remaining :=
  (mem_dropIds picked remaining item).mp h |>.1

theorem dropIds_ids_nodup
    (picked remaining : List Source)
    (hrem : (sourceIds remaining).Nodup) :
    (sourceIds (dropIds picked remaining)).Nodup :=
  nodup_ids_of_subset _ remaining
    (nodup_dropIds picked remaining (nodup_of_nodup_ids remaining hrem))
    (fun s hs => dropIds_subset picked remaining s hs) hrem

theorem dropIds_disjoint_ids
    (picked remaining : List Source) (id : String)
    (h : id ∈ sourceIds (dropIds picked remaining)) :
    id ∉ sourceIds picked := by
  rcases List.mem_map.mp h with ⟨item, hitem, rfl⟩
  have hfalse := (mem_dropIds picked remaining item).mp hitem |>.2
  intro hmem
  have : memId item.id picked = true := (memId_iff item.id picked).mpr hmem
  simp [this] at hfalse

theorem nodup_ids_append
    (xs ys : List Source)
    (hx : (sourceIds xs).Nodup) (hy : (sourceIds ys).Nodup)
    (hdisj : ∀ id, id ∈ sourceIds ys → id ∉ sourceIds xs) :
    (sourceIds (xs ++ ys)).Nodup := by
  have happ := (List.nodup_append (l₁ := sourceIds xs) (l₂ := sourceIds ys)).mpr
    ⟨hx, hy, fun a ha b hb => by
      intro eq
      exact hdisj b hb (eq ▸ ha)⟩
  simpa [sourceIds, List.map_append] using happ

/-! ### Schedule membership, eligibility, distinctness, budget -/

def scheduleAffinity (budget : Nat) (sources : List Source) : List Source :=
  takeSorted (affinitySlots budget) affinityBefore (uniqueEligible sources)

def scheduleAfterAffinity (budget : Nat) (sources : List Source) : List Source :=
  dropIds (scheduleAffinity budget sources) (uniqueEligible sources)

def scheduleStalest (budget : Nat) (sources : List Source) : List Source :=
  takeSorted (stalestSlots budget) stalestBefore (scheduleAfterAffinity budget sources)

def scheduleAfterStalest (budget : Nat) (sources : List Source) : List Source :=
  dropIds (scheduleStalest budget sources) (scheduleAfterAffinity budget sources)

def scheduleExploration (budget : Nat) (sources : List Source) : List Source :=
  takeSorted (explorationSlots budget) explorationBefore (scheduleAfterStalest budget sources)

def scheduleAfterExploration (budget : Nat) (sources : List Source) : List Source :=
  dropIds (scheduleExploration budget sources) (scheduleAfterStalest budget sources)

def schedulePicked (budget : Nat) (sources : List Source) : List Source :=
  scheduleAffinity budget sources ++ scheduleStalest budget sources ++ scheduleExploration budget sources

def scheduleSpill (budget : Nat) (sources : List Source) : List Source :=
  takeSorted
    (min budget (uniqueEligible sources).length - (schedulePicked budget sources).length)
    affinityBefore
    (scheduleAfterExploration budget sources)

theorem schedule_eq_parts (budget : Nat) (sources : List Source) :
    schedule budget sources = schedulePicked budget sources ++ scheduleSpill budget sources := by
  simp [schedule, schedulePicked, scheduleSpill, scheduleAffinity, scheduleAfterAffinity,
    scheduleStalest, scheduleAfterStalest, scheduleExploration, scheduleAfterExploration]

theorem scheduleAffinity_mem (budget : Nat) (sources : List Source) (item : Source)
    (h : item ∈ scheduleAffinity budget sources) :
    item ∈ uniqueEligible sources :=
  mem_takeSorted _ _ _ _ h

theorem scheduleAfterAffinity_mem (budget : Nat) (sources : List Source) (item : Source)
    (h : item ∈ scheduleAfterAffinity budget sources) :
    item ∈ uniqueEligible sources :=
  dropIds_subset _ _ _ h

theorem scheduleStalest_mem (budget : Nat) (sources : List Source) (item : Source)
    (h : item ∈ scheduleStalest budget sources) :
    item ∈ uniqueEligible sources :=
  scheduleAfterAffinity_mem budget sources item (mem_takeSorted _ _ _ _ h)

theorem scheduleAfterStalest_mem (budget : Nat) (sources : List Source) (item : Source)
    (h : item ∈ scheduleAfterStalest budget sources) :
    item ∈ uniqueEligible sources :=
  scheduleAfterAffinity_mem budget sources item (dropIds_subset _ _ _ h)

theorem scheduleExploration_mem (budget : Nat) (sources : List Source) (item : Source)
    (h : item ∈ scheduleExploration budget sources) :
    item ∈ uniqueEligible sources :=
  scheduleAfterStalest_mem budget sources item (mem_takeSorted _ _ _ _ h)

theorem scheduleAfterExploration_mem (budget : Nat) (sources : List Source) (item : Source)
    (h : item ∈ scheduleAfterExploration budget sources) :
    item ∈ uniqueEligible sources :=
  scheduleAfterStalest_mem budget sources item (dropIds_subset _ _ _ h)

theorem scheduleSpill_mem (budget : Nat) (sources : List Source) (item : Source)
    (h : item ∈ scheduleSpill budget sources) :
    item ∈ uniqueEligible sources :=
  scheduleAfterExploration_mem budget sources item (mem_takeSorted _ _ _ _ h)

theorem schedule_mem_uniqueEligible (budget : Nat) (sources : List Source) (item : Source)
    (h : item ∈ schedule budget sources) :
    item ∈ uniqueEligible sources := by
  rw [schedule_eq_parts] at h
  simp [schedulePicked, List.mem_append] at h
  rcases h with hA | hS | hE | hP
  · exact scheduleAffinity_mem budget sources item hA
  · exact scheduleStalest_mem budget sources item hS
  · exact scheduleExploration_mem budget sources item hE
  · exact scheduleSpill_mem budget sources item hP

theorem schedule_eligible (budget : Nat) (sources : List Source) (item : Source)
    (h : item ∈ schedule budget sources) :
    isEligible item = true ∧ item ∈ sources := by
  have hpool := schedule_mem_uniqueEligible budget sources item h
  exact ⟨uniqueEligible_eligible sources item hpool, uniqueEligible_mem sources item hpool⟩

theorem scheduleAffinity_ids_nodup (budget : Nat) (sources : List Source) :
    (sourceIds (scheduleAffinity budget sources)).Nodup :=
  nodup_ids_of_subset _ _
    (nodup_takeSorted _ _ _ (uniqueEligible_nodup sources))
    (fun _ hs => scheduleAffinity_mem budget sources _ hs)
    (uniqueEligible_nodup_ids sources)

theorem scheduleAfterAffinity_ids_nodup (budget : Nat) (sources : List Source) :
    (sourceIds (scheduleAfterAffinity budget sources)).Nodup :=
  dropIds_ids_nodup _ _ (uniqueEligible_nodup_ids sources)

theorem scheduleStalest_ids_nodup (budget : Nat) (sources : List Source) :
    (sourceIds (scheduleStalest budget sources)).Nodup :=
  nodup_ids_of_subset _ _
    (nodup_takeSorted _ _ _ (nodup_of_nodup_ids _ (scheduleAfterAffinity_ids_nodup budget sources)))
    (fun _ hs => mem_takeSorted _ _ _ _ hs)
    (scheduleAfterAffinity_ids_nodup budget sources)

theorem scheduleAfterStalest_ids_nodup (budget : Nat) (sources : List Source) :
    (sourceIds (scheduleAfterStalest budget sources)).Nodup :=
  dropIds_ids_nodup _ _ (scheduleAfterAffinity_ids_nodup budget sources)

theorem scheduleExploration_ids_nodup (budget : Nat) (sources : List Source) :
    (sourceIds (scheduleExploration budget sources)).Nodup :=
  nodup_ids_of_subset _ _
    (nodup_takeSorted _ _ _ (nodup_of_nodup_ids _ (scheduleAfterStalest_ids_nodup budget sources)))
    (fun _ hs => mem_takeSorted _ _ _ _ hs)
    (scheduleAfterStalest_ids_nodup budget sources)

theorem scheduleAfterExploration_ids_nodup (budget : Nat) (sources : List Source) :
    (sourceIds (scheduleAfterExploration budget sources)).Nodup :=
  dropIds_ids_nodup _ _ (scheduleAfterStalest_ids_nodup budget sources)

theorem scheduleSpill_ids_nodup (budget : Nat) (sources : List Source) :
    (sourceIds (scheduleSpill budget sources)).Nodup :=
  nodup_ids_of_subset _ _
    (nodup_takeSorted _ _ _ (nodup_of_nodup_ids _ (scheduleAfterExploration_ids_nodup budget sources)))
    (fun _ hs => mem_takeSorted _ _ _ _ hs)
    (scheduleAfterExploration_ids_nodup budget sources)

theorem scheduleStalest_disjoint_affinity (budget : Nat) (sources : List Source) (id : String)
    (h : id ∈ sourceIds (scheduleStalest budget sources)) :
    id ∉ sourceIds (scheduleAffinity budget sources) := by
  have hrem : id ∈ sourceIds (scheduleAfterAffinity budget sources) := by
    rcases List.mem_map.mp h with ⟨item, hitem, rfl⟩
    exact List.mem_map.mpr ⟨item, mem_takeSorted _ _ _ _ hitem, rfl⟩
  exact dropIds_disjoint_ids _ _ _ hrem

theorem scheduleExploration_disjoint_prior (budget : Nat) (sources : List Source) (id : String)
    (h : id ∈ sourceIds (scheduleExploration budget sources)) :
    id ∉ sourceIds (scheduleAffinity budget sources ++ scheduleStalest budget sources) := by
  have hrem : id ∈ sourceIds (scheduleAfterStalest budget sources) := by
    rcases List.mem_map.mp h with ⟨item, hitem, rfl⟩
    exact List.mem_map.mpr ⟨item, mem_takeSorted _ _ _ _ hitem, rfl⟩
  have hnotStale := dropIds_disjoint_ids _ _ _ hrem
  have hnotAff : id ∉ sourceIds (scheduleAffinity budget sources) := by
    have hAfterAff : id ∈ sourceIds (scheduleAfterAffinity budget sources) := by
      rcases List.mem_map.mp hrem with ⟨item, hitem, rfl⟩
      exact List.mem_map.mpr ⟨item, dropIds_subset _ _ _ hitem, rfl⟩
    exact dropIds_disjoint_ids _ _ _ hAfterAff
  intro hmem
  have : id ∈ sourceIds (scheduleAffinity budget sources) ∨
      id ∈ sourceIds (scheduleStalest budget sources) := by
    simpa [sourceIds, List.map_append, List.mem_append] using hmem
  cases this with
  | inl ha => exact hnotAff ha
  | inr hs => exact hnotStale hs

theorem scheduleSpill_disjoint_picked (budget : Nat) (sources : List Source) (id : String)
    (h : id ∈ sourceIds (scheduleSpill budget sources)) :
    id ∉ sourceIds (schedulePicked budget sources) := by
  have hrem : id ∈ sourceIds (scheduleAfterExploration budget sources) := by
    rcases List.mem_map.mp h with ⟨item, hitem, rfl⟩
    exact List.mem_map.mpr ⟨item, mem_takeSorted _ _ _ _ hitem, rfl⟩
  have hnotExpl := dropIds_disjoint_ids _ _ _ hrem
  have hnotStale : id ∉ sourceIds (scheduleStalest budget sources) := by
    have hAfterStale : id ∈ sourceIds (scheduleAfterStalest budget sources) := by
      rcases List.mem_map.mp hrem with ⟨item, hitem, rfl⟩
      exact List.mem_map.mpr ⟨item, dropIds_subset _ _ _ hitem, rfl⟩
    exact dropIds_disjoint_ids _ _ _ hAfterStale
  have hnotAff : id ∉ sourceIds (scheduleAffinity budget sources) := by
    have hAfterAff : id ∈ sourceIds (scheduleAfterAffinity budget sources) := by
      rcases List.mem_map.mp hrem with ⟨item, hitem, rfl⟩
      have h1 := dropIds_subset _ _ _ hitem
      have h2 := dropIds_subset _ _ _ h1
      exact List.mem_map.mpr ⟨item, h2, rfl⟩
    exact dropIds_disjoint_ids _ _ _ hAfterAff
  intro hmem
  have hparts :
      id ∈ sourceIds (scheduleAffinity budget sources) ∨
        id ∈ sourceIds (scheduleStalest budget sources) ∨
        id ∈ sourceIds (scheduleExploration budget sources) := by
    simpa [schedulePicked, sourceIds, List.map_append, List.mem_append, or_assoc] using hmem
  cases hparts with
  | inl ha => exact hnotAff ha
  | inr hrest =>
    cases hrest with
    | inl hs => exact hnotStale hs
    | inr he => exact hnotExpl he

theorem schedulePicked_ids_nodup (budget : Nat) (sources : List Source) :
    (sourceIds (schedulePicked budget sources)).Nodup := by
  have hAff := scheduleAffinity_ids_nodup budget sources
  have hStale := scheduleStalest_ids_nodup budget sources
  have hExpl := scheduleExploration_ids_nodup budget sources
  have hAffStale := nodup_ids_append
    (scheduleAffinity budget sources) (scheduleStalest budget sources) hAff hStale
    (fun id hid => scheduleStalest_disjoint_affinity budget sources id hid)
  refine nodup_ids_append
    (scheduleAffinity budget sources ++ scheduleStalest budget sources)
    (scheduleExploration budget sources) hAffStale hExpl ?_
  intro id hid
  exact scheduleExploration_disjoint_prior budget sources id hid

theorem schedule_nodup_ids (budget : Nat) (sources : List Source) :
    (scheduledIds budget sources).Nodup := by
  have hp := schedulePicked_ids_nodup budget sources
  have hs := scheduleSpill_ids_nodup budget sources
  have := nodup_ids_append (schedulePicked budget sources) (scheduleSpill budget sources) hp hs
    (fun id hid => scheduleSpill_disjoint_picked budget sources id hid)
  simpa [scheduledIds, schedule_eq_parts, sourceIds] using this

theorem length_dropIds_le (picked remaining : List Source) :
    (dropIds picked remaining).length ≤ remaining.length :=
  List.length_filter_le _ _


theorem filter_length_partition
    (p : Source → Bool) (xs : List Source) :
    (xs.filter p).length + (xs.filter (fun s => !p s)).length = xs.length := by
  induction xs with
  | nil => simp
  | cons head tail ih =>
    cases hp : p head
    · simp [List.filter, hp]
      omega
    · simp [List.filter, hp]
      omega

theorem length_filter_id_eq_one
    (picked : List Source) (id : String)
    (hp : (sourceIds picked).Nodup)
    (hmem : id ∈ sourceIds picked) :
    (picked.filter fun source => source.id == id).length = 1 := by
  induction picked with
  | nil => cases hmem
  | cons head tail ih =>
    have hids : (head.id :: sourceIds tail).Nodup := by
      change (sourceIds (head :: tail)).Nodup
      exact hp
    have hcons := List.nodup_cons.mp hids
    by_cases hid : head.id = id
    · have htailNil : tail.filter (fun source => source.id == id) = [] := by
        apply List.filter_eq_nil_iff.mpr
        intro s hs
        intro heq
        have hsId : s.id = id := by simpa using heq
        have hsMem : s.id ∈ sourceIds tail := List.mem_map.mpr ⟨s, hs, rfl⟩
        exact hcons.1 (hid ▸ hsId ▸ hsMem)
      simp [hid, htailNil]
    · have htailMem : id ∈ sourceIds tail := by
        have : id ∈ head.id :: sourceIds tail := by
          simpa [sourceIds] using hmem
        cases this with
        | head => exact (hid rfl).elim
        | tail _ ht => exact ht
      have := ih hcons.2 htailMem
      simp [hid, this]

theorem length_kept_ids_eq
    (picked remaining : List Source)
    (hsub : ∀ s, s ∈ picked → s ∈ remaining)
    (hp : (sourceIds picked).Nodup)
    (hr : (sourceIds remaining).Nodup) :
    (remaining.filter fun source => (sourceIds picked).contains source.id).length =
      picked.length := by
  induction remaining generalizing picked with
  | nil =>
    cases picked with
    | nil => simp
    | cons head tail =>
      have := hsub head (by simp)
      cases this
  | cons head tail ih =>
    have hrids : (head.id :: sourceIds tail).Nodup := by
      change (sourceIds (head :: tail)).Nodup
      exact hr
    have hrcons := List.nodup_cons.mp hrids
    by_cases hmem : (sourceIds picked).contains head.id = true
    · have hpickedMem : head.id ∈ sourceIds picked := (List.contains_iff_mem).mp hmem
      let picked' := picked.filter fun source => !(source.id == head.id)
      have hsub' : ∀ s, s ∈ picked' → s ∈ tail := by
        intro s hs
        have hsP : s ∈ picked := (List.mem_filter.mp hs).1
        have hne : s.id ≠ head.id := by
          have := (List.mem_filter.mp hs).2
          simpa using this
        have hsRem := hsub s hsP
        simp at hsRem
        cases hsRem with
        | inl eq => exact (hne (by simp [eq])).elim
        | inr ht => exact ht
      have hp' : (sourceIds picked').Nodup :=
        nodup_ids_of_subset picked' picked
          (List.Nodup.sublist List.filter_sublist (nodup_of_nodup_ids picked hp))
          (fun s hs => (List.mem_filter.mp hs).1) hp
      have hone := length_filter_id_eq_one picked head.id hp hpickedMem
      have hpart := filter_length_partition (fun source => source.id == head.id) picked
      have hpickedLen : picked.length = picked'.length + 1 := by
        have hnot :
            (picked.filter fun source => !(source.id == head.id)).length = picked'.length := rfl
        omega
      have ih' := ih picked' hsub' hp' hrcons.2
      have htailEq :
          (tail.filter fun source => (sourceIds picked).contains source.id) =
            (tail.filter fun source => (sourceIds picked').contains source.id) := by
        apply List.filter_congr
        intro s hs
        have hne : s.id ≠ head.id := by
          intro eq
          exact hrcons.1 (by
            have : s.id ∈ sourceIds tail := List.mem_map.mpr ⟨s, hs, rfl⟩
            simpa [eq] using this)
        apply Bool.eq_iff_iff.mpr
        constructor
        · intro hc
          have hid : s.id ∈ sourceIds picked := (List.contains_iff_mem).mp (by simpa using hc)
          rcases List.mem_map.mp hid with ⟨item, hitem, hidEq⟩
          have hkeep : !(item.id == head.id) = true := by simp [hidEq, hne]
          exact (List.contains_iff_mem).mpr
            (List.mem_map.mpr ⟨item, List.mem_filter.mpr ⟨hitem, hkeep⟩, hidEq⟩)
        · intro hc
          have hid : s.id ∈ sourceIds picked' := (List.contains_iff_mem).mp (by simpa using hc)
          rcases List.mem_map.mp hid with ⟨item, hitem, hidEq⟩
          exact (List.contains_iff_mem).mpr
            (List.mem_map.mpr ⟨item, (List.mem_filter.mp hitem).1, hidEq⟩)
      have hheadKeep : (sourceIds picked).contains head.id = true := hmem
      have hdec : decide (head.id ∈ sourceIds picked) = true := by
        simpa [List.contains_eq_mem] using hheadKeep
      simp [List.filter, hdec]
      have htailLen :
          (tail.filter fun source => decide (source.id ∈ sourceIds picked)).length =
            picked'.length := by
        have h1 :
            (tail.filter fun source => (sourceIds picked).contains source.id).length =
              (tail.filter fun source => (sourceIds picked').contains source.id).length := by
          rw [htailEq]
        have h2 :
            (tail.filter fun source => decide (source.id ∈ sourceIds picked)).length =
              (tail.filter fun source => (sourceIds picked).contains source.id).length := by
          apply congrArg List.length
          apply List.filter_congr
          intro s _
          simp [List.contains_eq_mem]
        have h3 :
            (tail.filter fun source => (sourceIds picked').contains source.id).length =
              picked'.length := ih'
        omega
      omega
    · have hheadNot : head ∉ picked := by
        intro hpMem
        have : head.id ∈ sourceIds picked := List.mem_map.mpr ⟨head, hpMem, rfl⟩
        exact hmem ((List.contains_iff_mem).mpr this)
      have hsub' : ∀ s, s ∈ picked → s ∈ tail := by
        intro s hs
        have hsRem := hsub s hs
        simp at hsRem
        cases hsRem with
        | inl eq =>
          subst eq
          exact (hheadNot hs).elim
        | inr ht => exact ht
      have ih' := ih picked hsub' hp hrcons.2
      have hfalse : (sourceIds picked).contains head.id = false := by
        cases hc : (sourceIds picked).contains head.id
        · rfl
        · exact (hmem hc).elim
      have hdec : decide (head.id ∈ sourceIds picked) = false := by
        simpa [List.contains_eq_mem] using hfalse
      simp [List.filter, hdec]
      have htailLen :
          (tail.filter fun source => decide (source.id ∈ sourceIds picked)).length =
            picked.length := by
        have h2 :
            (tail.filter fun source => decide (source.id ∈ sourceIds picked)).length =
              (tail.filter fun source => (sourceIds picked).contains source.id).length := by
          apply congrArg List.length
          apply List.filter_congr
          intro s _
          simp [List.contains_eq_mem]
        omega
      exact htailLen

theorem memId_eq_contains (id : String) (picked : List Source) :
    memId id picked = (sourceIds picked).contains id := by
  cases h : memId id picked
  · have hnot : ¬ id ∈ sourceIds picked := by
      intro hm
      have := (memId_iff id picked).mpr hm
      simp [this] at h
    simp [hnot]
  · have hm := (memId_iff id picked).mp h
    simp [hm]

theorem length_dropIds
    (picked remaining : List Source)
    (hsub : ∀ s, s ∈ picked → s ∈ remaining)
    (hp : (sourceIds picked).Nodup)
    (hr : (sourceIds remaining).Nodup) :
    (dropIds picked remaining).length + picked.length = remaining.length := by
  have hdrop :
      (dropIds picked remaining).length =
        (remaining.filter fun source => !((sourceIds picked).contains source.id)).length := by
    apply congrArg List.length
    apply List.filter_congr
    intro s _
    simp [memId_eq_contains]
  have hpart := filter_length_partition (fun source => (sourceIds picked).contains source.id) remaining
  have hkept := length_kept_ids_eq picked remaining hsub hp hr
  omega

theorem schedule_length_eq_min (budget : Nat) (sources : List Source) :
    (schedule budget sources).length = min budget (uniqueEligible sources).length := by
  let pool := uniqueEligible sources
  let aff := scheduleAffinity budget sources
  let r1 := scheduleAfterAffinity budget sources
  let stale := scheduleStalest budget sources
  let r2 := scheduleAfterStalest budget sources
  let expl := scheduleExploration budget sources
  let r3 := scheduleAfterExploration budget sources
  let picked := schedulePicked budget sources
  let spill := scheduleSpill budget sources
  have hpoolIds := uniqueEligible_nodup_ids sources
  have hAffSub : ∀ s, s ∈ aff → s ∈ pool := fun s hs => scheduleAffinity_mem budget sources s hs
  have hR1 : r1.length + aff.length = pool.length :=
    length_dropIds aff pool hAffSub (scheduleAffinity_ids_nodup budget sources) hpoolIds
  have hStaleSub : ∀ s, s ∈ stale → s ∈ r1 := fun s hs => mem_takeSorted _ _ _ _ hs
  have hR2 : r2.length + stale.length = r1.length :=
    length_dropIds stale r1 hStaleSub (scheduleStalest_ids_nodup budget sources)
      (scheduleAfterAffinity_ids_nodup budget sources)
  have hExplSub : ∀ s, s ∈ expl → s ∈ r2 := fun s hs => mem_takeSorted _ _ _ _ hs
  have hR3 : r3.length + expl.length = r2.length :=
    length_dropIds expl r2 hExplSub (scheduleExploration_ids_nodup budget sources)
      (scheduleAfterStalest_ids_nodup budget sources)
  have hPickedLen : picked.length = aff.length + stale.length + expl.length := by
    simp [picked, schedulePicked, aff, stale, expl, List.length_append, Nat.add_assoc]
  have hRemain : picked.length + r3.length = pool.length := by omega
  have hPickedLeBudget : picked.length ≤ budget := by
    have hAff : aff.length ≤ affinitySlots budget := by
      simp [aff, scheduleAffinity, length_takeSorted]; exact Nat.min_le_left _ _
    have hStale : stale.length ≤ stalestSlots budget := by
      simp [stale, scheduleStalest, length_takeSorted]; exact Nat.min_le_left _ _
    have hExpl : expl.length ≤ explorationSlots budget := by
      simp [expl, scheduleExploration, length_takeSorted]; exact Nat.min_le_left _ _
    have := slot_split_sum budget
    omega
  have hPickedLePool : picked.length ≤ pool.length := by omega
  have hSpillLen : spill.length = min (min budget pool.length - picked.length) r3.length := by
    simp [spill, scheduleSpill, length_takeSorted, pool, picked, r3]
  rw [schedule_eq_parts, List.length_append]
  change picked.length + spill.length = min budget pool.length
  rw [hSpillLen]
  omega

theorem schedule_length_le_budget (budget : Nat) (sources : List Source) :
    (schedule budget sources).length ≤ budget := by
  rw [schedule_eq_parts, List.length_append]
  have hAff : (scheduleAffinity budget sources).length ≤ affinitySlots budget := by
    simp [scheduleAffinity, length_takeSorted]
    exact Nat.min_le_left _ _
  have hStale : (scheduleStalest budget sources).length ≤ stalestSlots budget := by
    simp [scheduleStalest, length_takeSorted]
    exact Nat.min_le_left _ _
  have hExpl : (scheduleExploration budget sources).length ≤ explorationSlots budget := by
    simp [scheduleExploration, length_takeSorted]
    exact Nat.min_le_left _ _
  have hPicked :
      (schedulePicked budget sources).length ≤ budget := by
    simp [schedulePicked, List.length_append]
    have := slot_split_sum budget
    omega
  have hSpill :
      (scheduleSpill budget sources).length ≤
        min budget (uniqueEligible sources).length - (schedulePicked budget sources).length := by
    simp [scheduleSpill, length_takeSorted]
    exact Nat.min_le_left _ _
  have htarget : min budget (uniqueEligible sources).length ≤ budget := Nat.min_le_left _ _
  omega

/-! ### Manual-source safety -/

theorem archiveSource_manual (now : Int) (source : Source) (h : source.origin = .manual) :
    (archiveSource now source).archived = false := by
  simp [archiveSource, h]

theorem decaySource_keeps_origin (now : Int) (source : Source) :
    (decaySource now source).origin = source.origin := by
  unfold decaySource
  split
  · rfl
  · split
    · rfl
    · split <;> rfl

theorem archiveSource_keeps_origin (now : Int) (source : Source) :
    (archiveSource now source).origin = source.origin := by
  unfold archiveSource
  split
  · rfl
  · split <;> rfl

theorem archiveIds_manual
    (ids : List String) (sources : List Source) (source : Source)
    (hmem : source ∈ sources) (hman : source.origin = .manual) :
    source ∈ archiveIds ids sources := by
  refine List.mem_map.mpr ⟨source, hmem, ?_⟩
  simp [hman]

theorem enforceActiveCap_manual
    (cap : Nat) (sources : List Source) (source : Source)
    (hmem : source ∈ sources) (hman : source.origin = .manual) :
    source ∈ enforceActiveCap cap sources := by
  unfold enforceActiveCap
  split
  · exact hmem
  · exact archiveIds_manual _ sources source hmem hman

theorem maintain_length (now : Int) (cap : Nat) (sources : List Source) :
    (maintain now cap sources).length = sources.length := by
  unfold maintain
  simp [enforceActiveCap]
  split
  · simp [List.length_map]
  · simp [archiveIds, List.length_map]

theorem maintain_manual_never_archived
    (now : Int) (cap : Nat) (sources : List Source) (source : Source)
    (hmem : source ∈ sources) (hman : source.origin = .manual) :
    ∃ kept, kept ∈ maintain now cap sources ∧ kept.id = source.id ∧
      kept.origin = .manual ∧ kept.archived = false := by
  let decayed := decaySource now source
  let archived := archiveSource now decayed
  have hdecayMem : decayed ∈ sources.map (decaySource now) :=
    List.mem_map.mpr ⟨source, hmem, rfl⟩
  have horigD : decayed.origin = .manual := by
    simpa [decayed, hman] using decaySource_keeps_origin now source
  have harchMem : archived ∈ (sources.map (decaySource now)).map (archiveSource now) :=
    List.mem_map.mpr ⟨decayed, hdecayMem, rfl⟩
  have horigA : archived.origin = .manual := by
    simpa [archived, horigD] using archiveSource_keeps_origin now decayed
  have harchFalse : archived.archived = false := archiveSource_manual now decayed horigD
  have hkept : archived ∈ enforceActiveCap cap ((sources.map (decaySource now)).map (archiveSource now)) :=
    enforceActiveCap_manual cap _ archived harchMem horigA
  refine ⟨archived, ?_, ?_, horigA, harchFalse⟩
  · simpa [maintain] using hkept
  · simp [archived, decayed, archiveSource, decaySource, hman, clampAffinity]

theorem clampAffinity_idempotent (score : Nat) :
    clampAffinity (clampAffinity score) = clampAffinity score := by
  unfold clampAffinity AFFINITY_MAX AFFINITY_FLOOR
  omega

theorem maintain_decay_bounds
    (now : Int) (source : Source) :
    AFFINITY_FLOOR ≤ (decaySource now source).affinity ∧
      (decaySource now source).affinity ≤ AFFINITY_MAX := by
  unfold decaySource
  constructor
  · split
    · exact clampAffinity_ge_floor _
    · split
      · exact clampAffinity_ge_floor _
      · split
        · exact clampAffinity_ge_floor _
        · exact (decayAffinityDefault_bounds _ _).1
  · split
    · exact clampAffinity_le_max _
    · split
      · exact clampAffinity_le_max _
      · split
        · exact clampAffinity_le_max _
        · exact (decayAffinityDefault_bounds _ _).2



theorem clampAffinity_of_bounds (score : Nat)
    (hlo : AFFINITY_FLOOR ≤ score) (hhi : score ≤ AFFINITY_MAX) :
    clampAffinity score = score := by
  unfold clampAffinity
  have hmax : max AFFINITY_FLOOR score = score := Nat.max_eq_right hlo
  simp [hmax, Nat.min_eq_right hhi]

theorem nat_div_eq_zero_of_lt {n d : Nat} (h : n < d) : n / d = 0 :=
  Nat.div_eq_of_lt h

theorem advanced_elapsed_div_zero
    (now anchor : Int) (elapsed windows : Nat)
    (helapsed : elapsedSeconds now (some anchor) = elapsed)
    (hwindows : windows = elapsed / DECAY_WINDOW_S) :
    elapsedSeconds now (some (anchor + Int.ofNat (windows * DECAY_WINDOW_S))) / DECAY_WINDOW_S = 0 := by
  have hwindowPos : 0 < DECAY_WINDOW_S := by decide
  by_cases hfuture : now ≤ anchor
  · have hel0 : elapsed = 0 := by
      unfold elapsedSeconds at helapsed
      simp [hfuture] at helapsed
      exact helapsed.symm
    have hw0 : windows = 0 := by simp [hwindows, hel0]
    have hle' : now ≤ anchor + Int.ofNat (windows * DECAY_WINDOW_S) := by
      simp [hw0]
      exact hfuture
    have hzero : elapsedSeconds now (some (anchor + Int.ofNat (windows * DECAY_WINDOW_S))) = 0 := by
      change (if now ≤ anchor + Int.ofNat (windows * DECAY_WINDOW_S) then 0
        else (now - (anchor + Int.ofNat (windows * DECAY_WINDOW_S))).toNat) = 0
      rw [ite_eq_left hle']
    rw [hzero]
    exact Nat.zero_div _
  · have hle : anchor ≤ now := Int.le_of_not_gt (fun hgt => hfuture (Int.le_of_lt hgt))
    have hnonneg : 0 ≤ now - anchor := Int.sub_nonneg.mpr hle
    have helapsedNat : (now - anchor).toNat = elapsed := by
      unfold elapsedSeconds at helapsed
      simp [hfuture] at helapsed
      exact helapsed
    have hdiff : now - anchor = Int.ofNat elapsed := by
      calc
        now - anchor = Int.ofNat (now - anchor).toNat := (Int.toNat_of_nonneg hnonneg).symm
        _ = Int.ofNat elapsed := by simp [helapsedNat]
    have hleWin : windows * DECAY_WINDOW_S ≤ elapsed := by
      rw [hwindows]
      exact Nat.div_mul_le_self elapsed DECAY_WINDOW_S
    have hmod : elapsed % DECAY_WINDOW_S < DECAY_WINDOW_S := Nat.mod_lt elapsed hwindowPos
    have hrem : elapsed - windows * DECAY_WINDOW_S = elapsed % DECAY_WINDOW_S := by
      have hsplit : elapsed = windows * DECAY_WINDOW_S + elapsed % DECAY_WINDOW_S := by
        rw [hwindows, Nat.mul_comm]
        exact (Nat.div_add_mod elapsed DECAY_WINDOW_S).symm
      omega
    by_cases hbound : now ≤ anchor + Int.ofNat (windows * DECAY_WINDOW_S)
    · have hzero : elapsedSeconds now (some (anchor + Int.ofNat (windows * DECAY_WINDOW_S))) = 0 := by
        change (if now ≤ anchor + Int.ofNat (windows * DECAY_WINDOW_S) then 0
          else (now - (anchor + Int.ofNat (windows * DECAY_WINDOW_S))).toNat) = 0
        rw [ite_eq_left hbound]
      rw [hzero]
      exact Nat.zero_div _
    · have hsub :
          now - (anchor + Int.ofNat (windows * DECAY_WINDOW_S)) =
            Int.ofNat (elapsed % DECAY_WINDOW_S) := by
        calc
          now - (anchor + Int.ofNat (windows * DECAY_WINDOW_S))
              = (now - anchor) - Int.ofNat (windows * DECAY_WINDOW_S) := by omega
          _ = Int.ofNat elapsed - Int.ofNat (windows * DECAY_WINDOW_S) := by simp [hdiff]
          _ = Int.ofNat (elapsed - windows * DECAY_WINDOW_S) := (Int.ofNat_sub hleWin).symm
          _ = Int.ofNat (elapsed % DECAY_WINDOW_S) := by simp [hrem]
      have hel : elapsedSeconds now (some (anchor + Int.ofNat (windows * DECAY_WINDOW_S))) =
          elapsed % DECAY_WINDOW_S := by
        change (if now ≤ anchor + Int.ofNat (windows * DECAY_WINDOW_S) then 0
          else (now - (anchor + Int.ofNat (windows * DECAY_WINDOW_S))).toNat) =
            elapsed % DECAY_WINDOW_S
        rw [ite_eq_right hbound, hsub]
        exact Int.toNat_natCast _
      rw [hel]
      exact Nat.div_eq_of_lt hmod

theorem advancedDecayAt_stable
    (now : Int) (source : Source) (engaged : Int)
    (heng : source.lastEngagedAt = some engaged)
    (hstable :
      elapsedSeconds now
        (some ((source.lastDecayedAt.getD engaged) +
          Int.ofNat ((elapsedSeconds now (some (source.lastDecayedAt.getD engaged)) / DECAY_WINDOW_S) * DECAY_WINDOW_S))) /
        DECAY_WINDOW_S = 0) :
    advancedDecayAt now { source with lastDecayedAt := advancedDecayAt now source } =
      advancedDecayAt now source := by
  cases hdec : source.lastDecayedAt with
  | none =>
    have hdiv :
        elapsedSeconds now
          (some (engaged + Int.ofNat ((elapsedSeconds now (some engaged) / DECAY_WINDOW_S) * DECAY_WINDOW_S))) /
          DECAY_WINDOW_S = 0 := by
      simpa [hdec] using hstable
    simp [advancedDecayAt, decayAnchor, decayWindows, heng, hdec]
    change engaged + Int.ofNat ((elapsedSeconds now (some engaged) / DECAY_WINDOW_S) * DECAY_WINDOW_S) +
        Int.ofNat ((elapsedSeconds now
          (some (engaged + Int.ofNat ((elapsedSeconds now (some engaged) / DECAY_WINDOW_S) * DECAY_WINDOW_S))) /
          DECAY_WINDOW_S) * DECAY_WINDOW_S) =
      engaged + Int.ofNat ((elapsedSeconds now (some engaged) / DECAY_WINDOW_S) * DECAY_WINDOW_S)
    rw [hdiv]
    simp
  | some decayed =>
    have hdiv :
        elapsedSeconds now
          (some (decayed + Int.ofNat ((elapsedSeconds now (some decayed) / DECAY_WINDOW_S) * DECAY_WINDOW_S))) /
          DECAY_WINDOW_S = 0 := by
      simpa [hdec] using hstable
    simp [advancedDecayAt, decayAnchor, decayWindows, heng, hdec]
    change decayed + Int.ofNat ((elapsedSeconds now (some decayed) / DECAY_WINDOW_S) * DECAY_WINDOW_S) +
        Int.ofNat ((elapsedSeconds now
          (some (decayed + Int.ofNat ((elapsedSeconds now (some decayed) / DECAY_WINDOW_S) * DECAY_WINDOW_S))) /
          DECAY_WINDOW_S) * DECAY_WINDOW_S) =
      decayed + Int.ofNat ((elapsedSeconds now (some decayed) / DECAY_WINDOW_S) * DECAY_WINDOW_S)
    rw [hdiv]
    simp

theorem decaySource_skip
    (now : Int) (source : Source)
    (hskip : (source.origin != SourceOrigin.generated) = true ∨ source.archived = true) :
    decaySource now source = { source with affinity := clampAffinity source.affinity } := by
  unfold decaySource
  rw [ite_eq_left hskip]

theorem decaySource_idempotent (now : Int) (source : Source) :
    decaySource now (decaySource now source) = decaySource now source := by
  by_cases hskip : (source.origin != SourceOrigin.generated) = true ∨ source.archived = true
  · have h1 := decaySource_skip now source hskip
    have hskip2 :
        ((decaySource now source).origin != SourceOrigin.generated) = true ∨
          (decaySource now source).archived = true := by
      simpa [h1] using hskip
    have h2 := decaySource_skip now (decaySource now source) hskip2
    rw [h2, h1]
    simp [clampAffinity_idempotent]
  · have hgen : source.origin = SourceOrigin.generated := by
      cases h : source.origin <;> simp [h] at hskip ⊢
    have harch : source.archived = false := by
      cases h : source.archived <;> simp [h] at hskip ⊢
    cases heng : source.lastEngagedAt with
    | none =>
      have hfirst : decaySource now source =
          { source with
            affinity := clampAffinity source.affinity
            lastEngagedAt := some now
            lastDecayedAt := some now } := by
        simp [decaySource, hgen, harch, heng]
      rw [hfirst]
      simp [decaySource, hgen, harch, decayWindows, decayAnchor, advancedDecayAt, elapsedSeconds,
        clampAffinity_idempotent]
    | some engaged =>
      let anchor := source.lastDecayedAt.getD engaged
      let elapsed := elapsedSeconds now (some anchor)
      let windows := elapsed / DECAY_WINDOW_S
      have hstable := advanced_elapsed_div_zero now anchor elapsed windows rfl rfl
      by_cases hwin : windows = 0
      · have hfirst : decaySource now source =
            { source with
              affinity := clampAffinity source.affinity
              lastDecayedAt := advancedDecayAt now source } := by
          unfold decaySource
          have hskip' : ¬ ((source.origin != SourceOrigin.generated) = true ∨ source.archived = true) := hskip
          rw [ite_eq_right hskip']
          simp [heng]
          have hwinSrc : decayWindows now source = windows := by
            cases hdec : source.lastDecayedAt <;> simp [decayWindows, decayAnchor, heng, hdec, anchor, elapsed, windows]
          simp [hwinSrc, hwin]
        rw [hfirst]
        have hwin2 : decayWindows now { source with
              affinity := clampAffinity source.affinity
              lastDecayedAt := advancedDecayAt now source } = 0 := by
          have hadv : advancedDecayAt now source = some (anchor + Int.ofNat (windows * DECAY_WINDOW_S)) := by
            cases hdec : source.lastDecayedAt <;>
              simp [advancedDecayAt, decayAnchor, decayWindows, heng, hdec, anchor, elapsed, windows]
          simp [decayWindows, decayAnchor, hadv]
          simpa [hwin] using hstable
        unfold decaySource
        have hskip2 : ¬ ((({ source with
              affinity := clampAffinity source.affinity
              lastDecayedAt := advancedDecayAt now source }).origin != SourceOrigin.generated) = true ∨
            ({ source with
              affinity := clampAffinity source.affinity
              lastDecayedAt := advancedDecayAt now source }).archived = true) := by
          simp [hgen, harch]
        rw [ite_eq_right hskip2]
        simp [heng]
        have hwin2' : decayWindows now { source with
              affinity := clampAffinity source.affinity
              lastEngagedAt := some engaged
              lastDecayedAt := advancedDecayAt now source } = 0 := by
          simpa [heng] using hwin2
        rw [ite_eq_left hwin2']
        simp [clampAffinity_idempotent]
        have hstable' :
            elapsedSeconds now
              (some ((source.lastDecayedAt.getD engaged) +
                Int.ofNat ((elapsedSeconds now (some (source.lastDecayedAt.getD engaged)) / DECAY_WINDOW_S) * DECAY_WINDOW_S))) /
              DECAY_WINDOW_S = 0 := by
          simpa [anchor, elapsed, windows] using hstable
        have hstableEq := advancedDecayAt_stable now source engaged heng hstable'
        -- updated source differs only in affinity / lastEngagedAt / lastDecayedAt
        simpa [heng, advancedDecayAt, decayAnchor, decayWindows] using hstableEq
      · have hfirst : decaySource now source =
            { source with
              affinity := decayAffinityDefault (clampAffinity source.affinity) (windows * DECAY_WINDOW_S)
              lastDecayedAt := advancedDecayAt now source } := by
          unfold decaySource
          have hskip' : ¬ ((source.origin != SourceOrigin.generated) = true ∨ source.archived = true) := hskip
          rw [ite_eq_right hskip']
          simp [heng]
          have hwinSrc : decayWindows now source = windows := by
            cases hdec : source.lastDecayedAt <;> simp [decayWindows, decayAnchor, heng, hdec, anchor, elapsed, windows]
          simp [hwinSrc, hwin]
        rw [hfirst]
        have hwin2 : decayWindows now { source with
              affinity := decayAffinityDefault (clampAffinity source.affinity) (windows * DECAY_WINDOW_S)
              lastDecayedAt := advancedDecayAt now source } = 0 := by
          have hadv : advancedDecayAt now source = some (anchor + Int.ofNat (windows * DECAY_WINDOW_S)) := by
            cases hdec : source.lastDecayedAt <;>
              simp [advancedDecayAt, decayAnchor, decayWindows, heng, hdec, anchor, elapsed, windows]
          simp [decayWindows, decayAnchor, hadv, DECAY_WINDOW_S]
          simpa [DECAY_WINDOW_S] using hstable
        have hbounds := decayAffinityDefault_bounds (clampAffinity source.affinity) (windows * DECAY_WINDOW_S)
        have hclamp := clampAffinity_of_bounds _ hbounds.1 hbounds.2
        unfold decaySource
        have hskip2 : ¬ ((({ source with
              affinity := decayAffinityDefault (clampAffinity source.affinity) (windows * DECAY_WINDOW_S)
              lastDecayedAt := advancedDecayAt now source }).origin != SourceOrigin.generated) = true ∨
            ({ source with
              affinity := decayAffinityDefault (clampAffinity source.affinity) (windows * DECAY_WINDOW_S)
              lastDecayedAt := advancedDecayAt now source }).archived = true) := by
          simp [hgen, harch]
        rw [ite_eq_right hskip2]
        simp [heng]
        have hwin2' : decayWindows now { source with
              affinity := decayAffinityDefault (clampAffinity source.affinity) (windows * DECAY_WINDOW_S)
              lastEngagedAt := some engaged
              lastDecayedAt := advancedDecayAt now source } = 0 := by
          simpa [heng] using hwin2
        rw [ite_eq_left hwin2']
        simp [hclamp]
        have hstable' :
            elapsedSeconds now
              (some ((source.lastDecayedAt.getD engaged) +
                Int.ofNat ((elapsedSeconds now (some (source.lastDecayedAt.getD engaged)) / DECAY_WINDOW_S) * DECAY_WINDOW_S))) /
              DECAY_WINDOW_S = 0 := by
          simpa [anchor, elapsed, windows] using hstable
        have hstableEq := advancedDecayAt_stable now source engaged heng hstable'
        simpa [heng, advancedDecayAt, decayAnchor, decayWindows] using hstableEq

theorem archiveSource_idempotent (now : Int) (source : Source) :
    archiveSource now (archiveSource now source) = archiveSource now source := by
  unfold archiveSource
  split
  · simp [archiveSource]
  · split
    · simp [archiveSource, shouldArchiveGenerated]
    · rfl

theorem map_decaySource_idempotent (now : Int) (sources : List Source) :
    (sources.map (decaySource now)).map (decaySource now) = sources.map (decaySource now) := by
  induction sources with
  | nil => rfl
  | cons head tail ih =>
    simp [decaySource_idempotent, ih]

theorem map_archiveSource_idempotent (now : Int) (sources : List Source) :
    (sources.map (archiveSource now)).map (archiveSource now) = sources.map (archiveSource now) := by
  induction sources with
  | nil => rfl
  | cons head tail ih =>
    simp [archiveSource_idempotent, ih]


end Engagement
