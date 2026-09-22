#!/usr/bin/env python3
"""Short, supervised local tests. Changes only our guard and our test Amphetamine session."""
import fcntl
import json
import os
import pathlib
import signal
import subprocess
import tempfile
import time

project = pathlib.Path(__file__).resolve().parent.parent
base = pathlib.Path.home() / "Library/Application Support/AmphetamineGuard"
binary = base / "amphetamine-guard"
state = base / "session.json"
results = {}

def command(args, check=True):
    return subprocess.run(list(map(str, args)), text=True, capture_output=True, check=check, timeout=20)

def status():
    return json.loads(command([binary, "status"]).stdout)

def apple(command_text):
    command(["/usr/bin/osascript", "-e", 'tell application "Amphetamine" to ' + command_text])

def read():
    try:
        return json.loads(state.read_text())
    except FileNotFoundError:
        return None

def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False

def wait_for(predicate, seconds=12):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        value = predicate()
        if value:
            return value
        time.sleep(0.1)
    raise AssertionError("Timed out waiting for test condition")

def start():
    apple("start new session with options {duration:3, interval:minutes, displaySleepAllowed:true}")
    return wait_for(lambda: (s if (s := read()) and s["confirmed"] and s["readyPID"] > 0 else None))

def end():
    previous = read()
    apple("end session")
    wait_for(lambda: not state.exists())
    if previous:
        wait_for(lambda: not alive(previous["readyPID"]))
    s = status()
    assert s["sleepDisabled"] is False and s["activeAssertion"] is False
    return s

initial = status()
assert initial["lidClosed"] is False and initial["activeAssertion"] is False and initial["session"] is None
assert initial["sleepDisabled"] is False
try:
    session = start()
    first_id = session["assertionIdentity"]
    override = json.loads(command([project / "build/override"]).stdout)
    assert override["restored"] is True
    wait_for(lambda: read()["budget"]["total"] >= 1)
    results["override"] = override
    print("PASS one controlled override", override, flush=True)

    # Crash only the exact watcher PID recorded in this newly created test session.
    before = read()
    assert before["token"] == session["token"]
    cmdline = command(["/bin/ps", "-p", str(before["readyPID"]), "-o", "command="]).stdout.strip()
    assert cmdline == str(binary) + " watch", cmdline
    os.kill(before["readyPID"], signal.SIGKILL)
    restarted = wait_for(lambda: (s if (s := read()) and s["readyPID"] != before["readyPID"] and s["daemonStarts"] == 2 else None))
    assert restarted["token"] == before["token"]
    assert restarted["budget"] == before["budget"]
    assert status()["sleepDisabled"] is True
    results["crash_recovery"] = {"same_token": True, "budget_preserved": True, "daemon_starts": 2}
    print("PASS watcher crash recovery retains budget", flush=True)

    # Simulate prior burst history in OUR test session to avoid doing five needless
    # privileged power writes. The sixth override is real and must stop the guard.
    with (base / "control.lock").open("r+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        current = read()
        assert current["token"] == session["token"]
        # Use the same clock as production: Python's monotonic epoch differs here.
        now = float(command([project / "build/uptime"]).stdout)
        assert 0 <= now - current["began"] < 180
        current["budget"]["recent"] = [now] * 5
        current["budget"]["total"] = 5
        fd, name = tempfile.mkstemp(prefix=".test-budget-", dir=base)
        with os.fdopen(fd, "w") as file:
            json.dump(current, file)
        os.replace(name, state)
        fcntl.flock(lock, fcntl.LOCK_UN)
    command(["/usr/bin/sudo", "-n", "/usr/bin/pmset", "-a", "disablesleep", "0"])
    wait_for(lambda: not state.exists() and (base / "blocked.json").exists())
    wait_for(lambda: not alive(restarted["readyPID"]))
    assert status()["sleepDisabled"] is False
    log_before = (base / "events.log").read_bytes()
    blocked_before = (base / "blocked.json").read_bytes()
    for _ in range(2):
        refused = command([binary, "start"], check=False)
        assert refused.returncode != 0 and "protection-blocked" in refused.stderr
    assert not state.exists()
    assert (base / "events.log").read_bytes() == log_before
    assert (base / "blocked.json").read_bytes() == blocked_before
    results["rate_limit"] = {"prior_history_injected": True, "sixth_override_stopped": True, "repeated_enable_rejected_without_log_writes": True}
    print("PASS burst stop and repeated-enable latch (injected prior history)", flush=True)

    end()
    new = start()
    assert new["assertionIdentity"] != first_id
    assert not (base / "blocked.json").exists()
    assert status()["sleepDisabled"] is True
    results["new_session_resets_latch"] = True
    results["manual_end"] = end()
    print("PASS new session clears latch; manual end releases sleep and exits", flush=True)
finally:
    # Never leave our temporary test session or sleep gate enabled after a failure.
    apple("end session")
    command([binary, "stop"], check=False)

(project / "build/integration-results.json").write_text(json.dumps(results, indent=2))
print(json.dumps(results, indent=2), flush=True)
