"""Install the daily conversation archive for the current macOS user."""

import os
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path


def main():
    if sys.platform != "darwin":
        sys.exit("This installer requires macOS.")
    os.umask(0o077)
    home = Path.home()
    archive_dir = home / ".local/share/agent-history"
    archive_dir.mkdir(parents=True, exist_ok=True)
    label = "local.tyhal.agent-history"
    launch_agents = home / "Library/LaunchAgents"
    launch_agents.mkdir(parents=True, exist_ok=True)
    plist = launch_agents / f"{label}.plist"
    source = Path(__file__).with_name("history.py")
    installed = archive_dir / source.name
    temporary_script = installed.with_suffix(".py.new")
    shutil.copyfile(source, temporary_script)
    temporary_script.replace(installed)

    payload = plistlib.dumps({
        "Label": label,
        "ProcessType": "Background",
        "ProgramArguments": ["/usr/bin/python3", str(installed)],
        "StandardErrorPath": str(archive_dir / "errors.log"),
        "StandardOutPath": str(archive_dir / "daily.log"),
        "StartCalendarInterval": {"Hour": 3, "Minute": 15},
    })
    domain = f"gui/{os.getuid()}"
    service = f"{domain}/{label}"
    launchctl = "/bin/launchctl"
    loaded = subprocess.run(
        [launchctl, "print", service], capture_output=True
    ).returncode == 0
    if loaded and plist.exists() and plist.read_bytes() == payload:
        print(f"Already scheduled. Archive directory: {archive_dir}")
        return
    if loaded:
        subprocess.run([launchctl, "bootout", service], check=True)
    plist.write_bytes(payload)
    subprocess.run(["/usr/bin/plutil", "-lint", str(plist)], check=True)
    subprocess.run([launchctl, "bootstrap", domain, str(plist)], check=True)
    print(f"Scheduled daily at 03:15. Archive directory: {archive_dir}")


if __name__ == "__main__":
    main()
