import AHVRPrimeCount

open Filter MeasureTheory
open scoped Topology CompactlySupported
open AHVR AHVR.PrimeReconstruction

example : ArithmeticHilbertVectorResolvent →
    ∀ {q : ℕ} [NeZero q] (χ : DirichletCharacter ℂ q), χ.IsPrimitive → CharacterDyadicZeroCount χ :=
  @AHVR.PrimeReconstruction.characterDyadicZeroCount_of_ahvr

example : ArithmeticHilbertVectorResolvent →
    ∀ {q : ℕ} [NeZero q] (χ : DirichletCharacter ℂ q), χ.IsPrimitive →
      TruncatedCharacterExplicitFormula χ → ∀ f : C_c(ℝ, ℝ),
        Tendsto (fun X : ℕ => Real.pi⁻¹ * ∫ t : ℝ, f t *
          (completionCorrection χ (responsePoint X t) - correctedPrimeSum χ X (responsePoint X t)).re)
          atTop (𝓝 (∑' t : ℝ, (analyticOrderNatAt (Character.completion χ) (criticalPoint t) : ℝ) * f t)) :=
  @AHVR.zeroCountingMeasure_from_primePowers_of_explicitFormula

#print axioms AHVR.PrimeReconstruction.digamma_re_ofReal_le_log
#print axioms AHVR.PrimeReconstruction.lFunction_order_eq_multiplicity
#print axioms AHVR.PrimeReconstruction.characterDyadicZeroCount_of_ahvr
#print axioms AHVR.zeroCountingMeasure_from_primePowers_of_explicitFormula
