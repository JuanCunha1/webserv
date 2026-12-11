import subprocess
import sys

# The child inherits CGI stdout. The server must time out and kill the group.
subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"])
print("Content-Type: text/plain")
print()
print("The CGI parent exited but a descendant kept stdout open")
