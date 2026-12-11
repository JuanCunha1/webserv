import os
import sys

body = sys.stdin.read()
print("Content-Type: text/plain")
print("X-CGI-Method: " + os.environ.get("REQUEST_METHOD", ""))
print()
print("method=" + os.environ.get("REQUEST_METHOD", ""))
print("query=" + os.environ.get("QUERY_STRING", ""))
print("body_length=" + str(len(body)))
print("body=" + body)
