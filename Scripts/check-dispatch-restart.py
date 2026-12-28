"""Run after make test. Only disposable queues and a fake runner are used."""
import os
from pathlib import Path
import subprocess
import tempfile

for stage in ("claimed", "accepted"):
    with tempfile.TemporaryDirectory(prefix="at-crash-") as directory:
        root = Path(directory)
        for mode in (stage, "restart"):
            child = subprocess.run(
                ["swift", "test", "--skip-build", "--disable-xctest", "--filter", "dispatchCrashProbe"],
                env=dict(os.environ, AT_CRASH_MODE=mode, AT_CRASH_FIXTURE=directory),
                capture_output=True, text=True, timeout=60)
            assert (child.returncode == 0) == (mode == "restart"), child.stdout + child.stderr
            assert (root / "marker").read_text() == stage
        assert (root / "checked").exists()
        print(f"Restart after {stage} passed with zero repeat sends")
