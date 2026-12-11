#!/usr/bin/env python3
import os
import sys
length = int(os.environ.get("CONTENT_LENGTH", "0") or "0")
body = sys.stdin.buffer.read(length)
print("Content-Type: text/plain\r")
print("\r")
print("method=" + os.environ.get("REQUEST_METHOD", ""))
print("content_length=" + str(length))
print("received=" + str(len(body)))
print("body=" + body.decode("utf-8", errors="replace"))
