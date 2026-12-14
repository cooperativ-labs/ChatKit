#!/bin/sh
# Replays ChatReplay workloads through the gallery and collects one JSON
# report per run, then summarises them against the proposal's targets.
#
#   Scripts/streaming-replay.sh --udid <simulator or device id> [--device] \
#     [--runs 5] [--out /tmp/chat-replay] [--workloads "mixed-paced fence-closed"] \
#     [--modes "following selected"] [--team <development team>] [--no-build] [--no-cycles]
#
# Simulator runs need no signing. A device run (--device) signs with --team
# and installs over USB or the network; unlock the device first.
#
# Each workload runs once as a warmup, then --runs times with the stage
# probes on, alternating with --runs times with them off for the workloads
# whose frame and turn timings are compared both ways. One extra run replays
# mixed-burst ten times, opening and closing the conversation, for retained
# memory.
set -eu

cd "$(dirname "$0")/.."
ROOT=$(pwd)
BUNDLE=dev.cooperativ.chatkit.gallery
UDID=""
DEVICE=0
RUNS=5
OUT=/tmp/chat-replay
WORKLOADS="mixed-paced mixed-burst fence-closed fence-open fence-crlf fence-crlf-split mixed-correction structure-edits conversation-switch access-loss stale-result corpus-characters corpus-scalars"
MODES="following selected"
OVERHEAD="mixed-paced mixed-burst fence-closed"
TEAM=""
BUILD=1
CYCLES=1

while [ $# -gt 0 ]; do
  case "$1" in
    --udid) UDID=$2; shift 2 ;;
    --device) DEVICE=1; shift ;;
    --runs) RUNS=$2; shift 2 ;;
    --out) OUT=$2; shift 2 ;;
    --workloads) WORKLOADS=$2; shift 2 ;;
    --modes) MODES=$2; shift 2 ;;
    --team) TEAM=$2; shift 2 ;;
    --no-build) BUILD=0; shift ;;
    --no-cycles) CYCLES=0; shift ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
done
[ -n "$UDID" ] || { echo "--udid is required" >&2; exit 2; }

mkdir -p "$OUT"
DERIVED="$ROOT/.build/replay-derived-data"
REVISION=$(git rev-parse --short HEAD)
if ! git diff --quiet HEAD -- Sources Gallery Package.swift; then REVISION="$REVISION-dirty"; fi
SESSION=$(date +%Y%m%d%H%M%S)

if [ "$DEVICE" = 1 ]; then
  PLATFORM=iphoneos
  DESTINATION="id=$UDID"
  SIGNING="-allowProvisioningUpdates DEVELOPMENT_TEAM=$TEAM"
else
  PLATFORM=iphonesimulator
  DESTINATION="platform=iOS Simulator,id=$UDID"
  SIGNING="CODE_SIGNING_ALLOWED=NO"
  xcrun simctl boot "$UDID" 2>/dev/null || true
fi
APP="$DERIVED/Build/Products/Release-$PLATFORM/ChatKitGallery.app"

if [ "$BUILD" = 1 ]; then
  # shellcheck disable=SC2086
  xcodebuild build -project Gallery/ChatKitGallery.xcodeproj -scheme ChatKitGallery \
    -configuration Release -destination "$DESTINATION" -derivedDataPath "$DERIVED" $SIGNING -quiet
fi

if [ "$DEVICE" = 1 ]; then
  xcrun devicectl device install app --device "$UDID" "$APP" >/dev/null
else
  xcrun simctl install "$UDID" "$APP"
fi

{
  echo "revision: $REVISION"
  # Uncommitted sources, named by content, so a dirty run can be matched later.
  echo "worktree digest: $(git ls-files -m -o --exclude-standard -- Sources Gallery Scripts Tests Package.swift | sort | xargs shasum 2>/dev/null | shasum | cut -c1-16)"
  git status --short -- Sources Gallery Scripts Tests Package.swift
  echo "session: $SESSION"
  echo "target: $UDID (device=$DEVICE)"
  xcodebuild -version | tr '\n' ' '; echo
  sw_vers | tr '\n' ' '; echo
  sysctl -n machdep.cpu.brand_string
  if [ "$DEVICE" = 1 ]; then
    xcrun devicectl device info details --device "$UDID" 2>/dev/null | grep -E "marketingName|productType|osVersionNumber|buildVersion" || true
  else
    xcrun simctl list devices | grep "$UDID" || true
  fi
} > "$OUT/environment-$SESSION.txt"

launch() {
  if [ "$DEVICE" = 1 ]; then
    xcrun devicectl device process launch --device "$UDID" --terminate-existing --console "$BUNDLE" -- "$@" 2>&1 \
      | grep -E "^REPLAY_" || true
  else
    xcrun simctl launch --console-pty --terminate-running-process "$UDID" "$BUNDLE" "$@" 2>&1 \
      | grep -E "^REPLAY_" || true
  fi
}

run() {
  workload=$1 mode=$2 label=$3; shift 3
  echo "$workload $mode $label $*" >&2
  launch -replay "$workload" -replayMode "$mode" -replayRun "$SESSION.$label" -replayRevision "$REVISION" -replayExit "$@" \
    | grep REPLAY_SUMMARY >&2 || true
}

for workload in $WORKLOADS; do
  for mode in $MODES; do
    run "$workload" "$mode" warmup
    i=1
    while [ "$i" -le "$RUNS" ]; do
      run "$workload" "$mode" "r$i"
      case " $OVERHEAD " in
        *" $workload "*) [ "$mode" = following ] && run "$workload" "$mode" "r$i" -replayProbes off ;;
      esac
      i=$((i + 1))
    done
  done
done
[ "$CYCLES" = 1 ] && run mixed-burst following cycles -replayCycles 10

if [ "$DEVICE" = 1 ]; then
  xcrun devicectl device copy from --device "$UDID" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
    --source Documents/replay --destination "$OUT/reports-$SESSION" >/dev/null
else
  CONTAINER=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
  mkdir -p "$OUT/reports-$SESSION"
  cp "$CONTAINER"/Documents/replay/*"$SESSION"*.json "$OUT/reports-$SESSION/"
fi
find "$OUT/reports-$SESSION" -name "*.json" ! -name "*$SESSION*" -delete

swift Scripts/replay-report.swift "$OUT/reports-$SESSION" > "$OUT/summary-$SESSION.md"
echo "$OUT/summary-$SESSION.md"
