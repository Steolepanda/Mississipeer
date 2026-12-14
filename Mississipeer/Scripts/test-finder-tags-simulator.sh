#!/bin/sh
# DEC-0045: Finder tags from a Mac engine to the real iOS engine in the Simulator.
# Starts a private Mac Syncthing (the pinned binary, loopback only, no discovery,
# relays or port mapping), writes its address to .build/finder-tag-simulator-peer.json,
# and runs FinderTagSimulatorLoopbackTests on an iOS Simulator. Needs the iOS
# engine framework (Scripts/build-syncthing-bridge.sh). Never touches the
# owner's own Mississipeer engine or folders.
set -eu

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
BINARY="${PROJECT_ROOT}/Vendor/Syncthing/syncthing"
BUILD_ROOT="${PROJECT_ROOT}/../.build"
HANDOFF="${BUILD_ROOT}/finder-tag-simulator-peer.json"
DESTINATION="${MISSISSIPEER_SIMULATOR_DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
DERIVED_DATA="${MISSISSIPEER_SIMULATOR_DERIVED_DATA:-${BUILD_ROOT}/DerivedData-verify}"

[ -x "${BINARY}" ] || { echo "error: bootstrap Syncthing first with Scripts/bootstrap-syncthing.sh" >&2; exit 1; }
"${BINARY}" --version | grep -q ' v2\.1\.2 ' || { echo "error: only the pinned v2.1.2 engine is accepted" >&2; exit 1; }

mkdir -p "${BUILD_ROOT}"
RUN_DIR="$(mktemp -d "${BUILD_ROOT}/finder-tag-simulator.XXXXXX")"
HOME_DIR="${RUN_DIR}/mac-home"
FOLDER="${RUN_DIR}/mac-folder"
mkdir -p "${FOLDER}"
PID=""
cleanup() {
  if [ -n "${PID}" ]; then
    kill "${PID}" 2>/dev/null || true
    wait "${PID}" 2>/dev/null || true
  fi
  rm -f "${HANDOFF}"
  rm -rf "${RUN_DIR}"
}
trap cleanup EXIT INT TERM

free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'; }
GUI_PORT="$(free_port)"
SYNC_PORT="$(free_port)"
PHONE_PORT="$(free_port)"
API_KEY="$(python3 -I -c 'import secrets; print(secrets.token_hex(20))')"

# The phone's identity and config are generated here too: the iOS engine makes its
# own only in an empty home, and would then start with discovery and relays on.
PHONE_HOME="${RUN_DIR}/phone-home"
loopback_only() {
python3 -I - "$1" "$2" <<'PY'
import sys, xml.etree.ElementTree as ET
path, port = sys.argv[1], sys.argv[2]
tree = ET.parse(path)
options = tree.getroot().find("options")
for name in ("listenAddress",):
    for node in options.findall(name):
        options.remove(node)
values = {
    "listenAddress": f"tcp://127.0.0.1:{port}",
    "globalAnnounceEnabled": "false", "localAnnounceEnabled": "false",
    "relaysEnabled": "false", "natEnabled": "false", "announceLANAddresses": "false",
    "urAccepted": "-1", "crashReportingEnabled": "false", "autoUpgradeIntervalH": "0",
}
for name, value in values.items():
    node = options.find(name)
    if node is None:
        node = ET.SubElement(options, name)
    node.text = value
tree.write(path)
PY
}
"${BINARY}" generate --home="${HOME_DIR}" >/dev/null
"${BINARY}" generate --home="${PHONE_HOME}" >/dev/null
loopback_only "${HOME_DIR}/config.xml" "${SYNC_PORT}"
loopback_only "${PHONE_HOME}/config.xml" "${PHONE_PORT}"

"${BINARY}" serve --home="${HOME_DIR}" --gui-address="127.0.0.1:${GUI_PORT}" --gui-apikey="${API_KEY}" \
  --no-browser --no-port-probing --no-restart --no-upgrade >"${RUN_DIR}/mac.log" 2>&1 &
PID=$!

i=0
until curl -fsS -H "X-API-Key: ${API_KEY}" "http://127.0.0.1:${GUI_PORT}/rest/system/status" >"${RUN_DIR}/status.json" 2>/dev/null; do
  i=$((i + 1))
  [ "${i}" -lt 100 ] || { echo "error: the private Mac engine did not start" >&2; exit 1; }
  sleep 0.1
done
DEVICE_ID="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["myID"])' "${RUN_DIR}/status.json")"

umask 077
python3 -I - "${HANDOFF}" <<PY
import json, sys
json.dump({
    "apiURL": "http://127.0.0.1:${GUI_PORT}",
    "apiKey": "${API_KEY}",
    "deviceID": "${DEVICE_ID}",
    "syncPort": ${SYNC_PORT},
    "folderPath": "${FOLDER}",
    "phoneSyncPort": ${PHONE_PORT},
    "phoneHome": "${PHONE_HOME}",
}, open(sys.argv[1], "w"))
PY

xcodebuild \
  -project "${PROJECT_ROOT}/Mississipeer.xcodeproj" \
  -scheme Mississipeer \
  -destination "${DESTINATION}" \
  -derivedDataPath "${DERIVED_DATA}" \
  CODE_SIGNING_ALLOWED=NO \
  -parallel-testing-enabled NO \
  -only-testing:MississipeerTests/FinderTagSimulatorLoopbackTests \
  test
