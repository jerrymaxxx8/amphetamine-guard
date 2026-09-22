#!/usr/bin/env python3
"""Validate a real 2-minute timer and 90 seconds of steady-state resource use."""
import hashlib
import json
import os
import pathlib
import subprocess
import time

project = pathlib.Path(__file__).resolve().parent.parent
base = pathlib.Path.home() / "Library/Application Support/AmphetamineGuard"
binary = base / "amphetamine-guard"
state = base / "session.json"

def run(args):
    return subprocess.check_output(list(map(str, args)), text=True, timeout=110)

def status():
    return json.loads(run([binary, "status"]))

def script(text):
    return run(["/usr/bin/osascript", "-e", 'tell application "Amphetamine" to ' + text])

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

assert status()["activeAssertion"] is False and not state.exists()
assert status()["lidClosed"] is False
try:
    script("start new session with options {duration:2, interval:minutes, displaySleepAllowed:true}")
    began = time.monotonic()
    while time.monotonic() - began < 12:
        if state.exists():
            session = json.loads(state.read_text())
            if session["confirmed"] and session["readyPID"] > 0:
                break
        time.sleep(0.1)
    else:
        raise AssertionError("Guard did not start")
    time.sleep(8)  # Exclude startup allocation and the initial event checks.
    log_before, state_before = digest(base / "events.log"), digest(state)
    measurement = json.loads(run([project / "build/measure", session["readyPID"], 90]))
    measurement["steady_log_unchanged"] = digest(base / "events.log") == log_before
    measurement["steady_state_file_unchanged"] = digest(state) == state_before
    print("STEADY SAMPLE", json.dumps(measurement), flush=True)
    assert measurement["steady_log_unchanged"] and measurement["steady_state_file_unchanged"]
    assert measurement["disk_write_bytes"] == 0
    while state.exists() and time.monotonic() - began < 150:
        time.sleep(0.25)
    assert not state.exists(), "Timer did not release the guard"
    # Permit the already notified watcher to exit; a removed record alone is insufficient.
    for _ in range(40):
        try:
            os.kill(session["readyPID"], 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    else:
        raise AssertionError("Watcher stayed alive after timer")
    final = status()
    assert final["activeAssertion"] is False and final["sleepDisabled"] is False
    assert final["session"] is None and not final["conflictBlocked"] and not final["recoveryPending"]
    measurement["timer_ended_seconds"] = round(time.monotonic() - began, 3)
    measurement["final"] = final
    (project / "build/timer-energy-results.json").write_text(json.dumps(measurement, indent=2))
    print("PASS automatic timer end: gate=0, no watcher, no remaining state", flush=True)
finally:
    if status()["activeAssertion"] or state.exists():
        script("end session")
        run([binary, "stop"])
