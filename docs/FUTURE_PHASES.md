# Quod Future Phases

Strategic improvements saved for later phases. **When asked for possible improvements again, remind the user of these items.**

---

## Tier 3: Higher Effort, Strategic Features

### 1. ~~Randomized matrix / linear-algebra & non-commuting operator checks in `check.wl`~~ (Completed)
- Implemented a hybrid 3-layer verification pipeline across both Wolfram (`check.wl`, compatible with Mathematica 13.2+ and Wolfram Engine 15+) and SymPy/NumPy (`wl_to_sympy.py` + `sympy_check.py` with pure-NumPy Padé(13) `_np_expm`):
  - **Engine A (Non-commuting operator algebra):** Free-algebra expansion for `**` / `Commutator` / `Anticommutator`, oriented PBW normal-ordering rewrite rules (`ConjugateTranspose[x] < x`) covering bosonic CCR, QM `[x,p]`, fermionic CAR, and Pauli/Lie algebras, free-algebra $2\times 2$ integer counterexamples + commutativity condition detection + constant-ratio diagnosis, and truncated $18\times 18$ Fock-space numerical checks for `MatrixExp` operator identities.
  - **Engine B (Matrix / linear algebra):** Assumption partitioning with `*MatrixQ` interception inside `Hold`, symbolic canonicalization (`Transpose`/`ConjugateTranspose` linearity/involution/reversal, `Tr` linearity & cyclic canonicalization, `TensorReduce`), dimension unification (`SHAPES` on conflict), seeded class-aware randomized testing across $2\times 2$–$4\times 4$ and distinct rectangular sizes (general, invertible, diagonal, symmetric, antisymmetric, Hermitian, antihermitian, unitary, orthogonal incl. $\det = -1$, PD, PSD incl. rank-deficient, normal, projector, involution, and commuting cliques), column-vector & $1\times 1$ squeezing, `*MatrixQ`/inequality claims, $2\times 2$ integer counterexamples, ratio diagnosis, and missing-assumption probing (real / commuting / Hermitian / unitary).
  - Updated `Planner.swift`, `Check.swift`, and added full coverage in `Tests/QuodCoreTests/MatrixOperatorTests.swift`.

### 2. ~~Interactive native 2D plot view~~ (Completed)
- Implemented for 1D `line` and 2D `parametric` plots using Swift Charts (macOS 14+). Both Wolfram (`plot.wl`) and SymPy (`sympy_plot.py`) emit sampled `seriesData` JSON alongside the raster PNG with adaptive steep-region refinement and pole/discontinuity splitting. `InteractivePlotView` provides live crosshair coordinate readout, click-drag zoom-to-region with zoom history, double-click reset, kernel-backed `Resample` for zoomed line ranges, instant curve show/hide (and Option-click isolate) toggles with automatic Y-axis rescaling, and an **Interactive / Static** view switcher. 3D parametric, surface, contour, density, vector, and implicit plots continue using static raster images unchanged.

### 3. Full-page / whole-paper batch audit mode
- **Problem:** Quod currently inspects one dragged or pasted selection at a time.
- **Idea:** Build on `quodcheck` and `GlossaryStore` to scan an entire PDF page by page: progressively accumulate Paper Memory from page 1 to $N$, verify numbered equations and derivations, and present a structured audit summary table with clickable links back to each equation/page.
- **Impact:** Ideal for refereeing papers or checking your own preprint before arXiv submission.

### 4. ~~Optional zero-license SymPy backend fallback~~ (Completed)
- Implemented as a full selectable math engine (**Automatic / Wolfram / SymPy (Python)**) with one-click managed venv setup (`~/Library/Application Support/Quod/sympy-venv`), custom Python path support, AST-based Wolfram Language → SymPy translator (`wl_to_sympy.py`), sandboxed warm Python worker (`WarmSymPyPool` + `sandbox_sympy.sb`), Matplotlib plotting for all 7 plot kinds + vector PDF export, standalone `.py` script export, and full test coverage in `SymPyTests.swift`.

---

## Deferred from Earlier Brainstorm (Not Selected in Current Wave)

These two Tier 1 ideas were skipped for the current implementation wave and can be revisited later:

- **One-click "Assume Condition & Recheck" + inline `+ Add` in *Taken as Given*** (former T1.1): Surface raw `conditionWL` from `check.wl` on `StepResult` with a one-click button on `Conditional` verdicts, plus an inline `+ Add` context row and quick-add next to `MissingContext` symbols.
- **Cross-mode pivot: "Plot This" from Check & "Check This" from Plot** (former T1.4): Add buttons to send the existing `Selection` directly between `CheckModel` and `PlotModel` without re-dragging, and offer `"Plot Both Sides"` directly in Wolfram on `Doesn't Hold` steps.
