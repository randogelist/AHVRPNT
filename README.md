# AHVR Prime-Power Reconstruction — Windows local build

Extract the archive in Downloads and start the build from Windows CMD.

```cmd
cd /d "%USERPROFILE%\Downloads" && tar.exe -xf "AHVR-PNT-4330-v12.zip" && call "AHVR-PNT-4330-v12\Run.cmd"
```

The runner uses your installed Lean 4.33.0 and the existing project at `C:\G4330\ahvr-pnt-4330-v1\project`. It reuses the project and mathlib caches and shows compiled and replayed modules. If the 20 pinned upstream sources have already been staged by v11, it reuses them. Otherwise it fetches and verifies them automatically.

The default run builds and audits the moments and component targets, then builds `+AHVRPNT` and runs `audit/Closure.lean`. The audit checks the signature and transitive axioms of `AHVR.zeroCountingMeasure_from_primePowers`, whose analytic hypothesis is `ArithmeticHilbertVectorResolvent`. Its allowed axioms are `propext`, `Classical.choice` and `Quot.sound`.

A successful full run prints `LOCAL_AHVR_PNT_RECONSTRUCTION_BUILD_AND_AXIOMS_PASS` and the path to its new `receipt.json`. On failure the run directory contains the full build logs and `06-source-errors.log`.
