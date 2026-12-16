#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/updates/common.sh
source "$SCRIPT_DIR/common.sh"

ACTION="${1:-status}"
FEED_DIR="${2:-${UPDATE_TEST_ROOT}/feed}"
PORT="${3:-$UPDATE_TEST_PORT}"
PID_FILE="$UPDATE_TEST_ROOT/server.pid"
LOG_FILE="$UPDATE_TEST_ROOT/server.log"

stop_server() {
    if [ -f "$PID_FILE" ]; then
        local pid
        pid="$(cat "$PID_FILE" 2>/dev/null || true)"
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
            for _ in $(seq 1 20); do
                if ! kill -0 "$pid" 2>/dev/null; then
                    break
                fi
                sleep 0.1
            done
            kill -9 "$pid" 2>/dev/null || true
        fi
        rm -f "$PID_FILE"
    fi
}

case "$ACTION" in
    start)
        if [ ! -d "$FEED_DIR" ]; then
            echo "ERROR: Feed directory does not exist: $FEED_DIR" >&2
            exit 1
        fi
        mkdir -p "$UPDATE_TEST_ROOT"
        stop_server
        python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$FEED_DIR" >"$LOG_FILE" 2>&1 &
        SERVER_PID=$!
        echo "$SERVER_PID" > "$PID_FILE"
        for _ in $(seq 1 30); do
            if python3 - "$PORT" <<'PY' >/dev/null 2>&1
import socket, sys
s = socket.socket()
s.settimeout(0.2)
s.connect(("127.0.0.1", int(sys.argv[1])))
s.close()
PY
            then
                echo "Test update server running on http://127.0.0.1:${PORT}/ (PID ${SERVER_PID}, dir=${FEED_DIR})"
                exit 0
            fi
            sleep 0.1
        done
        echo "ERROR: Local update server failed to bind 127.0.0.1:${PORT}" >&2
        cat "$LOG_FILE" >&2 || true
        stop_server
        exit 1
        ;;
    stop)
        stop_server
        echo "Stopped test update server."
        ;;
    status)
        if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE" 2>/dev/null || echo 0)" 2>/dev/null; then
            echo "Running (PID $(cat "$PID_FILE"))"
        else
            echo "Not running"
        fi
        ;;
    *)
        echo "Usage: $0 {start <feed_dir> [port]|stop|status}" >&2
        exit 2
        ;;
esac
