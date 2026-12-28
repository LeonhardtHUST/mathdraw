"""Deterministic subprocess fixture for interrupted request/reply tests."""
import json
import sys
import time

for line in sys.stdin:
    key = line.strip()
    if key == "A":
        time.sleep(0.25)
    print("Failure " + json.dumps(key), flush=True)
