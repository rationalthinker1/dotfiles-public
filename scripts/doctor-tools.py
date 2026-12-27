"""Read-only CLI and deployment checks for both interactive profiles."""

import csv
import os
from pathlib import Path
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
WINDOWS = os.name == "nt"


def deployment():
    if WINDOWS:
        marker = ROOT / ".source"
        return (Path(marker.read_text(encoding="utf-8-sig").strip()) if marker.is_file() else ROOT), ROOT
    if os.getenv("WSL_DISTRO_NAME") and shutil.which("cmd.exe"):
        local = subprocess.check_output(["cmd.exe", "/d", "/c", "echo %LOCALAPPDATA%"],
                                        cwd="/mnt/c", text=True).strip()
        path = subprocess.check_output(["wslpath", "-u", local], text=True).strip()
        return ROOT, Path(path) / "dotfiles"
    return ROOT, None


def deployed_files(repo):
    for path in (repo / "powershell").iterdir():
        if path.name.endswith((".ps1", ".omp.json")) and path.name not in ("local.ps1", "install.ps1"):
            yield path
    for entry in (repo / "config/shared/deploy.txt").read_text().splitlines():
        path = repo / entry
        if path.is_dir():
            yield from (f for f in path.rglob("*") if f.is_file())
        else:
            yield path


def issues():
    with (ROOT / "config/shared/cli.csv").open(encoding="utf-8") as inventory:
        for row in csv.DictReader(inventory):
            name = row["Command"]
            if not WINDOWS and not row["Zinit"] and name != "mise":
                continue
            if WINDOWS and name == "7z" and any(
                (Path(os.environ[var]) / "7-Zip/7z.exe").is_file()
                for var in ("ProgramFiles", "ProgramFiles(x86)") if var in os.environ
            ):
                continue
            if not shutil.which(name):
                if WINDOWS and row["Winget"] and os.getenv("LOCALAPPDATA"):
                    packages = Path(os.environ["LOCALAPPDATA"]) / "Microsoft/WinGet/Packages"
                    if any(packages.glob(f"{row['Winget']}_*/**/{name}.exe")):
                        yield f"Installed by WinGet but off PATH: {name}"
                        continue
                yield f"Missing tool: {name}"
    if shutil.which("git"):
        def aliases(*flags):
            result = subprocess.run(["git", "config", *flags, "--get-regexp", "^alias\\."],
                                    cwd=Path.home(), capture_output=True, text=True)
            # Git takes the last value, including overrides in ~/.gitconfig.
            return dict(line.split(" ", 1) for line in result.stdout.splitlines() if " " in line)

        expected = aliases("--file", str(ROOT / "config/git/aliases.gitconfig"))
        actual = aliases("--includes")
        if not expected:
            yield "Shared Git alias file missing or unreadable"
        for name, value in expected.items():
            if actual.get(name) != value:
                yield f"Missing or overridden Git alias: {name}"
    else:
        yield "Missing tool: git"

    repo, deployed = deployment()
    if not (repo / "scripts/generate-tool-defaults.py").is_file():
        yield "Source unavailable. Could not check generated settings or sync."
        return
    if subprocess.run([sys.executable, "-I", str(repo / "scripts/generate-tool-defaults.py"), "--check"]).returncode:
        yield "Generated shell settings need refreshing"
    if deployed and repo != deployed:
        if not deployed.is_dir():
            yield "PowerShell deployment missing"
            return
        for file in deployed_files(repo):
            relative = file.relative_to(repo)
            copy = deployed / relative
            if not file.is_file() or not copy.is_file() or file.read_bytes() != copy.read_bytes():
                yield f"Out of sync: {relative}"


if __name__ == "__main__":
    findings = list(issues())
    for finding in findings:
        print(finding)
    print(f"Shared CLI checks: {len(findings)} issue(s)")
    sys.exit(bool(findings))
