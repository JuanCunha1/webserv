#!/usr/bin/env bash
# Run the complete project integration suite.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAILED=0

run_suite() {
    local script="$1"
    printf '\n========== %s ==========\n' "$script"
    if bash "$ROOT/tests/$script"; then
        printf '[SUITE PASS] %s\n' "$script"
    else
        printf '[SUITE FAIL] %s\n' "$script"
        FAILED=$((FAILED + 1))
    fi
}

run_suite run_webserv_tests.sh
run_suite run_cgi_tests.sh
run_suite run_shell_cgi_tests.sh

printf '\nCOMPLETE TEST RESULT: %d suite(s) failed\n' "$FAILED"
[[ "$FAILED" -eq 0 ]]
