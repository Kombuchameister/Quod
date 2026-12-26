# Quod

Quod is a macOS menu bar app for checking derivations and plotting formulas while you read a paper. Drag over an equation in a PDF viewer, Zotero, or a browser tab; Quod locates the full paper in the background, uses an AI model to pull relevant definitions from earlier pages and translate each step into computer algebra code, and runs the check locally in Wolfram or SymPy. The algebra engine decides whether each step holds, and you can inspect and re-run the exact code.

> **Early version.** Checks work best with Wolfram. SymPy support is experimental ([how they compare](#math-engines)). Open problems are listed in [docs/GAPS.md](docs/GAPS.md).

https://github.com/user-attachments/assets/d50ae08c-0f8d-43eb-aa72-bdd29a9b05b8

*Recorded results on a [synthetic paper](TestPapers/resonance-and-ripples.pdf) and a mock desktop, sped up to skip wait times.*

## Checking derivations (`⌃⌥Q`)

Press `⌃⌥Q` and drag across an equation or multi-step derivation (shortcuts can be changed in Settings). Quod locates the full paper behind the active window, pulls in relevant definitions from earlier pages, and checks each step locally.

The floating result panel shows:

- A verdict for each step, with diagnostics (such as sign flips, constant factors, or offsets) when a step fails.
- The exact expressions and assumptions passed to the algebra engine, each linked to the page where it appeared. Click a page badge to view the highlighted quote in context.
- Controls to edit any expression or assumption and click **Check Again** with no AI call, copy the CAS script or a Markdown summary, or pin the window beside the paper.

To change more than one expression at once, type an instruction into the field below the result, such as "assume T > 0". Quod asks the AI to revise its reading and checks the new expressions.

### What a green badge means

The algebra engine verifies the expressions shown in the panel. Because the AI reads the page and translates notation into code, it can still misread a symbol or miss a local convention. Always compare the translated expressions against the paper. If the reading is wrong, edit it inline and click **Check Again**.

Quod's end-to-end accuracy has not yet been formally benchmarked on published papers.

| Verdict | Meaning |
|---|---|
| Verified | Proved symbolically from the assumptions shown |
| Numerically Consistent | Agrees at every point tested, though not proved symbolically |
| Holds as an Approximation | Holds to the order or rounding the paper keeps |
| True by Definition | Restates a definition or a given relation |
| Only a Definition | Introduces notation without making a claim |
| Conditional | Holds only under an extra condition not stated in the paper, which the panel names (routine conditions, such as a variable being real, are noted without flagging the step) |
| Missing Context | Fails, and depends on a symbol or definition not found in the paper |
| Could Not Check | Neither proved nor tested; the panel explains why |
| Does Not Hold | Fails; the panel shows the counterexample or discrepancy |

## Plotting formulas (`⌃⌥P`)

Press `⌃⌥P` (or press `Tab` while dragging) and select a formula. Quod reads the expression and its parameter definitions from the paper and draws it in a floating panel.

Quod supports 2D curves as well as 3D surface, contour, and density plots. You get interactive sliders for constants and parameters (with log-scale toggles and range zoom), and you can export the plot as PNG, vector PDF, LaTeX, or a script for the engine that drew it (Mathematica or Python).

## Install

You build Quod from source. You need:

- A Mac with Apple silicon and macOS 14 or later. Intel Macs are not tested.
- The Xcode command line tools (`xcode-select --install`).
- An AI provider: [Codex](https://developers.openai.com/codex/cli) (installed and signed in), or an API key for [Claude](https://platform.claude.com/) or [Gemini](https://aistudio.google.com/apikey). Each check or plot uses your Codex plan or is billed to your key.
- A math engine: Wolfram (recommended) or SymPy (experimental, needs Python 3.9 or later). See [Math engines](#math-engines).

```bash
git clone https://github.com/Kombuchameister/Quod.git
cd Quod
./build.sh
open dist/Quod.app
```

On first launch, a four-step guide walks you through setup and ends with a sample check. Everything in it is also in Settings, and **Setup Guide…** in the menu bar reopens it.

1. **Let Quod see your selection:** grant **Screen Recording** (to capture your selection) and **Accessibility** (to identify which paper is open in the active window).
2. **Choose what reads the page:** choose Codex, or choose Claude or Gemini, paste your API key, and click **Save** (or press Return).
3. **Set up the math engine:** check that your Wolfram kernel is detected, or click **Set Up SymPy** (in Settings, this is **Set Up SymPy…** under **Math Engine**).
4. **Try a sample check:** click **Open Sample Page**, press `⌃⌥Q`, and drag over the first equation.

To update, quit Quod and run:

```bash
git pull && ./build.sh && open dist/Quod.app
```

There are no version announcements yet. To hear about releases later, choose **Watch → Custom → Releases** on GitHub.

**If you rebuild Quod:** without an Apple Development certificate on your Mac, macOS treats each build as a new app, and you must grant both permissions again. `build.sh` picks up an Apple Development certificate automatically if it finds one. You can create one in the full Xcode app with a free Apple Account: add the account under **Settings → Accounts**, then add an Apple Development certificate under **Manage Certificates**.

## How Quod finds the paper

Because definitions and conventions are often pages away from the equation you are reading, Quod locates the full document in the background without scrolling or taking focus:

- Open files in macOS PDF viewers (Preview, Skim, and others).
- Papers open in Zotero, matched against your local Zotero library.
- Web pages backed by a PDF in Safari, Chrome, and Firefox (other Firefox-based browsers are supported in code, but untested), including arXiv, ar5iv, alphaXiv, OpenReview, bioRxiv, medRxiv, ACL Anthology, PMLR, NeurIPS, and Hugging Face Papers.

If Quod finds only part of the document, none of it, or the wrong paper, the panel tells you. Drag and drop the PDF onto the panel to check again with it. Quod remembers that PDF for the window or document until you choose **Remove and Check Again** (**Remove and Plot Again** for a plot). A PDF added to a clipboard result applies only to that result.

### Clipboard, history, and keyboard access

- **Clipboard:** choose **Check Clipboard** or **Plot Clipboard** in the menu bar to use text, LaTeX, or an image without selecting on screen. If a document is open in the frontmost window and Quod does not find the copied text in it, Quod asks whether to send that document too. It always asks for short formulas and images. Press Return to leave the document out.
- **History:** Quod keeps your last 100 checks and plots under **History** in the menu bar; choose **Show All History…** to search or delete them. Reopened results can be edited and checked again without the AI. **Read Again** (in a result's title bar) asks the AI to read the same selection again with the same paper, and for results reopened from History it works only for the last 10 selections of the current session, because Quod does not save paper copies with results.
- **Keyboard and VoiceOver:** move the selection with the arrow keys, resize it with `⇧` and the arrow keys (add `⌥` for smaller steps), and press Return. With VoiceOver on, Quod announces the verdict and reads formulas aloud.

## Math engines

By default, Quod uses Wolfram when installed and falls back to SymPy otherwise. The two engines do not perform equally. We re-checked the AI's recorded readings of 21 equations from published papers with each engine as of December 25, 2026:

| | Wolfram | SymPy |
|---|---|---|
| Correct steps that passed (of 48) | 39 | 33 |
| Correct steps marked Conditional or Could Not Check | 9 | 15 |
| Correct steps called wrong | 0 | 0 |
| Steps made false by a wrong factor or flipped comparison, called wrong (of 47) | 37 | 23 |
| Steps made false by a wrong sign, called wrong (of 40) | 26 | 16 |
| Steps made false by wrong limits of a sum or integral, called wrong (of 8) | 4 | 1 |
| False steps that passed (of 95) | 0 | 0 |

These figures compare the engines only. Both were tuned using these same equations, so expect lower scores on unseen papers, especially with SymPy. False steps that were not called wrong were marked Could Not Check or Missing Context. Only 1 recorded paper step had a root branch, and both engines caught the wrong branch (it is omitted from the table above). On 36 separate synthetic textbook identities (12 each with a wrong sign, wrong limits, or the wrong branch of a root), Wolfram called 35 wrong and SymPy called 33 wrong, with none passing. The table does not measure how often the AI reads a page correctly. All 21 readings were made by `gpt-6.1-terra` through Codex; Claude and Gemini have not been measured.

**Wolfram** (recommended) is commercial. Quod uses an existing Mathematica or Wolfram Engine installation on your Mac under your own license. The free Wolfram Engine is limited to development and personal non-commercial use; review [Wolfram's terms](https://www.wolfram.com/legal/terms/wolfram-engine.html) before using it for research or commercial work.

**SymPy** (experimental) is free and open source. Quod installs it into a private environment when you choose **Set Up SymPy…** in Settings. It needs Python 3.9 or later, which the Xcode command line tools include. It covers fewer rules than Wolfram, so more steps return Could Not Check. If SymPy reports Does Not Hold, inspect the discrepancy it shows before trusting the verdict.

### Installing and activating Wolfram Engine

If you do not already have Mathematica installed, you can set up the free **Wolfram Engine for Developers** license:

1. Go to [wolfram.com/engine](https://www.wolfram.com/engine/) and click **Download**.
2. Sign in with a free **Wolfram ID** (or create one on the download page) to obtain your **Wolfram Engine for Developers** license, then download and run the macOS installer. This installs both Wolfram Engine and `wolframscript`.
3. Activate your license once in Terminal:

   ```bash
   wolframscript -activate
   ```

   Enter your Wolfram ID email and password when prompted. (Alternatively, launch the **Wolfram Engine** app once from Applications and sign in there.)
4. Verify that the local kernel responds:

   ```bash
   wolframscript -code "2 + 2"
   ```

   It should print `4`. Quod detects the installed kernel automatically.

## Privacy

Quod explains what it sends, and to whom, before your first check with each provider.

**Sent to your chosen AI provider on each check or plot:** your selection, the paper's text, images of relevant pages, and the definitions and assumptions that Quod remembers from your earlier checks and plots of that paper (including ones you confirmed). If no backing paper is found, a screenshot of the window is sent instead, and the result says so. Clipboard checks send no screenshot; they send the frontmost window's paper only if the copied text is found in it, or if you approve the prompt. Do not use Quod on unpublished manuscripts or confidential documents you are not permitted to share with that provider.

**Stored locally on your Mac:**

- Your last 100 checks and plots (with selection thumbnails) in `~/Library/Application Support/Quod`, clearable from the History window.
- Paper Memory: definitions and assumptions for each paper, either found in the paper or confirmed by you. You can view and delete entries from **Paper Memory…** in the menu bar or in Settings. Quod sends them only with the paper they belong to. When Quod can read only window text and cannot confirm which document is open, it reuses only quote-matched entries and skips entries you confirmed manually.
- Your API key, if used, in the macOS Keychain.

The math runs on your Mac inside a macOS sandbox. SymPy has no network access. Wolfram cannot reach the internet, though it can reach localhost on your Mac, which it needs to draw plots. Neither engine can modify files in your home folder or read private folders such as Documents, Mail, and the keychains. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#what-the-sandboxes-allow) lists exactly what each sandbox allows.

Quod has no backend server and collects no telemetry.

## Development

```bash
swift test
```

The test suite makes no AI calls, and tests for an engine you do not have installed are skipped. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how Quod works, and [docs/GAPS.md](docs/GAPS.md) for what is missing.

To report a wrong verdict or a problem with the app, [open an issue](https://github.com/Kombuchameister/Quod/issues). Do not post text from unpublished papers. For security problems, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Portions are adapted from Manicule; see [THIRD-PARTY.md](THIRD-PARTY.md).
