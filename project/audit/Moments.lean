import AHVRPrimeMoments

open Filter MeasureTheory
open scoped Topology CompactlySupported
open AHVR AHVR.PrimeReconstruction

/-- Check the primitive-character quantifiers, the arithmetic Taylor terms,
the exact limiting width, and the analytic multiplicities of the zeros. -/
example : ArithmeticHilbertVectorResolvent →
    ∀ {q : ℕ} [NeZero q] (χ : DirichletCharacter ℂ q), χ.IsPrimitive →
      ∀ f : C_c(ℝ, ℝ),
        Tendsto (fun X : ℕ => Real.pi⁻¹ * ∫ t : ℝ, f t *
          (∑' k : ℕ, primeMomentTerm χ (Real.sqrt (Real.log (X : ℝ)))⁻¹ t k).re)
          atTop (𝓝 (∑' t : ℝ,
            (analyticOrderNatAt (Character.completion χ) (criticalPoint t) : ℝ) * f t)) :=
  @AHVR.zeroCountingMeasure_from_primePowerMoments

#print axioms AHVR.zeroCountingMeasure_from_primePowerMoments
