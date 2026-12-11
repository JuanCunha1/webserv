#!/usr/bin/env bash
# Extra Python CGI integration tests for the 42 webserv project.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST="127.0.0.1"
PORT="${WEBSERV_CGI_PORT:-18091}"
PYTHON="$(command -v python3 || true)"
TMP="$(mktemp -d)"
WWW="$TMP/www"
CGI="$WWW/cgi-bin"
LOG="$TMP/server.log"
CFG="$TMP/cgi.conf"
PID=""
PASS=0
FAIL=0

report() { if [[ "$2" == 1 ]]; then echo "[PASS] $1"; PASS=$((PASS+1)); else echo "[FAIL] $1"; FAIL=$((FAIL+1)); fi; }
cleanup() {
  if [[ -n "$PID" ]] && kill -0 "$PID" 2>/dev/null; then
    kill -TERM "$PID" 2>/dev/null || true
    for _ in {1..30}; do kill -0 "$PID" 2>/dev/null || break; sleep .1; done
    kill -KILL "$PID" 2>/dev/null || true
    wait "$PID" 2>/dev/null || true
  fi
  echo "\nServer log: $LOG"
  if [[ "${KEEP_CGI_TEST_TMP:-0}" != 1 ]]; then rm -rf "$TMP"; else echo "Temporary files kept at: $TMP"; fi
}
trap cleanup EXIT

[[ -x "$ROOT/webserv" ]] || { echo "Build first: make -C '$ROOT'" >&2; exit 2; }
[[ -n "$PYTHON" ]] || { echo "python3 is required" >&2; exit 2; }
command -v curl >/dev/null || { echo "curl is required" >&2; exit 2; }
mkdir -p "$CGI"
cp "$ROOT"/tests/fixtures/cgi/*.py "$CGI/"
cp "$ROOT"/tests/fixtures/cgi/relative_data.txt "$CGI/"

cat > "$CFG" <<EOF
server {
    listen $PORT;
    host $HOST;
    server_name localhost;
    root $WWW;
    index index.html;
    client_max_body_size 2M;
    location /cgi-bin/ {
        root $CGI;
        allowed_methods GET POST;
        cgi .py $PYTHON;
    }
    location / {
        root $WWW;
        allowed_methods GET POST;
        autoindex on;
    }
}
EOF

(cd "$ROOT" && ./webserv "$CFG") >"$LOG" 2>&1 &
PID=$!
BASE="http://$HOST:$PORT/cgi-bin"
READY=0
for _ in {1..60}; do
  CODE="$(curl -sS --max-time 1 -o /dev/null -w '%{http_code}' "$BASE/get_query.py?ready=1" 2>/dev/null || true)"
  [[ "$CODE" == 200 ]] && { READY=1; break; }
  kill -0 "$PID" 2>/dev/null || break
  sleep .1
done
if [[ "$READY" != 1 ]]; then echo "Server failed to start (port $PORT)."; cat "$LOG"; exit 1; fi

CODE="$(curl -sS --max-time 5 -o "$TMP/get" -w '%{http_code}' "$BASE/get_query.py?name=juan&x=42")"
report "GET + QUERY_STRING" "$( [[ "$CODE" == 200 && $(grep -c 'query=name=juan&x=42' "$TMP/get") -eq 1 ]] && echo 1 || echo 0 )"

CODE="$(curl -sS --max-time 5 -o "$TMP/post" -w '%{http_code}' -H 'Content-Type: text/plain' --data 'hello-cgi' "$BASE/post_echo.py")"
report "POST body + CONTENT_LENGTH" "$( [[ "$CODE" == 200 && $(grep -c 'content_length=9' "$TMP/post") -eq 1 && $(grep -c 'body=hello-cgi' "$TMP/post") -eq 1 ]] && echo 1 || echo 0 )"

CODE="$(curl -sS --max-time 5 -o "$TMP/env" -w '%{http_code}' -H 'Content-Type: text/plain' "$BASE/env_dump.py")"
report "CGI environment variables" "$( [[ "$CODE" == 200 && $(grep -c 'REQUEST_METHOD=GET' "$TMP/env") -eq 1 && $(grep -c 'GATEWAY_INTERFACE=CGI/1.1' "$TMP/env") -eq 1 ]] && echo 1 || echo 0 )"

CODE="$(curl -sS --max-time 5 -D "$TMP/headers" -o "$TMP/custom" -w '%{http_code}' "$BASE/custom_headers.py")"
report "CGI Status and custom response header" "$( [[ "$CODE" == 201 && $(grep -ic '^X-CGI-Test: header-ok' "$TMP/headers") -ge 1 ]] && echo 1 || echo 0 )"

SIZE="$(curl -sS --max-time 15 -o "$TMP/large" -w '%{size_download}' "$BASE/large_output.py" || echo 0)"
report "Large CGI stdout (512 KB)" "$( [[ "$SIZE" -ge 512000 ]] && echo 1 || echo 0 )"

CODE="$(curl -sS --max-time 5 -o "$TMP/relative" -w '%{http_code}' "$BASE/relative_file.py")"
report "CGI relative-file access (execution directory)" \
    "$( [[ "$CODE" == 200 ]] && grep -q 'CONTENT: relative-file-ok' "$TMP/relative" && echo 1 || echo 0 )"
CODE="$(curl -sS --max-time 15 \
    -o "$TMP/timeout" \
    -w '%{http_code}' \
    "$BASE/slow_timeout.py" 2>/dev/null || true)"

report "CGI timeout returns 504" \
    "$( [[ "$CODE" == 504 ]] && echo 1 || echo 0 )"

CODE="$(curl -sS --max-time 5 -o "$TMP/bad" -w '%{http_code}' "$BASE/bad_response.py" || true)"
report "Malformed CGI response handled as gateway error" "$( [[ "$CODE" == 502 || "$CODE" == 500 ]] && echo 1 || echo 0 )"

CODE="$(curl -sS --max-time 5 -o "$TMP/static" -w '%{http_code}' "$BASE/relative_data.txt" || true)"
report "Static request still works after CGI tests" "$( [[ "$CODE" == 200 ]] && echo 1 || echo 0 )"

echo ""
echo "PYTHON CGI RESULT: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
