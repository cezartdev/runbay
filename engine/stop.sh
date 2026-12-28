#!/bin/sh
# Stops the engine in order: dockerd stops the containers first.

pid=$(pgrep -x dockerd) || exit 0
kill -TERM $pid
tenths=0
while pgrep -x dockerd >/dev/null && [ $tenths -lt 300 ]; do sleep 0.1; tenths=$((tenths + 1)); done
sync
