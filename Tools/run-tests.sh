#!/bin/bash
# Reminder sync rules, run headless. Never opens or changes real Reminders.
#   ./Tools/run-tests.sh
set -e
cd "$(dirname "$0")/.."
SRC=Sources/Fade
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
# swiftc only allows top-level statements in a file called main.swift.
cp Tools/ReminderTests.swift "$OUT/main.swift"
swiftc -o "$OUT/tests" "$OUT/main.swift" "$SRC/Models.swift" "$SRC/ReminderSync.swift" "$SRC/ReminderPicker.swift"
"$OUT/tests"
