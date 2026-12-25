#!/usr/bin/env python3
"""Tests Quod on equations from real papers. A model reads each equation once; its answer is kept and can then be checked again, for free,
whenever the checker changes.

  papers.py list                      what there is, and what has been recorded
  papers.py crops                     PaperTests/crops.html, to see that each box holds its equation
  papers.py record [names] --yes      asks the model for equations with no recording, or one made with older instructions (--again: all).
                                      Each takes one to three requests, on your plan or API key. Without --yes it only says how many.
  papers.py replay [names] [--sympy]  checks the recorded answers again, and false versions of every step: a wrong factor, and, where the
                                      step has one to change, a wrong sign, a wrong limit of a sum or an integral, and the other branch of
                                      a root. Without names also the identities in Scripts/textbook.json. Asks no model. Uses Wolfram, and
                                      writes report.md and results.json; with --sympy, SymPy, report-sympy.md and results-sympy.json.
                                      Without names the counts also go into docs/benchmark.json.

PaperTests/cases.json lists the equations: name, paper (a PDF on this Mac), page, box (x, y, width, height as fractions of the page from
its top left), maths, and expected (holds, fails or defines). QUOD_MODEL chooses the model, codex:gpt-6.1-terra unless set."""
import copy, json, os, re, subprocess, sys, time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
HOME = os.path.join(ROOT, "PaperTests")
TOOL = os.path.join(ROOT, ".build/debug/quodcheck")
PASS = {"verified", "numeric", "approximate", "byDefinition"}
# What becomes of a step that gets no verdict though it should.
MISSING = {"not run", "no verdict"}
TITLE = {"verified": "Verified", "numeric": "Numerically Consistent", "approximate": "Approximation", "byDefinition": "True by Definition", "definition": "Only a Definition",
         "conditional": "Conditional", "needsContext": "Missing Context", "unchecked": "Could Not Check", "wrong": "Does Not Hold"}

def tape(name): return os.path.join(HOME, "recordings", name + ".json")
def load(path, other=None): return json.load(open(path)) if os.path.exists(path) else other
def save(path, value):
    with open(path, "w") as file: json.dump(value, file, ensure_ascii=False, indent=1)
def current_prompt():
    save(os.path.join(HOME, "work-empty.json"), [])
    return subprocess.run([TOOL, "--replay", HOME + "/work-empty.json", HOME + "/work-empty-out.json"], capture_output=True, text=True, timeout=60).stdout.strip()

def record(cases, again, sure):
    provider, _, model = os.environ.get("QUOD_MODEL", "codex:gpt-6.1-terra").partition(":")
    if provider == "claude": sys.exit("Claude is not used for Quod's tests.")
    prompt = current_prompt()
    wanted = [c for c in cases if again or (load(tape(c["name"])) or {}).get("prompt") != prompt]
    print(f"{len(wanted)} of {len(cases)} equations to ask {model} about, one to three requests each.")
    if not wanted or not sure: return
    def ask(case):
        start, new = time.time(), tape(case["name"]) + ".new"
        try:
            run = subprocess.run([TOOL, os.path.expanduser(case["paper"]), str(case["page"]), ",".join(map(str, case["box"])), provider, model], capture_output=True, text=True,
                                 timeout=600, env={**os.environ, "QUOD_RECORD": new, "QUOD_EFFORT": os.environ.get("QUOD_EFFORT", "medium"), "QUOD_BACKEND": "wolfram"})
            said = (run.stdout + run.stderr).strip().split("\n")[-1]
        except subprocess.TimeoutExpired: said = "no answer within ten minutes"
        # An earlier recording is replaced only once there is a new one.
        if os.path.exists(new): os.replace(new, tape(case["name"])); said = "recorded"
        return case["name"], said, time.time() - start
    with ThreadPoolExecutor(4) as pool:
        for name, said, seconds in pool.map(ask, wanted): print(f"  {name:28}{said[:110]}  {seconds:.0f}s", flush=True)

def wrong_factor(step):
    """The right side times 3/2, and 1 more where it may be zero; a comparison turned round."""
    right, claim = (step.get("right_wl") or "").strip(), (step.get("claim_wl") or "").strip()
    if (step.get("left_wl") or "").strip() and right:
        return {**step, "right_wl": "1" if right in ("0", "0.") else f"(3/2) ({right})" + (" + 1" if re.search(r"\b(Tr|Det)\[", right) and "IdentityMatrix" not in right else "")}
    if len(re.findall(r">=|<=|(?<![-:|<>=])>(?!=)|<(?![>|=])", claim)) == 1 and "||" not in claim and "&&" not in claim:
        return {**step, "claim_wl": re.sub(r">=|<=|(?<![-:|<>=])>(?!=)|<(?![>|=])", lambda m: {">=": "<", "<=": ">", ">": "<=", "<": ">="}[m.group()], claim)}
    return None

SUMS = ("Sum", "Product", "Integrate")
def places(code):
    """Each character that is not in quotes, with what it stands in, from the outside in: the name of a function, or the bracket itself."""
    heads, quoted = [], False
    for at, sign in enumerate(code):
        if sign == '"': quoted = not quoted
        if quoted: continue
        if sign in "[({":
            name = re.search(r"\\?[A-Za-z]*$", code[:at]).group() if sign == "[" else ""
            heads.append(name or sign)
        yield at, sign, tuple(heads)
        if sign in "])}": heads.pop()

def groups(code):
    """Each pair of brackets: where it opens and closes, what it stands in with itself as the last, and its commas."""
    found, still_open = [], []
    for at, sign, heads in places(code):
        if sign in "[({": still_open.append((len(found), [])); found.append((at, heads))
        elif sign == "," and still_open: still_open[-1][1].append(at)
        elif sign in "])}": number, commas = still_open.pop(); found[number] = (found[number][0], at, heads, commas)
    return found

def wrong_sign(step):
    """One sign of the right side turned round: the outermost plus or minus between two terms, and the last of these. Else the first minus
    in front of something is left out, and else the whole side gets one. Not in indices or limits, and not in front of a root."""
    right = (step.get("right_wl") or "").strip()
    if not (step.get("left_wl") or "").strip() or right in ("", "0", "0."): return None
    between, front = [], []
    for at, sign, heads in places(right):
        if sign not in "+-" or right[at + 1:at + 2] == ">" or {"Subscript", "Superscript", "\\"} & set(heads) or any(a in SUMS and b == "{" for a, b in zip(heads, heads[1:])): continue
        if right[at + 1:].lstrip().startswith("Sqrt["): continue
        if re.search(r"[\w\])}\"']\s*$", right[:at]): between.append((len(heads), -at))
        elif sign == "-": front.append(at)
    if between:
        at = -min(between)[1]
        return {**step, "right_wl": right[:at] + {"+": "-", "-": "+"}[right[at]] + right[at + 1:]}
    return {**step, "right_wl": right[:front[0]] + right[front[0] + 1:] if front else f"-({right})"}

def wrong_limit(step):
    """A sum or product that starts one term late, or an integral over the first half of its range (from 1 on, if it has no end). On the
    right side, or else on the left."""
    if not (step.get("left_wl") or "").strip() or not (step.get("right_wl") or "").strip(): return None
    for side in ("right_wl", "left_wl"):
        code = step[side]
        for start, end, heads, commas in groups(code):
            if heads[-1] != "{" or heads[-2:-1] not in [(h,) for h in SUMS] or len(commas) != 2: continue
            name, low, high = (code[a + 1:b].strip() for a, b in zip([start, *commas], [*commas, end]))
            if heads[-2] == "Integrate" and "Infinity" not in low + high: high = f"(({low}) + ({high}))/2"
            else: low = str(int(low) + 1) if re.fullmatch(r"-?\d+", low) else f"({low}) + 1"
            return {**step, side: code[:start] + f"{{{name}, {low}, {high}}}" + code[end + 1:]}
    return None

def wrong_root(step):
    """The first square root of the right side with the other sign."""
    right = step.get("right_wl") or ""
    if not (step.get("left_wl") or "").strip(): return None
    for start, end, heads, _ in groups(right):
        if heads[-1] == "Sqrt": return {**step, "right_wl": right[:start - 4] + "(-" + right[start - 4:end + 1] + ")" + right[end + 1:]}
    return None

# Each kind of false step, with what makes a step false in this way, or gives nothing where the step has nothing of the kind.
KINDS = {"factor": wrong_factor, "sign": wrong_sign, "limits": wrong_limit, "root": wrong_root}
NAMES = {"factor": "a wrong factor", "sign": "a wrong sign", "limits": "wrong limits", "root": "the other branch of a root"}

def steps_of(recording, result):
    """The steps of the answer that was checked. An answer before the last may do by now."""
    return recording["answers"][((result or {}).get("answers") or len(recording["answers"])) - 1].get("steps") or []

def falsified(recording, kind="factor"):
    """The recording and the same with false steps, in each answer, whichever will be checked. With a wrong factor all steps are kept, also
    those that can not be made false. For the other kinds, both have only the steps that can."""
    made, plain = copy.deepcopy(recording), copy.deepcopy(recording)
    for false, true in zip(made["answers"], plain["answers"]):
        pairs = [(KINDS[kind](s), s) for s in true.get("steps") or []]
        if kind != "factor": pairs = [(f, s) for f, s in pairs if f]
        false["steps"], true["steps"] = [f or s for f, s in pairs], [s for _, s in pairs]
    return plain, made

def side_by_side(recording, made, result):
    """A recording that asks whether the sides that were changed are the same as before after all, as 3/2 of a zero in disguise is. Only for
    steps that were not called false. Also gives the numbers of these steps, in order."""
    verdicts = {r["step"]["id"]: r["verdict"] for r in ((result or {}).get("report") or {}).get("results", [])}
    asked = [(n, s, f, side) for n, (s, f) in enumerate(zip(steps_of(recording, result), steps_of(made, result)), 1) if verdicts.get(n, "wrong") != "wrong"
             for side in ("left_wl", "right_wl") if f.get(side) != s.get(side)]
    answer = {**recording["answers"][((result or {}).get("answers") or len(recording["answers"])) - 1],
              "steps": [{**s, "left_wl": s[side], "right_wl": f[side], "claim_wl": "", "equations": []} for _, s, f, side in asked]}
    return {**recording, "answers": [answer]}, [n for n, *_ in asked]

def tally(names, recorded, results, same={}):
    """What became of every step that was to be tried: (name, number, kind) for each, so that none can go missing. The kinds are a verdict,
    'not run' (the check ended with an error or gave nothing), 'no verdict' (it ended without this step), 'unchanged' (the false version
    says the same as the true one) and 'no false version'. With `same`, the numbers of the unchanged steps by name, the steps are false ones."""
    trials = []
    for name in names:
        result = results.get(name)
        verdicts = {r["step"]["id"]: r["verdict"] for r in ((result or {}).get("report") or {}).get("results", [])}
        for number, step in enumerate(steps_of(recorded[name], result), 1):
            if same is not None and not wrong_factor(step): kind = "no false version"
            elif not (result or {}).get("report"): kind = "not run"
            elif number not in verdicts: kind = "no verdict"
            elif same is not None and number in same.get(name, ()): kind = "unchanged"
            else: kind = verdicts[number]
            trials.append((name, number, kind))
        # A verdict on a step that was never asked for would be counted nowhere.
        extra = set(verdicts) - set(range(1, len(steps_of(recorded[name], result)) + 1))
        if extra: sys.exit(f"{name} has verdicts on steps that are not in its recording: {sorted(extra)}")
    return trials

def counted(trials):
    """How often each kind came up, with the largest first. The numbers add up to the trials."""
    kinds = Counter(kind for _, _, kind in trials)
    assert sum(kinds.values()) == len(trials)
    return dict(kinds.most_common())

def textbook(prompt, side):
    """The identities in textbook.json as recordings, with their `right` or their `false` side. They were written by hand, not read by a model.
    What is given counts as part of the selection, so that no quote is looked for. A relation (with = in front) is what a step is solved from."""
    made = {}
    for entry in load(os.path.join(ROOT, "Scripts", "textbook.json")):
        given = [dict(id=f"g{n}", kind="relation" if g[0] == "=" else "domain", wolfram=g.lstrip("="), latex=g.lstrip("="), symbol_wl="", parameters=[], quote="", page=None, source="selection")
                 for n, g in enumerate(entry["given"], 1)]
        step = dict(operation=entry["name"], left_wl=entry["left"], right_wl=entry[side], claim_wl="", uses=[g["id"] for g in given], note="", is_approximation=False, tolerance=None,
                    equations=[g["id"] for g in given if g["kind"] == "relation"])
        made[f"{entry['kind']}: {entry['name']}"] = dict(model="none", prompt=prompt, answers=[dict(latex=[entry["name"]], context=given, steps=[step], missing=[], defines="", problem="", need_pages=[])])
    return made

def run(jobs, label, engine):
    """Two at a time, since a Wolfram licence often allows two kernels. Equations of one paper stay together, so it is opened once."""
    jobs = sorted(jobs, key=lambda j: j["paper"]); halves = [[], []]
    for paper in dict.fromkeys(j["paper"] for j in jobs): min(halves, key=len).extend(j for j in jobs if j["paper"] == paper)
    def one(index):
        if not halves[index]: return []
        source, result = f"{HOME}/work-{engine}-{label}-{index}.json", f"{HOME}/work-{engine}-{label}-{index}-out.json"
        save(source, halves[index])
        if os.path.exists(result): os.remove(result)
        # What it wrote before it stopped still counts, and the rest is counted as not run.
        try:
            done = subprocess.run([TOOL, "--replay", source, result, engine], capture_output=True, text=True, timeout=1800)
            if done.returncode: print("quodcheck stopped:", done.stderr[-300:])
        except subprocess.TimeoutExpired: print("quodcheck was stopped after half an hour.")
        return load(result, [])
    with ThreadPoolExecutor(2) as pool: return {r["name"]: r for part in pool.map(one, range(2)) for r in part}

def issues(case, recording, result, prompt):
    """What is wrong with one equation, as (kind, words). Kinds are in the order in which they matter."""
    found = []; name = case["name"]
    if recording["prompt"] != prompt: found.append(("old recording", "made with other instructions than the present ones"))
    if not result: return found + [("stopped", "no result")]
    if result.get("error"): return found + [("model asked again" if "asked again" in result["error"] else "stopped", result["error"][:400])]
    report, answer = result["report"], recording["answers"][(result.get("answers") or len(recording["answers"])) - 1]
    verdicts = [r["verdict"] for r in report["results"]]
    for r in report["results"]:
        what = f"step {r['step']['id']}: {r['finding'][:260]}"
        if case["expected"] == "holds" and r["verdict"] in ("wrong", "needsContext"): found.append(("false alarm", what))
        if r["verdict"] == "unchecked": found.append(("not checked", what))
        if case["expected"] == "holds" and r["verdict"] == "conditional": found.append(("conditional", what))
    if case["expected"] == "fails" and not set(verdicts) & {"wrong", "needsContext", "conditional"}: found.append(("false pass", f"known to be false, came out as {[TITLE[v] for v in verdicts]}"))
    if case["expected"] != "defines" and not verdicts: found.append(("no step", report["plan"].get("defines") or "the model found nothing to check"))
    if report.get("page") != case["page"]: found.append(("wrong page", f"found {report.get('page')}, is {case['page']}"))
    grounding = {c["id"]: c["grounding"] for c in report["plan"]["context"]}
    for item in answer.get("context") or []:
        quote, place = item.get("quote") or "", grounding.get(item.get("id"))
        if quote and item.get("source") != "inferred" and place is not None and "notFound" in place: found.append(("quote not found", f"{item['wolfram'][:70]}: \"{quote[:140]}\""))
    for m in report["plan"]["missing"]:
        if "in words" in m["why"]: found.append(("prose", m["latex"]))
    shown = list(report.get("shown", {}).values()) + [r.get(k) or "" for r in report["results"] for k in ("readLeft", "readRight")]
    for tex in dict.fromkeys(t for t in shown if re.search(r"\\text\{[^}]*\$", t)): found.append(("display", tex[:140]))
    if result["seconds"] > 30: found.append(("slow", f"{result['seconds']:.0f} s"))
    return found

def summarise(engine, cases, recorded, unrecorded, prompt, results, true_kinds, false_kinds, others):
    """Puts the counts of a whole run into docs/benchmark.json, which can be shared: it names no paper and quotes nothing."""
    def git(*words): return subprocess.run(["git", "-C", ROOT, *words], capture_output=True, text=True).stdout.strip()
    path = os.path.join(ROOT, "docs", "benchmark.json")
    save(path, {**load(path, {}), engine: {
        "date": time.strftime("%Y-%m-%d"), "revision": git("rev-parse", "--short", "HEAD") + (" with changes" if git("status", "--porcelain", "--", "Sources", "Scripts") else ""),
        "engines": sorted({r["report"]["kernel"] for r in results.values() if (r.get("report") or {}).get("kernel")}),
        "models": sorted({recorded[c["name"]]["model"] for c in cases}), "presentPrompt": prompt,
        "equationsByPrompt": dict(Counter(recorded[c["name"]]["prompt"] for c in cases)),
        "equations": len(cases), "equationsWithoutRecording": unrecorded, "trueSteps": {"all": sum(true_kinds.values()), **true_kinds}, "falseSteps": {"all": sum(false_kinds.values()), **false_kinds},
        **{key: {kind: {"all": sum(kinds.values()), **kinds} for kind, kinds in part.items()} for key, part in others.items()}}})

def replay(cases, engine="wolfram", whole=False):
    # Each engine keeps its own results, so that one is never compared with the other.
    end = "" if engine == "wolfram" else "-" + engine
    start, prompt = time.time(), current_prompt()
    recorded = {c["name"]: load(tape(c["name"])) for c in cases}
    cases = [c for c in cases if recorded[c["name"]]]
    unrecorded = len(recorded) - len(cases)
    if not cases: return print("Nothing has been recorded yet.")
    def job(case, recording): return dict(name=case["name"], paper=os.path.expanduser(case["paper"]), page=case["page"], box=case["box"], recording=recording)
    true = run([job(c, recorded[c["name"]]) for c in cases], "true", engine)
    to_fail = [c for c in cases if c["expected"] != "fails"]
    def tried(kind):
        """What became of the false steps of one kind, and the recordings that they stood in."""
        both = {c["name"]: falsified(recorded[c["name"]], kind) for c in to_fail}
        chosen = [c for c in to_fail if any(a["steps"] for a in both[c["name"]][1]["answers"])]
        plain, made = ({name: pair[k] for name, pair in both.items()} for k in (0, 1))
        false = run([job(c, made[c["name"]]) for c in chosen], kind, engine)
        # Whether each false version that was not called false says something else than the true one.
        pairs = {c["name"]: side_by_side(plain[c["name"]], made[c["name"]], false.get(c["name"])) for c in chosen}
        compared = run([job(c, pairs[c["name"]][0]) for c in chosen if pairs[c["name"]][1]], "same", engine)
        same = {name: {asked[r["step"]["id"] - 1] for r in ((compared.get(name) or {}).get("report") or {}).get("results", []) if r["verdict"] in ("verified", "numeric")}
                for name, (_, asked) in pairs.items()}
        return tally([c["name"] for c in chosen], plain, false, same), made, false
    tried_true = tally([c["name"] for c in cases if c["expected"] == "holds"], recorded, true, None)
    trials = {kind: tried(kind) for kind in KINDS}
    book = {}
    if whole:
        page = dict(paper=os.path.join(ROOT, "TestPapers", "plot-test.pdf"), page=1, box=[0.1, 0.1, 0.8, 0.2])
        for side in ("right", "false"):
            made = textbook(prompt, side)
            results = run([dict(name=name, recording=recording, **page) for name, recording in made.items()], "textbook-" + side, engine)
            book[side] = tally(list(made), made, results, None)
    lines_open = []
    before, summary, lines, kinds = load(f"{HOME}/results{end}.json", {}), {}, [], Counter()
    for case in cases:
        name = case["name"]; result = true.get(name); report = (result or {}).get("report") or {}
        found = issues(case, recorded[name], result, prompt)
        for error, (tried_false, made, false) in trials.items():
            for _, number, kind in (t for t in tried_false if t[0] == name):
                step = steps_of(made[name], false.get(name))[number - 1]
                words = f"{NAMES[error]}: {step.get('claim_wl') or step['left_wl'] + ' == ' + step['right_wl']}"
                if kind in PASS: found.insert(0, ("false version passed", words[:400]))
                elif kind in MISSING: found.append((f"false version {kind}", words[:200] + f" {((false.get(name) or {}).get('error') or '')[:200]}"))
                elif kind != "wrong": lines_open.append(f"- {TITLE.get(kind, kind)}: {name}, {words[:300]}")
        for _, number, kind in (t for t in tried_true if t[0] == name):
            if kind in MISSING: found.append((kind, f"step {number}"))
        verdicts = [r["verdict"] for r in report.get("results", [])]
        old = before.get(name, {}).get("verdicts")
        if old is not None and old != verdicts: found.insert(0, ("changed", f"was {[TITLE[v] for v in old]}"))
        summary[name] = dict(verdicts=verdicts, issues=found); kinds.update({k for k, _ in found})
        lines.append(f"\n## {name}\n{case['maths']}, page {case['page']} of {os.path.basename(case['paper'])}, expected: {case['expected']}. {case.get('note', '')}\n\n"
                     f"**{', '.join(TITLE[v] for v in verdicts) or 'No step'}** in {(result or {}).get('seconds', 0):.1f} s\n" + "".join(f"\n- {k}: {w}" for k, w in found) + "\n")
        print(f"{name:28}{', '.join(TITLE[v] for v in verdicts)[:70] or 'no step':72}{'; '.join(dict.fromkeys(k for k, _ in found))}")
    true_kinds, false_kinds = counted(tried_true), {kind: counted(t[0]) for kind, t in trials.items()}
    def said(kinds): return ", ".join(f"{n} {TITLE.get(k, k)}" for k, n in kinds.items()) or "none"
    def outcome(kinds):
        did = {k: n for k, n in kinds.items() if k in TITLE}
        rest = {k: n for k, n in kinds.items() if k not in TITLE}
        return f"{sum(did.values())} were tried: {said(did)}. {sum(n for k, n in did.items() if k in PASS)} passed." + (f" Not tried: {said(rest)}." if rest else "")
    by_error = {side: {error: counted([t for t in told if t[0].startswith(error + ":")]) for error in KINDS if error != "factor"} for side, told in book.items()}
    head = [f"{len(cases)} equations, and {unrecorded} more without a recording. Of {len(tried_true)} steps that should hold: {said(true_kinds)}.",
            *(f"Of {sum(kinds.values())} steps with {NAMES[error]}, {outcome(kinds)}" for error, kinds in false_kinds.items()),
            *(f"Textbook, {error}, {'as it is' if side == 'right' else 'made false'}: {said(kinds)}." for side, part in by_error.items() for error, kinds in part.items()),
            "Equations with each kind of issue: " + (", ".join(f"{k} {n}" for k, n in kinds.most_common()) or "none") + "."]
    if whole: summarise(engine, cases, recorded, unrecorded, prompt, true, true_kinds, false_kinds["factor"], {"falseStepsOfOtherKinds": {k: v for k, v in false_kinds.items() if k != "factor"},
                                              "textbookTrue": by_error["right"], "textbookFalse": by_error["false"]})
    # A run on a few equations leaves the others' results in place.
    save(f"{HOME}/results{end}.json", {**before, **summary})
    open(f"{HOME}/report{end}.md", "w").write(f"# Quod on real papers, checked with {'SymPy' if end else 'Wolfram'}\n\n" + "\n".join("- " + h for h in head) + "\n" + "".join(lines)
                                             + "\n## False versions that were not called false\n" + "\n".join(lines_open)
                                             + "\n\n## Textbook\n" + "\n".join(f"- {'as it is' if side == 'right' else 'made false'}: {name}: {TITLE.get(kind, kind)}" for side, told in book.items() for name, _, kind in told) + "\n")
    print("\n" + "\n".join(head) + f"\n{time.time() - start:.0f} s, no model asked. Details: PaperTests/report{end}.md")

if __name__ == "__main__":
    options = [a for a in sys.argv[2:] if a.startswith("--")]; names = [a for a in sys.argv[2:] if not a.startswith("--")]
    cases = [c for c in json.load(open(HOME + "/cases.json")) if not names or any(n in c["name"] for n in names)]
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command == "list":
        for c in cases: print(f"{'recorded' if os.path.exists(tape(c['name'])) else '-':10}{c['name']:28}{c['expected']:9}{c['maths']}")
    elif command == "crops":
        for c in cases: subprocess.run([TOOL, "--crop", os.path.expanduser(c["paper"]), str(c["page"]), ",".join(map(str, c["box"])), f"{HOME}/crops/{c['name']}.png"], check=True, capture_output=True)
        open(HOME + "/crops.html", "w").write("".join(f"<p>{c['name']}<br><img style='max-width:700px' src='crops/{c['name']}.png'></p>" for c in cases))
    elif command == "record": record(cases, "--again" in options, "--yes" in options)
    elif command == "replay": replay(cases, "sympy" if "--sympy" in options else "wolfram", whole=not names)
    else: print(__doc__)
