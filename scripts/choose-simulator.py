#!/usr/bin/env python3
"""Print one *installed* iPhone UDID from `simctl list devices available --json`."""

import json
import re
import sys


def choose(devices):
    candidates = []
    for runtime, entries in devices.items():
        match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+(?:-\d+)*)", runtime)
        if not match:
            continue
        version = tuple(int(part) for part in match[1].split("-"))
        if version[0] < 17:
            continue
        for device in entries:
            if not device.get("isAvailable", False):
                continue
            name = device.get("name", "")
            if not device.get("deviceTypeIdentifier", "").split(".")[-1].startswith("iPhone-"):
                continue
            # Newest available runtime first; a standard, not Max-sized, phone if possible.
            priority = 2 if re.fullmatch(r"iPhone \d+", name) else int("Max" not in name)
            if device.get("state") not in {"Shutdown", "Booted"}:
                continue
            udid = device.get("udid", "")
            if re.fullmatch(r"[\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12}", udid):
                candidates.append((version, priority, device["state"] == "Booted", name, udid))
    if not candidates:
        raise ValueError("No available, installed iPhone simulator with iOS 17 or newer")
    return max(candidates)[-1]


if __name__ == "__main__":
    try:
        print(choose(json.load(sys.stdin)["devices"]))
    except (ValueError, KeyError) as error:
        sys.exit(str(error))
