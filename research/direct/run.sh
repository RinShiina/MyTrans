#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
adb=${ADB_PATH:-"$PWD/.build/adb/platform-tools/adb"}
probe=.build/direct/probe
mode=${1:---scan}
[[ "$mode" == --scan || "$mode" == --join ]] || exit 2
if pgrep -x MyTrans >/dev/null || "$adb" -d shell pidof my.trans >/dev/null; then
    echo "Stop both daily clients before using their Bluetooth service." >&2
    exit 2
fi
id=$("$probe" --identity)
peer=$(defaults read local.mytrans.desktop peer)
report=$(mktemp)
trap 'rm -f "$report"' EXIT
"$adb" -d shell am instrument -w --user 0 -e peer "$id" -e band "${BAND:-auto}" my.trans.direct/.Runner >"$report" &
pid=$!
sleep 1
status=0
if kill -0 "$pid" 2>/dev/null; then
    "$probe" "$mode" <<< "$peer" || status=$?
else
    status=1
fi
wait "$pid"
cat "$report"
grep -q '^INSTRUMENTATION_CODE: 0' "$report" || exit 1
grep -q '^INSTRUMENTATION_RESULT: removed=true' "$report" || exit 1
if [[ "$mode" == --join ]]; then
    grep -q '^INSTRUMENTATION_RESULT: data=verified' "$report" || exit 1
fi
exit "$status"
