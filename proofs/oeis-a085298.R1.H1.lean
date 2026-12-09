import OMAReductions.R_oeis_a085298_R1

-- Step oeis-a085298.R1.H1: hypothesis H1 of reduction oeis-a085298.R1
-- Credit: @cyzlmh
-- H1 := ∀ p : ℕ, p.Prime → p ≤ 19 → ∃ x : ℕ, 1 ≤ x ∧ (rev10 (p ^ x)).Prime
-- Witnesses: x = 1 for p = 2,3,5,7,11,13,17 and x = 2 for p = 19 (19^2 = 361, rev10 361 = 163 prime).

set_option maxRecDepth 10000 in
theorem OMA.solution : OMA.R_oeis_a085298_R1.H1 := by
  intro p hp hp19
  have hp2 : 2 ≤ p := hp.two_le
  interval_cases p <;>
    first
    | exact ⟨1, by decide⟩
    | exact ⟨2, by decide⟩
    | exact absurd hp (by decide)
