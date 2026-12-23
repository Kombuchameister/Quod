# Quod Future Phases

Strategic improvements saved for later phases. **When asked for possible improvements again, remind the user of these items.**

---

## Tier 3: Higher Effort, Strategic Features

### 1. Randomized matrix / linear-algebra & non-commuting operator checks in `check.wl`
- **Problem:** `Planner.swift` currently flags non-commuting operators as uncheckable unless explicit matrices are provided.
- **Idea:** Extend `check.wl` to test matrix and operator identities numerically over random $2\times 2$, $3\times 3$, and $4\times 4$ matrices drawn from the appropriate class (general, Hermitian, unitary, or PSD, guided by domain assumptions) as well as basic canonical commutator/anticommutator rules.
- **Impact:** Unlocks checking across quantum mechanics, control theory, and machine-learning papers.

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
