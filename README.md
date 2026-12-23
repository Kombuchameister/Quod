# Quod

A menu bar app for macOS that checks and plots the maths you are reading. Press **⌃⌥Q**, drag over an equation or a derivation, and a small window says whether each step holds, what exactly was checked and what was taken as given. Press **⌃⌥P** and drag over a formula to see it plotted. Both shortcuts can be changed in Settings. While dragging, hold the space bar to move the selection or press **Tab** to switch between Check and Plot. You can also choose **Check Clipboard** or **Plot Clipboard** from the menu bar to inspect an equation image or LaTeX snippet without dragging.

## How it works

1. **Capture.** Quod takes a picture of the selection and finds the document in the window under it silently in the background: from its file, from its address if it is a PDF (including arXiv, ar5iv, alphaXiv, Hugging Face Papers, OpenReview, bioRxiv/medRxiv, ACL Anthology, PMLR, and NeurIPS pages mapped to their PDF), from a PDF the program has open, found with `lsof`, when the window names it by file name or title, or from the text the app offers to accessibility tools. Nothing scrolls or comes to the front. If background retrieval degrades to text-only or selection-only, the window flags it loudly and lets you attach or drop a PDF (you can also drop a PDF onto a panel anytime to override the source). Attached-PDF mappings are remembered across launches; the window says when one is in use and lets you remove it.
2. **Read.** A model gets the selection, the paper's text (kept in a separate prompt-cacheable block from dynamic Paper Memory and follow-up state) and cached pictures of its pages: all pages of a paper of up to 8, otherwise the first two, the ones around the selection, and any it asks for. It transcribes the claim and collects the definitions and conditions it needs, each with a quote. It isn't asked whether the maths is right.
3. **Ground.** Quod looks up every quote in the paper itself. What it can't find is marked **Not in Paper**. Clicking a **Page N** badge opens a preview popover of that PDF page with the matched quote highlighted.
4. **Check.** Wolfram (or SymPy) checks each step on your Mac, using a warm sandboxed kernel without network (which shuts itself down automatically after 5 minutes of inactivity). It tries to prove the step symbolically, then tests it with numbers, and flags sign flips, constant factors, or constant offsets when a counterexample is found. It also supports **symbolic matrix/linear-algebra identities** (exact canonicalization + `TensorReduce`, then class-aware randomized testing across $2\times 2$–$4\times 4$ and rectangular matrices for general, invertible, symmetric, Hermitian, unitary, orthogonal, PSD/PD, diagonal, normal, projector, involution, and commuting classes, with missing-assumption probing) and **non-commuting operator algebra** (`**`, `Commutator`, `Anticommutator` via oriented normal-ordering rewrite rules for CCR/CAR/Lie algebras, plus truncated Fock-space checks for `MatrixExp` ladder-operator identities). A known result, such as a response function, is checked with its governing equation: Wolfram is asked one true-or-false statement, that for all values the equations and assumptions imply the formula (`Resolve[ForAll[...]]`, shown under Exact Expressions). The statement copies Taken as Given: definitions are bound with `With`, conditions and equations are what is assumed, and the formula is the one thing to be implied, never listed as given. Where Wolfram can't take it in that form (an unknown function, a transform, a decimal), the definitions are put in first and the card says so. Only when the answer isn't True are the equations solved, to show what comes out instead. Other equations and inequalities are first asked as written too, as `With[{definitions}, FullSimplify[claim, assumptions]]`. Where that returns True it is what Exact Expressions shows; where it does not, Quod works out both sides with the definitions put in, compares them and tests numbers as described above. Exact Expressions then lists the calls behind the verdict, each as it can be run again with what it returned: the sides and their difference for a proof by comparison; for a step that does not hold, test values where the two sides differ; and for a conditional one, the proof with the missing condition and test values without it. A formula that is right except where something vanishes is reported with that condition. Everything under Taken as Given is drawn from the code Wolfram received.

| Result | Meaning |
|---|---|
| Verified | Proved symbolically from what the paper says |
| Numerically Consistent | Agrees at test points, but wasn't proved |
| Holds as an Approximation | Holds to the order or rounding the paper keeps |
| True by Definition | Only restates a definition or a given relation |
| Only a Definition | Gives something a name or a form and claims nothing |
| Conditional | Needs something the paper does not state; the window says what. An equation the model supplied counts as this |
| Missing Context | Fails, but a symbol in it is undefined, or the model brought the equation it was tested against |
| Couldn't Check | Neither proved nor tested; the window says why |
| Does Not Hold | The two sides differ; the window shows where |

**Read this before you trust a green badge.** Wolfram proves the expressions shown in the window. That they are what the paper says is the model's reading, so compare them with the page. You can edit any expression or assumption and choose Check Again, which runs Wolfram alone, or use the **Refine** bar (and its one-click suggestion chips) to steer the result in plain English or LaTeX. Right-click any rendered formula to copy its LaTeX, click **Pin** to keep a result open in a separate window for side-by-side comparison, **Copy Markdown** for notes or referee reports, or **Copy Script** / **Open in Mathematica** to repeat in Mathematica. Grounded and user-confirmed definitions are remembered per paper and reused automatically on later scans.

## Plots

A plot starts the same way: the selection and the paper go to the model, which picks the kind of picture (line, path, 3D surface, contour, density, field lines or implicit curve), transcribes the expressions, and chooses ranges and a number for every constant. It writes no plotting code. Quod builds the script (`plot.wl`) and Wolfram draws it in the same warm sandboxed kernel as a check.

The window shows the expression that was drawn, the range and each value. A value is marked with its page when the paper states it, and **Chosen** when it only illustrates. For 1D line and 2D parametric plots, Quod renders an interactive native Swift Charts view (with an **Interactive / Static** switcher) featuring a live crosshair coordinate readout, click-drag zoom-to-region (with zoom history, double-click reset, and **Resample** to redraw a zoomed X range at full resolution), and clickable curve toggles (Option-click to isolate) that rescale the Y axis automatically. Change a value (or drag its slider — fractions, `Pi`, and scientific notation work, with an optional **Log** slider toggle for positive values), **Reset** values and ranges, zoom ranges with **− / +**, toggle Log X / Log Y, switch between 3D / Contour / Density, edit Taken as Given, or use the **Refine** bar (and suggestion chips) to adjust the plot. You can export via **Copy LaTeX**, **Save…** (PNG or vector PDF), **Copy Image**, **Copy Script**, or **Open in Mathematica**, and **Pin** plots side by side. A complex quantity is split into real and imaginary parts (on a surface, its absolute value), and the window says so. A plot shows behaviour; it checks nothing.

## Set up

You need macOS 14, the Xcode command line tools, either a Wolfram kernel (Mathematica or the free Wolfram Engine, activated) or the local **SymPy** Python backend (installed automatically in one click under **Settings → Math Engine**, zero license required), and one of Claude Code, Codex, a Claude API key or a Gemini API key.

In **Settings → Math Engine** (or the menu bar's **Math Engine** submenu), choose:
- **Automatic (Wolfram, else SymPy)** — uses Wolfram when installed and working, falling back to SymPy otherwise.
- **Wolfram** — uses Mathematica or Wolfram Engine exclusively.
- **SymPy (Python)** — runs checks and plots locally in a sandboxed Python/SymPy/NumPy/Matplotlib environment (managed venv at `~/Library/Application Support/Quod/sympy-venv`, or a custom Python path).

You can also override the backend for `quodcheck` via `QUOD_BACKEND=auto|wolfram|sympy`.

```bash
./build.sh
```

```bash
open dist/Quod.app
```

Allow Screen Recording and Accessibility when Quod asks. Newer versions of macOS list the second one as Privacy & Security > System & App Protection Override; their Accessibility list is for assistive apps only. If Quod is missing from the list in System Settings, drag its icon there from Quod's settings, or press + and choose it. macOS leaves it out once its alert has been turned down.

## Models

Settings lists the models your account has, as Codex, Claude Code or the API reports them, with separate **Check thinking** and **Plot thinking** levels for each one. You can also switch providers and thinking levels directly from the menu bar's **Model** submenu. Codex starts with GPT-6.1 Terra at high for checks and medium for plots. The model and level used are always shown: in the menu, while it reads, and under each result.

Claude Code and Codex run on this Mac with the sign-in they already have. They get no tools: a paper is a stranger's text, and an agent that can read files could be talked into sending them. The Antigravity CLI isn't offered for that reason: it takes pictures only through a tool that also reads any other file.

## Privacy

For each check or plot, the selection, the paper's text and page pictures go to the model you choose. If no paper is found, a picture of the window goes instead. A paper from the web is fetched again from its address, without your cookies, and kept in memory only. API keys are kept in your keychain.

## Test

```bash
swift test
```

`Tests/Fixtures/make_paper.py` writes a made-up paper with 20 steps, 8 of them wrong, and `Scripts/evaluate.py` compares Quod's verdicts with the known ones. The second one uses your model plan. A made-up paper is easier than real ones, so its score says little about those.

## Documentation

- [docs/ROADMAP.md](docs/ROADMAP.md) — Active improvement roadmap, architecture overview, and agent handoff spec.
- [docs/FUTURE_PHASES.md](docs/FUTURE_PHASES.md) — Saved Tier 3 features and deferred items for future phases.

## Licence

Parts come from Manicule; see [THIRD-PARTY.md](THIRD-PARTY.md).
