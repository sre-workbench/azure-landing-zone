"""Reads `tofu show -json` and writes what would change, by name only: no IDs, addresses or values."""

import json
import sys

changes = [
    (" and ".join(item["change"]["actions"]), item["address"])
    for item in json.load(sys.stdin).get("resource_changes", [])
    if item["change"]["actions"] not in (["no-op"], ["read"])
]
print(f"### {len(changes)} change(s)\n")
if changes:
    print("| Action | Resource |\n| --- | --- |")
    for action, address in changes:
        mark = "**" if "delete" in action else ""
        print(f"| {mark}{action}{mark} | `{address}` |")
    if any("delete" in action for action, _ in changes):
        print("\n**This plan removes something. Approve only if that is what you want.**")
with open(sys.argv[1], "w", encoding="utf-8") as out:
    out.write(str(len(changes)))
