#!/usr/bin/env bash
#
# Basic integration tests for the 42 webserv project.
# Run from the project root: ./test_webserv.sh [port]
#
# The script builds ./webserv, creates isolated test fixtures/configuration,
# starts the server, runs HTTP tests, then stops the server and removes fixtures.

set -u

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$ROOT_DIR/webserv"
PORT="${1:-18080}"
HOST="127.0.0.1"
BASE_URL="http://${HOST}:${PORT}"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/webserv-test.XXXXXX")"
SERVER_PID=""
PASS=0
FAIL=0
SKIP=0

cleanup() {
    if [[ -n "$SERVER_PID" ]] && kill -0 "$SERVER_PID" 2>/dev/null; then
        kill -INT "$SERVER_PID" 2>/dev/null || true
        for _ in {1..30}; do
            kill -0 "$SERVER_PID" 2>/dev/null || break
            sleep 0.1
        done
        kill -TERM "$SERVER_PID" 2>/dev/null || true
        wait "$SERVER_PID" 2>/dev/null || true
    fi
    if [[ "${KEEP_TEST_FILES:-0}" == "1" ]]; then
        echo "Test files kept at: $TMP_DIR"
    else
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT INT TERM

pass() {
    printf '\033[32m[PASS]\033[0m %s\n' "$1"
    PASS=$((PASS + 1))
}

fail() {
    printf '\033[31m[FAIL]\033[0m %s\n' "$1"
    FAIL=$((FAIL + 1))
}

skip() {
    printf '\033[33m[SKIP]\033[0m %s\n' "$1"
    SKIP=$((SKIP + 1))
}

need_command() {
    command -v "$1" >/dev/null 2>&1 || {
        echo "Required command not found: $1" >&2
        exit 2
    }
}

check_status() {
    local name="$1"
    local expected="$2"
    local method="$3"
    local url="$4"
    local data="${5:-}"
    local output="$TMP_DIR/response.body"
    local actual

    if [[ "$method" == "POST" ]]; then
        actual="$(curl --max-time 8 -sS -o "$output" -w '%{http_code}' \
            -X POST --data-binary "$data" "$url" 2>/dev/null || true)"
    else
        actual="$(curl --max-time 8 -sS -o "$output" -w '%{http_code}' \
            -X "$method" "$url" 2>/dev/null || true)"
    fi

    if [[ "$actual" == "$expected" ]]; then
        pass "$name (HTTP $actual)"
    else
        fail "$name (expected HTTP $expected, got ${actual:-no response})"
        if [[ -s "$output" ]]; then
            echo "       Response body: $(head -c 180 "$output" | tr '\n' ' ')"
        fi
    fi
}

echo "========================================"
echo "        WEBSERV INTEGRATION TESTS"
echo "========================================"
echo "Project: $ROOT_DIR"
echo "Target:  $BASE_URL"
echo

need_command make
need_command curl
need_command python3
need_command nc
need_command cmp

if [[ ! -x "$BIN" ]]; then
    echo "[INFO] Building webserv..."
    if ! make -C "$ROOT_DIR"; then
        echo "[ERROR] Build failed."
        exit 2
    fi
fi

if [[ ! -x "$BIN" ]]; then
    echo "[ERROR] $BIN does not exist or is not executable."
    exit 2
fi

# Isolated document root and upload destination.
mkdir -p "$TMP_DIR/www/cgi-bin" "$TMP_DIR/uploads"
printf 'WEB SERV HOME OK\n' > "$TMP_DIR/www/index.html"
printf 'STATIC FILE OK\n' > "$TMP_DIR/www/hello.txt"

cat > "$TMP_DIR/www/cgi-bin/get.py" <<'PY'
#!/usr/bin/env python3
import os
print("Content-Type: text/plain")
print()
print("CGI_GET_OK")
print("METHOD=" + os.environ.get("REQUEST_METHOD", ""))
print("QUERY=" + os.environ.get("QUERY_STRING", ""))
PY

cat > "$TMP_DIR/www/cgi-bin/post.py" <<'PY'
#!/usr/bin/env python3
import os
body = os.read(0, int(os.environ.get("CONTENT_LENGTH", "0") or "0"))
print("Content-Type: text/plain")
print()
print("CGI_POST_OK")
print("METHOD=" + os.environ.get("REQUEST_METHOD", ""))
print("BODY=" + body.decode("utf-8", errors="replace"))
PY
chmod +x "$TMP_DIR/www/cgi-bin/"*.py

# Use only directives implemented by this project's ConfigParser.
cat > "$TMP_DIR/test.conf" <<CONF
server {
    listen $PORT;
    host $HOST;
    server_name localhost;
    root $TMP_DIR/www;
    index index.html;
    client_max_body_size 1024;

    location / {
        allowed_methods GET;
        autoindex on;
    }

    location /upload {
        allowed_methods POST DELETE GET;
        upload_path $TMP_DIR/uploads;
    }

    location /cgi-bin {
        allowed_methods GET POST;
        root $TMP_DIR/www/cgi-bin;
        cgi .py /usr/bin/python3;
    }
}
CONF

# Fail early if the selected port is already in use.
if curl --max-time 1 -sS "$BASE_URL/" >/dev/null 2>&1; then
    echo "[ERROR] Port $PORT already appears to have a web server."
    echo "        Run with another port, e.g. ./test_webserv.sh 18081"
    exit 2
fi

echo "[INFO] Starting server..."
"$BIN" "$TMP_DIR/test.conf" >"$TMP_DIR/server.log" 2>&1 &
SERVER_PID=$!

READY=0
for _ in {1..50}; do
    if curl --max-time 1 -sS "$BASE_URL/" >/dev/null 2>&1; then
        READY=1
        break
    fi
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done

if [[ "$READY" != "1" ]]; then
    echo "[ERROR] Server did not become ready. Server output:"
    cat "$TMP_DIR/server.log"
    exit 2
fi

echo "[INFO] Server is ready."
echo

# GET and routing.
check_status "GET / serves index" 200 GET "$BASE_URL/"
check_status "GET existing static file" 200 GET "$BASE_URL/hello.txt"
check_status "GET missing file" 404 GET "$BASE_URL/not-found.txt"

# Method restrictions.
check_status "POST rejected on GET-only location" 405 POST "$BASE_URL/" "not allowed"

# Upload handler: POST writes the raw request body to the URL filename.
UPLOAD_BODY="WEBSERV_UPLOAD_TEST"
check_status "POST creates uploaded file" 201 POST "$BASE_URL/upload/upload-test.txt" "$UPLOAD_BODY"
if [[ -f "$TMP_DIR/uploads/upload-test.txt" ]] &&
   [[ "$(cat "$TMP_DIR/uploads/upload-test.txt")" == "$UPLOAD_BODY" ]]; then
    pass "Uploaded file contains the exact request body"
else
    fail "Uploaded file missing or content differs"
fi

# Existing upload is replaced by POST (expected 200 in this implementation).
check_status "POST replaces existing uploaded file" 200 POST "$BASE_URL/upload/upload-test.txt" "REPLACED"
if [[ -f "$TMP_DIR/uploads/upload-test.txt" ]] &&
   [[ "$(cat "$TMP_DIR/uploads/upload-test.txt")" == "REPLACED" ]]; then
    pass "Replaced upload has the new content"
else
    fail "POST replacement content is incorrect"
fi

# DELETE returns 204 and removes the file.
delete_code="$(curl --max-time 8 -sS -o "$TMP_DIR/delete.body" -w '%{http_code}' \
    -X DELETE "$BASE_URL/upload/upload-test.txt" 2>/dev/null || true)"
if [[ "$delete_code" == "204" ]] && [[ ! -e "$TMP_DIR/uploads/upload-test.txt" ]]; then
    pass "DELETE removes uploaded file (HTTP 204)"
else
    fail "DELETE expected HTTP 204 and file removal (got ${delete_code:-no response})"
fi

check_status "DELETE missing upload" 404 DELETE "$BASE_URL/upload/no-such-file.txt"

# CGI.
cgi_get_code="$(curl --max-time 8 -sS -o "$TMP_DIR/cgi-get.body" -w '%{http_code}' \
    "$BASE_URL/cgi-bin/get.py?hello=world" 2>/dev/null || true)"
if [[ "$cgi_get_code" == "200" ]] && grep -q "CGI_GET_OK" "$TMP_DIR/cgi-get.body" &&
   grep -q "METHOD=GET" "$TMP_DIR/cgi-get.body" &&
   grep -q "QUERY=hello=world" "$TMP_DIR/cgi-get.body"; then
    pass "CGI GET executes and receives environment variables (HTTP 200)"
else
    fail "CGI GET execution/environment (HTTP ${cgi_get_code:-no response})"
    [[ -f "$TMP_DIR/cgi-get.body" ]] && sed -n '1,12p' "$TMP_DIR/cgi-get.body"
fi

cgi_post_code="$(curl --max-time 8 -sS -o "$TMP_DIR/cgi-post.body" -w '%{http_code}' \
    -X POST --data-binary "cgi-input-42" "$BASE_URL/cgi-bin/post.py" 2>/dev/null || true)"
if [[ "$cgi_post_code" == "200" ]] && grep -q "CGI_POST_OK" "$TMP_DIR/cgi-post.body" &&
   grep -q "METHOD=POST" "$TMP_DIR/cgi-post.body" &&
   grep -q "BODY=cgi-input-42" "$TMP_DIR/cgi-post.body"; then
    pass "CGI POST receives request body through stdin (HTTP 200)"
else
    fail "CGI POST/stdin (HTTP ${cgi_post_code:-no response})"
    [[ -f "$TMP_DIR/cgi-post.body" ]] && sed -n '1,12p' "$TMP_DIR/cgi-post.body"
fi

# Body-size limit: this project's server parser should reject > 1024 bytes with 413.
python3 - "$TMP_DIR/large-body.bin" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(b"x" * 2048)
PY
large_code="$(curl --max-time 8 -sS -o "$TMP_DIR/large.body" -w '%{http_code}' \
    -X POST --data-binary "@$TMP_DIR/large-body.bin" "$BASE_URL/upload/too-large.bin" \
    2>/dev/null || true)"
if [[ "$large_code" == "413" ]]; then
    pass "Request body above client_max_body_size returns HTTP 413"
else
    fail "Body-size limit expected HTTP 413 (got ${large_code:-no response})"
fi

# ---------------------------------------------------------------------------
# Additional HTTP semantics, parser, transfer, persistence and stress tests.
# ---------------------------------------------------------------------------

# Verify response payload and MIME type, not only the status code.
static_code="$(curl --max-time 8 -sS -D "$TMP_DIR/static.headers" -o "$TMP_DIR/static.body" -w '%{http_code}' "$BASE_URL/hello.txt" 2>/dev/null || true)"
if [[ "$static_code" == "200" ]] && grep -q "STATIC FILE OK" "$TMP_DIR/static.body"; then
    pass "GET response contains the expected file contents"
else
    fail "GET response body differs from the static file"
fi
if grep -qi '^Content-Type: text/plain' "$TMP_DIR/static.headers"; then
    pass "TXT response has text/plain Content-Type"
else
    fail "TXT response has incorrect or missing Content-Type"
fi

# Unsupported methods are rejected by this implementation with 501.
check_status "HEAD is reported as unsupported" 501 HEAD "$BASE_URL/hello.txt"
check_status "PUT is reported as unsupported" 501 PUT "$BASE_URL/hello.txt"
check_status "OPTIONS is reported as unsupported" 501 OPTIONS "$BASE_URL/hello.txt"

# HTTP/1.0 does not require Host.
http10_code="$(printf 'GET /hello.txt HTTP/1.0\r\n\r\n' | nc -w 3 "$HOST" "$PORT" 2>/dev/null | head -n 1 | awk '{print $2}')"
if [[ "$http10_code" == "200" ]]; then
    pass "HTTP/1.0 request without Host is accepted"
else
    fail "HTTP/1.0 without Host expected 200 (got ${http10_code:-no response})"
fi

# HTTP/1.1 requires Host.
missing_host_code="$(printf 'GET / HTTP/1.1\r\nConnection: close\r\n\r\n' | nc -w 3 "$HOST" "$PORT" 2>/dev/null | head -n 1 | awk '{print $2}')"
if [[ "$missing_host_code" == "400" ]]; then
    pass "HTTP/1.1 request without Host returns 400"
else
    fail "Missing Host expected 400 (got ${missing_host_code:-no response})"
fi

# Malformed request line and invalid Content-Length must be rejected.
malformed_code="$(printf 'NOT_HTTP\r\nHost: localhost\r\n\r\n' | nc -w 3 "$HOST" "$PORT" 2>/dev/null | head -n 1 | awk '{print $2}')"
if [[ "$malformed_code" == "400" ]]; then
    pass "Malformed request line returns 400"
else
    fail "Malformed request line expected 400 (got ${malformed_code:-no response})"
fi

bad_length_code="$(printf 'POST /upload/bad-length.txt HTTP/1.1\r\nHost: localhost\r\nContent-Length: nope\r\nConnection: close\r\n\r\nx' | nc -w 3 "$HOST" "$PORT" 2>/dev/null | head -n 1 | awk '{print $2}')"
if [[ "$bad_length_code" == "400" ]]; then
    pass "Invalid Content-Length returns 400"
else
    fail "Invalid Content-Length expected 400 (got ${bad_length_code:-no response})"
fi

# Conflicting message framing must be rejected.
framing_code="$(printf 'POST /upload/framing.txt HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n0\r\n\r\n' | nc -w 3 "$HOST" "$PORT" 2>/dev/null | head -n 1 | awk '{print $2}')"
if [[ "$framing_code" == "400" ]]; then
    pass "Content-Length plus Transfer-Encoding returns 400"
else
    fail "Conflicting request framing expected 400 (got ${framing_code:-no response})"
fi

# Chunked request body should be decoded before the POST handler writes it.
chunked_code="$(printf 'POST /upload/chunked.txt HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5\r\nHello\r\n6\r\n World\r\n0\r\n\r\n' | nc -w 3 "$HOST" "$PORT" 2>/dev/null | head -n 1 | awk '{print $2}')"
if [[ "$chunked_code" == "201" ]] && [[ -f "$TMP_DIR/uploads/chunked.txt" ]] && [[ "$(cat "$TMP_DIR/uploads/chunked.txt")" == "Hello World" ]]; then
    pass "Chunked POST is decoded and saved correctly (HTTP 201)"
else
    fail "Chunked POST expected HTTP 201 and body 'Hello World' (got ${chunked_code:-no response})"
fi

# Traversal attempts must not expose files outside the document root.
traversal_code="$(curl --path-as-is --max-time 8 -sS -o "$TMP_DIR/traversal.body" -w '%{http_code}' "$BASE_URL/../etc/passwd" 2>/dev/null || true)"
if [[ "$traversal_code" == "403" ]]; then
    pass "Path traversal attempt is rejected with 403"
else
    fail "Path traversal expected 403 (got ${traversal_code:-no response})"
fi

# Missing CGI script should be a 404, not a server crash.
check_status "Missing CGI script returns 404" 404 GET "$BASE_URL/cgi-bin/missing.py"

# Fragmented request: request line and headers arrive in separate writes.
partial_code="$(python3 - "$HOST" "$PORT" <<'PY'
import socket, sys, time
host, port = sys.argv[1], int(sys.argv[2])
s = socket.create_connection((host, port), timeout=3)
s.sendall(b"GET /hello.txt HTTP/1.1\r\n")
time.sleep(0.15)
s.sendall(b"Host: localhost\r\nConnection: close\r\n\r\n")
s.settimeout(4)
data = b""
try:
    while True:
        part = s.recv(4096)
        if not part:
            break
        data += part
except socket.timeout:
    pass
s.close()
line = data.split(b"\r\n", 1)[0].split()
print(line[1].decode() if len(line) > 1 else "")
PY
)"
if [[ "$partial_code" == "200" ]]; then
    pass "Fragmented request across multiple writes returns 200"
else
    fail "Fragmented request expected 200 (got ${partial_code:-no response})"
fi

# Two sequential requests on one HTTP/1.1 keep-alive connection.
keepalive_result="$(python3 - "$HOST" "$PORT" <<'PY'
import socket, sys
host, port = sys.argv[1], int(sys.argv[2])
s = socket.create_connection((host, port), timeout=4)
s.settimeout(4)
def read_response(sock):
    data = b""
    while b"\r\n\r\n" not in data:
        part = sock.recv(4096)
        if not part: return None, b""
        data += part
    head, body = data.split(b"\r\n\r\n", 1)
    lines = head.split(b"\r\n")
    status = lines[0].split()[1].decode()
    length = 0
    for line in lines[1:]:
        if line.lower().startswith(b"content-length:"):
            length = int(line.split(b":", 1)[1].strip())
    while len(body) < length:
        part = sock.recv(4096)
        if not part: break
        body += part
    return status, body[:length]
s.sendall(b"GET /hello.txt HTTP/1.1\r\nHost: localhost\r\nConnection: keep-alive\r\n\r\n")
first, _ = read_response(s)
s.sendall(b"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
second, _ = read_response(s)
s.close()
print((first or "") + "," + (second or ""))
PY
)"
if [[ "$keepalive_result" == "200,200" ]]; then
    pass "Two sequential requests work on one keep-alive connection"
else
    fail "Keep-alive expected two HTTP 200 responses (got ${keepalive_result:-no response})"
fi

# Large static response checks send-loop handling and exact byte integrity.
python3 - "$TMP_DIR/www/large.bin" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(bytes(range(256)) * 4096)  # 1 MiB
PY
large_get_code="$(curl --max-time 15 -sS -o "$TMP_DIR/large-download.bin" -w '%{http_code}' "$BASE_URL/large.bin" 2>/dev/null || true)"
if [[ "$large_get_code" == "200" ]] && cmp -s "$TMP_DIR/www/large.bin" "$TMP_DIR/large-download.bin"; then
    pass "1 MiB static response is transferred without corruption"
else
    fail "1 MiB static response failed or content differs (HTTP ${large_get_code:-no response})"
fi

# Multiple independent clients should all receive successful responses.
concurrent_result="$(python3 - "$HOST" "$PORT" <<'PY'
import concurrent.futures, socket, sys
host, port = sys.argv[1], int(sys.argv[2])
def request(_):
    try:
        s = socket.create_connection((host, port), timeout=4)
        s.settimeout(4)
        s.sendall(b"GET /hello.txt HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        data = b""
        while b"\r\n" not in data:
            part = s.recv(4096)
            if not part: break
            data += part
        s.close()
        return data.startswith(b"HTTP/1.1 200")
    except OSError:
        return False
with concurrent.futures.ThreadPoolExecutor(max_workers=20) as pool:
    results = list(pool.map(request, range(20)))
print(str(sum(results)) + "/20")
PY
)"
if [[ "$concurrent_result" == "20/20" ]]; then
    pass "20 simultaneous clients all receive HTTP 200"
else
    fail "Concurrent clients expected 20/20 successes (got ${concurrent_result:-no result})"
fi

# Invalid configuration should be rejected before the server starts listening.
cat > "$TMP_DIR/invalid.conf" <<CONF
server {
    listen $((PORT + 1));
    host $HOST;
    root $TMP_DIR/www;
    this_is_not_a_valid_directive value;
}
CONF
if "$BIN" "$TMP_DIR/invalid.conf" >"$TMP_DIR/invalid-config.log" 2>&1; then
    fail "Unknown configuration directive should make startup fail"
else
    pass "Unknown configuration directive is rejected"
fi


# Exact body-size boundary: 1024 bytes should fit; 1025 should not.
python3 - "$TMP_DIR/body-1024.bin" "$TMP_DIR/body-1025.bin" <<'PY'
import sys
for path, size in zip(sys.argv[1:], (1024, 1025)):
    with open(path, "wb") as f:
        f.write(b"B" * size)
PY
exact_limit_code="$(curl --max-time 8 -sS -o "$TMP_DIR/exact-limit.body" -w '%{http_code}' -X POST --data-binary "@$TMP_DIR/body-1024.bin" "$BASE_URL/upload/exact-limit.bin" 2>/dev/null || true)"
if [[ "$exact_limit_code" == "201" ]] && [[ -f "$TMP_DIR/uploads/exact-limit.bin" ]] && [[ "$(wc -c < "$TMP_DIR/uploads/exact-limit.bin")" -eq 1024 ]]; then
    pass "Body exactly at 1024-byte limit is accepted"
else
    fail "1024-byte body expected HTTP 201 and exact file size (got ${exact_limit_code:-no response})"
fi
over_limit_code="$(curl --max-time 8 -sS -o "$TMP_DIR/over-limit.body" -w '%{http_code}' -X POST --data-binary "@$TMP_DIR/body-1025.bin" "$BASE_URL/upload/over-limit.bin" 2>/dev/null || true)"
if [[ "$over_limit_code" == "413" ]]; then
    pass "Body one byte above 1024-byte limit is rejected with 413"
else
    fail "1025-byte body expected HTTP 413 (got ${over_limit_code:-no response})"
fi

# Empty POST body is still a complete request and creates an empty file.
empty_post_code="$(curl --max-time 8 -sS -o "$TMP_DIR/empty-post.body" -w '%{http_code}' -X POST --data-binary '' "$BASE_URL/upload/empty.bin" 2>/dev/null || true)"
if [[ "$empty_post_code" == "201" ]] && [[ -f "$TMP_DIR/uploads/empty.bin" ]] && [[ ! -s "$TMP_DIR/uploads/empty.bin" ]]; then
    pass "Empty POST creates a zero-byte upload"
else
    fail "Empty POST expected HTTP 201 and zero-byte file (got ${empty_post_code:-no response})"
fi

# Unsupported transfer coding must not be interpreted as a normal request body.
unsupported_te_code="$(printf 'POST /upload/unsupported-te.txt HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: gzip\r\nConnection: close\r\n\r\nhello' | nc -w 3 "$HOST" "$PORT" 2>/dev/null | head -n 1 | awk '{print $2}')"
if [[ "$unsupported_te_code" == "400" ]]; then
    pass "Unsupported Transfer-Encoding returns 400"
else
    fail "Unsupported Transfer-Encoding expected 400 (got ${unsupported_te_code:-no response})"
fi

# CGI concurrency: each child should be associated with the correct client.
cgi_concurrent_ok=0
cgi_pids=()
for n in 1 2 3 4 5; do
    curl --max-time 10 -sS -o "$TMP_DIR/cgi-concurrent-$n.body" "$BASE_URL/cgi-bin/get.py?client=$n" \
        > /dev/null 2>&1 &
    cgi_pids+=("$!")
done
for pid in "${cgi_pids[@]}"; do
    wait "$pid" || true
done
for n in 1 2 3 4 5; do
    if grep -q "CGI_GET_OK" "$TMP_DIR/cgi-concurrent-$n.body" && grep -q "QUERY=client=$n" "$TMP_DIR/cgi-concurrent-$n.body"; then
        cgi_concurrent_ok=$((cgi_concurrent_ok + 1))
    fi
done
if [[ "$cgi_concurrent_ok" -eq 5 ]]; then
    pass "Five concurrent CGI requests return to the correct clients"
else
    fail "Concurrent CGI expected 5/5 correct responses (got $cgi_concurrent_ok/5)"
fi

# Upload path must not allow nested names or traversal segments.
invalid_upload_code="$(curl --path-as-is --max-time 8 -sS -o "$TMP_DIR/invalid-upload.body" -w '%{http_code}' -X POST --data-binary x "$BASE_URL/upload/../escape.txt" 2>/dev/null || true)"
if [[ "$invalid_upload_code" == "403" ]]; then
    pass "Upload path traversal is rejected"
else
    fail "Upload traversal expected 403 (got ${invalid_upload_code:-no response})"
fi


echo
echo "========================================"
printf 'Results: \033[32m%d passed\033[0m, \033[31m%d failed\033[0m, \033[33m%d skipped\033[0m\n' \
    "$PASS" "$FAIL" "$SKIP"
echo "========================================"

if [[ "$FAIL" -gt 0 ]]; then
    echo
    echo "[INFO] Server log (last 80 lines):"
    tail -n 80 "$TMP_DIR/server.log"
    exit 1
fi

exit 0
