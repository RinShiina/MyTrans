#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
adb=${ADB_PATH:-"$PWD/.build/adb/platform-tools/adb"}
probe=.build/direct/probe
mode=${1:---scan}
case "$mode" in
    --scan|--interfaces|--join|--lan|--lan6|--safe|--reverse|--peer) ;;
    *) exit 2 ;;
esac
if pgrep -x MyTrans >/dev/null || "$adb" -d shell pidof my.trans >/dev/null; then
    echo "Stop both daily clients before using their Bluetooth service." >&2
    exit 2
fi
[[ ${FREQ:-0} =~ ^[0-9]{1,4}$ && ${BAND:-auto} =~ ^(auto|2|5)$ ]] || exit 2
if [[ "$mode" == --peer ]]; then
    [[ ${WIFI_POLICY:-observe} =~ ^(observe|hold|aware)$ ]] || exit 2
    [[ ${PHONE_IF:-} =~ ^[a-zA-Z][a-zA-Z0-9_]{0,14}$ ]] || exit 2
fi
id=$("$probe" --identity)
peer=$(defaults read local.mytrans.desktop peer)
report=$(mktemp)
trap 'rm -f "$report"' EXIT
"$adb" -d shell am instrument -w --user 0 -e peer "$id" -e policy "${WIFI_POLICY:-observe}" -e peerInterface "${PHONE_IF:-none}" -e frequency "${FREQ:-0}" -e band "${BAND:-auto}" my.trans.direct/.Runner >"$report" &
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
if [[ "$mode" != --scan && "$mode" != --interfaces ]]; then
    grep -q '^INSTRUMENTATION_RESULT: data=verified' "$report" || exit 1
fi
exit "$status"
