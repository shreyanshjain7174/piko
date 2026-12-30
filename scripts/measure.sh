#!/usr/bin/env bash
# Times Piko's own speech, turn and model code on this Mac, next to the last run.
#   scripts/measure.sh turn      spoken clips: when listening ended and when the reply was ready
#   scripts/measure.sh answers   everyday requests: what Piko decided, and how long it took
#   scripts/measure.sh voice     Bella saying 6 replies: time to the first sound and to the last
#   scripts/measure.sh over      someone talking over Bella, and Bella alone, which Piko must ignore
# Nothing else should be busy on the Mac meanwhile. These are not iPhone numbers.
set -euo pipefail
cd "$(dirname "$0")/.."

WHAT="${1:-turn}"
case "$WHAT" in
  turn) TEST='turn()' ;;
  answers) TEST='answers()' ;;
  voice) TEST='voice()' ;;
  over) TEST='over()' ;;
  *) echo "Usage: $0 turn|answers|voice|over" >&2; exit 2 ;;
esac
OUT="$PWD/.build/measure" CLIPS="$PWD/.build/measure/clips"
mkdir -p "$CLIPS"

# Synthetic speech. [[slnc 800]] is a pause of 0.8 s in the middle of a sentence.
while IFS='|' read -r name voice text; do
  [[ -f "$CLIPS/$name.wav" ]] || say -v "$voice" --data-format=LEI16@16000 -o "$CLIPS/$name.wav" "$text"
done <<'CLIPS'
abilities|Tara|What can you do for me?
capital|Samantha|What is the capital of France?
greeting|Rishi|How are you?
pause-airport|Aman|I want to go to the [[slnc 700]] airport on Friday.
pause-boss|Samantha|I had a rough day. [[slnc 800]] My boss shouted at me.
pause-capital|Rishi|What is the [[slnc 700]] capital of France?
pause-dentist|Rishi|Remind me to [[slnc 800]] call the dentist tomorrow.
pause-weekend|Rishi|Can you help me plan [[slnc 900]] my weekend?
CLIPS

cp Package.resolved "$OUT/Package.resolved"
trap 'cp "$OUT/Package.resolved" Package.resolved' EXIT
# Live Activities, which the package also builds, need Mac Catalyst 27.3.
failed=0
xcodebuild test -scheme Piko-Package -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' \
  -derivedDataPath .build/check/measure ARCHS=arm64 IPHONEOS_DEPLOYMENT_TARGET=27.3 \
  "-only-testing:PikoMeasureTests/MeasureTests/$TEST" -parallel-testing-enabled NO > "$OUT/$WHAT.log" 2>&1 || failed=1
sed -n 's/^MEASURE //p' "$OUT/$WHAT.log" > "$OUT/$WHAT.new"

if [[ $failed == 1 || ! -s "$OUT/$WHAT.new" ]]; then
  echo "FAIL  $WHAT" >&2
  { grep -E 'recorded an issue|error:' "$OUT/$WHAT.log" || tail -5 "$OUT/$WHAT.log"; } | sort -u | head -5 >&2
  echo "      full log: .build/measure/$WHAT.log" >&2
  exit 1
fi
touch "$OUT/$WHAT.last"
if [[ $WHAT == voice ]]; then
  echo "Seconds from the finished reply. Sound is the first sentence ready to play, all is the last."
  printf '%6s %6s %6s  %s\n' 'sound' 'all' 'last' 'reply'
elif [[ $WHAT == over ]]; then
  echo "Heard is 1 when Piko noticed someone. After is seconds from their first sound."
  printf '%6s %6s %6s  %s\n' 'heard' 'after' 'last' 'clip'
else
  echo "Seconds. Reply is the whole reply, before it is spoken."
  printf '%6s %6s %6s  %s\n' 'ended' 'reply' 'last' 'heard | reply'
fi
awk 'FILENAME == ARGV[1] { last[$1] = $3; next }
     { was = ($1 in last) ? last[$1] : "-"; line = $0; sub(/^[^|]*\| /, "", line)
       printf "%6s %6s %6s  %s\n", $2, $3, was, substr(line, 1, 110); sum += $3; n++ }
     END { printf "%6s %6.2f         mean of %d\n", "", sum / n, n }' "$OUT/$WHAT.last" "$OUT/$WHAT.new"
mv "$OUT/$WHAT.new" "$OUT/$WHAT.last"
sed -n 's/^MEASURED //p' "$OUT/$WHAT.log"
