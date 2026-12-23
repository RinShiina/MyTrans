#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
adb=${ADB_PATH:-"$PWD/.build/adb/platform-tools/adb"}
probe=.build/direct/probe
mode=${1:---scan}
case "$mode" in
    --scan|--interfaces|--join|--lan|--lan6|--safe|--auto|--reverse|--peer) ;;
    *) exit 2 ;;
esac
if pgrep -x MyTrans >/dev/null || "$adb" -d shell pidof my.trans >/dev/null; then
    echo "Stop both daily clients before using their Bluetooth service." >&2
    exit 2
fi
[[ ${FREQ:-0} =~ ^[0-9]{1,4}$ && ${BAND:-auto} =~ ^(auto|2|5)$ ]] || exit 2
if [[ "$mode" == --auto ]]; then export PHONE_IF=${PHONE_IF:-mosey0}; fi
[[ ${WIFI_POLICY:-observe} =~ ^(observe|hold|aware|scan|scan-visible)$ ]] || exit 2
[[ ${PHONE_IF:-none} =~ ^[a-zA-Z][a-zA-Z0-9_]{0,14}$ ]] || exit 2
if [[ "$mode" == --peer && -z ${PHONE_IF:-} ]]; then exit 2; fi
[[ ${BT_INIT:-mac} =~ ^(mac|phone)$ ]] || exit 2
[[ ${PREFLIGHT:-1} =~ ^(0|1)$ ]] || exit 2
survey=false
if [[ "$mode" == --scan || "$mode" == --interfaces ]]; then survey=true; fi
id=$("$probe" --identity)
peer=$(defaults read local.mytrans.desktop peer)
report=$(mktemp)
trap 'rm -f "$report"' EXIT
phone() {
    "$adb" -d shell am instrument -w --user 0 -e peer "$id" -e initiator "${BT_INIT:-mac}" \
        -e policy "${WIFI_POLICY:-observe}" -e peerInterface "${PHONE_IF:-none}" \
        -e survey "$survey" -e frequency "${FREQ:-0}" -e band "${BAND:-auto}" my.trans.direct/.Runner >"$report"
}
status=0
if [[ ${BT_INIT:-mac} == phone ]]; then
    "$probe" "$mode" <<< "$peer" &
    pid=$!
    sleep 1
    if kill -0 "$pid" 2>/dev/null; then phone || status=$?; fi
    wait "$pid" || status=$?
else
    phone &
    pid=$!
    sleep 1
    if kill -0 "$pid" 2>/dev/null; then
        "$probe" "$mode" <<< "$peer" || status=$?
    else
        status=1
    fi
    wait "$pid"
fi
cat "$report"
grep -q '^INSTRUMENTATION_CODE: 0' "$report" || exit 1
grep -q '^INSTRUMENTATION_RESULT: removed=true' "$report" || exit 1
if [[ "$mode" != --scan && "$mode" != --interfaces ]]; then
    grep -q '^INSTRUMENTATION_RESULT: data=verified' "$report" || exit 1
fi
exit "$status"
