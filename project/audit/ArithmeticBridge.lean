import AHVRPrimeExplicitFormula

open Filter MeasureTheory
open scoped Topology CompactlySupported
open AHVR AHVR.PrimeReconstruction

/- The reconstruction in this audit uses both arithmetic inputs explicitly.
   Expanding the statistics fixes the numerical cutoff and zero multiplicity. -/
example : ArithmeticHilbertVectorResolvent →
    ∀ {q : ℕ} [NeZero q] (χ : DirichletCharacter ℂ q), χ.IsPrimitive →
      TruncatedCharacterExplicitFormula χ → CharacterDyadicZeroCount χ →
      ∀ f : C_c(ℝ, ℝ),
        Tendsto (fun X : ℕ => Real.pi⁻¹ * ∫ t : ℝ, f t *
          (completionCorrection χ (responsePoint X t) - correctedPrimeSum χ X (responsePoint X t)).re)
          atTop (𝓝 (∑' t : ℝ, (analyticOrderNatAt (Character.completion χ) (criticalPoint t) : ℝ) * f t)) :=
  @AHVR.zeroCountingMeasure_from_primePowers_of_explicitFormula_and_zeroCounts

#print axioms AHVR.PrimeReconstruction.logWeightedPrimeSum_succ_sub
#print axioms AHVR.PrimeReconstruction.dyadic_zero_reciprocal_bound
#print axioms AHVR.PrimeReconstruction.rawCharacterEstimate_of_truncatedExplicitFormula
#print axioms AHVR.zeroCountingMeasure_from_primePowers_of_explicitFormula_and_zeroCounts
