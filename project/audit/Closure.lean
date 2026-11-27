import AHVRPNT

open Filter MeasureTheory
open scoped Topology CompactlySupported
open AHVR AHVR.PrimeReconstruction

/-- Check both the hypothesis list and the two explicit statistics at the
published cutoff, independently of the capstone's abbreviations. -/
example : ArithmeticHilbertVectorResolvent →
    ∀ {q : ℕ} [NeZero q] (χ : DirichletCharacter ℂ q), χ.IsPrimitive →
      ∀ f : C_c(ℝ, ℝ),
        Tendsto (fun X : ℕ => Real.pi⁻¹ * ∫ t : ℝ, f t *
          (completionCorrection χ (responsePoint X t) - correctedPrimeSum χ X (responsePoint X t)).re)
          atTop (𝓝 (∑' t : ℝ, (analyticOrderNatAt (Character.completion χ) (criticalPoint t) : ℝ) * f t)) :=
  @AHVR.zeroCountingMeasure_from_primePowers

#print axioms AHVR.zeroCountingMeasure_from_primePowers
