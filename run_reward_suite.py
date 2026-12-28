"""Run 2号's reward_consistency.zig as a standalone baseline suite.

WHY a separate runner: those tests deliberately inject failures (IsDir write
errors, FailingAllocator OOMs, empty reward packages).  Product code logs
log.err on each, and zig's test_runner exits 1 whenever log_err_count != 0 --
so merging them into tests/regression.zig (whose contract is "any error-level
log is a test failure") would turn the main regression permanently red.

This runner therefore judges success by the summary line
    All <N> tests passed.
and only reports the error-log count.  That keeps the 5 real regression locks
(writeFile ordering, empty-package guard, hasResolvableItems identity,
applyInfo ordering) inside the baseline without weakening the other suites.

Usage:
    python -I run_reward_suite.py [--src <tree>] [--suite <dir>] [--test <file>]
Defaults: the parent checkout, handoff1220/suite, and the test file next to
this script in tests/reward_consistency.zig.
"""
import argparse
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

HERE = Path(__file__).resolve().parent
DFLT_ZIG = Path(r"D:\mingchao\deploy-tools\zig-tool\zig-x86_64-windows-0.16.0\zig.exe")
DFLT_SUITE = Path(r"D:\mingchao\deploy-tools\handoff1220\suite")

cli = argparse.ArgumentParser()
cli.add_argument("--src", type=Path, default=HERE)
cli.add_argument("--suite", type=Path, default=DFLT_SUITE)
cli.add_argument("--test", type=Path, default=HERE / "tests/reward_consistency.zig")
cli.add_argument("--zig", default=str(DFLT_ZIG))
args = cli.parse_args()

if not (args.suite / "assets/StoryPlan.json").is_file():
    sys.exit("Expected an isolated suite dir containing assets/StoryPlan.json: %s" % args.suite)
if not args.test.is_file():
    sys.exit("test file not found: %s" % args.test)

ver = subprocess.check_output([args.zig, "version"], text=True).strip()
if ver != "0.16.0":
    sys.exit("Use Zig 0.16.0, found %s" % ver)

with tempfile.TemporaryDirectory(dir=str(HERE)) as temp:
    wd = Path(temp)
    for m in ("gamesv", "proto", "common", "cfgsv", "loginsv"):
        shutil.copytree(args.src / m / "src", wd / m / "src")
    src = wd / "gamesv/src"

    # The module graph needs mem.zig / network.zig, which already live in the
    # copied tree; only the test file itself has to be added.
    shutil.copyfile(args.test, src / args.test.name)

    # tests/regression.zig is the normal root; this one is its own root.
    exe = wd / ("rc_run.exe" if os.name == "nt" else "rc_run")
    cmd = [
        args.zig, "test", "-O", "ReleaseSafe", "-j2",
        "--dep", "proto", "--dep", "common",
        "-Mroot=gamesv/src/" + args.test.name,
        "-Mcommon=common/src/root.zig",
        "-Mproto=proto/src/root.zig",
        "-fno-llvm", "--test-no-exec", "-femit-bin=" + str(exe),
    ]
    rc = subprocess.call(cmd, cwd=wd)
    if rc:
        sys.exit("compile failed: %d" % rc)

    if os.name == "nt":
        # These tests recurse deep enough to need a bigger reservation than the
        # default 1 MB; stack overflow shows up as 0xC00000FD.
        d = bytearray(exe.read_bytes())
        off = struct.unpack_from("<I", d, 60)[0] + 24
        assert struct.unpack_from("<H", d, off)[0] == 0x20b, "not PE32+"
        struct.pack_into("<Q", d, off + 72, 134217728)
        exe.write_bytes(d)

    r = subprocess.run([str(exe)], cwd=args.suite, capture_output=True, text=True)
    out = (r.stdout or "") + (r.stderr or "")
    print(out)

    summary = re.search(r"All (\d+) tests passed\.", out)
    n_logged = re.search(r"(\d+) errors were logged\.", out)
    fail_lines = [ln for ln in out.splitlines()
                  if "FAIL" in ln or "panic" in ln or "error:" in ln]

    print()
    print("---- reward_consistency verdict ----")
    print("process exit          :", r.returncode)
    print("error logs (expected) :", n_logged.group(1) if n_logged else "none")
    if summary:
        print("tests passed          :", summary.group(1))
        if fail_lines:
            print("FAIL/panic lines      :", len(fail_lines))
            for ln in fail_lines[:10]:
                print("   ", ln[:300])
            sys.exit(1)
        print("VERDICT: PASS (judged on the summary line, not the exit code)")
        sys.exit(0)
    print("VERDICT: FAIL (no 'All N tests passed.' summary)")
    sys.exit(1)
