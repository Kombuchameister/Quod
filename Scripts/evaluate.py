#!/usr/bin/env python3
"""Runs quodcheck on the test paper's steps, a few at a time, and compares the verdicts with what is known.
Usage: evaluate.py <folder with paper.pdf and cases.json> <provider> [part of a case's name]. It asks a model once or twice for each case, which counts against your plan or API key."""
import json, os, re, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
folder = sys.argv[1]; provider = sys.argv[2]; only = sys.argv[3] if len(sys.argv) > 3 else ""
tool = os.path.join(os.path.dirname(__file__), "../.build/debug/quodcheck")
PASS = {"VERIFIED", "NUMERICALLY CONSISTENT", "HOLDS AS AN APPROXIMATION"}
def run(case):
    start = time.time()
    p = subprocess.run([tool, folder + "/paper.pdf", str(case["page"]), ",".join(map(str, case["box"])), provider], capture_output=True, text=True, timeout=400)
    found = re.search(r"^([A-Z' ]+?)  page (\S+)", p.stdout, re.M)
    verdict, page = (found.group(1), found.group(2)) if found else ("FAILED", "?")
    open(f"{folder}/out-{case['name']}.txt", "w").write(p.stdout + p.stderr)
    return case, verdict, page, time.time() - start
cases = [c for c in json.load(open(folder + "/cases.json")) if only in c["name"]]
false_pass = false_alarm = undecided = pages = 0
start = time.time()
with ThreadPoolExecutor(6) as pool:
    for case, verdict, page, seconds in pool.map(run, cases):
        passed, wrong = verdict in PASS, verdict == "DOES NOT HOLD"
        good = passed if case["expected"] == "holds" else wrong
        mark = "ok" if good else "FALSE PASS" if passed else "FALSE ALARM" if wrong else "undecided"
        false_pass += mark == "FALSE PASS"; false_alarm += mark == "FALSE ALARM"; undecided += mark == "undecided"; pages += page == str(case["page"])
        print(f"{case['name']:26}{case['expected']:7}{verdict:28}{mark:12}{seconds:5.0f}s", flush=True)
n = len(cases)
print(f"{n - false_pass - false_alarm - undecided}/{n} right, {false_pass} false passes, {false_alarm} false alarms, {undecided} undecided; page found {pages}/{n}; {time.time() - start:.0f}s")
