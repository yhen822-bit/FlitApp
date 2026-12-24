#!/usr/bin/env python3
"""Runs the Flit tests that never show a window, for a desktop that is in use.

Usage: python3 scripts/check-headless.py [--list] [--verbose]

Each file in FILES has been read to see that it never orders a window on screen, never activates
the app and never posts an event: a window it makes is only drawn off screen. A file that is not
named there is not run, whatever it does. Read a file before adding its name; a test added to a
named file runs from then on.

The filter is built from the test names declared in these files, and the run is read back: no
test outside the list may have run, and every test in the list must have.
"""
import argparse
import pathlib
import re
import subprocess
import sys

FILES = """
LayoutPanelTests SplitPairTests CarbonTests GeometryTests LauncherLayoutTests LauncherTests
RankingTests HistoryShortcutTests IndexTests InstantIntegrationTests InstantIsolationTests
InstantMathTests InstantTimeTests InstantUnitsTests AwakeTests RetiredSelectionTests RoutingTests
SnappingTests PresetTests LayoutSafetyTests LayoutIncidentTests SessionPermitTests
BookmarkUnchosenTests BookmarkOnDemandTests BookmarkOnDemandLauncherTests BookmarkUpgradeTests
BookmarkRestartTests
""".split()


def declared(root):
    """The test names of the files, as Swift Testing and XCTest list them."""
    names = set()
    for name in FILES:
        code = (root / "Tests/FlitTests" / (name + ".swift")).read_text()
        code = re.sub(r"//[^\n]*", "", code)  # an attribute quoted in a comment is not a test
        for attribute in re.finditer(r"@Test\b", code):
            function = re.search(r"\bfunc (\w+)\(", code[attribute.end():])
            if function:
                names.add(function.group(1))
        for case in re.finditer(r"\bfunc (test\w+)\(\)", code):
            names.add(case.group(1))
    return names


def filter_for(names):
    # This SwiftPM finds a file-level test by its name only inside the identifier it is given:
    # neither ^ nor a leading \b reaches that name. The name is closed by what follows it there.
    return "(?:" + "|".join(sorted(names)) + r")\("


def checked(names, code, output):
    """What a run did, from its output, and whether that is all it was allowed to do."""
    started = set(re.findall(r"^◇ Test (\w+)\(", output, re.M))
    started |= set(re.findall(r"Test Case '- \[FlitTests\.\w+/(\w+)\]' started", output))
    failed = set(re.findall(r"^✘ Test (\w+)\(", output, re.M))
    failed |= set(re.findall(r"Test Case '- \[FlitTests\.\w+/(\w+)\]' failed", output))
    problems = [line for line in output.splitlines() if line.startswith(("✘", "⚠", "error:"))]
    passed = re.findall(
        r"^✔ Test run with (\d+) tests? in (?:\d+|no) suites? passed after ([\d.]+) seconds\.", output, re.M)
    counts = re.findall(r"^Executed (\d+) tests?, with (\d+) failures?", output, re.M)
    outside = sorted(started - names)
    missing = sorted(names - started)
    return {
        "passed": passed, "counts": counts, "started": started, "failed": failed, "outside": outside,
        "missing": missing, "problems": problems,
        "agreed": code == 0 and bool(passed) and not failed and not outside and not missing and not problems,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--list", action="store_true", help="print the tests and exit")
    parser.add_argument("--verbose", action="store_true", help="print all the output of swift test")
    arguments = parser.parse_args()
    root = pathlib.Path(__file__).resolve().parent.parent
    names = declared(root)
    if arguments.list:
        for name in sorted(names):
            print(name)
        print("%d tests in %d files" % (len(names), len(FILES)))
        return 0

    lines = []
    with subprocess.Popen(
        ["swift", "test", "--no-parallel", "--filter", filter_for(names)], cwd=root,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
    ) as run:
        for line in run.stdout:
            lines.append(line.rstrip())
    output = "\n".join(lines)

    agreed = checked(names, run.returncode, output)
    if arguments.verbose:
        print(output)
    print("exit %d; Swift Testing %s; XCTest %s" % (run.returncode, agreed["passed"] or "no summary", agreed["counts"] or "none"))
    print(
        "ran %d of %d listed tests; failed %s" % (len(agreed["started"] & names), len(names), sorted(agreed["failed"]) or "none"))
    print(
        "outside the list: %s; listed but not run: %s" % (agreed["outside"] or "none", agreed["missing"] or "none"))
    for line in agreed["problems"]:
        print(line)
    return 0 if agreed["agreed"] else 1


if __name__ == "__main__":
    sys.exit(main())
