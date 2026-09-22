#!/usr/bin/env python3
"""Install the reviewed build with exact-original backup and atomic replacement."""
import hashlib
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
backup = project / "backups/powerProtect.original.scpt"

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def atomic_copy(source, dest, mode):
    fd, name = tempfile.mkstemp(prefix=".amphetamine-guard-", dir=dest.parent)
    try:
        with os.fdopen(fd, "wb") as file:
            file.write(source.read_bytes())
            file.flush()
            os.fsync(file.fileno())
        os.chmod(name, mode)
        os.replace(name, dest)
    finally:
        if os.path.exists(name):
            os.unlink(name)

if support.exists() or agent.exists():
    raise SystemExit("Refusing to overwrite an existing AmphetamineGuard installation")
if digest(target) != digest(backup):
    raise SystemExit("Original Power Protect changed since backup; refusing replacement")
if subprocess.check_output(["/usr/bin/osascript", "-e", 'tell application "Amphetamine" to session is active'], text=True).strip() != "false":
    raise SystemExit("End the Amphetamine session before installation")

support.mkdir(mode=0o700)
(support / "original").mkdir(mode=0o700)
shutil.copy2(backup, support / "original/powerProtect.scpt")
os.chmod(support / "original/powerProtect.scpt", 0o600)
atomic_copy(project / "build/amphetamine-guard", support / "amphetamine-guard", 0o700)
agent.parent.mkdir(exist_ok=True)
atomic_copy(project / "build/local.amphetamine.session-guard.plist", agent, 0o600)
try:
    subprocess.run(["/bin/launchctl", "bootstrap", f"gui/{os.getuid()}", str(agent)], check=True)
    atomic_copy(project / "build/powerProtect.scpt", target, 0o644)
except Exception:
    subprocess.run(["/bin/launchctl", "bootout", f"gui/{os.getuid()}/local.amphetamine.session-guard"], check=False)
    # These are newly created by this installer, not pre-existing user data.
    agent.unlink(missing_ok=True)
    shutil.rmtree(support)
    raise
print("Installed. Original SHA256:", digest(backup))
print("Power Protect SHA256:", digest(target))
print("Binary:", support / "amphetamine-guard")
