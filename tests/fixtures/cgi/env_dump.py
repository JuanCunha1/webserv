#!/usr/bin/env python3
import os
keys = ["GATEWAY_INTERFACE", "SERVER_PROTOCOL", "REQUEST_METHOD", "SCRIPT_NAME", "QUERY_STRING", "CONTENT_TYPE", "CONTENT_LENGTH", "REMOTE_ADDR"]
print("Content-Type: text/plain\r")
print("\r")
for key in keys:
    print(f"{key}={os.environ.get(key, '')}")
