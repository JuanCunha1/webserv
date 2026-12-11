#!/usr/bin/env python3

import os
import sys
from pathlib import Path

print("Content-Type: text/plain")
print()

try:
    with open("relative_data.txt", "r") as f:
        print("relative-file-ok")
        print("CONTENT:", f.read().strip())
except Exception as exc:
    print("relative-read-error:", repr(exc))
