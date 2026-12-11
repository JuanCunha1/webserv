#!/usr/bin/env bash
# CGI integration tests. CGI programs are Python scripts, but the test runner
# itself is Bash and uses curl for HTTP requests.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST="127.0.0.1"
PORT="${WEBSERV_CGI_TEST_PORT:-18090}"
RUNTIME="$(mktemp -d)"
WWW="$RUNTIME/www"
CGI_DIR="$WWW/cgi-bin"
CONFIG="$RUNTIME/cgi.conf"
SERVER_LOG="$RUNTIME/server.log"
SERVER_PID=""
PASSED=0
FAILED=0
PYTHON="$(command -v python3 || true)"

report() {
    if [[ "$2" == "1" ]]; then
        printf '[PASS] %s\n' "$1"
        PASSED=$((PASSED + 1))
    else
        printf '[FAIL] %s\n' "$1"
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

if [[ -z "$PYTHON" || ! -x "$PYTHON" ]]; then
    echo "python3 is required as the CGI interpreter" >&2
    exit 2
fi
if ! command -v curl >/dev/null 2>&1; then
    echo "curl is required" >&2
    exit 2
fi

mkdir -p "$CGI_DIR"
cp "$ROOT"/tests/fixtures/cgi/* "$CGI_DIR/"

cat > "$CONFIG" <<EOF
server {
    listen $PORT;
    host $HOST;
    server_name localhost;
    root $WWW;
    index index.html;
    client_max_body_size 1048576;

    location /cgi-bin/ {
        allowed_methods GET POST;
        root $CGI_DIR;
        cgi .py $PYTHON;
    }

    location / {
        allowed_methods GET POST DELETE;
        root $WWW;
        autoindex on;
    }
}
EOF

make -C "$ROOT" re || exit 1
(cd "$ROOT" && ./webserv "$CONFIG") >"$SERVER_LOG" 2>&1 &
SERVER_PID=$!

ready=0
for _ in {1..2}; do
    if curl -sS --max-time 1 "http://$HOST:$PORT/cgi-bin/echo.py" >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 0.1
done
if [[ "$ready" != "1" ]]; then
    echo "Server did not start. Log:" >&2
    cat "$SERVER_LOG" >&2
    exit 1
fi

BODY="$RUNTIME/body.txt"
head -c 300000 /dev/zero | tr '\000' 'A' > "$BODY"

STATUS="$(curl -sS --max-time 5 -o "$RUNTIME/get.out" -w '%{http_code}' \
    "http://$HOST:$PORT/cgi-bin/echo.py?name=webserv")"
report "CGI GET and QUERY_STRING" "$([[ "$STATUS" == "200" && $(grep -c 'query=name=webserv' "$RUNTIME/get.out") -eq 1 ]] && echo 1 || echo 0)"

STATUS="$(curl -sS --max-time 10 -o "$RUNTIME/post.out" -w '%{http_code}' \
    -H 'Content-Type: text/plain' --data-binary "@$BODY" \
    "http://$HOST:$PORT/cgi-bin/echo.py")"
report "CGI POST with 300 KB body / partial pipe writes" "$([[ "$STATUS" == "200" && $(grep -c 'body_length=300000' "$RUNTIME/post.out") -eq 1 ]] && echo 1 || echo 0)"

SIZE="$(curl -sS --max-time 10 -o "$RUNTIME/large.out" -w '%{size_download}' \
    "http://$HOST:$PORT/cgi-bin/large.py")"
report "CGI stdout larger than pipe capacity / partial reads" "$([[ "$SIZE" -ge 250000 ]] && echo 1 || echo 0)"

STATUS="$(curl -sS --max-time 10 -o "$RUNTIME/ignore.out" -w '%{http_code}' \
    --data-binary "@$BODY" "http://$HOST:$PORT/cgi-bin/ignore_stdin.py")"
report "CGI that closes stdin without consuming body" "$([[ "$STATUS" == "200" && $(grep -c 'completed without reading' "$RUNTIME/ignore.out") -eq 1 ]] && echo 1 || echo 0)"

STATUS="$(curl -sS --max-time 15 -o "$RUNTIME/slow.out" -w '%{http_code}' \
    "http://$HOST:$PORT/cgi-bin/slow.py")"
report "CGI timeout returns HTTP 504" "$([[ "$STATUS" == "504" ]] && echo 1 || echo 0)"

STATUS="$(curl -sS --max-time 15 -o "$RUNTIME/orphan.out" -w '%{http_code}' \
    "http://$HOST:$PORT/cgi-bin/orphan.py")"
report "CGI process-group timeout (descendant holds stdout)" "$([[ "$STATUS" == "504" ]] && echo 1 || echo 0)"

STATUS="$(curl -sS --max-time 5 -o "$RUNTIME/static.out" -w '%{http_code}' \
    "http://$HOST:$PORT/cgi-bin/plain.txt")"
report "Non-CGI static request remains functional" "$([[ "$STATUS" == "200" && $(grep -c 'static response' "$RUNTIME/static.out") -eq 1 ]] && echo 1 || echo 0)"

printf '\nCGI TEST RESULT: %d passed, %d failed\n' "$PASSED" "$FAILED"
printf 'Server log: %s\n' "$SERVER_LOG"
[[ "$FAILED" -eq 0 ]]
