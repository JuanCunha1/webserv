#!/usr/bin/env bash
# Black-box integration tests for webserv (CGI excluded).
# Run from any directory: bash tests/run_webserv_tests.sh
# Optional: WEBSERV_TEST_PORT=19090 bash tests/run_webserv_tests.sh

set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST="127.0.0.1"
PORT="${WEBSERV_TEST_PORT:-18089}"
RUNTIME="$ROOT/.webserv_test_runtime"
WWW="$RUNTIME/www"
UPLOADS="$WWW/uploads"
LISTING="$WWW/listing"
CONFIG="$RUNTIME/test.conf"
SERVER_LOG="$RUNTIME/server.log"
RESPONSE="$RUNTIME/response.body"
HEADERS="$RUNTIME/response.headers"
SERVER_PID=""
PASSED=0
FAILED=0

if ! command -v curl >/dev/null 2>&1; then
    echo "ERROR: curl is required." >&2
    exit 2
fi
if ! command -v timeout >/dev/null 2>&1; then
    echo "ERROR: timeout is required for raw socket tests." >&2
    exit 2
fi

report() {
    local name="$1" ok="$2" detail="${3:-}"
    if [[ "$ok" == "1" ]]; then
        printf '[PASS] %s\n' "$name"
        PASSED=$((PASSED + 1))
    else
        printf '[FAIL] %s%s\n' "$name" "${detail:+ - $detail}"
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
}
trap cleanup EXIT INT TERM

curl_status() {
    # Usage: curl_status METHOD PATH [extra curl args...]
    local method="$1" path="$2"
    shift 2
    curl -sS --http1.1 --max-time 4 -X "$method" \
        -D "$HEADERS" -o "$RESPONSE" -w '%{http_code}' \
        "$@" "http://$HOST:$PORT$path" 2>/dev/null || true
}

expect_status() {
    local name="$1" method="$2" path="$3" expected="$4"
    shift 4
    local actual
    actual="$(curl_status "$method" "$path" "$@")"
    if [[ "$actual" == "$expected" ]]; then
        report "$name" 1
    else
        report "$name" 0 "expected HTTP $expected, got ${actual:-no response}"
    fi
}

# Raw HTTP helper. It opens a TCP socket through Bash /dev/tcp, writes the
# supplied request bytes, and reads until the peer closes or timeout expires.
raw_exchange() {
    local request="$1" output="$2"
    timeout 4 bash -c '
        host="$1" port="$2" request="$3"
        exec 3<>/dev/tcp/${host}/${port} || exit 10
        printf "%b" "$request" >&3 || exit 11
        cat <&3
    ' _ "$HOST" "$PORT" "$request" >"$output" 2>/dev/null || true
}

# Read one HTTP response from already-open fd 3. Results are returned in
# RAW_STATUS, RAW_HEADERS and RAW_BODY. Supports Content-Length responses.
read_http_response() {
    local line key value length=0
    RAW_STATUS=""
    RAW_HEADERS=""
    RAW_BODY=""

    IFS= read -r line <&3 || return 1
    line="${line%$'\r'}"
    RAW_STATUS="$(awk '{print $2}' <<< "$line")"
    [[ "$RAW_STATUS" =~ ^[0-9]{3}$ ]] || return 1

    while IFS= read -r line <&3; do
        line="${line%$'\r'}"
        [[ -z "$line" ]] && break
        RAW_HEADERS+="$line"$'\n'
        key="${line%%:*}"
        value="${line#*:}"
        key="$(tr '[:upper:]' '[:lower:]' <<< "$key" | tr -d '[:space:]')"
        value="${value# }"
        if [[ "$key" == "content-length" ]]; then
            length="$value"
        fi
    done

    if [[ "$length" =~ ^[0-9]+$ ]] && (( length > 0 )); then
        IFS= read -r -N "$length" RAW_BODY <&3 || [[ ${#RAW_BODY} -eq $length ]] || return 1
    fi
    return 0
}

prepare() {
    rm -rf "$RUNTIME"
    mkdir -p "$UPLOADS" "$LISTING"
    printf 'WEBSERV_INDEX_OK\n' > "$WWW/index.html"
    printf 'HELLO_FILE_OK\n' > "$WWW/hello.txt"
    printf 'LISTING_FILE\n' > "$LISTING/inside.txt"

    cat > "$CONFIG" <<CFG
server {
    listen $PORT;
    host 127.0.0.1;
    server_name localhost;
    root $WWW;
    client_max_body_size 64;

    location / {
        allowed_methods GET;
        index index.html;
        autoindex off;
    }

    location /uploads {
        allowed_methods POST DELETE;
        upload_path $UPLOADS;
    }

    location /noindex/ {
        allowed_methods GET;
        root $WWW;
        autoindex off;
    }

    location /listing/ {
        allowed_methods GET;
        root $LISTING;
        autoindex on;
    }
}
CFG
}

start_server() {
    "$ROOT/webserv" "$CONFIG" >"$SERVER_LOG" 2>&1 &
    SERVER_PID=$!
    for _ in {1..60}; do
        if ! kill -0 "$SERVER_PID" 2>/dev/null; then
            echo "Server exited during startup. Log: $SERVER_LOG" >&2
            return 1
        fi
        if (echo >/dev/tcp/$HOST/$PORT) >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
    done
    echo "Server did not start. Log: $SERVER_LOG" >&2
    return 1
}

test_get() {
    local status
    status="$(curl_status GET /)"
    report "GET / serves configured index" "$([[ "$status" == 200 ]] && grep -q 'WEBSERV_INDEX_OK' "$RESPONSE" && echo 1 || echo 0)"
    expect_status "GET existing file" GET /hello.txt 200
    expect_status "GET missing file returns 404" GET /missing.txt 404

    status="$(curl_status GET /listing/)"
    report "GET autoindex directory" "$([[ "$status" == 200 ]] && grep -q 'inside.txt' "$RESPONSE" && echo 1 || echo 0)" "status=$status"
    expect_status "GET directory without index/autoindex is forbidden" GET /noindex/ 403

    status="$(curl -sS --path-as-is --http1.1 --max-time 4 -D "$HEADERS" -o "$RESPONSE" -w '%{http_code}' "http://$HOST:$PORT/../etc/passwd" 2>/dev/null || true)"
    report "GET traversal attempt rejected" "$([[ "$status" == 403 || "$status" == 400 ]] && echo 1 || echo 0)" "status=$status"
}

test_methods_and_errors() {
    expect_status "POST to GET-only location returns 405" POST /hello.txt 405 --data-binary 'x'
    expect_status "Unsupported PUT returns 501" PUT /hello.txt 501

    raw_exchange $'GET / HTTP/1.1\r\nConnection: close\r\n\r\n' "$RUNTIME/no_host.raw"
    report "HTTP/1.1 without Host returns 400" "$([[ "$(awk 'NR==1 {print $2}' "$RUNTIME/no_host.raw")" == 400 ]] && echo 1 || echo 0)"

    expect_status "Request body over configured limit returns 413" POST /uploads/too-big.txt 413 --data-binary "$(printf '%065d' 0)"

    raw_exchange $'POST /uploads/bad.txt HTTP/1.1\r\nHost: localhost\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n0\r\n\r\n' "$RUNTIME/conflicting_framing.raw"
    report "Content-Length plus Transfer-Encoding rejected" "$([[ "$(awk 'NR==1 {print $2}' "$RUNTIME/conflicting_framing.raw")" == 400 ]] && echo 1 || echo 0)"

    raw_exchange $'GET / HTTP/1.1\r\nBroken-Header\r\nHost: localhost\r\nConnection: close\r\n\r\n' "$RUNTIME/bad_header.raw"
    report "Malformed header returns 400" "$([[ "$(awk 'NR==1 {print $2}' "$RUNTIME/bad_header.raw")" == 400 ]] && echo 1 || echo 0)"
}

test_post_delete() {
    local status
    status="$(curl_status POST /uploads/test.txt --data-binary 'upload-content-123')"
    report "POST creates uploaded file (201)" "$([[ "$status" == 201 && -f "$UPLOADS/test.txt" ]] && cmp -s <(printf 'upload-content-123') "$UPLOADS/test.txt" && echo 1 || echo 0)" "status=$status"

    status="$(curl_status POST /uploads/test.txt --data-binary 'replacement')"
    report "POST replaces existing file (200)" "$([[ "$status" == 200 ]] && cmp -s <(printf 'replacement') "$UPLOADS/test.txt" && echo 1 || echo 0)" "status=$status"

    status="$(curl_status DELETE /uploads/test.txt)"
    report "DELETE removes uploaded file (204)" "$([[ "$status" == 204 && ! -e "$UPLOADS/test.txt" ]] && echo 1 || echo 0)" "status=$status"
    expect_status "DELETE missing file returns 404" DELETE /uploads/not-there.txt 404

    # curl sends chunked framing when Transfer-Encoding: chunked is supplied
    # and Content-Length is explicitly removed.
    printf 'Wikipedia' > "$RUNTIME/chunked.body"
    status="$(curl -sS --http1.1 --max-time 4 -X POST \
        -H 'Transfer-Encoding: chunked' -H 'Content-Length:' \
        -D "$HEADERS" -o "$RESPONSE" -w '%{http_code}' \
        --data-binary @"$RUNTIME/chunked.body" \
        "http://$HOST:$PORT/uploads/chunked.txt" 2>/dev/null || true)"
    report "Chunked POST body is decoded" "$([[ "$status" == 201 && -f "$UPLOADS/chunked.txt" ]] && cmp -s <(printf 'Wikipedia') "$UPLOADS/chunked.txt" && echo 1 || echo 0)" "status=$status"
}

test_keepalive() {
    # Sequential HTTP/1.1 requests on one TCP connection.
    local ok=1
    if ! exec 3<>"/dev/tcp/$HOST/$PORT"; then
        report "HTTP/1.1 sequential keep-alive requests" 0 "connect failed"
        return
    fi
    printf 'GET /hello.txt HTTP/1.1\r\nHost: localhost\r\n\r\n' >&3
    read_http_response || ok=0
    [[ "$RAW_STATUS" == 200 ]] || ok=0
    [[ "$RAW_HEADERS" == *$'Connection: keep-alive'* || "$RAW_HEADERS" == *$'connection: keep-alive'* ]] || ok=0
    printf 'GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' >&3 || ok=0
    read_http_response || ok=0
    [[ "$RAW_STATUS" == 200 ]] || ok=0
    exec 3<&- 3>&-
    report "HTTP/1.1 sequential keep-alive requests" "$ok"

    # Two requests written together; second response asks the server to close.
    raw_exchange $'GET /hello.txt HTTP/1.1\r\nHost: localhost\r\n\r\nGET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' "$RUNTIME/pipelined.raw"
    local count
    count="$(grep -cE '^HTTP/1\.[01] 200' "$RUNTIME/pipelined.raw" || true)"
    report "Two pipelined requests preserved and answered in order" "$([[ "$count" == 2 ]] && echo 1 || echo 0)" "200 responses=$count"

    # Explicit HTTP/1.1 close.
    raw_exchange $'GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' "$RUNTIME/close.raw"
    report "HTTP/1.1 Connection: close returns a response" "$([[ "$(awk 'NR==1 {print $2}' "$RUNTIME/close.raw")" == 200 ]] && echo 1 || echo 0)"

    # HTTP/1.0 default close.
    raw_exchange $'GET / HTTP/1.0\r\n\r\n' "$RUNTIME/http10_close.raw"
    report "HTTP/1.0 defaults to close" "$([[ "$(awk 'NR==1 {print $2}' "$RUNTIME/http10_close.raw")" == 200 ]] && echo 1 || echo 0)"

    # HTTP/1.0 explicit keep-alive followed by a close request.
    raw_exchange $'GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\nGET /hello.txt HTTP/1.0\r\nConnection: close\r\n\r\n' "$RUNTIME/http10_keepalive.raw"
    count="$(grep -cE '^HTTP/1\.[01] 200' "$RUNTIME/http10_keepalive.raw" || true)"
    report "HTTP/1.0 explicit keep-alive" "$([[ "$count" == 2 ]] && echo 1 || echo 0)" "200 responses=$count"
}

test_partial_and_concurrent() {
    local output="$RUNTIME/partial.raw"
    timeout 4 bash -c '
        host="$1" port="$2"
        exec 3<>/dev/tcp/${host}/${port} || exit 10
        printf "GET /hello" >&3; sleep 0.05
        printf ".txt HTTP/1.1\r\nHost: " >&3; sleep 0.05
        printf "localhost\r\nConnection: close\r\n\r\n" >&3
        cat <&3
    ' _ "$HOST" "$PORT" > "$output" 2>/dev/null || true
    report "Request received in several TCP writes" "$([[ "$(awk 'NR==1 {print $2}' "$output")" == 200 ]] && grep -q 'HELLO_FILE_OK' "$output" && echo 1 || echo 0)"

    local pids=() i status_ok=1
    for i in {1..8}; do
        curl -sS --http1.1 --max-time 5 -H 'Connection: close' \
            -o "$RUNTIME/concurrent_$i.body" -w '%{http_code}' \
            "http://$HOST:$PORT/hello.txt" > "$RUNTIME/concurrent_$i.status" 2>/dev/null &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do wait "$pid" || status_ok=0; done
    for i in {1..8}; do
        [[ "$(cat "$RUNTIME/concurrent_$i.status" 2>/dev/null)" == 200 ]] || status_ok=0
        grep -q 'HELLO_FILE_OK' "$RUNTIME/concurrent_$i.body" 2>/dev/null || status_ok=0
    done
    report "Eight concurrent clients" "$status_ok"
}

main() {
    echo "Webserv integration tests (CGI excluded)"
    echo "Project: $ROOT"
    echo "Target:  $HOST:$PORT"
    echo

    if [[ ! -f "$ROOT/Makefile" ]]; then
        echo "ERROR: Makefile not found at $ROOT. Put this script in <project>/tests/." >&2
        exit 2
    fi

    if ! make -C "$ROOT" re; then
        echo "ERROR: compilation failed." >&2
        exit 2
    fi

    prepare
    start_server || exit 2

    test_get
    test_methods_and_errors
    test_post_delete
    test_keepalive
    test_partial_and_concurrent

    echo
    printf 'RESULT: %d passed, %d failed\n' "$PASSED" "$FAILED"
    echo "Server log: $SERVER_LOG"
    [[ "$FAILED" -eq 0 ]]
}

main "$@"
