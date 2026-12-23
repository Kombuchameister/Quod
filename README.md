# Quod

A menu bar app for macOS that checks and plots the maths you are reading. Press **⌃⌥Q**, drag over an equation or a derivation, and a small window says whether each step holds, what exactly was checked and what was taken as given. Press **⌃⌥P** and drag over a formula to see it plotted. Both shortcuts can be changed in Settings. While dragging, hold the space bar to move the selection.

## How it works

1. **Capture.** Quod takes a picture of the selection and finds the document in the window under it. It reads the whole document in the background: from its file, from its address if it is a PDF on the web, or else from the text the app offers to accessibility tools. Nothing scrolls or comes to the front.
2. **Read.** A model gets the selection, the paper's text and pictures of its pages: all pages of a paper of up to 8, otherwise the first two, the ones around the selection, and any it asks for. It transcribes the claim and collects the definitions and conditions it needs, each with a quote. It isn't asked whether the maths is right.
3. **Ground.** Quod looks up every quote in the paper itself. What it can't find is marked **Not in Paper**.
4. **Check.** Wolfram checks each step on your Mac, in a sandbox without network. It tries to prove the step, then tests it with numbers. A known result, such as a response function, is checked with its governing equation: Wolfram is asked one true-or-false statement, that for all values the equations and assumptions imply the formula (`Resolve[ForAll[...]]`, shown under Exact Expressions). The statement copies Taken as Given: definitions are bound with `With`, conditions and equations are what is assumed, and the formula is the one thing to be implied, never listed as given. Where Wolfram can't take it in that form (an unknown function, a transform, a decimal), the definitions are put in first and the card says so. Only when the answer isn't True are the equations solved, to show what comes out instead. A formula that is right except where something vanishes is reported with that condition. Everything under Taken as Given is drawn from the code Wolfram received.

| Result | Meaning |
|---|---|
| Verified | Proved symbolically from what the paper says |
| Numerically Consistent | Agrees at test points, but wasn't proved |
| Holds as an Approximation | Holds to the order or rounding the paper keeps |
| True by Definition | Only restates a definition or a given relation |
| Only a Definition | Gives something a name or a form and claims nothing |
| Conditional | Needs something the paper doesn't state; the window says what. An equation the model supplied counts as this |
| Missing Context | Fails, but a symbol in it is undefined, or the model brought the equation it was tested against |
| Couldn't Check | Neither proved nor tested; the window says why |
| Doesn't Hold | The two sides differ; the window shows where |

**Read this before you trust a green badge.** Wolfram proves the expressions shown in the window. That they are what the paper says is the model's reading, so compare them with the page. You can edit any expression or assumption and choose Check Again, which runs Wolfram alone. Copy Script gives the script that ran, to repeat in Mathematica.

## Plots

A plot starts the same way: the selection and the paper go to the model, which picks the kind of picture (line, path, 3D surface, contour, density, field lines or implicit curve), transcribes the expressions, and chooses ranges and a number for every constant. It writes no plotting code. Quod builds the script (`plot.wl`) and Wolfram draws it in the same sandbox as a check.

The window shows the expression that was drawn, the range and each value. A value is marked with its page when the paper states it, and **Chosen** when it only illustrates. Change a value, range or expression and choose Redraw, which runs Wolfram alone. A complex quantity is split into real and imaginary parts (on a surface, its absolute value), and the window says so. A plot shows behaviour; it checks nothing.

## Set up

You need macOS 14, the Xcode command line tools, a Wolfram kernel (Mathematica or the free Wolfram Engine, activated) and one of Claude Code, Codex, a Claude API key or a Gemini API key.

```bash
./build.sh
```

```bash
open dist/Quod.app
```

Allow Screen Recording and Accessibility when Quod asks. Newer versions of macOS list the second one as Privacy & Security > System & App Protection Override; their Accessibility list is for assistive apps only. If Quod is missing from the list in System Settings, drag its icon there from Quod's settings, or press + and choose it. macOS leaves it out once its alert has been turned down.

## Models

Settings lists the models your account has, as Codex, Claude Code or the API reports them, with the thinking levels each one takes. Codex starts with GPT-6.1 Terra at high. The model and level used are always shown: in the menu, while it reads, and under each result.

Claude Code and Codex run on this Mac with the sign-in they already have. They get no tools: a paper is a stranger's text, and an agent that can read files could be talked into sending them. The Antigravity CLI isn't offered for that reason: it takes pictures only through a tool that also reads any other file.

## Privacy

For each check or plot, the selection, the paper's text and page pictures go to the model you choose. If no paper is found, a picture of the window goes instead. A paper from the web is fetched again from its address, without your cookies, and kept in memory only. API keys are kept in your keychain.

## Test

```bash
swift test
```

`Tests/Fixtures/make_paper.py` writes a made-up paper with 20 steps, 8 of them wrong, and `Scripts/evaluate.py` compares Quod's verdicts with the known ones. The second one uses your model plan. A made-up paper is easier than real ones, so its score says little about those.

## Licence

Parts come from Manicule; see [THIRD-PARTY.md](THIRD-PARTY.md).
