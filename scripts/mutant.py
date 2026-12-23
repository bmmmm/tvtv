#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""One mutant: read its line, apply it to the tree here, run its bats file, say the verdict.

scripts/mutants.sh runs this in the test image, a container per mutant; the format of the lists and
the verdicts are explained there. Never run "try" in a working tree: it changes the file for good.

  mutant.py list [area | area:line]...   the mutants, "<area>:<line> TAB <expected verdict>" each;
                                         exit 2 and the reasons if a list cannot be used
  mutant.py try <area>:<line>            the output of make and bats, then as the last line
                                         "verdict TAB <verdict> TAB <why>"

MUTANT_SECS (default 600) is the time make and bats may take, each.
"""
import os
import pathlib
import re
import signal
import subprocess
import sys

LISTS = pathlib.Path("tests/mutants")
SECS = float(os.environ.get("MUTANT_SECS", "600"))
# what the image has built already: made again after a mutant in it
TARGETS = ["bc101", "tvctl", "build/preview", "fonts/big.psf", "fonts/small.psf"]
# bats reports these as "not ok" too, but no test was judged
FIXTURE = {"setup_file failed", "teardown_file failed", "bats-gather-tests"}


class Broken(Exception):
    """No verdict of a test was reached; the text says why."""


def unescape(text):
    r"""\t, \n and \\ in a field; any other backslash is a mistake."""
    if re.search(r"\\(?![tn])", text.replace("\\\\", "")):
        raise ValueError(r"a backslash is written \\, a tab \t, a newline \n")
    return re.sub(r"\\(.)", lambda m: {"t": "\t", "n": "\n", "\\": "\\"}[m[1]], text)


def read_list(area):
    """The mutants of tests/mutants/<area>.tsv by line number, and what is wrong with the file."""
    path = LISTS / f"{area}.tsv"
    mutants, errors = {}, []
    if not pathlib.Path(f"tests/{area}.bats").is_file():
        errors.append(f"{path}: no tests/{area}.bats to catch them")
    if not path.is_file():
        return mutants, errors + [f"{path}: no such list"]
    for number, line in enumerate(path.read_text(encoding="utf-8").split("\n"), 1):
        if not line.strip() or line.startswith("#"):
            continue
        fields = line.split("\t")
        try:
            if len(fields) != 6:
                raise ValueError(f"{len(fields)} fields, not 6")
            expect, file, old, new, tests, reason = fields
            if expect not in ("killed", "SURVIVED"):
                raise ValueError(f"expects {expect!r}, not killed or SURVIVED")
            if not file or not old or not reason.strip():
                raise ValueError("file, old and reason must not be empty")
            red = {name.strip() for name in tests.split("|")} if tests != "-" else set()
            if bool(red) != (expect == "killed") or "" in red:
                raise ValueError("killed takes the names of the tests that go red, | between them; SURVIVED takes -")
            old, new = unescape(old), unescape(new)
            if old == new:
                raise ValueError("old and new are the same: a control changes a comment")
        except ValueError as error:
            errors.append(f"{path}:{number}: {error}")
            continue
        mutants[number] = {"expect": expect, "file": file, "old": old, "new": new, "red": red}
    if not mutants and not errors:
        errors.append(f"{path}: no mutants in it")
    elif not errors and all(m["expect"] != "SURVIVED" for m in mutants.values()):
        errors.append(f"{path}: no control: one line must expect SURVIVED, or a red file kills them all")
    return mutants, errors


def cmd_list(args):
    wanted, errors = [], []
    if not args:
        # a bats file without a list is an error too: no such list
        args = sorted({p.stem for p in [*LISTS.glob("*.tsv"), *pathlib.Path("tests").glob("*.bats")]})
        if not args:
            errors.append(f"no lists in {LISTS}/")
    for arg in args:
        area, colon, number = arg.partition(":")
        mutants, wrong = read_list(area)
        errors += [e for e in wrong if e not in errors]
        # with one line come the controls of its area: they show that the file is green without it
        ids = [n for n, m in mutants.items() if not colon or str(n) == number or m["expect"] == "SURVIVED"]
        if colon and not wrong and number not in map(str, mutants):
            errors.append(f"{LISTS}/{area}.tsv: no mutant in line {number}")
        wanted += [(f"{area}:{n}", mutants[n]["expect"]) for n in ids]
    if errors:
        print("\n".join(errors))
        return 2
    for name, expect in dict.fromkeys(wanted):
        print(f"{name}\t{expect}")
    return 0


def run(*command):
    """The exit code and the output of a command, which is stopped with all its children in time."""
    log = pathlib.Path(os.environ.get("TMPDIR", "/tmp"), f"mutant-{os.getpid()}.log")
    with open(log, "wb") as out:
        child = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=out, stderr=out, start_new_session=True)
        try:
            code = child.wait(timeout=SECS)
        except subprocess.TimeoutExpired:
            code = None
            os.killpg(child.pid, signal.SIGKILL)
            child.wait()
    text = log.read_text(encoding="utf-8", errors="replace")
    log.unlink()
    print(text, end="", flush=True)
    if code is None:
        raise Broken(f"timeout: {command[0]} took more than {SECS:g} s")
    return code, text


def apply(mutant):
    """Replace the one occurrence of old; its number of occurrences otherwise."""
    path = pathlib.Path(mutant["file"])
    if not path.is_file():
        return 0
    # bytes that are not UTF-8 and line ends come through as they are
    text = path.read_bytes().decode("utf-8", "surrogateescape")
    count = text.count(mutant["old"])
    if count == 1:
        path.write_bytes(text.replace(mutant["old"], mutant["new"]).encode("utf-8", "surrogateescape"))
    return count


def build(file):
    """What does not even parse or compile would fail any test: that measures the compiler."""
    first = pathlib.Path(file).read_bytes().split(b"\n", 1)[0]
    if file.endswith(".py") or re.match(rb"#!.*python", first):
        code, _ = run(sys.executable, "-c", "import ast, sys; ast.parse(open(sys.argv[1], 'rb').read())", file)
    elif file.endswith(".sh") or re.match(rb"#!.*[/ ](ba|da)?sh( |$)", first):
        code, _ = run("bash", "-n", file)
    else:
        code = 0
    if code == 0:
        code, _ = run("make", "-s", *TARGETS)
    if code != 0:
        raise Broken(f"does not build: exit {code}")


def judge(code, tap, tests, listed):
    """The verdict on bats' exit code and TAP output, for a file with that many tests, of which the
    listed ones have to go red (none are listed for a control)."""
    red, dead, passed, skipped, plan = [], [], 0, 0, None
    for part in re.split(r"^(?=ok |not ok |1\.\.)", tap, flags=re.M):
        line, _, notes = part.partition("\n")
        if m := re.fullmatch(r"1\.\.(\d+)", line):
            plan = int(m[1])
        elif m := re.fullmatch(r"not ok \d+ (.*)", line):
            red.append(m[1])
            if m[1] in FIXTURE or re.search(r"^# +\(?from function `(setup|teardown)' in test file", notes, re.M):
                dead.append(m[1])
        elif re.fullmatch(r"ok \d+ .* # skip( .*)?", line):
            skipped += 1
        elif re.fullmatch(r"ok \d+ .*", line):
            passed += 1
    if dead:
        raise Broken(f"setup or teardown died: {names(dead)}")
    # first whether every test was run, then which are red: half a run says nothing about the rest
    whole = tests > 0 and plan == tests and passed + len(red) == tests
    if not whole or code != (1 if red else 0):
        raise Broken(f"bats exit {code}, {passed} of {tests} tests passed, {skipped} skipped, {len(red)} red")
    if not red:
        return "SURVIVED", f"all {passed} tests passed"
    if listed and set(red) != listed:
        return "MISMATCH", f"listed: {names(sorted(listed))}; red: {names(red)}"
    return "killed", f"by {names(red)}"


def names(tests):
    return ", ".join(f'"{name}"' for name in tests)


def cmd_try(name):
    area, _, number = name.partition(":")
    mutants, errors = read_list(area)
    if errors:
        print("\n".join(errors))
        return 2
    mutant = mutants[int(number)]
    try:
        count = apply(mutant)
        if count != 1:
            verdict, why = "STALE", f"old occurs {count} times in {mutant['file']}"
        else:
            build(mutant["file"])
            bats = f"tests/{area}.bats"
            code, tap = run("bats", "--tap", bats)
            tests = len(re.findall(r"^@test ", pathlib.Path(bats).read_text(encoding="utf-8"), re.M))
            verdict, why = judge(code, tap, tests, mutant["red"])
    except Broken as error:
        verdict, why = "BROKEN", str(error)
    print(f"\nverdict\t{verdict}\t{why}")
    return 0


def main(argv):
    if argv[:1] == ["list"]:
        return cmd_list(argv[1:])
    if argv[:1] == ["try"] and len(argv) == 2:
        return cmd_try(argv[1])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
