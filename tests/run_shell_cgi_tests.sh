#!/usr/bin/env bash
# Integration tests for every shell CGI script in www/cgi-bin.
# Usage: bash tests/run_shell_cgi_tests.sh
# Optional: WEBSERV_SHELL_CGI_PORT=18091 bash tests/run_shell_cgi_tests.sh
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST=127.0.0.1
PORT="${WEBSERV_SHELL_CGI_PORT:-18091}"
RUNTIME="$(mktemp -d)"
CONFIG="$RUNTIME/cgi-shell.conf"
LOG="$RUNTIME/server.log"
BODY="$RUNTIME/body.txt"
HEADERS="$RUNTIME/headers.txt"
OUTPUT="$RUNTIME/output.txt"
SERVER_PID=""
PASSED=0
FAILED=0

report() {
    if [[ "$2" == 1 ]]; then
        printf '[PASS] %s\n' "$1"
        PASSED=$((PASSED + 1))
    else
        printf '[FAIL] %s%s\n' "$1" "${3:+ - $3}"
        FAILED=$((FAILED + 1))
    fi
}

cleanup() {
    if [[ -n "$SERVER_PID" ]] && kill -0 "$SERVER_PID" 2>/dev/null; then
        kill -TERM "$SERVER_PID" 2>/dev/null || true
        for _ in {1..30}; do
            kill -0 "$SERVER_PID" 2>/dev/null || break
            sleep 0.1
        done
        kill -KILL "$SERVER_PID" 2>/dev/null || true
        wait "$SERVER_PID" 2>/dev/null || true
    fi
    rm -rf "$RUNTIME"
}
trap cleanup EXIT INT TERM

for command_name in curl make; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "ERROR: $command_name is required" >&2
        exit 2
    fi
done

if [[ ! -x "$ROOT/webserv" ]]; then
    make -C "$ROOT" || exit 2
fi

cat > "$CONFIG" <<CFG
server {
    listen $PORT;
    host $HOST;
    server_name localhost;
    root $ROOT/www;
    index index.html;
    client_max_body_size 10M;

    location /cgi-bin/ {
        root $ROOT/www/cgi-bin;
        allowed_methods GET POST;
        cgi .sh /bin/sh;
    }

    location / {
        root $ROOT/www;
        allowed_methods GET;
    }
}
CFG

"$ROOT/webserv" "$CONFIG" >"$LOG" 2>&1 &
SERVER_PID=$!
READY=0
for _ in {1..60}; do
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then
        echo "Server exited during startup. Log follows:" >&2
        cat "$LOG" >&2
        exit 2
    fi
    if curl -sS --max-time 1 "http://$HOST:$PORT/cgi-bin/hello.sh" -o "$OUTPUT" 2>/dev/null; then
        READY=1
        break
    fi
    sleep 0.1
done
if [[ "$READY" != 1 ]]; then
    echo "Server did not start. Log follows:" >&2
    cat "$LOG" >&2
    exit 2
fi

request() {
    local method="$1" path="$2"
    shift 2
    curl -sS --http1.1 --max-time 15 -X "$method" \
        -D "$HEADERS" -o "$OUTPUT" -w '%{http_code}' \
        "$@" "http://$HOST:$PORT$path" 2>/dev/null || true
}

# hello.sh: basic CGI response and CRLF header parsing.
STATUS="$(request GET /cgi-bin/hello.sh)"
report 'hello.sh returns 200 and body' "$([[ "$STATUS" == 200 ]] && grep -q 'Hello from CGI!' "$OUTPUT" && echo 1 || echo 0)" "HTTP $STATUS"

# headers.sh: CGI response headers must be forwarded to the HTTP response.
STATUS="$(request GET /cgi-bin/headers.sh)"
report 'headers.sh forwards custom CGI headers' "$([[ "$STATUS" == 200 ]] && grep -qi '^X-CGI-Test: working' "$HEADERS" && grep -q 'Custom headers are working!' "$OUTPUT" && echo 1 || echo 0)" "HTTP $STATUS"

# query.sh: QUERY_STRING must be preserved.
STATUS="$(request GET '/cgi-bin/query.sh?name=webserv&value=42')"
report 'query.sh receives QUERY_STRING' "$([[ "$STATUS" == 200 ]] && grep -q 'QUERY_STRING=name=webserv&value=42' "$OUTPUT" && echo 1 || echo 0)" "HTTP $STATUS"

# method.sh: CGI environment must expose request method.
STATUS="$(request GET /cgi-bin/method.sh)"
report 'method.sh receives REQUEST_METHOD=GET' "$([[ "$STATUS" == 200 ]] && grep -q 'REQUEST_METHOD=GET' "$OUTPUT" && echo 1 || echo 0)" "HTTP $STATUS"

# post.sh: request body and CONTENT_LENGTH must reach CGI stdin/environment.
printf 'shell-cgi-post-body' > "$BODY"
STATUS="$(request POST /cgi-bin/post.sh -H 'Content-Type: text/plain' --data-binary "@$BODY")"
report 'post.sh receives POST body and CONTENT_LENGTH' "$([[ "$STATUS" == 200 ]] && grep -q 'BODY=shell-cgi-post-body' "$OUTPUT" && grep -q 'CONTENT_LENGTH=19' "$OUTPUT" && echo 1 || echo 0)" "HTTP $STATUS"

# env.sh: check the important CGI variables are populated.
STATUS="$(request GET /cgi-bin/env.sh)"
report 'env.sh receives CGI environment variables' "$([[ "$STATUS" == 200 ]] && grep -q 'REQUEST_METHOD=GET' "$OUTPUT" && grep -q 'SCRIPT_NAME=' "$OUTPUT" && grep -q 'SCRIPT_FILENAME=' "$OUTPUT" && grep -q 'SERVER_PROTOCOL=HTTP/1.1' "$OUTPUT" && grep -q 'GATEWAY_INTERFACE=CGI/1.1' "$OUTPUT" && echo 1 || echo 0)" "HTTP $STATUS"

# large.sh: output is intentionally much larger than a typical pipe buffer.
SIZE="$(request GET /cgi-bin/large.sh >/dev/null; wc -c < "$OUTPUT" | tr -d ' ')"
report 'large.sh streams large CGI stdout completely' "$([[ "$SIZE" -gt 1000000 ]] && echo 1 || echo 0)" "received $SIZE bytes"

# slow.sh: valid CGI that takes a few seconds to finish.
START="$(date +%s)"
STATUS="$(request GET /cgi-bin/slow.sh)"
ELAPSED=$(( $(date +%s) - START ))
report 'slow.sh completes successfully' "$([[ "$STATUS" == 200 && "$ELAPSED" -ge 2 ]] && grep -q 'Finished' "$OUTPUT" && echo 1 || echo 0)" "HTTP $STATUS, ${ELAPSED}s"

# The filename contains a space; URL-encode it to verify path handling.
STATUS="$(request GET '/cgi-bin/git%20status.sh')"
report 'CGI script filename containing a space is resolved' "$([[ "$STATUS" == 200 ]] && grep -q 'Finished' "$OUTPUT" && echo 1 || echo 0)" "HTTP $STATUS"

# error.sh intentionally writes to stderr and exits non-zero. A CGI failure
# should become a gateway/server error, never a successful HTTP response.
STATUS="$(request GET /cgi-bin/error.sh)"
report 'error.sh non-zero exit becomes an HTTP error' "$([[ "$STATUS" == 500 || "$STATUS" == 502 ]] && echo 1 || echo 0)" "HTTP $STATUS (expected 500 or 502)"

printf '\nSHELL CGI TEST RESULT: %d passed, %d failed\n' "$PASSED" "$FAILED"
printf 'Server log: %s\n' "$LOG"
[[ "$FAILED" -eq 0 ]]
