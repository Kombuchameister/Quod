# Architecture

Quod is a Swift package without outside dependencies. It has three parts:

- `Sources/QuodCore`: everything except the windows
- `Sources/Quod`: the menu bar app, in SwiftUI and AppKit
- `Sources/quodcheck`: a command line tool that runs the same checks, for tests

## What happens in a check

1. **Capture.** `SelectionOverlay` returns the selected area, and `Capture` takes the picture. `PaperFinder` finds the document behind the window at the same time, without touching the app that shows it. `ZoteroLibrary` does this for Zotero.
2. **Preparation.** `MathBackend` makes sure that an engine can run before anything is sent. `Preparation` starts the engine while the model is still reading.
3. **Reading.** `Engine` finds the page and puts the question together from the selection, the paper's text and pictures of pages. `Models` sends it to Codex, Claude or Gemini. The answer follows a fixed JSON form: steps, definitions and assumptions, each with a quote.
4. **Looking up the quotes.** `Planner` searches the paper for every quote. What it does not find is marked as not in the paper, whatever the model says about it.
5. **Checking.** `Checker` in `Check.swift` turns the plan into a script, and Wolfram or SymPy runs it. If something was not found in the paper, the steps are also checked without it. A step that needs it becomes Conditional.
6. **Verdict.** `Checker` turns the engine's answer into a verdict and a finding. The model has no part in this. It is asked once more only if the engine could not read an expression.

Two rules decide what a result may rest on. `Routine` accepts harmless assumptions, such as a variable being real, and names them in the result. `Premise` keeps a step from being proved by an equation that only repeats its own claim.

Plots take the same way through `Plot.swift`. **Check Again** starts at step 5 and asks no model.

## The math engines

| | Wolfram | SymPy |
|---|---|---|
| Started by | `WolframRunner.swift` | `SymPyRunner.swift` |
| Worker process | `worker.wl` | `sympy_worker.py` |
| Checks | `check.wl` | `sympy_check.py`, with expressions translated by `wl_to_sympy.py` |
| Plots | `plot.wl` | `sympy_plot.py` |
| Sandbox | `sandbox.sb` | `sandbox_sympy.sb` |

These files are in `Sources/QuodCore/Resources`. The model always writes Wolfram Language, for both engines.

A worker stays ready between checks and stops after a few minutes without work. It runs under `sandbox-exec`: no network, no writing to the home folder except for what Wolfram's license needs, and no reading of folders such as Documents, Mail and the keychains.

The Python scripts must run on Python 3.9, the version in Apple's command line tools. A test reads them with it. In practice this means no backslash and no repeated quote mark inside the braces of an f-string.

## What is stored

Everything is in `~/Library/Application Support/Quod`: the history (`History`), remembered definitions for each paper (`Glossary`), links to attached PDFs (`PaperFinder`), and SymPy's Python environment. API keys are in the keychain, and settings in the app's preferences.

## Tests

- `swift test` runs everything and asks no model. Tests for an engine that is not installed are skipped. The free Wolfram Engine allows two kernels at a time, so do not run several Wolfram test groups at once.
- `Scripts/papers.py replay` checks recorded readings of real papers again, together with a false version of every step. The recordings are not in the repository.
- `Scripts/papers.py record` and `Scripts/evaluate.py` ask a model and use your plan or API key.

`Scripts/make_icon.swift` draws the app icon. `Scripts/demo/make.sh` makes the README's demo from recorded answers, with Quod's own panels on a drawn desktop.
