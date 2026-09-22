#!/usr/bin/env python3
"""Build staged integration files; this does not install or change power settings."""
import pathlib
import plistlib
import subprocess

project = pathlib.Path(__file__).resolve().parent
home = pathlib.Path.home()
support = home / "Library/Application Support/AmphetamineGuard"
binary = support / "amphetamine-guard"
original = (project / "backups/powerProtect.original.applescript").read_text()
start = original.index("on enableDisablePowerProtect(inputString)")
end = original.index("end enableDisablePowerProtect", start) + len("end enableDisablePowerProtect")
replacement = '''on enableDisablePowerProtect(inputString)
    set helperPath to POSIX path of (path to home folder) & "Library/Application Support/AmphetamineGuard/amphetamine-guard"
    try
        if inputString is "enable" then
            do shell script quoted form of helperPath & " start"
        else if inputString is "disable" then
            do shell script quoted form of helperPath & " stop"
        end if
        return "success"
    on error
        -- Preserve sleep safety even if the local helper is unavailable.
        if inputString is "disable" then
            try
                do shell script "/usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0"
                return "success"
            end try
        end if
        return "fail"
    end try
end enableDisablePowerProtect'''
script = original[:start] + replacement + original[end:]
(project / "build/powerProtect.applescript").write_text(script)
subprocess.run(["/usr/bin/osacompile", "-o", str(project / "build/powerProtect.scpt"), str(project / "build/powerProtect.applescript")], check=True)
agent = {
    "Label": "local.amphetamine.session-guard",
    "ProgramArguments": [str(binary), "watch"],
    "RunAtLoad": False,
    "KeepAlive": {"PathState": {str(support / "session.json"): True}},
    "ThrottleInterval": 5,
    "ProcessType": "Background",
    "LowPriorityIO": True,
    "Nice": 10,
    "ExitTimeOut": 10,
    "StandardOutPath": "/dev/null",
    "StandardErrorPath": "/dev/null",
    "EnvironmentVariables": {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
}
with (project / "build/local.amphetamine.session-guard.plist").open("wb") as file:
    plistlib.dump(agent, file)
print("Staged Power Protect script and launchd manifest")
