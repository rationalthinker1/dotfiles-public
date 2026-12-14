"""Measure fresh interactive shells from WSL. Emit one JSON line per launch."""

import argparse
import errno
import json
import os
from pathlib import Path
import random
import re
import select
import shutil
import signal
import sqlite3
from statistics import median
import subprocess
import sys
import tempfile
import termios
import time


def now():
    return time.monotonic_ns() / 1_000_000


def winpath(path):
    return subprocess.check_output(["wslpath", "-w", path], text=True).strip()


def windows_launch(exe, args, env=None):
    # Start the child on an existing Windows console. Exclude the parent's own
    # startup and WSL interop from the measured window.
    def quote(s):
        return "'" + s.replace("'", "''") + "'"

    environment = "\n".join(
        f"$pi.Environment[{quote(k)}] = {quote(v)}" for k, v in (env or {}).items()
    )
    return f"""
$ErrorActionPreference = 'Stop'
$pi = [Diagnostics.ProcessStartInfo]::new({quote(exe)}, {quote(subprocess.list2cmdline(args))})
$pi.UseShellExecute = $false
{environment}
[Console]::WriteLine('LAUNCH!')
$child = [Diagnostics.Process]::Start($pi)
$child.WaitForExit()
exit $child.ExitCode
"""


class Terminal:
    def __init__(self, cmd, cwd, trace):
        self.buffer = b""
        self.start = now()
        self.pid, self.fd = os.forkpty()
        if self.pid == 0:
            try:
                termios.tcsetwinsize(0, (35, 125))
                os.chdir(cwd)
                os.environ["TERM"] = "xterm-256color"
                os.environ["DOTFILES_STARTUP_TIMING"] = "1" if trace else "0"
                os.environ["WSLENV"] = os.environ.get("WSLENV", "") + ":DOTFILES_STARTUP_TIMING"
                os.execv(cmd[0], cmd)
            finally:
                os._exit(127)

    def read(self, deadline):
        timeout = max(0, (deadline - now()) / 1000)
        if not select.select([self.fd], [], [], timeout)[0]:
            return
        try:
            data = os.read(self.fd, 65536)
        except OSError as exc:
            if exc.errno != errno.EIO:
                raise
            data = b""
        if not data:
            raise EOFError
        # ConPTY waits for a cursor position report on a new terminal.
        self.buffer += data
        query = b"\x1b[6n"
        while query in self.buffer:
            os.write(self.fd, b"\x1b[1;1R")
            self.buffer = self.buffer.replace(query, b"", 1)

    def until(self, pattern, stage):
        deadline = now() + 15000
        while not (match := re.search(pattern, self.buffer)):
            if now() >= deadline:
                raise TimeoutError(stage)
            try:
                self.read(deadline)
            except EOFError:
                raise RuntimeError(f"shell exited during {stage}") from None
        self.buffer = self.buffer[match.end():]
        return match

    def wait_until(self, deadline):
        while now() < deadline:
            self.read(deadline)

    def close(self):
        deadline = now() + 5000
        try:
            while now() < deadline:
                self.read(deadline)
        except EOFError:
            pass
        os.close(self.fd)
        while now() < deadline:
            pid, status = os.waitpid(self.pid, os.WNOHANG)
            if pid:
                return os.waitstatus_to_exitcode(status)
            time.sleep(0.01)
        os.kill(self.pid, signal.SIGKILL)
        os.waitpid(self.pid, 0)
        raise TimeoutError("shell exit")


def command(route, variant, project, win_home):
    directory = project if variant in ("project", "git") else ""
    if route == "zsh":
        return [shutil.which("zsh"), "-il"], Path.home()
    pwsh = shutil.which("pwsh.exe")
    if route == "wsl":
        args = ["-d", os.environ["WSL_DISTRO_NAME"], "--cd", str(Path.home() / directory)]
        if variant == "bare":
            args += ["--exec", "/usr/bin/zsh", "-fil"]
        parent = windows_launch("wsl.exe", args)
    else:
        args = ["-WorkingDirectory", winpath(win_home / directory) if directory else "~"]
        if variant == "bare":
            args.insert(0, "-NoProfile")
        if route == "interop":
            return [pwsh, *args], win_home
        parent = windows_launch(winpath(pwsh), args)
    return [pwsh, "-NoProfile", "-NoLogo", "-Command", parent], win_home


def stages(term, ps):
    if ps:
        os.write(term.fd, b' "STATS=$($DotfilesStartupMs | ConvertTo-Json -Compress)END" #token\r')
        return json.loads(term.until(rb"STATS=(\{[^\r\n]+\})END", "profile stages")[1])
    os.write(term.fd, b' print -r -- "STATS=${(j:,:)DotfilesStartupMs}END"\r')
    raw = term.until(rb"STATS=(Setup [\d\w ,]+)END", "zsh stages")[1]
    return {k: int(v) for k, v in (s.split() for s in raw.decode().split(","))}


def cycles(term, rng):
    # Cross both factors in the same disposable process after the first two
    # commands. Keep PSReadLine itself loaded and vary only its history wrapper.
    setup = (
        b" $p0=$function:prompt; $p1={'PS> '}; $r0=$function:PSConsoleHostReadLine;"
        b" $r1=(Get-Module PSReadLine).ExportedFunctions['PSConsoleHostReadLine'].ScriptBlock;"
        b" if($r0.Module.Name -eq 'Atuin' -and $r1){echo R$((139*29))X} #token\r"
    )
    os.write(term.fd, setup)
    term.until(b"R4031X", "Atuin and PSReadLine detection")
    modes = [("normal", 0, 0), ("plain_prompt", 1, 0), ("psreadline", 0, 1), ("both", 1, 1)]
    rng.shuffle(modes)
    samples = {}
    for name, p, r in modes:
        switch = (
            f" $function:prompt=$p{p}; $function:PSConsoleHostReadLine=$r{r};"
            f" if($function:prompt -eq $p{p} -and $function:PSConsoleHostReadLine -eq $r{r})"
            " {echo R$((140*29))X} #token\r"
        )
        os.write(term.fd, switch.encode())
        term.until(b"R4060X", "switching prompt and history")
        start = now()
        os.write(term.fd, b" echo R$((137*29))X #token\r")
        term.until(b"R3973X", "command cycle")
        samples[name] = round(now() - start, 2)
    return samples


def recorded_commands(win_home, pause):
    # Leading-space probes skip Atuin. Use a disposable database for real writes
    # and check the saved records after the process has flushed its queue.
    pwsh = shutil.which("pwsh.exe")
    with tempfile.TemporaryDirectory(dir=win_home / "AppData/Local/Temp") as tmp:
        root = Path(tmp)
        (root / "config.toml").write_text("auto_sync = false\nupdate_check = false\n")
        env = dict(ATUIN_DATA_DIR=winpath(root), ATUIN_CONFIG_DIR=winpath(root),
                   ATUIN_DAEMON__ENABLED="false")
        args = ["-WorkingDirectory", "~", "-NoExit", "-Command",
                "Set-PSReadLineOption -HistorySaveStyle SaveNothing -ErrorAction Stop"]
        parent = windows_launch(winpath(pwsh), args, env)
        term = Terminal([pwsh, "-NoProfile", "-NoLogo", "-Command", parent], win_home, False)
        samples, commands = [], []
        try:
            term.until(rb"\x1b\]0;pwsh in ", "first prompt")
            for n in range(137, 142):
                term.wait_until(now() + pause)
                commands.append(f"echo R$(({n}*29))X")
                start = now()
                os.write(term.fd, commands[-1].encode() + b"\r")
                term.until(f"R{n*29}X".encode(), "recorded command")
                samples.append(round(now() - start, 2))
        finally:
            start = now()
            os.write(term.fd, b" exit 0\r")
            status = term.close()
        close = round(now() - start, 2)
        if status:
            raise RuntimeError(f"exit code {status}")
        db = sqlite3.connect((root / "history.db").as_uri() + "?mode=ro", uri=True)
        try:
            rows = db.execute("SELECT command, exit, duration FROM history ORDER BY timestamp").fetchall()
        finally:
            db.close()
        if [c for c, code, ns in rows if code == 0 and ns >= 0] != commands or len(rows) != len(commands):
            raise RuntimeError("missing, duplicate, failed or unordered Atuin records")
        return dict(first=samples[0], repeat=round(median(samples[1:]), 2), samples=samples, close=close)


def measure(case, project, win_home, rng):
    route, _, variant = case.partition("-")
    if variant in ("burst", "recorded"):
        return recorded_commands(win_home, 750 if variant == "recorded" else 0)
    ps = route in ("win", "interop")
    trace = variant == "trace"
    # Leading space skips Zsh/Atuin history. Use the profile's PSReadLine
    # history filter too. Computed results can't occur in the echoed input.
    enter = b" #token\r" if ps else b"\r"
    line = b" echo R$((137*29))X"
    if variant == "git":
        redirect = b"$null" if ps else b"/dev/null"
        line = b" git --no-optional-locks status --short >" + redirect + b" &&" + line
    term = Terminal(*command(route, variant, project, win_home), trace)
    try:
        start = term.start
        if route in ("win", "wsl"):
            term.until(b"LAUNCH!", "Windows parent")
            start = now()
        prompt = rb"\x1b\[\?2004h"  # Includes the instant prompt before ZLE is ready.
        if ps:
            prompt = rb"PS [^\r\n]+> " if variant == "bare" else rb"\x1b\]0;pwsh in "
        term.until(prompt, "first prompt")
        shown = now()
        if variant == "pause":
            term.wait_until(shown + 1200)
        first = now()
        if variant == "type":
            for i, char in enumerate(line):
                term.wait_until(first + i * 80)
                os.write(term.fd, bytes([char]))
        else:
            os.write(term.fd, line)
        submitted = now()
        os.write(term.fd, enter)
        term.until(b"R3973X", "first command")
        result = now()
        os.write(term.fd, b" echo R$((138*29))X" + enter)
        term.until(b"R4002X", "second command")
        second = now()
        row = dict(
            prompt=shown - start, idle=first - shown, typing=submitted - first,
            response=result - submitted, total=result - start, repeat=second - result,
        )
        row = {k: round(v, 2) for k, v in row.items()}
        if trace:
            row["stages"] = stages(term, ps)
        if variant == "cycles":
            row["cycles"] = cycles(term, rng)
    finally:
        try:
            os.write(term.fd, b" exit" + enter)
        except OSError:
            pass
        status = term.close()
    if status:
        raise RuntimeError(f"exit code {status}")
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", type=int, default=10, help="Measured blocks after one warm-up block")
    parser.add_argument("--seed", type=int, default=83)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--project", help="Trusted Git directory relative to each home")
    modes.add_argument("--trace", action="store_true", help="Separate run with profile stages")
    modes.add_argument("--cycles", action="store_true", help="Compare Windows prompt and history costs")
    modes.add_argument("--history", action="store_true", help="Time and verify recorded PowerShell commands")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("use at least one measured round")
    if not shutil.which("pwsh.exe") or not os.getenv("WSL_DISTRO_NAME"):
        parser.error("run from WSL with Windows PowerShell 7 on PATH")
    home = subprocess.check_output(["cmd.exe", "/d", "/c", "echo %USERPROFILE%"], cwd="/mnt/c", text=True)
    win_home = Path(subprocess.check_output(["wslpath", "-u", home.strip()], text=True).strip())
    if args.trace:
        cases = ["win-trace", "wsl-trace"]
    elif args.cycles:
        cases = ["win-cycles"]
    elif args.history:
        cases = ["win-burst", "win-recorded"]
    else:
        variants = ["", "-bare", "-pause", "-type"]
        if args.project:
            path = Path(args.project)
            if path.is_absolute() or ".." in path.parts or not all(
                (root / path / ".git").exists() for root in [Path.home(), win_home]
            ):
                parser.error("--project must identify a Git checkout under both home directories")
            variants += ["-project", "-git"]
        cases = [route + v for route in ("win", "wsl") for v in variants] + ["zsh", "interop"]
    rng = random.Random(args.seed)
    failed = False
    for block in range(args.rounds + 1):
        rng.shuffle(cases)
        for case in cases:
            row = dict(case=case, block=block, epoch=time.time())
            try:
                row.update(measure(case, args.project, win_home, rng))
            except (RuntimeError, OSError, EOFError, ValueError, sqlite3.Error) as exc:
                row["error"] = f"{type(exc).__name__}: {exc}"
                failed = True
            print(json.dumps(row), flush=True)
            if block == 0 and "error" in row:
                return 1
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
