import Engagement.Model

namespace Engagement

/-! ### Clamp and re-engagement -/

theorem clampWeight_le_max (w : Nat) : clampWeight w ≤ W_MAX :=
  Nat.min_le_right w W_MAX

theorem clampWeight_le_self (w : Nat) : clampWeight w ≤ w :=
  Nat.min_le_left w W_MAX

theorem clampWeight_of_le (w : Nat) (h : w ≤ W_MAX) : clampWeight w = w :=
  Nat.min_eq_left h

theorem reengage_le_max (w boost : Nat) : reengage w boost ≤ W_MAX :=
  clampWeight_le_max _

theorem reengage_ge_clamped (w boost : Nat) :
    clampWeight w ≤ reengage w boost := by
  unfold reengage clampWeight
  let a := min w W_MAX
  have ha : a ≤ W_MAX := Nat.min_le_right _ _
  by_cases h : a + boost ≤ W_MAX
  · have : min (a + boost) W_MAX = a + boost := Nat.min_eq_left h
    omega
  · have hgt : W_MAX < a + boost := Nat.lt_of_not_ge h
    have : min (a + boost) W_MAX = W_MAX := Nat.min_eq_right (Nat.le_of_lt hgt)
    omega

theorem reengage_increases
    (w boost : Nat) (hboost : 0 < boost) (hroom : clampWeight w < W_MAX) :
    clampWeight w < reengage w boost := by
  unfold reengage clampWeight
  let a := min w W_MAX
  have ha : a < W_MAX := hroom
  by_cases h : a + boost ≤ W_MAX
  · have : min (a + boost) W_MAX = a + boost := Nat.min_eq_left h
    omega
  · have hgt : W_MAX < a + boost := Nat.lt_of_not_ge h
    have : min (a + boost) W_MAX = W_MAX := Nat.min_eq_right (Nat.le_of_lt hgt)
    omega

theorem reengage_stays_in_bounds (w boost : Nat) :
    reengage w boost ≤ W_MAX :=
  reengage_le_max w boost

/-! ### Decay helpers -/

theorem halfLife_pos_ne_zero {halfLife : Nat} (hh : 0 < halfLife) : halfLife ≠ 0 :=
  Nat.pos_iff_ne_zero.mp hh

theorem two_mul_halfLife_pos {halfLife : Nat} (hh : 0 < halfLife) :
    0 < 2 * halfLife :=
  Nat.mul_pos (by decide : 0 < 2) hh

theorem decayWeight_of_halfLife_zero (w elapsed : Nat) :
    decayWeight w elapsed 0 = 0 := by
  simp [decayWeight]

theorem decayWeight_unfold
    (w elapsed halfLife : Nat) (hh : halfLife ≠ 0) :
    decayWeight w elapsed halfLife =
      ((w / 2 ^ (elapsed / halfLife)) * (2 * halfLife - elapsed % halfLife)) /
        (2 * halfLife) := by
  simp [decayWeight, hh]

theorem pow2_pos (k : Nat) : 0 < 2 ^ k :=
  Nat.pow_pos (by decide : 0 < 2)

theorem decay_base_le (w elapsed halfLife : Nat) :
    w / 2 ^ (elapsed / halfLife) ≤ w :=
  Nat.div_le_self _ _

theorem decayWeight_le_base
    (w elapsed halfLife : Nat) (hh : 0 < halfLife) :
    decayWeight w elapsed halfLife ≤ w / 2 ^ (elapsed / halfLife) := by
  have hne : halfLife ≠ 0 := halfLife_pos_ne_zero hh
  rw [decayWeight_unfold w elapsed halfLife hne]
  let base := w / 2 ^ (elapsed / halfLife)
  let r := elapsed % halfLife
  have hden : 0 < 2 * halfLife := two_mul_halfLife_pos hh
  have hfac : 2 * halfLife - r ≤ 2 * halfLife := Nat.sub_le _ _
  have hmul : base * (2 * halfLife - r) ≤ base * (2 * halfLife) :=
    Nat.mul_le_mul_left base hfac
  have hdiv :
      (base * (2 * halfLife - r)) / (2 * halfLife) ≤
        (base * (2 * halfLife)) / (2 * halfLife) :=
    Nat.div_le_div_right hmul
  have hcancel : (base * (2 * halfLife)) / (2 * halfLife) = base :=
    Nat.mul_div_cancel base hden
  rw [hcancel] at hdiv
  exact hdiv

theorem decayWeight_le_weight
    (w elapsed halfLife : Nat) (hh : 0 < halfLife) :
    decayWeight w elapsed halfLife ≤ w :=
  Nat.le_trans (decayWeight_le_base w elapsed halfLife hh) (decay_base_le w elapsed halfLife)

theorem decayWeight_le_max
    (w elapsed halfLife : Nat) (hh : 0 < halfLife) (hw : w ≤ W_MAX) :
    decayWeight w elapsed halfLife ≤ W_MAX :=
  Nat.le_trans (decayWeight_le_weight w elapsed halfLife hh) hw

theorem decayWeight_zero_elapsed
    (w halfLife : Nat) (hh : 0 < halfLife) :
    decayWeight w 0 halfLife = w := by
  have hne : halfLife ≠ 0 := halfLife_pos_ne_zero hh
  rw [decayWeight_unfold w 0 halfLife hne]
  have hden : 0 < 2 * halfLife := two_mul_halfLife_pos hh
  simp [Nat.pow_zero, Nat.div_one, Nat.zero_mod, Nat.mul_div_cancel _ hden]

theorem decayWeight_zero_weight (elapsed halfLife : Nat) :
    decayWeight 0 elapsed halfLife = 0 := by
  by_cases hh : halfLife = 0
  · simp [decayWeight, hh]
  · rw [decayWeight_unfold 0 elapsed halfLife hh]
    simp

/-! ### Strict decrease after positive elapsed time -/

theorem one_lt_pow2_of_pos {k : Nat} (hk : 0 < k) : 1 < 2 ^ k := by
  have : 2 ^ 1 ≤ 2 ^ k := Nat.pow_le_pow_right (by decide : 0 < 2) hk
  omega

theorem decayWeight_lt_of_pos_elapsed
    (w elapsed halfLife : Nat)
    (hw : 0 < w) (he : 0 < elapsed) (hh : 0 < halfLife) :
    decayWeight w elapsed halfLife < w := by
  have hne : halfLife ≠ 0 := halfLife_pos_ne_zero hh
  by_cases hlt : elapsed < halfLife
  · have hk : elapsed / halfLife = 0 := Nat.div_eq_of_lt hlt
    have hr : elapsed % halfLife = elapsed := Nat.mod_eq_of_lt hlt
    rw [decayWeight_unfold w elapsed halfLife hne, hk, hr, Nat.pow_zero, Nat.div_one]
    have hden : 0 < 2 * halfLife := two_mul_halfLife_pos hh
    have hrle : elapsed ≤ 2 * halfLife :=
      Nat.le_trans (Nat.le_of_lt hlt) (Nat.le_mul_of_pos_left halfLife (by decide : 0 < 2))
    have hsub : w * (2 * halfLife - elapsed) = w * (2 * halfLife) - w * elapsed :=
      Nat.mul_sub_left_distrib w (2 * halfLife) elapsed
    have hwr : 0 < w * elapsed := Nat.mul_pos hw he
    have hltprod : w * (2 * halfLife - elapsed) < w * (2 * halfLife) := by
      rw [hsub]
      exact Nat.sub_lt (Nat.mul_pos hw hden) hwr
    exact (Nat.div_lt_iff_lt_mul hden).mpr hltprod
  · have hge : halfLife ≤ elapsed := Nat.le_of_not_gt hlt
    have hk : 0 < elapsed / halfLife := Nat.div_pos hge hh
    have hbase : w / 2 ^ (elapsed / halfLife) < w :=
      Nat.div_lt_self hw (one_lt_pow2_of_pos hk)
    exact Nat.lt_of_le_of_lt (decayWeight_le_base w elapsed halfLife hh) hbase

/-! ### Exact half-life and monotonicity -/

theorem decayWeight_exact_halfLife
    (w halfLife : Nat) (hh : 0 < halfLife) :
    decayWeight w halfLife halfLife = w / 2 := by
  have hne : halfLife ≠ 0 := halfLife_pos_ne_zero hh
  have hdiv : halfLife / halfLife = 1 := Nat.div_self hh
  have hmod : halfLife % halfLife = 0 := Nat.mod_self halfLife
  rw [decayWeight_unfold w halfLife halfLife hne, hdiv, hmod, Nat.pow_one]
  have hden : 0 < 2 * halfLife := two_mul_halfLife_pos hh
  simp [Nat.mul_div_cancel _ hden]

theorem mul_div_mul_right_eq (a halfLife : Nat) (hh : 0 < halfLife) :
    (a * halfLife) / (2 * halfLife) = a / 2 := by
  have hmul : 2 * halfLife = halfLife * 2 := Nat.mul_comm 2 halfLife
  rw [hmul, ← Nat.div_div_eq_div_mul, Nat.mul_div_cancel a hh]

theorem half_le_interp_end
    (base halfLife : Nat) (hh : 0 < halfLife) :
    base / 2 ≤ (base * (halfLife + 1)) / (2 * halfLife) := by
  have hhalf : base / 2 = (base * halfLife) / (2 * halfLife) :=
    (mul_div_mul_right_eq base halfLife hh).symm
  rw [hhalf]
  exact Nat.div_le_div_right (Nat.mul_le_mul_left base (Nat.le_succ halfLife))

theorem decayWeight_succ_le
    (w elapsed halfLife : Nat) (hh : 0 < halfLife) :
    decayWeight w (elapsed + 1) halfLife ≤ decayWeight w elapsed halfLife := by
  have hne : halfLife ≠ 0 := halfLife_pos_ne_zero hh
  let k := elapsed / halfLife
  let r := elapsed % halfLife
  have hr : r < halfLife := Nat.mod_lt elapsed hh
  have hsplit : elapsed = halfLife * k + r := (Nat.div_add_mod elapsed halfLife).symm
  by_cases hnext : r + 1 < halfLife
  · have hsum : elapsed + 1 = (r + 1) + halfLife * k := by omega
    have hdiv : (elapsed + 1) / halfLife = k := by
      rw [hsum, Nat.add_mul_div_left (r + 1) k hh, Nat.div_eq_of_lt hnext, Nat.zero_add]
    have hmod : (elapsed + 1) % halfLife = r + 1 := by
      rw [hsum, Nat.add_mul_mod_self_left, Nat.mod_eq_of_lt hnext]
    rw [decayWeight_unfold w (elapsed + 1) halfLife hne,
      decayWeight_unfold w elapsed halfLife hne, hdiv, hmod]
    exact Nat.div_le_div_right
      (Nat.mul_le_mul_left _ (Nat.sub_le_sub_left (Nat.le_succ r) _))
  · have hrlast : r + 1 = halfLife := by omega
    have hsucc : elapsed + 1 = halfLife * (k + 1) := by
      have : elapsed + 1 = halfLife * k + (r + 1) := by omega
      rw [this, hrlast, Nat.mul_succ]
    have hdiv : (elapsed + 1) / halfLife = k + 1 := by
      rw [hsucc, Nat.mul_comm, Nat.mul_div_cancel _ hh]
    have hmod : (elapsed + 1) % halfLife = 0 := by
      rw [hsucc, Nat.mul_comm, Nat.mul_mod_left]
    have hr' : elapsed % halfLife = halfLife - 1 := by
      change r = halfLife - 1
      omega
    have hk' : elapsed / halfLife = k := rfl
    rw [decayWeight_unfold w (elapsed + 1) halfLife hne,
      decayWeight_unfold w elapsed halfLife hne, hdiv, hmod, hr', hk']
    have hden : 0 < 2 * halfLife := two_mul_halfLife_pos hh
    have hbase : w / 2 ^ (k + 1) = (w / 2 ^ k) / 2 := by
      rw [Nat.pow_succ, ← Nat.div_div_eq_div_mul]
    have hfac : 2 * halfLife - (halfLife - 1) = halfLife + 1 := by omega
    simp [hbase, hfac, Nat.mul_div_cancel _ hden]
    exact half_le_interp_end (w / 2 ^ k) halfLife hh

theorem decayWeight_mono
    (w halfLife : Nat) (hh : 0 < halfLife) {e1 e2 : Nat} (hle : e1 ≤ e2) :
    decayWeight w e2 halfLife ≤ decayWeight w e1 halfLife := by
  obtain ⟨d, hd⟩ := Nat.exists_eq_add_of_le hle
  subst hd
  have hmono : ∀ n, decayWeight w (e1 + n) halfLife ≤ decayWeight w e1 halfLife := by
    intro n
    induction n with
    | zero => simp
    | succ n ih =>
      have hstep := decayWeight_succ_le w (e1 + n) halfLife hh
      have hsucc : e1 + (n + 1) = e1 + n + 1 := by omega
      rw [hsucc]
      exact Nat.le_trans hstep ih
  exact hmono d

/-! ### Half-life step strictly decreases a positive decayed weight -/

theorem decayWeight_halfLife_step_le_half
    (w elapsed halfLife : Nat) (hh : 0 < halfLife) :
    decayWeight w (elapsed + halfLife) halfLife ≤
      decayWeight w elapsed halfLife / 2 := by
  have hne : halfLife ≠ 0 := halfLife_pos_ne_zero hh
  let k := elapsed / halfLife
  let r := elapsed % halfLife
  have hdiv : (elapsed + halfLife) / halfLife = k + 1 :=
    Nat.add_div_right elapsed hh
  have hmod : (elapsed + halfLife) % halfLife = r := by
    have : elapsed + halfLife = elapsed + halfLife * 1 := by simp
    rw [this, Nat.add_mul_mod_self_left]
  have hk : elapsed / halfLife = k := rfl
  have hr' : elapsed % halfLife = r := rfl
  rw [decayWeight_unfold w (elapsed + halfLife) halfLife hne,
    decayWeight_unfold w elapsed halfLife hne, hdiv, hmod, hk, hr']
  let base := w / 2 ^ k
  let f := 2 * halfLife - r
  have hbase : w / 2 ^ (k + 1) = base / 2 := by
    rw [Nat.pow_succ, ← Nat.div_div_eq_div_mul]
  rw [hbase]
  have hmul : (base / 2) * f * 2 ≤ base * f := by
    have h2 : base / 2 * 2 ≤ base := Nat.div_mul_le_self base 2
    calc
      (base / 2) * f * 2 = (base / 2 * 2) * f := by
        rw [Nat.mul_assoc, Nat.mul_comm f 2, ← Nat.mul_assoc]
      _ ≤ base * f := Nat.mul_le_mul_right f h2
  have hleft :
      ((base / 2) * f) / (2 * halfLife) =
        (((base / 2) * f) * 2) / (2 * halfLife * 2) :=
    (Nat.mul_div_mul_right ((base / 2) * f) (2 * halfLife) (by decide : 0 < 2)).symm
  have hright :
      ((base * f) / (2 * halfLife)) / 2 = (base * f) / (2 * halfLife * 2) :=
    Nat.div_div_eq_div_mul _ _ _
  -- Goal is now about `((base / 2) * f) / (2h)` vs `((base * f) / (2h)) / 2`.
  change ((base / 2) * f) / (2 * halfLife) ≤ ((base * f) / (2 * halfLife)) / 2
  rw [hleft, hright]
  exact Nat.div_le_div_right hmul

theorem decayWeight_halfLife_step_lt
    (w elapsed halfLife : Nat) (hh : 0 < halfLife)
    (hpos : 0 < decayWeight w elapsed halfLife) :
    decayWeight w (elapsed + halfLife) halfLife < decayWeight w elapsed halfLife := by
  have hle := decayWeight_halfLife_step_le_half w elapsed halfLife hh
  have hhalf : decayWeight w elapsed halfLife / 2 < decayWeight w elapsed halfLife :=
    Nat.div_lt_self hpos (by decide : 1 < 2)
  exact Nat.lt_of_le_of_lt hle hhalf

/-! ### Eventual pruning -/

theorem decayWeight_after_full_halfLives
    (w k halfLife : Nat) (hh : 0 < halfLife) :
    decayWeight w (k * halfLife) halfLife = w / 2 ^ k := by
  have hne : halfLife ≠ 0 := halfLife_pos_ne_zero hh
  have hdiv : (k * halfLife) / halfLife = k := Nat.mul_div_cancel k hh
  have hmod : (k * halfLife) % halfLife = 0 := Nat.mul_mod_left k halfLife
  rw [decayWeight_unfold w (k * halfLife) halfLife hne, hdiv, hmod]
  have hden : 0 < 2 * halfLife := two_mul_halfLife_pos hh
  simp [Nat.mul_div_cancel _ hden]

theorem exists_elapsed_below_threshold
    (w threshold halfLife : Nat) (hh : 0 < halfLife) (ht : 0 < threshold) :
    ∃ elapsed, decayWeight w elapsed halfLife < threshold := by
  refine ⟨w * halfLife, ?_⟩
  have hpow : w < 2 ^ w := Nat.lt_pow_self (by decide : 1 < 2)
  have hzero : w / 2 ^ w = 0 := Nat.div_eq_of_lt hpow
  have hdec := decayWeight_after_full_halfLives w w halfLife hh
  simpa [hdec, hzero] using ht

theorem eventually_pruned_default (w : Nat) :
    ∃ elapsed, decayWeight w elapsed DEFAULT_HALF_LIFE_NS < DEFAULT_PRUNE_THRESHOLD :=
  exists_elapsed_below_threshold w DEFAULT_PRUNE_THRESHOLD DEFAULT_HALF_LIFE_NS
    (by decide) (by decide)

end Engagement
