#!/usr/bin/env python3
import json
import os
import subprocess
import sys

SCRIPT = os.path.join(os.path.dirname(__file__), "check-terraform-plan.py")
KEY = "tailscale_tailnet_key.k3s_nodes"


def run(*changes):
    plan = {"format_version": "1.2"}
    if changes:
        plan["resource_changes"] = [
            {"address": a, "change": {"actions": list(actions), "after": "s3cret"}}
            for a, *actions in changes
        ]
    result = subprocess.run(
        [sys.executable, SCRIPT], input=json.dumps(plan), capture_output=True, text=True
    )
    assert "s3cret" not in result.stdout + result.stderr
    return result.returncode


assert run() == 0
assert run(("a.b", "no-op"), ("data.a.b", "read"), ("a.c", "create"), ("a.d", "update")) == 0
assert run(("a.b", "delete")) == 3
assert run(("a.b", "delete", "create")) == 3
assert run(("a.b", "create", "delete")) == 3
assert run(("a.b", "create"), ("a.c", "delete")) == 3
assert run((KEY, "delete", "create")) == 0
assert run((KEY, "create", "delete")) == 0
assert run((KEY, "delete")) == 3
assert run((KEY, "delete", "create"), ("a.b", "delete")) == 3
assert run(("a.b", "forget")) == 3

broken = subprocess.run([sys.executable, SCRIPT], input="", capture_output=True, text=True)
assert broken.returncode not in (0, 3)
print("OK")
