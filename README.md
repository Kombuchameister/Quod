# Quod

Quod is a macOS menu bar app that checks the maths in whatever you are reading.

<!-- Demo GIF goes here -->

Press **⌃⌥Q** and drag over an equation or a derivation, in a PDF viewer or a browser. An AI model reads the selection and the paper around it and writes each step out as a precise expression. A computer algebra system on your Mac, Wolfram or SymPy, then tests those expressions. The AI never decides whether a step is right.

A small window shows the verdict for each step, the exact expression that was tested, and every assumption, marked with the page it came from. You can copy the script and run it yourself.

Quod also plots. Press **⌃⌥P** and drag over a formula to see it drawn, with sliders for its constants.

## Before you trust a green badge

The algebra system tests the expressions shown in the window. The AI's reading of the page is what turned the maths into those expressions, and it can misread a symbol or miss a convention. Compare them with the page. If something is off, edit it and choose **Check Again**, which runs without the AI.

Quod's accuracy has not yet been measured on published papers.

| Verdict | Meaning |
|---|---|
| Verified | Proved symbolically from the assumptions shown |
| Numerically Consistent | Agrees at every point tested, but not proved |
| Holds as an Approximation | Holds to the order or rounding the paper keeps |
| True by Definition | Restates a definition or a given relation |
| Only a Definition | Names something and claims nothing |
| Conditional | Holds only with a condition the paper does not state, which the window names |
| Missing Context | Fails, but something it depends on was not found in the paper |
| Couldn't Check | Neither proved nor tested; the window says why |
| Does Not Hold | Fails; the window shows where |

## Install

There is no download yet, so you build Quod yourself. You need:

- macOS 14 or later, with the Xcode command line tools (`xcode-select --install`)
- an AI model: either [Codex](https://developers.openai.com/codex/cli), installed and signed in, or an API key for [Claude](https://platform.claude.com/) or [Gemini](https://aistudio.google.com/apikey). Each check and plot counts against your Codex plan or is charged to your key.
- a maths engine, SymPy or Wolfram (see below)

```bash
git clone https://github.com/Kombuchameister/Quod.git
cd Quod
./build.sh
open dist/Quod.app
```

Then, in Quod's settings:

1. Allow **Screen Recording**, to read what you select, and **Accessibility**, to find which paper a window shows.
2. Choose Codex under **Model**, or choose Claude or Gemini, paste your API key and press Return.
3. Choose **Set Up SymPy…** under **Math Engine**, unless you use Wolfram.

### Maths engines

**SymPy** is free and open source. Quod installs it into its own folder.

**Wolfram** is commercial. Quod uses the copy of Mathematica or Wolfram Engine on your Mac, under your own licence. The free Wolfram Engine is limited to development and personal non-commercial projects, so check [Wolfram's terms](https://www.wolfram.com/legal/terms/wolfram-engine.html) before using it for your work.

By default, Quod uses Wolfram if it is installed and SymPy otherwise.

## Finding the paper

Quod looks for the whole document behind your selection, because definitions are often pages away. It can use the file open in your PDF viewer, or the PDF behind a web page, including arXiv, OpenReview, bioRxiv, ACL Anthology, PMLR and NeurIPS pages. If it finds only part of the paper, or none, the window says so and you can drop in the PDF.

## Privacy

**Sent to your AI provider for each check or plot:** the selection, the paper's text and pictures of its pages. If no paper is found, a picture of the window is sent instead. Do not use Quod on documents you may not share with that provider.

**Kept on your Mac:**

- your last 100 checks and plots, with a thumbnail of each selection, in `~/Library/Application Support/Quod`. You can clear them in the History window.
- definitions remembered for each paper, which you can clear in Settings.
- your API key, if you use one, in the keychain.

The algebra runs in a sandbox with no network access. Quod has no server and collects nothing.

## Development

```bash
swift test
```

The tests call no AI model. Tests for an engine you do not have are skipped. [docs/ROADMAP.md](docs/ROADMAP.md) describes the architecture.

## Licence

[MIT](LICENSE). Some parts come from Manicule; see [THIRD-PARTY.md](THIRD-PARTY.md).
