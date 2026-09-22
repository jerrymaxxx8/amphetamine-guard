#!/usr/bin/env python3
"""Real open-lid manual end/timer tests; never simulate a closed lid."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time

project = Path(__file__).resolve().parent.parent
base = Path.home() / "Library/Application Support/AmphetamineGuard"
binary = base / "amphetamine-guard"
state = base / "session.json"
log = base / "events.log"
tokens = set()
results = {"closed_lid_hardware_test": "pending",
           "replacement_observation": "Separate real replacement test skipped sleep because a new assertion was active; Amphetamine omitted its next Power Protect enable callback, so continuous replacement is not fully supported."}

def run(args, timeout=20):
    return subprocess.check_output(list(map(str, args)), text=True, timeout=timeout)

def apple(text):
    return run(["/usr/bin/osascript", "-e", 'tell application "Amphetamine" to ' + text])

def status():
    return json.loads(run([binary, "status"]))

def read():
    try:
        return json.loads(state.read_text())
    except FileNotFoundError:
        return None

def wait_for(predicate, seconds=12):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.1)
    raise AssertionError("Test condition timed out")

def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False

def start(minutes, previous_token=None):
    assert status()["lidClosed"] is False, "Keep the lid open during this test"
    apple(f"start new session with options {{duration:{minutes}, interval:minutes, displaySleepAllowed:true}}")
    # The app's scripting command returns before its Power Protect callback.
    def ready():
        s = read()
        if s and s["token"] != previous_token:
            tokens.add(s["token"])
            if s["confirmed"] and s["readyPID"] > 0:
                return s
        return None
    return wait_for(ready)

def assert_ended(session):
    wait_for(lambda: not state.exists())
    wait_for(lambda: not alive(session["readyPID"]))
    current = status()
    assert current["lidClosed"] is False
    assert current["activeAssertion"] is False and current["sleepDisabled"] is False
    assert current["session"] is None and not current["recoveryPending"]
    needle = f'end-sleep token={session["token"]} skipped=lid-open'
    wait_for(lambda: needle in log.read_text())
    return current

initial = status()
assert initial["lidClosed"] is False and initial["activeAssertion"] is False
assert initial["session"] is None and initial["sleepDisabled"] is False
offset = log.stat().st_size
try:
    manual = start(3)
    apple("end session")
    results["manual_end"] = assert_ended(manual)
    log_before = log.read_bytes()
    run([binary, "stop"])
    run([binary, "stop"])
    assert log.read_bytes() == log_before
    results["duplicate_stop_no_log_or_sleep_request"] = True
    print("PASS manual end while open; duplicate stops do nothing", flush=True)

    time.sleep(5)  # Let Amphetamine finish its own asynchronous Power Protect transition.
    began = time.monotonic()
    timer = start(1)
    assert timer["assertionIdentity"] != manual["assertionIdentity"]
    assert status()["sleepDisabled"] is True
    results["separate_new_session_started"] = True
    override = json.loads(run([project / "build/override"]))
    assert override["restored"] is True
    results["override"] = override
    time.sleep(3)
    digest = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
    before = (digest(log), digest(state))
    measurement = json.loads(run([project / "build/measure", timer["readyPID"], 30], timeout=40))
    measurement["steady_log_and_state_unchanged"] = before == (digest(log), digest(state))
    results["steady_measurement"] = measurement
    print("PASS separate new session and override; steady sample", json.dumps(measurement), flush=True)
    wait_for(lambda: not state.exists(), seconds=75)
    results["timer_end"] = assert_ended(timer)
    results["timer_elapsed_seconds"] = round(time.monotonic() - began, 3)
    entries = log.read_bytes()[offset:].decode()
    assert " requested result=" not in entries, "Open-lid test must never request sleep"
    results["events"] = entries.splitlines()
    print("PASS automatic timer end while open; no sleep requested", flush=True)
finally:
    current = read()
    if current and current["token"] in tokens:
        apple("end session")
        run([binary, "stop"])

(project / "build/end-sleep-results.json").write_text(json.dumps(results, indent=2))
print(json.dumps(results, indent=2), flush=True)
