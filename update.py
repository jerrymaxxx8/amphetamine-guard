#!/usr/bin/env python3
"""Update only this task's inactive, previously installed guard."""
import hashlib
import os
import pathlib
import subprocess
import tempfile

project = pathlib.Path(__file__).resolve().parent
support = pathlib.Path.home() / "Library/Application Support/AmphetamineGuard"
target = pathlib.Path.home() / "Library/Application Scripts/com.if.Amphetamine/powerProtect.scpt"
if not (support / "original/powerProtect.scpt").is_file():
    raise SystemExit("Missing original backup; refusing update")
if target.read_bytes() != (project / "build/powerProtect.scpt").read_bytes():
    raise SystemExit("Power Protect integration was changed; refusing update")
if subprocess.check_output(["/usr/bin/osascript", "-e", 'tell application "Amphetamine" to session is active'], text=True).strip() != "false":
    raise SystemExit("End Amphetamine session before update")
if (support / "session.json").exists():
    raise SystemExit("Unexpected active guard state; refusing update")
subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(project / "build/amphetamine-guard")], check=True)
fd, name = tempfile.mkstemp(prefix=".guard-update-", dir=support)
try:
    data = (project / "build/amphetamine-guard").read_bytes()
    with os.fdopen(fd, "wb") as file:
        file.write(data)
        file.flush()
        os.fsync(file.fileno())
    os.chmod(name, 0o700)
    os.replace(name, support / "amphetamine-guard")
finally:
    if os.path.exists(name):
        os.unlink(name)
print("Updated inactive guard SHA256:", hashlib.sha256(data).hexdigest())
