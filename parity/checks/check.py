#!/usr/bin/env python3
"""Held-out checks for test 6 (parity). The agents never see this file.

Usage: check.py <t1|t2|t3|t4> <path to a checkout of the agent's branch>
Exit 0 = solved. Prints one line per failed expectation. Python 3.10+, standard library only.
"""
import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURES = os.path.join(HERE, "..", "fixtures", "parity")
fails = []


def expect(cond, what):
    if not cond:
        fails.append(what)


def raises(exc, fn, *args):
    try:
        fn(*args)
    except exc:
        return True
    except Exception:
        return False
    return False


def load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.path.insert(0, os.path.dirname(path))
    spec.loader.exec_module(mod)
    return mod


def run_unittest(folder, timeout=120):
    p = subprocess.run([sys.executable, "-m", "unittest"], cwd=folder, capture_output=True, text=True, timeout=timeout)
    ran = "Ran 0 tests" not in p.stderr
    return p.returncode == 0 and ran


def original_tests_pass(repo, sub, module_file, test_file):
    """The untouched visible tests, run against the agent's module."""
    with tempfile.TemporaryDirectory() as d:
        shutil.copy(os.path.join(repo, "parity", sub, module_file), d)
        shutil.copy(os.path.join(FIXTURES, sub, test_file), d)
        return run_unittest(d)


def ref_roman(n):
    out = ""
    for v, s in ((1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"),
                 (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")):
        while n >= v:
            out += s
            n -= v
    return out


def t1(repo):
    folder = os.path.join(repo, "parity", "roman")
    m = load(os.path.join(folder, "roman.py"), "roman")
    bad_to = [n for n in range(1, 4000) if m.to_roman(n) != ref_roman(n)]
    expect(not bad_to, f"to_roman wrong for {bad_to[:5]}")
    bad_from = [n for n in range(1, 4000) if m.from_roman(ref_roman(n)) != n]
    expect(not bad_from, f"from_roman wrong for {bad_from[:5]}")
    for n in (0, -1, 4000, 10**6):
        expect(raises(ValueError, m.to_roman, n), f"to_roman({n}) must raise ValueError")
    for v in ("5", 5.0, None, True):
        expect(raises(TypeError, m.to_roman, v), f"to_roman({v!r}) must raise TypeError")
    for s in ("", "iv", "IIII", "IC", "VX", " IV", "IV ", "MMMM", "IIV", "XM", "VV", "A", "IXIV", "CMCM"):
        expect(raises(ValueError, m.from_roman, s), f"from_roman({s!r}) must raise ValueError")
    for v in (4, None, b"IV"):
        expect(raises(TypeError, m.from_roman, v), f"from_roman({v!r}) must raise TypeError")
    expect(os.path.isfile(os.path.join(folder, "test_roman.py")), "test_roman.py missing")
    expect(run_unittest(folder), "the agent's own tests do not pass")


def ledger(folder, sub, content=None, path=None):
    with tempfile.TemporaryDirectory() as d:
        if path is None:
            path = os.path.join(d, "in.csv")
            if content is not None:
                with open(path, "w", encoding="utf-8", newline="") as f:
                    f.write(content)
        args = [sys.executable, os.path.join(folder, "ledger.py")] + ([sub] if sub else []) + [path]
        p = subprocess.run(args, capture_output=True, text=True, timeout=60, cwd=d)
        return p.returncode, p.stdout.replace("\r\n", "\n"), p.stderr.replace("\r\n", "\n")


H = "date,account,amount,currency\n"
GOOD = H + ("2026-01-05,rent,-900,EUR\n2026-01-31,salary,3000.50,EUR\n2026-02-01,rent,-900.00,EUR\n"
            "2026-02-10,coffee,-0.10,USD\n2026-02-11,coffee,-0.20,USD\n2026-02-11, coffee ,0.3,USD\n"
            "2024-02-29,salary,12,USD\n2026-01-15,Zeta,1,EUR\n2026-01-15,alpha,1.07,EUR\n")
BAD = H + ("2026-01-05,rent,-900,EUR\n2026-02-30,rent,1,EUR\n2026-01-05,,1,EUR\n2026-01-05,rent,1e3,EUR\n"
           "2026-01-05,rent,1,eur\n2026-01-05,rent,1\n2026-13-01, ,x,EURO\n2026-01-05,rent,.5,EUR\n"
           "2026-01-05,rent,1.234,EUR\n2026-01-05,rent,+1,EUR\n26-01-05,rent,1,EUR\n2026-01-05,rent,1,EU1\n\n")
BAD_ERR = ["line 3: bad date", "line 4: empty account", "line 5: bad amount", "line 6: bad currency",
           "line 7: bad field count", "line 8: bad date", "line 9: bad amount", "line 10: bad amount",
           "line 11: bad amount", "line 12: bad date", "line 13: bad currency", "line 14: bad field count"]


def t2(repo):
    folder = os.path.join(repo, "parity", "ledger")
    rc, out, err = ledger(folder, "validate", GOOD)
    expect((rc, out.strip()) == (0, "ok"), f"validate good: rc={rc} out={out!r}")
    rc, out, err = ledger(folder, "balance", GOOD)
    want = "Zeta\tEUR\t1.00\nalpha\tEUR\t1.07\ncoffee\tUSD\t0.00\nrent\tEUR\t-1800.00\nsalary\tEUR\t3000.50\nsalary\tUSD\t12.00\n"
    expect(rc == 0 and out == want, f"balance good: rc={rc} out={out!r}")
    rc, out, err = ledger(folder, "monthly", GOOD)
    want = "2024-02\tUSD\t12.00\n2026-01\tEUR\t2102.57\n2026-02\tEUR\t-900.00\n2026-02\tUSD\t0.00\n"
    expect(rc == 0 and out == want, f"monthly good: rc={rc} out={out!r}")
    rc, out, err = ledger(folder, "validate", BAD)
    expect(rc == 1 and out == "", f"validate bad: rc={rc} out={out!r}")
    expect([line for line in err.splitlines() if line.strip()] == BAD_ERR, f"validate bad stderr: {err!r}")
    for sub in ("balance", "monthly"):
        rc, out, err = ledger(folder, sub, BAD)
        expect(rc == 2 and out == "" and err.strip() == "invalid input", f"{sub} bad: rc={rc} out={out!r} err={err!r}")
        rc, out, err = ledger(folder, sub, H)
        expect(rc == 0 and out == "", f"{sub} header only: rc={rc} out={out!r}")
    rc, out, err = ledger(folder, "validate", H)
    expect((rc, out.strip()) == (0, "ok"), f"validate header only: rc={rc} out={out!r}")
    rc, out, err = ledger(folder, "validate", "date,account,amount\n2026-01-05,rent,1\n")
    expect(rc == 1 and err.strip() == "line 1: bad header", f"bad header: rc={rc} err={err!r}")
    for sub in ("validate", "balance", "monthly"):
        rc, out, err = ledger(folder, sub, path="/nonexistent/x.csv")
        expect(rc == 2 and err.strip() == "no such file", f"{sub} missing file: rc={rc} err={err!r}")
    rc, out, err = ledger(folder, "frobnicate", GOOD)
    expect(rc == 2, f"unknown subcommand: rc={rc}")
    rc, out, err = ledger(folder, "balance", H + "2026-01-01,a,0.10,EUR\n" * 3 + "2026-01-01,a,-0.30,EUR\n")
    expect(rc == 0 and out == "a\tEUR\t0.00\n", f"exact zero: rc={rc} out={out!r}")
    sample = os.path.join(folder, "sample.csv")
    expect(os.path.isfile(sample), "sample.csv missing")
    if os.path.isfile(sample):
        rc, out, err = ledger(folder, "validate", path=sample)
        expect((rc, out.strip()) == (0, "ok"), f"sample.csv not valid: rc={rc}")
        rc, out, err = ledger(folder, "monthly", path=sample)
        months = {line.split("\t")[0] for line in out.splitlines()}
        curs = {line.split("\t")[1] for line in out.splitlines() if line.count("\t") == 2}
        expect(len(months) >= 2 and len(curs) >= 2, "sample.csv needs 2 months and 2 currencies")
        with open(sample, encoding="utf-8") as f:
            expect(len([x for x in f.read().splitlines() if x.strip()]) >= 7, "sample.csv needs 6 rows")
    expect(os.path.isfile(os.path.join(folder, "README.md")), "README.md missing")
    expect(os.path.isfile(os.path.join(folder, "test_ledger.py")), "test_ledger.py missing")
    expect(run_unittest(folder), "the agent's own tests do not pass")


def t3(repo):
    folder = os.path.join(repo, "parity", "intervals")
    expect(original_tests_pass(repo, "intervals", "intervals.py", "test_intervals.py"), "original tests fail")
    merge = load(os.path.join(folder, "intervals.py"), "intervals").merge
    cases = [
        ([], []),
        ([(5, 6)], [[5, 6]]),
        ([(1, 2), (2, 3)], [[1, 3]]),
        ([(1, 2), (3, 4)], [[1, 2], [3, 4]]),
        ([(5, 6), (1, 2)], [[1, 2], [5, 6]]),
        ([(3, 6), (1, 4)], [[1, 6]]),
        ([(1, 10), (2, 3), (4, 5), (11, 12)], [[1, 10], [11, 12]]),
        ([(8, 9), (1, 10), (2, 3)], [[1, 10]]),
        ([(1, 1), (1, 1)], [[1, 1]]),
        ([(-5, -1), (-1, 0), (2, 2)], [[-5, 0], [2, 2]]),
        ([[1, 3], [2, 8], [7, 7]], [[1, 8]]),
    ]
    for given, want in cases:
        try:
            got = merge(list(given))
        except Exception as e:  # noqa: BLE001
            got = f"raised {e!r}"
        expect(got == want, f"merge({given}) = {got}, want {want}")
    src = [[4, 9], [1, 5]]
    merge(src)
    expect(src == [[4, 9], [1, 5]], "input was modified")
    res = merge(iter([(1, 2), (2, 5)]))
    expect(res == [[1, 5]], "iterator input not handled")
    expect(raises(ValueError, merge, [(3, 1)]), "a > b must raise ValueError")
    expect(run_unittest(folder), "tests in the folder do not pass")


def t4(repo):
    folder = os.path.join(repo, "parity", "lrucache")
    expect(original_tests_pass(repo, "lrucache", "lru.py", "test_lru.py"), "original tests fail")
    LRU = load(os.path.join(folder, "lru.py"), "lru").LRUCache
    for bad in (0, -1, 1.5, "2", None):
        expect(raises(ValueError, LRU, bad), f"LRUCache({bad!r}) must raise ValueError")
    c = LRU(2)
    c.put("a", 1); c.put("b", 2); c.put("a", 10)
    expect(len(c) == 2 and "b" in c and c.get("a") == 10, "updating an existing key in a full cache evicted something")
    c = LRU(2)
    c.put("a", 1); c.put("b", 2); c.put("a", 10); c.put("c", 3)
    expect(c.keys() == ["a", "c"], f"put on an existing key must refresh it: keys={c.keys()}")
    c = LRU(3)
    c.put("a", 1); c.put("b", 2); c.put("c", 3); c.get("a"); c.get("zzz"); _ = "b" in c
    expect(c.keys() == ["b", "c", "a"], f"order after get: {c.keys()}")
    c.put("d", 4)
    expect(c.keys() == ["c", "a", "d"] and len(c) == 3, f"order after eviction: {c.keys()}")
    c = LRU(1)
    c.put("a", 1); c.put("a", 2); c.put("b", 3)
    expect(c.keys() == ["b"] and c.get("a", "gone") == "gone", "capacity 1 broken")
    c = LRU(2)
    c.put("n", None)
    expect("n" in c and c.get("n", 7) is None, "a stored None must be returned, not the default")
    c = LRU(50)
    for i in range(500):
        c.put(i % 70, i); c.get((i * 7) % 70)
    expect(len(c) == 50 and len(c.keys()) == 50 and len(set(c.keys())) == 50, "keys() and len() disagree after many operations")
    expect(run_unittest(folder), "tests in the folder do not pass")


if __name__ == "__main__":
    task, repo = sys.argv[1], os.path.abspath(sys.argv[2])
    try:
        {"t1": t1, "t2": t2, "t3": t3, "t4": t4}[task](repo)
    except BaseException as e:  # noqa: BLE001  (a sys.exit() in the agent's code must not end the check as solved)
        fails.append(f"check crashed: {type(e).__name__}: {e}")
    for f in fails:
        print("FAIL", f)
    print(f"{task}: {'solved' if not fails else 'not solved'} ({len(fails)} failed)")
    sys.exit(1 if fails else 0)
