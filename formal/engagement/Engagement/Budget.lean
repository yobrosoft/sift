import Engagement.Model

namespace Engagement

theorem leadCap_le_n_of_share (n share : Nat) (h : share ≤ 100) :
    leadCap n share ≤ n := by
  unfold leadCap pct
  have hmul : n * share ≤ n * 100 := Nat.mul_le_mul_left n h
  have hdiv : n * share / 100 ≤ n * 100 / 100 := Nat.div_le_div_right hmul
  have hcancel : n * 100 / 100 = n := Nat.mul_div_cancel n (by decide : 0 < 100)
  rw [hcancel] at hdiv
  exact hdiv

theorem default_leadShare_le : DEFAULT_LEAD_SHARE ≤ 100 := by decide

theorem take_length_le_min (xs : List String) (k : Nat) :
    (xs.take k).length ≤ k := by
  simp [List.length_take]
  exact Nat.min_le_left _ _

theorem reserved_length
    (n leadShare : Nat) (core : List String) :
    (core.take (min core.length (coreFloor n leadShare))).length =
      min core.length (coreFloor n leadShare) := by
  simp [List.length_take]

theorem reserved_length_le_n
    (n leadShare : Nat) (core : List String) :
    (core.take (min core.length (coreFloor n leadShare))).length ≤ n := by
  rw [reserved_length]
  exact Nat.le_trans (Nat.min_le_right _ _) (Nat.sub_le n _)

theorem min_min_le_right (a b c : Nat) : min a (min b c) ≤ c :=
  Nat.le_trans (Nat.min_le_right _ _) (Nat.min_le_right _ _)

theorem min_min_le_left_right (a b c : Nat) : min a (min b c) ≤ b :=
  Nat.le_trans (Nat.min_le_right _ _) (Nat.min_le_left _ _)

theorem allocate_metered_length_le_cap
    (n leadShare meteredShare : Nat)
    (core free metered : List String) :
    (allocate n leadShare meteredShare core free metered).meteredLeads.length ≤
      meteredCap n meteredShare := by
  unfold allocate
  simp [List.length_take]
  exact min_min_le_left_right _ _ _

theorem inferred_take_bound
    (leadCapN remaining freeLen meteredLen meteredCapN : Nat) :
    min freeLen (min leadCapN remaining) +
        min meteredLen
          (min meteredCapN (min leadCapN remaining - min freeLen (min leadCapN remaining))) ≤
      leadCapN := by
  let leadBudget := min leadCapN remaining
  let freeTake := min freeLen leadBudget
  let slotsLeft := leadBudget - freeTake
  let metTake := min meteredLen (min meteredCapN slotsLeft)
  have hfree : freeTake ≤ leadBudget := Nat.min_le_right _ _
  have hmet : metTake ≤ slotsLeft := min_min_le_right _ _ _
  have hsum : freeTake + metTake ≤ leadBudget := by omega
  exact Nat.le_trans hsum (Nat.min_le_left _ _)

theorem total_take_bound
    (n leadCapN meteredCapN coreLen freeLen meteredLen floor : Nat) :
    let reservedLen := min coreLen floor
    let remaining := n - reservedLen
    let leadBudget := min leadCapN remaining
    let freeTake := min freeLen leadBudget
    let slotsLeft := leadBudget - freeTake
    let metTake := min meteredLen (min meteredCapN slotsLeft)
    let used := reservedLen + freeTake + metTake
    let extra := min (n - used) (coreLen - reservedLen)
    reservedLen + extra + freeTake + metTake ≤ n ∨ reservedLen > n := by
  intro reservedLen remaining leadBudget freeTake slotsLeft metTake used extra
  by_cases hres : reservedLen ≤ n
  · have hfree : freeTake ≤ leadBudget := Nat.min_le_right _ _
    have hmet : metTake ≤ slotsLeft := min_min_le_right _ _ _
    have hleads : freeTake + metTake ≤ leadBudget := by omega
    have hbudget : leadBudget ≤ remaining := Nat.min_le_right _ _
    have hused : used ≤ n := by
      have hsum : reservedLen + (freeTake + metTake) ≤ reservedLen + remaining :=
        Nat.add_le_add_left (Nat.le_trans hleads hbudget) _
      have hrem : reservedLen + remaining = n := Nat.add_sub_of_le hres
      omega
    have hextra : extra ≤ n - used := Nat.min_le_left _ _
    exact Or.inl (by omega)
  · exact Or.inr (Nat.lt_of_not_ge hres)

theorem allocate_inferred_length_le_leadCap
    (n leadShare meteredShare : Nat)
    (core free metered : List String) :
    (allocate n leadShare meteredShare core free metered).inferred.length ≤
      leadCap n leadShare := by
  unfold allocate Allocation.inferred
  simp [List.length_append, List.length_take]
  simpa [Nat.min_assoc, Nat.min_left_comm, Nat.min_comm] using
    inferred_take_bound (leadCap n leadShare)
      (n - min core.length (coreFloor n leadShare))
      free.length metered.length (meteredCap n meteredShare)

theorem allocate_total_le_n
    (n leadShare meteredShare : Nat)
    (core free metered : List String) :
    (allocate n leadShare meteredShare core free metered).total ≤ n := by
  unfold allocate Allocation.total Allocation.scheduled Allocation.inferred
  simp [List.length_append, List.length_take, List.length_drop]
  have hbound :=
    total_take_bound n (leadCap n leadShare) (meteredCap n meteredShare)
      core.length free.length metered.length (coreFloor n leadShare)
  have hres : min core.length (coreFloor n leadShare) ≤ n :=
    Nat.le_trans (Nat.min_le_right _ _) (Nat.sub_le n _)
  cases hbound with
  | inl hle =>
    -- lengths associate as `a + (b + (c + d))`
    omega
  | inr hgt =>
    exact (Nat.not_lt_of_ge hres hgt).elim

theorem allocate_core_ge_reserved
    (n leadShare meteredShare : Nat)
    (core free metered : List String) :
    min core.length (coreFloor n leadShare) ≤
      (allocate n leadShare meteredShare core free metered).core.length := by
  unfold allocate
  simp [List.length_append, List.length_take]

theorem allocate_core_ge_floor_when_enough
    (n leadShare meteredShare : Nat)
    (core free metered : List String)
    (henough : coreFloor n leadShare ≤ core.length) :
    coreFloor n leadShare ≤
      (allocate n leadShare meteredShare core free metered).core.length := by
  have hge := allocate_core_ge_reserved n leadShare meteredShare core free metered
  have hmin : min core.length (coreFloor n leadShare) = coreFloor n leadShare :=
    Nat.min_eq_right henough
  rw [hmin] at hge
  exact hge

theorem allocate_core_all_when_scarce
    (n leadShare meteredShare : Nat)
    (core free metered : List String)
    (hscarce : core.length ≤ coreFloor n leadShare) :
    core.length ≤
      (allocate n leadShare meteredShare core free metered).core.length := by
  have hge := allocate_core_ge_reserved n leadShare meteredShare core free metered
  have hmin : min core.length (coreFloor n leadShare) = core.length :=
    Nat.min_eq_left hscarce
  rw [hmin] at hge
  exact hge

theorem default_coreFloor_ge_seventy (n : Nat) :
    n * 70 / 100 ≤ coreFloor n DEFAULT_LEAD_SHARE := by
  unfold coreFloor leadCap pct DEFAULT_LEAD_SHARE
  have hsplit : n * 70 + n * 30 = n * 100 := by
    rw [← Nat.mul_add]
  have hdiv :
      n * 70 / 100 + n * 30 / 100 ≤ (n * 70 + n * 30) / 100 :=
    Nat.div_add_div_le_add_div
  have hcancel : (n * 70 + n * 30) / 100 = n := by
    rw [hsplit, Nat.mul_div_cancel n (by decide : 0 < 100)]
  have hle : n * 70 / 100 + n * 30 / 100 ≤ n := by
    rw [hcancel] at hdiv
    exact hdiv
  have hcap : n * 30 / 100 ≤ n := by
    have := leadCap_le_n_of_share n 30 (by decide)
    simpa [leadCap, pct] using this
  omega

theorem default_allocate_inferred_le_thirty
    (n : Nat) (core free metered : List String) :
    (allocateDefault n core free metered).inferred.length ≤ n * 30 / 100 :=
  allocate_inferred_length_le_leadCap n DEFAULT_LEAD_SHARE DEFAULT_METERED_SHARE
    core free metered

theorem default_allocate_metered_le_ten
    (n : Nat) (core free metered : List String) :
    (allocateDefault n core free metered).meteredLeads.length ≤ n * 10 / 100 :=
  allocate_metered_length_le_cap n DEFAULT_LEAD_SHARE DEFAULT_METERED_SHARE
    core free metered

theorem default_allocate_total_le_n
    (n : Nat) (core free metered : List String) :
    (allocateDefault n core free metered).total ≤ n :=
  allocate_total_le_n n DEFAULT_LEAD_SHARE DEFAULT_METERED_SHARE core free metered

theorem default_allocate_core_floor
    (n : Nat) (core free metered : List String)
    (henough : coreFloor n DEFAULT_LEAD_SHARE ≤ core.length) :
    coreFloor n DEFAULT_LEAD_SHARE ≤
      (allocateDefault n core free metered).core.length :=
  allocate_core_ge_floor_when_enough n DEFAULT_LEAD_SHARE DEFAULT_METERED_SHARE
    core free metered henough

theorem default_allocate_core_seventy_when_enough
    (n : Nat) (core free metered : List String)
    (henough : coreFloor n DEFAULT_LEAD_SHARE ≤ core.length) :
    n * 70 / 100 ≤ (allocateDefault n core free metered).core.length :=
  Nat.le_trans (default_coreFloor_ge_seventy n)
    (default_allocate_core_floor n core free metered henough)

end Engagement
