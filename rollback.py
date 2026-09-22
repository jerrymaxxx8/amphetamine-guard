#!/usr/bin/env python3
"""Restore original Power Protect; keep the removed guard/logs in the project backup."""
import datetime
import os
import pathlib
import shutil
import subprocess
import tempfile

project = pathlib.Path(__file__).resolve().parent
home = pathlib.Path.home()
support = home / "Library/Application Support/AmphetamineGuard"
target = home / "Library/Application Scripts/com.if.Amphetamine/powerProtect.scpt"
agent = home / "Library/LaunchAgents/local.amphetamine.session-guard.plist"
original = support / "original/powerProtect.scpt"
if not original.is_file():
    raise SystemExit("Missing original backup; no changes made")
if subprocess.check_output(["/usr/bin/osascript", "-e", 'tell application "Amphetamine" to session is active'], text=True).strip() != "false":
    raise SystemExit("End the Amphetamine session before rollback")
subprocess.run([str(support / "amphetamine-guard"), "stop"], check=True)
subprocess.run(["/bin/launchctl", "bootout", f"gui/{os.getuid()}/local.amphetamine.session-guard"], check=False)
fd, temp = tempfile.mkstemp(prefix=".restore-powerProtect-", dir=target.parent)
with os.fdopen(fd, "wb") as file:
    file.write(original.read_bytes())
    file.flush()
    os.fsync(file.fileno())
os.chmod(temp, 0o644)
os.replace(temp, target)
archive = project / "backups" / ("removed-guard-" + datetime.datetime.now().strftime("%Y%m%d-%H%M%S"))
shutil.move(str(support), archive)
if agent.exists():
    shutil.move(str(agent), archive / agent.name)
print("Restored original Power Protect; guard files preserved at", archive)
