# Known Gaps

What is missing or weak in Quod, and what has to be done about it before each step of making it public. Counts are from 2026-12-25, unless an entry says otherwise. New features are in [FUTURE_PHASES.md](FUTURE_PHASES.md).

**How to use this list:** take the first open entry of the earliest milestone. Tick it only when its "Done when" is met, and add the commit. Add new gaps under the next free number and never reuse one.

**Milestones**

1. **Public repository:** anyone can build Quod from source. It is labelled an early version.
2. **Next:** what improves Quod most once it is public.
3. **Later:** worth doing, but holds nothing up.

"Not tested" means that nobody has looked yet, so there may be no problem.

| Area | Public repository | Next | Later |
|---|---|---|---|
| Setup | | | |
| Checking | | | |
| Reading | | P1, P2, P3, P4, P5 | |
| Distribution | D1 | D6, D12 | |
| App | | A4 | A5 |
| Documentation | | | |

Quod is meant to be built from source. A signed download and tests on other Macs are not planned, so S2, S5, D2 and D5 were dropped.

## Setup

- [x] **S1. SymPy checks failed on Python older than 3.12.** One line of `sympy_check.py` did not parse there, and setup still reported success. Fixed: setup and **Test** now load Quod's scripts, and a test reads every script with the system's Python 3.9. The SymPy tests pass on Python 3.9, 3.11 and 3.13.
- [x] **S3. Codex counted as ready when it was installed but not signed in.** Settings now asks Codex itself and says how to sign in, and so does a check that fails for this reason.
- [x] **S4. Codex was found only in a few folders.** It is now also found in those of nvm, fnm, Volta, Bun, pnpm, asdf, mise and a personal npm folder.
- [x] **S6. SymPy, NumPy and Matplotlib were installed in whatever version was newest.** Setup now installs fixed versions. They load on Python 3.9, 3.10, 3.12, 3.13 and 3.14. A Python newer than 3.14 still gets the newest.
- [x] **S7. There was no guided first launch.** A setup guide now leads from permissions to model to math engine and ends with a sample check, on a page with one equation that holds and one that does not. Both engines give the promised results. The sample check itself needs a model request, so that last step is part of A4.
- [x] **S8. An API key that could not be saved was dropped silently.** Settings now shows the keychain's error, and the earlier key is kept.

## Checking

Recorded answers for 21 equations from papers, checked again without a model. A step is made false by changing its right side or turning its comparison round.

| | Wolfram | SymPy |
|---|---|---|
| True steps that passed, of 48 | 39 | 33 |
| Conditional | 6 | 3 |
| Could Not Check | 3 | 12 |
| True steps called wrong | 0 | 0 |
| False steps called wrong, of 47 | 37 | 23 |
| False steps that passed | 0 | 0 |

- [x] **C1. SymPy called a true step wrong.** It expands an anticommutator of fermion operators with complex coefficients. Fixed, and tested in a true and a false version.
- [x] **C2. SymPy left 32 of 48 true steps open.** It now passes 32, leaves 13 open and 3 Conditional, and passes no false step. The checker was improved on these same equations, so other papers may do worse.
- [x] **C3. Kinds of step that both engines left open.** Series with a remainder and big O, derivatives by a matrix, least-squares gradients, eigenvalue equations, solutions of an ODE, total expectation, variance of a sample mean, maximum and argmax, and the discounted return. Both engines now check all of them, many of them in concrete examples that meet the assumptions, and then the finding says that nothing was proved. A gradient that is off by a transpose is left open, since the layout is a convention. The variance of a sample mean is Conditional until the context says that the sample is independent and alike. What stays open for want of a method says that it is not supported.
- [x] **C4. Kinds that only SymPy left open.** Pauli matrices and rotations, expectation in a state, rank-one updates, norms, principal values, consequences of an ODE, softmax and sigmoid derivatives, Bayes' rule, Jensen's inequality, named distributions, and the KL divergence of Gaussians. SymPy now checks all of them. Of named distributions it knows the normal, exponential, uniform, Poisson and Bernoulli ones, and principal values only without letters in them.
- [x] **C5. Wolfram left 10 of 48 true steps open.** Five of them now pass: a moment of Haar-random unitaries, worked out exactly for a few sizes, and four steps on matrix series. Two more are Conditional. Still open are an exponential of a differential operator, and two conditional probabilities that can not pass as they are printed, since the conditioning is not written.
- [x] **C6. False steps were often left open.** Wolfram now calls 37 of 47 wrong, and SymPy 23. Part of this is a new rule: a step whose sides differ by one constant factor is wrong, even with unnamed functions in it. Most of the 47 were made false by a constant factor, so errors of other kinds are caught less often than this figure says.
- [x] **C7. Some checks were slow.** The slowest recorded equation takes 20 s on Wolfram (40 s before) and 14 s on SymPy (61 s before).
- [x] **C8. A false step could pass by luck, and a true one could be called wrong.** Random numbers rarely met some signs and never a condition such as `c == 3`, and a false inequality about vectors could hold in the few examples tried. These cases are now looked for. A step such as `Sqrt[c^2] = c` in front of a matrix was called wrong when nothing was said about `c`, and is now Conditional. Fixed on both engines, and tested in true and false versions.
- [x] **C9. A quote was found on a page that says the opposite.** Looking it up ignored signs, numbers and "not", so "x > 0" was found where the page says "x < 0", and what relied on it was Verified. A quote is now refused where the page has another sign, number, exponent or negation in its place. Symbols that the PDF's text lost still do not matter. (`afb1a94`)
- [x] **C10. Two assumptions under one name passed for one.** If only one of them was in the paper, the other counted as found too. Each is now kept apart, and a step that relies on one that was not found is Conditional and names it. (`ba7b5ae`)
- [x] **C11. A second reading could drop a step already found wrong.** When some steps can not be read, the model is asked again. Its second answer now counts only if every step that could be read is still there with the same claim and the same outcome. (`a97928a`)
- [x] **C12. `Pi = 3` was True by Definition.** Wolfram's built-in constants are no longer taken as new names. Where the letter may be the paper's own, as in `E = m c^2`, the step is Missing Context and says that the letter was read as the constant. (`ba7b5ae`, `e80666b`)
- [x] **C13. Sums without a value passed.** A geometric sum for `x > 1` was Verified by Wolfram and Numerically Consistent with SymPy, which also passed `1 - 1 + 1 - … = 1/2`. Both engines now look at the terms far out. A sum or integral to infinity that has no value is Could Not Check, and one that has a value only for some letters is Conditional, or Could Not Check where the condition was not found. (`a408ec9`) Sums that grow very slowly, such as that of `1/(n Log[n])`, were still missed by SymPy, and by Wolfram with a minus sign or a letter in front. Both now find these too. (`42d7cc0`) A sum whose terms only settle down very far out may still be missed, and one that barely has a value, such as that of `1/n^1.001`, may be left open.
- [x] **C14. The script exported for SymPy could disagree with the check.** It kept some assumptions only as comments and took the first of several solutions, so it could print `True` where the check found several cases. Each step is now a short script of its own, made from the answer that decided it, and Quod runs it before showing it. Where it prints something else than the check found, as for a condition or one of several solutions, the step is only listed as a comment. Quod's result stands above each step. (`99be196`)
- [x] **C15. The figures could hide a missing trial.** `Scripts/papers.py` counted the false steps it planned, not those that were tried, and a side that is zero in disguise did not change. Every step is now followed by its number. Steps that were not run, came back without a verdict, did not change or have no false version are counted on their own, and the totals must add up. The counts of a full run are in [benchmark.json](benchmark.json), with the revision, the engine and the instructions the model had. (`3a778d3`)
- [x] **C16. Text in a formula was run as Python code with SymPy.** SymPy evaluates text that its functions are given, so text that a paper got the model to write into a formula ran in the sandbox, and also in the exported script, which has no sandbox. Text that is no plain name is now refused before SymPy gets it. An older way to write scripts, which copied the model's code, is gone. (`99be196`)
- [x] **C17. The false steps were of one kind.** They were all off by a constant factor or had a comparison turned round. `Scripts/papers.py` now also gives each recorded step a wrong sign, wrong limits or the other branch of a root, where it has one. Wolfram calls 26 of 40 wrong signs and 4 of 8 wrong limits wrong, and SymPy 16 and 1. The rest is left open, and none passes. The papers have only one step with a root, and both engines catch the wrong branch there. So there are also 36 textbook identities, 12 for each of these three kinds, in `Scripts/textbook.json`. They were written before either engine saw them. Wolfram calls 35 of the false versions wrong and SymPy 33, and none passes. No true one is called wrong. (`654d5b0`)
- [x] **C18. X and x counted as the same symbol.** Looking up a quote ignored case, so "x > 0" was found where the paper says "X > 0", and what relied on it was Verified. The same went for the question whether copied text comes from the document in front. A symbol now has to have the same case. Only ordinary words may begin with a capital in one place and not in the other. All 104 quotes in the recorded answers are still found. (`4794e9f`)

## Reading the page

These need a model, so each run uses a plan or an API key. Agree on the number of requests first.

- [ ] **P1. There is no figure for how often Quod is right from start to finish.** The numbers above test the checker on answers that were already recorded. The README says so too.
  *Done when:* the README gives a measured rate, with the number of equations, the model and the date.
- [ ] **P2. The recordings are incomplete and partly old.** 13 of the 34 chosen equations were never recorded, and 12 of the 21 recordings were made with older instructions.
  *Done when:* all 34 are recorded with the present instructions. That takes 25 to 75 requests.
- [ ] **P3. No real misprint is in the set.** 32 of the 34 equations are expected to hold and 2 only define something. All false steps are made by a script.
  *Done when:* at least five equations with a known error in a published paper are in the set.
- [ ] **P4. Difficult pages are not tested:** scans, two columns, chains of equalities over several lines, selections that cut off a symbol, and definitions many pages away.
  *Done when:* the set has at least two of each.
- [ ] **P5. It is not known whether a reading is stable.** The same selection may be read differently the next time.
  *Done when:* five equations have been recorded three times each and the verdicts compared.
- [x] **P6. The README did not say which provider the figures are for.** It now names the model that read all 21 equations, and says that Claude and Gemini have not been measured. By the project owner's rule, Claude is not used in Quod's tests.

## Distribution

- [ ] **D1. The GitHub repository is private,** so `git clone` in the README fails for everyone else. The history holds no API keys or private keys in the formats searched for.
  *Done when:* the repository is public, a clone without an account builds, and private vulnerability reporting is switched on in its settings, since `SECURITY.md` relies on it.
- [x] **D3. The app's identifier was a placeholder.** It is now `io.github.kombuchameister.quod`.
- [x] **D4. It was not said that Quod is for Apple silicon.** The README now says so, and that Intel Macs are not tested.
- [ ] **D6. The tests have not yet run on GitHub.** `.github/workflows/tests.yml` starts them on every push, with SymPy on Python 3.9 and 3.13. None has started so far: GitHub first had too few Macs, and since 2026-12-25 it refuses because of the account's payments or spending limit. That has to be settled under Billing & plans. Public repositories are not charged for these runs. A rehearsal on this Mac, without Wolfram and on Python 3.9, passes.
  *Done when:* they have passed on GitHub.
- [x] **D7. There was no way to learn of a new version.** The README now says how to update and how to follow releases on GitHub.
- [x] **D8. The engines' sandbox uses `sandbox-exec`,** which Apple has marked as deprecated. There is now a [tested plan](ARCHITECTURE.md#if-macos-drops-sandbox-exec) for replacing it. If the tool is missing, Quod says so and runs nothing.
- [x] **D9. Every commit shows the author's email address.** Decided: it stays, and the history is not rewritten.
- [x] **D10. Wolfram's sandbox was wider than the documents said.** The kernel could write to most of `~/Library`, including Quod's own folder, and functions such as `CopyDirectory` were not refused by name. It can now write only to its own temporary folder, to `/tmp/MathLink` and to one scratch folder of Wolfram, and many more functions are refused. Wolfram 15.0 and Mathematica 13.2 still start, find their license and draw. What stays open is listed in [ARCHITECTURE.md](ARCHITECTURE.md#what-the-sandboxes-allow). (`3ddce6c`)
- [x] **D11. Wolfram can reach other programs on this Mac.** Decided: it stays. Wolfram draws plots through a second program, which it talks to over localhost, and the sandbox can not tell that program from others. The functions that open connections are refused by name, but that list may miss one. The README and [ARCHITECTURE.md](ARCHITECTURE.md#what-the-sandboxes-allow) say so. SymPy has no network at all.
- [ ] **D12. Wolfram's kernel listens on all of this Mac's addresses while it draws.** The sandbox allows only localhost, but macOS counts the Mac's own addresses in the network as that. It is not known whether another computer could connect. Asking Wolfram to use 127.0.0.1 only had no effect.
  *Done when:* a try from another computer has shown that it can not connect, or the profile prevents it.

## App

- [x] **A1. There was no app icon.** Fixed: `Scripts/make_icon.swift` draws one, a Q whose tail is the square that ends a proof, and `build.sh` puts it in the bundle. The menu bar shows the same mark in one colour.
- [x] **A2. Nothing in the app said what is sent before the first check.** It now says so once for each provider, names who receives it, and sends nothing if the answer is no.
- [x] **A3. There was no About window.** The menu now has one, with the version, the license and where to report a problem.
- [ ] **A4. The live app has not been tested as a whole since the latest changes to the checker.** The list is in [LIVE_TESTS.md](LIVE_TESTS.md). Done so far: Quod finds and reads a paper in Preview, Safari, Chrome, Firefox and Zotero, and the setup guide, a result and a plot look right in light mode. Open: Skim, two displays, Settings and History in light mode, and everything that needs a model request.
  *Done when:* the whole list has been gone through.
- [ ] **A5. Use with VoiceOver has not been tried by ear.** Low priority: take it after the other entries under Later. The selection can now be made with the keyboard, results are announced, and a test checks that every control in the result window and the setup guide has a name.
  *Done when:* a check has been made, read and corrected with VoiceOver on (step 8 of [LIVE_TESTS.md](LIVE_TESTS.md)).
- [x] **A6. Messages had contractions.** Decided: Quod shows none. A test keeps them out. The instructions for the model still have some, since changing those would make every recording outdated.
- [x] **A7. Attaching or removing a PDF skipped the notice for a new provider.** Both now ask first, and each request goes to the provider that was agreed to, even if another is chosen meanwhile. (`3101c83`)
- [x] **A8. With two open PDFs of the same name, either could be taken for the paper.** Now neither is. (`74405d1`)
- [x] **A9. A check that was stopped could still ask the model.** It now starts no program and sends nothing, and it does not overwrite a newer selection. (`3101c83`)
- [x] **A10. A math engine that fell silent held up the check past its time limit.** The limit itself now ends the wait, and the next check gets a new worker. (`f79ca4e`)
- [x] **A11. The panel said that only the selection was read, though a picture of the window was sent too.** It now says what was sent. Results saved earlier keep the old text. (`023ea7a`)
- [x] **A12. An edited plan could be copied or saved with the old results.** Copy Markdown and the plot's exports are now off until it has been checked or drawn again. (`4e217e3`)
- [x] **A13. History could pair a result with the wrong paper, and clearing it could leave files behind.** A result and its selection are now saved together, and only once the new result is there. So an entry opened again has the paper it was made with, also after a PDF was attached or removed, or after that failed. Clearing removes every file of the history by its name, even if the index can not be read, and says so if some are still there. (`31c3ae4`)
- [x] **A14. A clipboard check could take an unrelated paper.** The document in the frontmost window is now sent without asking only if the copied text, of at least 20 letters and digits, stands in it. Otherwise, as for a short formula, LaTeX or a picture, Quod names the document and asks. Return leaves it out. The same goes for plots. (`31c3ae4`)
- [x] **A15. A PDF attached to a clipboard result could be tied to an unrelated window.** It is now used for that result only, and **Remove and Check Again** goes back to what the result had before. The same goes for a result opened from History. For a selection on the screen, the PDF is still remembered for its window. (`aba8ce3`)
- [x] **A16. Quod found no paper in Firefox.** Firefox shows other apps its page only while one of them asks for it. Quod now asks while it looks for the paper, and then takes this back, unless VoiceOver or another app had asked before. Local PDFs, a paper on arXiv and an ordinary web page were found, with several tabs and two windows, and right after Firefox started. Other browsers with Firefox's engine, such as Zen, are treated the same way but were not tried. (`e3b12b9`)
- [x] **A17. A picture of the screen that macOS never delivers held up a check forever.** This happens when two programs take pictures at the same moment, and lasts until one of them quits. A check or plot now ends after 8 seconds and says to quit Quod and open it again. If only the picture of the window is missing, Quod goes on without it. Tried with two programs that blocked each other. (`0576e4b`)
- [x] **A18. Paper Memory could mix up two documents.** Web addresses that differ only after the `#`, and windows with the same title, counted as one document. What was remembered from one could be sent with the other, and what the user confirmed for one was taken as confirmed for the other. Addresses such as `#/document/A` are now kept apart. Besides, a remembered quote is used, and sent, only if it stands in the document at hand. What the user confirmed is reused only for a file or a PDF, not where just the text of a window could be read. A file is still known by its path, so another PDF saved under the same name takes over what was confirmed. (`977895d`)
- [x] **A19. It was not said that remembered definitions are sent.** The notice before the first check, Settings and the README now say so. Whoever agreed to the notice before is not asked again. (`977895d`)
- [x] **A20. A plot with Wolfram sometimes hung until its time was over.** Wolfram's kernel locked up with the program that draws for it, in 4 of about 80 tries. It is a fault in Wolfram 15.0 that Quod can not prevent. Quod now notices it after ten seconds, starts a new kernel and draws again, and says so if that locks up too. (`b91fcb6`)

## Documentation

- [x] **T1. The README did not name the Python versions that work.** It now says 3.9 or later, as tested in S1.
- [x] **T2. The README had a placeholder where the demo should be.** It now shows a looping trailer on a made-up paper, with a wrong step, a verified one and two plots. `Scripts/demo/make.sh` makes it again from recorded answers, without asking a model.
- [x] **T3. The README did not say how the two engines differ.** It now recommends Wolfram, calls SymPy experimental and gives the figures. Update them when C1 or C2 is closed.
- [x] **T4. There was no guide for reporting problems.** There are now two issue forms and a [security page](../SECURITY.md). The security page needs D1.
- [x] **T5. The README linked to a finished plan for the architecture.** It is now described in [ARCHITECTURE.md](ARCHITECTURE.md).
- [x] **T6. The README did not say that permissions can be lost when Quod is rebuilt.** Without an Apple Development certificate, macOS asks for them again after every build. It now says so, and how to get a certificate.
