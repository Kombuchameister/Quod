# Quod

**Verify the math in any paper without leaving the page.**

Quod is a macOS menu bar app for checking derivations and plotting formulas while you read. Drag over an equation in a PDF viewer, Zotero, or a browser tab. Quod reads the surrounding paper in the background, translates the step into computer algebra code, and runs it locally in Wolfram or SymPy. You get a verdict backed by deterministic, inspectable code rather than an LLM's say-so.

> **Early version.** Checks work best with Wolfram. SymPy support is experimental ([how they compare](#math-engines)). Open problems are listed in [docs/GAPS.md](docs/GAPS.md).

![Quod finds that an equation in a paper is off by a factor of 2, verifies another one, and draws a 2D and a 3D plot](docs/demo/quod-trailer.avif)

*Real results on a [made-up paper](TestPapers/resonance-and-ripples.pdf) and a drawn desktop, with the waiting time shortened. To pause it or see it in full quality, [download the video](docs/demo/quod-trailer.mp4?raw=true).*

## Why Quod

Reading a technical paper usually means taking a derivation on faith, working it out by hand, or breaking your flow to download the PDF and paste screenshots into a chat window. Even then, asking a language model whether an equation holds leaves you checking the model's algebra yourself.

Quod lives in your menu bar and follows whatever you are reading. Trigger a check directly over Preview, Zotero, Skim, or a browser tab on arXiv, OpenReview, bioRxiv, medRxiv, ACL Anthology, PMLR, or NeurIPS, without downloading the PDF or switching apps.

The language model reads the page and pulls definitions from earlier pages into formal expressions, while a sandboxed local computer algebra system (Wolfram or SymPy) runs the symbolic and numeric checks. The model never decides whether a step holds. Every result shows the exact code that ran, every assumption linked to its page in the paper, and inline editing so you can fix a misread symbol and click **Check Again** with no AI involved.

## Checking derivations (`⌃⌥Q`)

Press `⌃⌥Q` and drag across an equation or multi-step derivation. Quod locates the full paper behind the active window, pulls in relevant definitions from earlier pages, and checks each step locally.

The floating result panel displays:

- A verdict for each step, with diagnostic details (such as sign flips, constant factors, or offsets) when a step fails.
- The exact expressions and assumptions passed to the algebra engine, each linked to the page where it appeared. Click a page badge to inspect the highlighted quote in context.
- Controls to edit any expression or assumption and re-verify without calling the AI, copy the CAS script or a Markdown summary, or pin the window for side-by-side comparison.

To change more than one expression, type an instruction into the field below the result, such as "assume T > 0". This asks the AI again and then checks its new reading.

To check an equation you copied, as text, LaTeX, or an image, choose **Check Clipboard** in the menu bar menu. **Plot Clipboard** draws it. If a document is open in the frontmost window and Quod does not find the copied text in it, Quod asks whether to send that document too. It always asks for short formulas and images. Press Return to leave it out.

Without a mouse, place the selection with the arrow keys, size it with `⇧` and the arrow keys (add `⌥` for small steps), and press Return. With VoiceOver on, Quod says how a check came out and reads formulas in words. Checking from the clipboard needs no selection at all.

### What a green badge means

The algebra engine verifies the expressions shown in the panel. Because the AI is responsible for reading the page and turning notation into code, it can still misread a symbol or miss a local convention. Always compare the translated expressions against the paper. If the reading is wrong, fix it inline and run **Check Again**.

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

## Quick plotting (`⌃⌥P`)

When you want intuition for a formula rather than a proof, press `⌃⌥P` (or press `Tab` while dragging) and select the expression. Quod reads the formula and its parameter definitions from the paper and draws it in a floating panel.

You get interactive sliders for constants and parameters (with log-scale toggles and range zoom), and you can export the plot as PNG, vector PDF, LaTeX, or a script for the engine that drew it (Mathematica or Python).

## How Quod finds the paper

Definitions and conventions are often pages away from the equation you are reading. Quod locates the full document silently in the background without scrolling or taking focus:

- Open files in macOS PDF viewers (Preview, Skim, and others).
- Papers open in Zotero, matched against your local Zotero library.
- Web pages backed by a PDF, including arXiv, ar5iv, alphaXiv, OpenReview, bioRxiv, medRxiv, ACL Anthology, PMLR, NeurIPS, and Hugging Face Papers.

If Quod only finds part of the document, or none of it, the panel tells you. Drag and drop the PDF onto the panel to check again with it. This also works if Quod found the wrong paper. Quod remembers the PDF for that window or document until you choose **Remove and Check Again** (**Remove and Plot Again** for a plot). A PDF that you add to a result from the clipboard is used for that result only.

## History

Quod keeps your last 100 checks and plots. Open them from **History** in the menu bar menu, or choose **Show All History…** there to search and delete them. You can edit a reopened result and check it again without the AI.

**Read Again**, in a result's title bar, asks the AI to read the same selection again with the same paper. For results reopened from History, it works only for the last 10 selections since you started Quod, because Quod does not save the paper with a result.

## Install

You build Quod from source. You need:

- A Mac with Apple silicon and macOS 14 or later. Intel Macs are not tested.
- The Xcode command line tools (`xcode-select --install`)
- An AI provider: [Codex](https://developers.openai.com/codex/cli) (installed and signed in), or an API key for [Claude](https://platform.claude.com/) or [Gemini](https://aistudio.google.com/apikey). Each check or plot uses your Codex plan or is billed to your key.
- A math engine: Wolfram (recommended) or SymPy (experimental, needs Python 3.9 or later). See [Math engines](#math-engines).

```bash
git clone https://github.com/Kombuchameister/Quod.git
cd Quod
./build.sh
open dist/Quod.app
```

On the first launch, a guide leads through these steps and ends with a sample check. Everything in it is also in Settings, and **Setup Guide…** in the menu bar menu opens it again.

1. Grant **Screen Recording** (to capture your selection) and **Accessibility** (to identify which paper is open in the active window).
2. Under **Model**, choose Codex, or choose Claude or Gemini, paste your API key, and press Return.
3. Under **Math Engine**, check that your Wolfram kernel is listed, or choose **Set Up SymPy…**.
4. Open the sample page, press `⌃⌥Q` and drag over its first equation.

To update, quit Quod, then run this in the `Quod` folder:

```bash
git pull && ./build.sh && open dist/Quod.app
```

There are no version announcements yet. To hear about them later, choose **Watch → Custom → Releases** on GitHub.

**If you rebuild Quod:** without an Apple Development certificate on your Mac, macOS treats each build as a new app, and you have to grant both permissions again. `build.sh` uses such a certificate automatically if it finds one. The full Xcode app can create one with a free Apple Account: add the account under **Settings → Accounts**, then add an Apple Development certificate under **Manage Certificates**.

### Math engines

By default, Quod uses Wolfram when installed and falls back to SymPy otherwise. The two are not equally capable. We took the AI's recorded readings of 21 equations from published papers and checked them again with each engine. These are the results as of December 25, 2026:

| | Wolfram | SymPy |
|---|---|---|
| Correct steps that passed (of 48) | 39 | 33 |
| Correct steps left Conditional or Could Not Check | 9 | 15 |
| Correct steps called wrong | 0 | 0 |
| Steps made false by a wrong factor, called wrong (of 47) | 37 | 23 |
| Steps made false by a wrong sign, called wrong (of 40) | 26 | 16 |
| Steps made false by wrong limits of a sum or integral, called wrong (of 8) | 4 | 1 |
| False steps that passed (of 95) | 0 | 0 |

This compares the engines only. Both were improved with the help of these same equations, so expect lower figures on other papers, above all with SymPy. False steps that were not called wrong were left open. Outside the papers, we wrote 36 textbook identities with a wrong sign, wrong limits or the wrong branch of a root in each. Wolfram called 35 of them wrong and SymPy 33, and none passed. The table does not measure how often the AI reads a page correctly. All 21 readings were made by `gpt-6.1-terra` through Codex. Claude and Gemini have not been measured.

**Wolfram** (recommended) is commercial. Quod uses an existing Mathematica or Wolfram Engine installation on your Mac under your own license. The free Wolfram Engine is limited to development and personal non-commercial use; review [Wolfram's terms](https://www.wolfram.com/legal/terms/wolfram-engine.html) before using it for research or commercial work.

**SymPy** (experimental) is free and open source. Quod installs it into its own private environment when you choose **Set Up SymPy…** in Settings. It needs Python 3.9 or later, which the Xcode command line tools include. It covers less than Wolfram, so more steps come back as Could Not Check. If SymPy says that a step does not hold, look at the discrepancy it shows before you trust it.

#### Installing and activating Wolfram Engine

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

   It should print `4`. Quod will detect the installed kernel automatically.

## Privacy

Quod says what it sends, and to whom, before your first check with each provider.

**Sent to your chosen AI provider on each check or plot:** your selection, the paper's text, images of relevant pages, and the definitions and assumptions that Quod remembers from your earlier checks and plots of that paper, including those you confirmed. If no backing paper is found, a screenshot of the window is sent instead, and the result says so. A check of the clipboard sends no screenshot. It sends the paper in the frontmost window only if the copied text is found in it, or if you say so when Quod asks. Do not use Quod on unpublished manuscripts or confidential documents you are not permitted to share with that provider.

**Stored locally on your Mac:**

- Your last 100 checks and plots (with selection thumbnails) in `~/Library/Application Support/Quod`, clearable from the History window.
- Paper Memory: definitions and assumptions for each paper, found in it or confirmed by you. You can see and delete them in Settings. Quod sends them only with the paper they belong to. If it can read only the text of a window, it can not be sure which document that is, so it reuses only what it finds in that text again, and not what you confirmed.
- Your API key, if used, in the macOS Keychain.

The math runs on your Mac in a macOS sandbox. SymPy has no network access. Wolfram can not reach the internet, but it can reach other programs on your Mac through localhost, which it needs to draw plots. Neither engine can change your files in the home folder or read folders such as Documents, Mail and the keychains. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#what-the-sandboxes-allow) lists exactly what they can do.

Quod has no backend server and collects no telemetry.

## Development

```bash
swift test
```

The test suite makes no AI calls, and tests for an engine you do not have installed are skipped. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how Quod works, and [docs/GAPS.md](docs/GAPS.md) for what is missing.

To report a wrong verdict or a problem with the app, [open an issue](https://github.com/Kombuchameister/Quod/issues). Do not post text from unpublished papers. For security problems, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Portions are adapted from Manicule; see [THIRD-PARTY.md](THIRD-PARTY.md).
