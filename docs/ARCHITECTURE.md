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
| Checks | `check.wl` | `sympy_check.py`, with concrete examples from `sympy_examples.py` and expressions translated by `wl_to_sympy.py` |
| Plots | `plot.wl` | `sympy_plot.py` |
| Sandbox | `sandbox.sb` | `sandbox_sympy.sb` |

These files are in `Sources/QuodCore/Resources`. The model always writes Wolfram Language, for both engines.

A worker stays ready between checks and stops after a few minutes without work. If it says nothing until its time limit is over, it is ended and the next check gets a new one. It runs under `sandbox-exec`.

Now and then the kernel of Wolfram 15.0 locks up while it starts or uses its front end to draw. It then waits for a lock of its own, so its time limit does not end it. Quod takes it for locked up when both programs have used almost no processor time for ten seconds, replaces it and runs the job once more (`Subprocess.Stall`).

### What the sandboxes allow

| | Wolfram | SymPy |
|---|---|---|
| Network | Only this Mac (localhost) | None |
| Writing | Its own temporary folder, `/tmp/MathLink`, and the folder `Paclets/Temporary` of Wolfram in `~/Library` | Its own temporary folder, and places outside the home folder that you can write to, such as `/tmp` |
| Reading | Everything you can read, except the private folders | The same |

The private folders are Documents, Desktop, Downloads, Pictures, Mail, Messages, Safari, the keychains, iCloud Drive, the data of sandboxed apps, and a few that hold keys or sign-ins, such as `~/.ssh`. They are listed in the two profiles.

Wolfram's kernel draws pictures through a second program, its front end, and talks to it through localhost and `/tmp/MathLink`. The profile can not tell the front end from other programs, so the kernel could also reach a server that you run on this Mac. While a picture is drawn, the kernel also listens for its front end on all of this Mac's addresses, not only on localhost ([D12](GAPS.md#distribution)). Checking the license takes neither writing nor a network.

Before Wolfram code runs, `worker.wl` also refuses it by name if it uses functions that reach files, programs, connections or other kernels, or that run code held in text. That list is a second barrier and may miss something. The sandbox is what limits the damage.

For SymPy, the formula is read by Quod's own parser and never run as code. SymPy itself evaluates text that its functions are given, so text that is no plain name is refused. The short script that Quod shows for each step is run once in the sandbox, to see that it says what the check found. It may use nothing besides SymPy.

### If macOS drops `sandbox-exec`

Apple has marked the `sandbox-exec` command as deprecated. If it is missing, Quod says so, runs no engine and sends nothing to the model. It never runs an engine without a sandbox. These replacements were tried on macOS 27.3, in this order of preference:

1. **The same profiles without the command.** A small helper calls `sandbox_init_with_parameters` in the system's sandbox library and then starts the engine. Python with SymPy ran this way, and the network, the home folder and the private folders stayed closed. The function is not documented either, so it may disappear together with the command. Wolfram has not been tried with it.
2. **Apple's App Sandbox,** which is supported. A helper signed with the `com.apple.security.app-sandbox` entitlement starts the engine, which inherits the sandbox. An ad hoc signature is enough. SymPy ran this way with read access to its environment and to Python. It could list the names of the files in the keychain folder, which the present profile prevents. Wolfram did not start, because App Sandbox refuses the shared memory it asks for.

So SymPy has a supported way forward. For Wolfram, only the first way is left, unless a later version starts in App Sandbox.

## Python versions

The Python scripts must run on Python 3.9, the version in Apple's command line tools. A test reads them with it. In practice this means no backslash and no repeated quote mark inside the braces of an f-string.

## What is stored

Everything is in `~/Library/Application Support/Quod`: the history (`History`), remembered definitions for each paper (`Glossary`), links to attached PDFs (`PaperFinder`), and SymPy's Python environment. API keys are in the keychain, and settings in the app's preferences.

Remembered definitions are filed under the paper's path or address, but an address or a window title can stand for several documents. So before anything is reused, and sent, `GlossaryStore.entries(usableWith:)` looks for its quote in the paper at hand. What the user confirmed has no such quote, and is reused only for a file or a PDF.

## Tests

- `swift test` runs everything and asks no model. Tests for an engine that is not installed are skipped. The free Wolfram Engine allows two kernels at a time, so do not run several Wolfram test groups at once.
- GitHub runs the tests on every push, without Wolfram, with SymPy on Python 3.9 and 3.13 (`.github/workflows/tests.yml`).
- `Scripts/papers.py replay` checks recorded readings of real papers again, together with false versions of every step: a wrong factor, sign or limit, or the other branch of a root. It also runs the textbook identities in `Scripts/textbook.json`. The recordings are not in the repository. A run on all equations puts its counts into `docs/benchmark.json`.
- `Scripts/papers.py record` and `Scripts/evaluate.py` ask a model and use your plan or API key.

`Scripts/make_icon.swift` draws the app icon. `Scripts/demo/make.sh` makes the README's demo from recorded answers, with Quod's own panels on a drawn desktop.
