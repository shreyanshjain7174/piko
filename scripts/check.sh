#!/usr/bin/env bash
# Every check in one place, side by side. Prints one line per part and the first failures.
#   scripts/check.sh          everything
#   scripts/check.sh --fast   module tests and the keyboard check, no simulator
# PIKO_SIMULATOR picks another simulator by name or id.
set -uo pipefail
cd "$(dirname "$0")/.."

LOGS="$PWD/.build/check/logs"
SIMULATOR="${PIKO_SIMULATOR:-iPhone 17}"
[[ "$SIMULATOR" =~ ^[0-9A-F-]{36}$ ]] && DESTINATION="id=$SIMULATOR" || DESTINATION="platform=iOS Simulator,name=$SIMULATOR"
mkdir -p "$LOGS"
# Xcode rewrites this file when it resolves the package. The check must not change the project.
cp Package.resolved "$LOGS/Package.resolved"
trap 'cp "$LOGS/Package.resolved" Package.resolved' EXIT

names=() pids=()
part() {
  local name="$1"; shift
  ( "$@" > "$LOGS/$name.log" 2>&1; code=$?; echo "$SECONDS" > "$LOGS/$name.time"; exit $code ) &
  names+=("$name"); pids+=($!)
}

app() {
  (cd App && xcodegen generate) && xcodebuild test -project App/Piko.xcodeproj -scheme Piko \
    -destination "$DESTINATION" -derivedDataPath .build/check/app ARCHS=arm64 \
    -only-testing:PikoAppTests -parallel-testing-enabled NO
}
capture() {
  xcodebuild test -scheme Piko-Package -destination "$DESTINATION" -derivedDataPath .build/check/package \
    ARCHS=arm64 -only-testing:PikoTranscribeTests -only-testing:PikoAudioTests -parallel-testing-enabled NO
}
security() {
  semgrep scan --config p/swift --config p/secrets --metrics=off --error --quiet App Sources Tests scripts
}

part modules make test
part keyboard python3 scripts/check_keyboard_dependencies.py
if [[ "${1:-}" != --fast ]]; then
  part app app
  part capture capture
  command -v semgrep > /dev/null && part security security || echo "SKIP  security   semgrep is not installed"
fi

failed=0
for i in "${!names[@]}"; do
  name="${names[$i]}" log="$LOGS/${names[$i]}.log"
  if wait "${pids[$i]}"; then result=PASS; else result=FAIL; failed=1; fi
  tests="$(sed -nE 's/.*Test run with ([0-9]+) tests? .*/\1/p' "$log" | awk '{ n += $1 } END { if (n) print n " tests" }')"
  # A run that finds no tests also exits with 0.
  if [[ "$name" =~ ^(modules|app|capture)$ && $result == PASS && -z "$tests" ]]; then result=FAIL failed=1 tests="ran no tests"; fi
  printf '%s  %-9s  %4ss  %s\n' "$result" "$name" "$(cat "$LOGS/$name.time")" "$tests"
  if [[ $result == FAIL ]]; then
    { grep -E 'recorded an issue|error:' "$log" | sort -u | head -5 | grep . || grep . "$log" | tail -8; } | cut -c1-300
    echo "      full log: .build/check/logs/$name.log"
  fi
done
exit $failed
