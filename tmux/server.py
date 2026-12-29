from __future__ import annotations

import os
import plistlib
import shutil
import subprocess
import tempfile
import time

from tmux import TMUX, run_tmux

LAUNCHD_LABEL = "com.agentwindow.tmux"
READY_TIMEOUT_SEC = 3


def start_tmux_server() -> None:
    domain = f"gui/{os.getuid()}"
    loaded = subprocess.run(["launchctl", "print", f"{domain}/{LAUNCHD_LABEL}"], capture_output=True, check=False)
    if loaded.returncode != 0:
        with tempfile.NamedTemporaryFile(suffix=".plist") as job:
            plistlib.dump(
                {
                    "Label": LAUNCHD_LABEL,
                    "ProgramArguments": [shutil.which("tmux"), *TMUX[1:], "-D"],
                    "EnvironmentVariables": {"PATH": os.environ["PATH"], "LC_CTYPE": "C.UTF-8"},
                    "SoftResourceLimits": {"NumberOfFiles": 2560},
                    "ProcessType": "Interactive",
                    "KeepAlive": True,
                },
                job,
            )
            job.flush()
            subprocess.run(["launchctl", "bootstrap", domain, job.name], check=True)
    deadline = time.monotonic() + READY_TIMEOUT_SEC
    while run_tmux(["show-options", "-s"]).returncode != 0:
        if time.monotonic() > deadline:
            raise RuntimeError("tmux server did not start")
        time.sleep(0.05)
