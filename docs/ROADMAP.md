# Quod Improvement Roadmap & Handoff Spec

> This plan is finished and kept for reference. For how Quod works now see [ARCHITECTURE.md](ARCHITECTURE.md), and for open problems see [GAPS.md](GAPS.md).

Active implementation plan for the selected **Tier 1** improvements and all **Tier 2** features. Future strategic items (Tier 3) and deferred brainstorm items live in [FUTURE_PHASES.md](FUTURE_PHASES.md).

## Architecture Overview

- **`Sources/QuodCore/`** — Core Swift library (platform services, LLM clients, PDF/paper grounding, Wolfram runner, history, glossary):
  - `Engine.swift` — `Selection`, `Report`, `Stage`, `Engine.check`, `Engine.refine`, `Engine.recheck`
  - `Check.swift` — `Grounding`, `ContextItem`, `PlannedStep`, `Verdict`, `StepResult`, `Checker`
  - `Plot.swift` — `PlotKind`, `PlotPlan`, `PlotReport`, `PlotPlanner`, `Plotter`, `Engine.plot`, `Engine.refine`, `Engine.replot`
  - `Models.swift` — `Question`, `ModelProvider`, `Keys`, `ModelClient` (Codex, Claude API, Gemini API)
  - `ModelCatalog.swift` — Fetches available models and thinking levels per provider
  - `Paper.swift` — `ContextStatus`, `Paper` (PDF text, page rendering, quote/page lookup), `Pictures` (JPEG/PNG/OCR)
  - `PaperFinder.swift` — Silent background document lookup (`kAXDocumentAttribute`, web PDF URL conversion, `lsof` open PDF fallback, AX scraped text, attached PDFs)
  - `Planner.swift` — `Plan`, system prompt, JSON schema, quote grounding, claim separation
  - `Glossary.swift` — Per-paper persistent memory (`~/Library/Application Support/Quod/glossary.json`)
  - `History.swift` — Persisted check/plot history (`~/Library/Application Support/Quod/history/`)
  - `WolframRunner.swift` — Runs sandboxed Wolfram kernels via `/usr/bin/sandbox-exec` + `worker.wl`
  - `Capture.swift` — `WindowInfo` & ScreenCaptureKit screenshot capture
  - `Subprocess.swift` — Async subprocess runner with cancellation and timeout
  - `JSONValue.swift` — Lightweight JSON helper
- **`Sources/QuodCore/Resources/`** — Wolfram scripts & macOS sandbox profile:
  - `check.wl` — Symbolic/numeric verification, assumption consistency check, equation solving, counterexample detection
  - `plot.wl` — Plotting pipeline (line, parametric, surface, contour, density, vector, implicit) + PNG/PDF rendering
  - `worker.wl` — Sandboxed Wolfram worker (context isolation, blocked host symbols, time/memory limits)
  - `sandbox.sb` — `sandbox-exec` profile denying sensitive reads, writes outside `WORK_DIR` and what the front end needs, and non-localhost network
- **`Sources/Quod/`** — macOS menu bar app (SwiftUI + AppKit):
  - `QuodApp.swift` — Menu bar status item, global hotkeys, floating `ResultPanel` management
  - `CheckModel.swift` / `PlotModel.swift` — `@MainActor` state machines for check & plot flows
  - `ResultView.swift` / `PlotView.swift` — Floating result/plot UI
  - `ContextBanner.swift` — Degraded-context banner, `RefineBar`, PDF drag-and-drop helper
  - `HistoryModel.swift` / `HistoryView.swift` — Scan/plot history UI
  - `GlossaryModel.swift` / `GlossaryView.swift` — Paper Memory inspector UI
  - `SettingsView.swift` — Permissions, shortcuts, model/thinking/kernel settings
  - `SelectionOverlay.swift` — Screen drag-selection overlay
  - `MathViews.swift` / `PageMath.swift` — STIX Two Math TeX typesetter & SwiftUI views
  - `HotKey.swift` — Carbon global hotkey registration
- **`Sources/quodcheck/`** — Headless CLI for checking/plotting selections directly from PDFs or open windows.

## Build & Test Commands

```bash
# Non-kernel unit tests inside a sandboxed environment:
TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/quod-clang-cache SWIFTPM_MODULECACHE_OVERRIDE=/tmp/quod-swiftpm-cache swift test --disable-sandbox --skip KernelTests --skip testAComplexResponseIsDrawnAsItsTwoParts --skip testEveryKindOfPlotIsDrawn --skip testAMissingValueIsNamedAndTheScriptCannotReachTheMac --skip testPlotWindowDraws --skip testPlotLabelsRestoreSubscriptsAndCapSymbols

# Full test suite including live Wolfram KernelTests (requires unsandboxed sandbox-exec access):
swift test

# Build signed app bundle (outputs dist/Quod.app):
./build.sh
```

Installed Wolfram kernels detected on this machine: `/Applications/Mathematica.app` and `/Applications/Wolfram Engine.app`.

---

## Accepted Work Checklist

### Phase 1 — Tier 1 Core & Backend Wins
- [x] **T1.2: Fix Claude prompt-cache invalidation + cache rendered PDF page images**
  - `Sources/QuodCore/Models.swift`: Add `var supplemental: String = ""` to `Question`. Keep `question.document` as the immutable cached block in `claudeContent` (`cache_control: ephemeral`); emit `supplemental` in a separate non-cached block. Pass `supplemental` right before `question.ask` for Codex and Gemini.
  - `Sources/QuodCore/Engine.swift` & `Sources/QuodCore/Plot.swift`: Move dynamic glossary blocks, encoded plans, and results/notes out of `question.document` into `question.supplemental`.
  - `Sources/QuodCore/Paper.swift`: Cache rendered page JPEGs in `Paper` (LRU, max 24 entries, keyed by `"\(number)@\(Int(dpi.rounded()))"`, guarded by `lock`).
- [x] **T1.3: Diagnostic diffing on `COUNTEREXAMPLE` (sign flip / factor / offset)**
  - `Sources/QuodCore/Resources/check.wl`: Add `diagnose[]` helper inside `checkOne` (≤2s, scalar non-rough counterexamples). Check symbolic `FullSimplify[lhs/rhs, assum]`, symbolic `FullSimplify[lhs - rhs, assum]`, and fallback numeric ratio against common constants (`-1, 2, -2, 1/2, -1/2, 4, 1/4, Pi, -Pi, 1/Pi, 2 Pi, -2 Pi, 1/(2 Pi), I, -I`) confirmed at 2 additional valid points. Return `"relation"`, `"factor"`/`"factorTeX"`, `"offset"`/`"offsetTeX"`.
  - `Sources/QuodCore/Check.swift`: Format sign flips, constant factors, and constant offsets clearly in `Checker.judge` under `case "COUNTEREXAMPLE":`.
- [x] **T1.5: Expand automatic academic PDF URL resolution**
  - `Sources/QuodCore/PaperFinder.swift`: Add `public static func academicPDFURL(from url: URL) -> URL?` supporting `arxiv.org`/`www.arxiv.org`/`export.arxiv.org`, `ar5iv.labs.arxiv.org`/`ar5iv.org`, `alphaxiv.org`/`www.alphaxiv.org`, `huggingface.co`/`www.huggingface.co` (arXiv-ID papers), `openreview.net`/`www.openreview.net` (`/forum?id=`), `biorxiv.org`/`medrxiv.org` (`/content/...` -> `.full.pdf`), `aclanthology.org`/`www.aclanthology.org`, `proceedings.mlr.press` (`/<vol>/<id>.html` -> `/<vol>/<id>/<id>.pdf`), `proceedings.neurips.cc`/`papers.nips.cc`. Keep `arxivPDFURL(from:)` working for existing tests.

### Phase 2 — Tier 1 Menu Bar & Panel UX Polish
- [x] **T1.6: Interactive Model & Thinking switcher in Menu Bar + separate Check/Plot effort**
  - `Sources/QuodCore/Models.swift`: Add `plotEffortKey`, `defaultPlotEffort`, `plotEffort`, `plotLabel`, and `standardLevels(for:)`.
  - `Sources/Quod/PlotModel.swift`: Pass `effort: ModelProvider.current.plotEffort` into `Engine(...)`.
  - `Sources/Quod/SettingsView.swift`: Label check effort `"Check thinking"` and add `"Plot thinking"` picker; fit both in `fitLevel()`.
  - `Sources/Quod/QuodApp.swift`: Replace passive `"Reads with ..."` item with an interactive `"Model: ..."` submenu allowing quick switching of provider, Check Thinking level, and Plot Thinking level.
- [x] **T1.7: Panel UX polish & exports**
  - `Sources/Quod/MathViews.swift`: Add right-click `"Copy LaTeX"` context menu to `FormulaView`.
  - `Sources/Quod/SelectionOverlay.swift` & `Sources/Quod/QuodApp.swift`: Pass initial mode (`check`/`plot`), draw floating mode pill (`Check` / `Plot · Hold Space to move · Tab to switch · Esc to cancel`), toggle mode across screens on `Tab` (`keyCode == 48`), return `(rect, mode)`.
  - `Sources/QuodCore/Check.swift`: Add `Report.markdownSummary()`.
  - `Sources/QuodCore/Resources/plot.wl` & `Sources/QuodCore/Plot.swift`: Add `quodRenderPDF[result_]`, `Plotter.exportPDF(_:with:)`, and `Engine.exportPlotPDF(_:)`.
  - `Sources/Quod/ExportHelpers.swift`: Add `copyText`, `saveData`, and `openInMathematica`.
  - `Sources/Quod/ResultView.swift` & `Sources/Quod/PlotView.swift`: Add **Copy Markdown** & **Open in Mathematica** (Check); **Copy LaTeX**, **Save… (PNG / Vector PDF)**, & **Open in Mathematica** (Plot); allow PDF drag-and-drop anytime `canAttachPDF` is true with drop-target visual border.

### Phase 3 — Tier 2 Core Infrastructure
- [x] **T2.1: Persistent warm sandboxed Wolfram worker with idle auto-shutdown**
  - `Sources/QuodCore/Resources/worker.wl`: Keep one-shot mode intact; add `QUOD_WOLFRAM_DAEMON=1` line-delimited JSON loop (`QUOD_READY` / `QUOD_DONE <id>` / `QUIT`), using `InputString[""]` and `WriteString["stdout", ...]` (note: `ReadLine` doesn't exist in WL and `Print` quotes strings under `-noprompt -script`), fresh `QuodRun<N>\`` isolation per request, periodic `ClearSystemCache[]` if memory > 500 MB, read daemon flag before clearing env, define `daemonLoop` before locking `QuodHost\`*`.
  - `Sources/QuodCore/WolframRunner.swift`: Add `public actor WarmWolframPool` (default `idleTimeout: 300` seconds = 5 min idle shutdown), serialized request queue, automatic crash/cancel/timeout teardown & respawn, `shutdown()` exposed via `WolframRunner.shutdownWarmWorkers()`. Route `WolframRunner` through warm worker by default (`useWarmWorker: true`); keep `WolframRunner.test(_:)` one-shot.
  - `Sources/Quod/QuodApp.swift`: Call `WolframRunner.shutdownWarmWorkers()` in `applicationWillTerminate(_:)`.
- [x] **T2.7: Persist attached-PDF mappings across launches**
  - `Sources/QuodCore/PaperFinder.swift`: Add `public struct AttachedPDFStore` persisting `sourceKey -> (filePath, bookmarkData?, updatedAt)` in `~/Library/Application Support/Quod/attached-pdfs.json` (max 50 entries, auto-pruning missing files). Inject into `PaperFinder` and update `attach(_:for:fileURL:)` and `paper(in:)`.
  - `Sources/Quod/CheckModel.swift` & `Sources/Quod/PlotModel.swift`: Pass `fileURL: url` to `finder.attach(...)`.

### Phase 4 — Tier 2 User-Facing Features
- [x] **T2.2: Clickable `Page N` badge to preview rendered PDF page with quote highlight**
  - `Sources/QuodCore/Paper.swift`: Add `previewImage(ofPage:highlighting:dpi:) -> NSImage?` drawing translucent yellow highlights over matched quote bounds.
  - `Sources/Quod/PagePreviewPopover.swift`: Popover view showing page header, `"Open PDF"` button (for local files), scrollable rendered page image, and quoted text.
  - `Sources/Quod/CheckModel.swift` & `Sources/Quod/PlotModel.swift`: Expose cached `previewPaper` (uses `selection?.paper` or loads local `report?.paperKey`).
  - `Sources/Quod/ResultView.swift` & `Sources/Quod/PlotView.swift`: Wire `quote` & `paper` into `GroundingBadge`; clicking a `Page N` badge with image-capable `Paper` toggles the popover.
- [x] **T2.3: Check / Plot from Clipboard (image or LaTeX text)**
  - `Sources/QuodCore/Engine.swift` & `Sources/QuodCore/Plot.swift`: Make `Selection.image: CGImage?`, add `Selection.clipboardText: String?`, add clipboard convenience initializer. Skip OCR/PNG when `clipboardText` is provided. Handle optional image + clipboard text in `read` and both `refine` methods.
  - `Sources/Quod/CheckModel.swift` & `Sources/Quod/PlotModel.swift`: Add `checkClipboard()` and `plotClipboard()`, preferring clipboard image over text and still attempting silent paper detection on the frontmost other window.
  - `Sources/Quod/QuodApp.swift`: Add `"Check Clipboard"` and `"Plot Clipboard"` menu bar items.
- [x] **T2.4: Smarter plot sliders, Reset & Quick-Zoom range controls**
  - `Sources/Quod/PlotControls.swift`: `PlotMathValue.parse(_:)` (decimals, scientific notation `1e-3`/`10^-3`/`2*^ -4`, fractions `1/2`, `Pi` multiples), `format(_:)`, and `zoomRange(from:to:factor:positiveOnly:)`.
  - `Sources/Quod/PlotModel.swift`: Track `originalPlan`, expose `canResetValues`, add `resetValues()`.
  - `Sources/Quod/PlotView.swift`: Use `PlotMathValue.parse` for sliders, add per-parameter `Log` slider toggle for positive values, add `-` (`×2`) / `+` (`×0.5`) range zoom buttons per variable, and add **Reset** button in `Values` header.
- [x] **T2.5: Pin / Multi-Window Results for side-by-side comparison**
  - `Sources/Quod/CheckModel.swift` & `Sources/Quod/PlotModel.swift`: Add `makePinnedCopy()`.
  - `Sources/Quod/ResultView.swift` & `Sources/Quod/PlotView.swift`: Add optional `onPin` footer button.
  - `Sources/Quod/QuodApp.swift`: Track `pinnedPanels`, open offset standalone `ResultPanel`, clean up on `willCloseNotification`.
- [x] **T2.6: Quick-action suggestion chips above `RefineBar`**
  - `Sources/Quod/ContextBanner.swift`: Add `RefineSuggestion` and `suggestions` horizontal chip strip in `RefineBar`.
  - `Sources/Quod/ResultView.swift` & `Sources/Quod/PlotView.swift`: Supply contextual suggestions for Check and Plot reports.

### Phase 5 — Verification & Final Sync
- [x] Add unit & kernel tests covering all new behaviors (`Tests/QuodCoreTests/RoadmapFeaturesTests.swift`).
- [x] Run non-kernel test suite (41/41 passed, 0 failures).
- [x] Run full `swift test` including live Wolfram `KernelTests` & `RoadmapKernelTests` (62/62 passed, 0 failures in 43.3s).
- [x] Update this checklist with `[x]` and test summary.
- [x] Update `README.md` with new features and docs links.
- [x] Run `./build.sh` and confirm `codesign --verify --strict dist/Quod.app`.

---

## Explicitly Out of Scope for This Wave
See [FUTURE_PHASES.md](FUTURE_PHASES.md):
- Tier 3 items 1–4 (matrix/non-commuting checks, native interactive 2D plots, full-paper batch audit, optional SymPy fallback).
- Deferred Tier 1 #1 (one-click Assume Condition & inline `+ Add` context) and Tier 1 #4 (cross-mode Plot This / Check This).
