#!/usr/bin/env python3
"""`terraform show -json <plan>` を stdin で受け、自動 apply してよいか判定する。

終了コード 0 は許可、3 は拒否。属性値は機密を含むため、アドレスと操作種別だけを出力する。
"""

import json
import sys

SAFE = {("no-op",), ("read",), ("create",), ("update",)}
REPLACE = {("delete", "create"), ("create", "delete")}
# expiry が 1 時間のため、ほぼ毎回置換になる
REPLACEABLE = {"tailscale_tailnet_key.k3s_nodes"}
BLOCKED = 3


def main():
    plan = json.load(sys.stdin)
    if "format_version" not in plan:
        sys.exit("terraform の plan JSON ではない")

    blocked = False
    for change in plan.get("resource_changes", []):
        address = change["address"]
        actions = tuple(change["change"]["actions"])
        if actions == ("no-op",):
            continue
        ok = actions in SAFE or (actions in REPLACE and address in REPLACEABLE)
        blocked = blocked or not ok
        print(f"{'ok     ' if ok else 'BLOCKED'} {'/'.join(actions)} {address}")

    if blocked:
        print("削除・置換を含むため apply しない")
        sys.exit(BLOCKED)
    print("apply 可能")


if __name__ == "__main__":
    main()
