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
| Distribution | D1 | D6 | |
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
- [ ] **D6. The tests have not yet run on GitHub.** `.github/workflows/tests.yml` starts them on every push, with SymPy on Python 3.9 and 3.13. The first two tries on 2026-12-25 got no Mac from GitHub, which had too few. A rehearsal on this Mac, without Wolfram and on Python 3.9, passes.
  *Done when:* they have passed on GitHub.
- [x] **D7. There was no way to learn of a new version.** The README now says how to update and how to follow releases on GitHub.
- [x] **D8. The engines' sandbox uses `sandbox-exec`,** which Apple has marked as deprecated. There is now a [tested plan](ARCHITECTURE.md#if-macos-drops-sandbox-exec) for replacing it. If the tool is missing, Quod says so and runs nothing.
- [x] **D9. Every commit shows the author's email address.** Decided: it stays, and the history is not rewritten.

## App

- [x] **A1. There was no app icon.** Fixed: `Scripts/make_icon.swift` draws one, a Q whose tail is the square that ends a proof, and `build.sh` puts it in the bundle. The menu bar shows the same mark in one colour.
- [x] **A2. Nothing in the app said what is sent before the first check.** It now says so once for each provider, names who receives it, and sends nothing if the answer is no.
- [x] **A3. There was no About window.** The menu now has one, with the version, the license and where to report a problem.
- [ ] **A4. The live app has not been tested as a whole since the latest changes to the checker.** The list is in [LIVE_TESTS.md](LIVE_TESTS.md). Done so far: Quod finds and reads the sample page in Preview, Safari and Chrome. Open: Firefox, where the one try found no paper, Zotero, Skim, two displays, light mode, and everything that needs a model request.
  *Done when:* the whole list has been gone through.
- [ ] **A5. Use with VoiceOver has not been tried by ear.** Low priority: take it after the other entries under Later. The selection can now be made with the keyboard, results are announced, and a test checks that every control in the result window and the setup guide has a name.
  *Done when:* a check has been made, read and corrected with VoiceOver on (step 8 of [LIVE_TESTS.md](LIVE_TESTS.md)).
- [x] **A6. Messages had contractions.** Decided: Quod shows none. A test keeps them out. The instructions for the model still have some, since changing those would make every recording outdated.

## Documentation

- [x] **T1. The README did not name the Python versions that work.** It now says 3.9 or later, as tested in S1.
- [x] **T2. The README had a placeholder where the demo should be.** It now shows a looping trailer on a made-up paper, with a wrong step, a verified one and two plots. `Scripts/demo/make.sh` makes it again from recorded answers, without asking a model.
- [x] **T3. The README did not say how the two engines differ.** It now recommends Wolfram, calls SymPy experimental and gives the figures. Update them when C1 or C2 is closed.
- [x] **T4. There was no guide for reporting problems.** There are now two issue forms and a [security page](../SECURITY.md). The security page needs D1.
- [x] **T5. The README linked to a finished plan for the architecture.** It is now described in [ARCHITECTURE.md](ARCHITECTURE.md).
- [x] **T6. The README did not say that permissions can be lost when Quod is rebuilt.** Without an Apple Development certificate, macOS asks for them again after every build. It now says so, and how to get a certificate.
