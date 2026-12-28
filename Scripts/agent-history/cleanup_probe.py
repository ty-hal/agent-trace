"""Bounded child cancellation probe. Only signals its own unreaped child."""
import json
import os
import signal
import sys
import time


def probe(mode):
    if sys.platform != "darwin" or mode not in ("natural", "terminate", "grace"):
        raise ValueError("Expected macOS and a supported cleanup mode")
    read_fd, write_fd = os.pipe()
    pid = os.fork()
    if pid == 0:
        os.close(read_fd)
        signal.signal(signal.SIGTERM, signal.SIG_DFL)
        if mode == "grace":
            def cleanup(*_):
                time.sleep(.5)
                os._exit(0)
            signal.signal(signal.SIGTERM, cleanup)
        os.write(write_fd, b"1")
        time.sleep(.6 if mode == "natural" else 3)
        os._exit(0 if mode == "natural" else 1)

    os.close(write_fd)
    ready = os.read(read_fd, 1)
    os.close(read_fd)
    time.sleep(.6)
    requested = time.monotonic_ns()
    if mode != "natural":
        os.kill(pid, signal.SIGTERM)
    _, status, usage = os.wait4(pid, 0)
    observed = time.time_ns() // 1000000
    elapsed = (time.monotonic_ns() - requested) / 1e6
    expected = -signal.SIGTERM if mode == "terminate" else 0
    if not ready or os.waitstatus_to_exitcode(status) != expected:
        raise RuntimeError("Unexpected child exit")
    print(json.dumps([observed, usage.ru_maxrss, round(elapsed, 1)]))


if __name__ == "__main__":
    probe(sys.argv[1])
