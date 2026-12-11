#!/usr/bin/env python3
import sys
print("Content-Type: text/plain\r\n\r\n", flush=True)
print("intentional failure", file=sys.stderr, flush=True)
sys.exit(7)
