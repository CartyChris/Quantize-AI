#!/usr/bin/env python3
"""Validate Resources/coding_exam.json.

For every task, two programs run in an isolated subprocess (python -I, 5 s timeout):
  (a) reference + tests  -> must pass (exit 0)
  (b) stub + tests       -> must fail (the stub defines the entry to return None,
                            or as an empty class for class tasks)
A task is valid only if (a) passes and (b) fails. Exit status 1 if any task is invalid.

Usage: python3 scripts/validate_exam.py [path/to/coding_exam.json]
"""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_EXAM = ROOT / "Resources" / "coding_exam.json"
REQUIRED = ("id", "tier", "skill", "entry", "prompt", "tests", "reference")
SKILLS = {"strings", "lists", "dicts", "math", "parsing", "algorithms", "recursion",
          "classes", "regex", "dates", "matrices", "graphs"}


def run(code: str):
    """Run code in a fresh isolated interpreter. Returns (ok, last stderr line)."""
    try:
        r = subprocess.run([sys.executable, "-I", "-c", code],
                           capture_output=True, text=True, timeout=5)
    except subprocess.TimeoutExpired:
        return False, "timeout"
    err = r.stderr.strip().splitlines()
    return r.returncode == 0, (err[-1] if err else "")


def stub_for(task) -> str:
    name = task["entry"]
    if task.get("skill") == "classes" or name[:1].isupper():
        return f"class {name}:\n    pass\n"
    return f"def {name}(*args, **kwargs):\n    return None\n"


def check_shape(task, seen_ids):
    missing = [k for k in REQUIRED if k not in task]
    if missing:
        return f"missing fields {missing}"
    if task["id"] in seen_ids:
        return "duplicate id"
    if task["tier"] not in (1, 2, 3):
        return f"bad tier {task['tier']!r}"
    if task["skill"] not in SKILLS:
        return f"bad skill {task['skill']!r}"
    if task["entry"] not in task["prompt"]:
        return "entry name not mentioned in prompt"
    return None


def main() -> int:
    path = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_EXAM
    tasks = json.loads(path.read_text(encoding="utf-8"))
    seen, valid = set(), 0
    tiers = {1: 0, 2: 0, 3: 0}
    for task in tasks:
        tid = task.get("id", "?")
        problem = check_shape(task, seen)
        seen.add(tid)
        if problem:
            print(f"INVALID {tid}: {problem}")
            continue
        ref_ok, ref_err = run(task["reference"] + "\n\n" + task["tests"] + "\n")
        stub_ok, _ = run(stub_for(task) + "\n\n" + task["tests"] + "\n")
        if ref_ok and not stub_ok:
            valid += 1
            tiers[task["tier"]] += 1
            print(f"ok      {tid} tier={task['tier']} {task['skill']:<10} {task['entry']}")
        elif not ref_ok:
            print(f"INVALID {tid}: reference fails tests ({ref_err})")
        else:
            print(f"INVALID {tid}: stub passes tests (tests too weak)")
    print(f"tiers: t1={tiers[1]} t2={tiers[2]} t3={tiers[3]}")
    print(f"VALID {valid}/{len(tasks)}")
    return 0 if valid == len(tasks) and tasks else 1


if __name__ == "__main__":
    sys.exit(main())
