#!/usr/bin/env bash
# video-digest.test.sh — DIVE-10919 (box report 3957).
#
# 5dive-video-digest turns a video into frames and speech on one timeline, and
# says which tracks the file has. Offline: ffmpeg builds the fixtures, and a
# fake 5dive-transcribe (VOICE_TRANSCRIBE_BIN) answers with what the real one
# prints, logging each call. Graded:
#   1. a 20 s H.264+AAC clip, sound at 0:01 and 0:12: both tracks reported,
#      10 frames named by their time, each sound piece heard ON ITS OWN and
#      timed where it sits (0:01, 0:12), the original AAC kept beside them;
#   2. a clip with no audio track says so, and hearing is never called;
#   3. an audio track of pure silence: "no speech heard", hearing never called;
#   4. a backend that returns text only (OpenRouter's json): the piece's span;
#   5. hearing that fails: the reason is in the timeline, the frames still are;
#   6. --scenes: a frame at the start and at the cut, none between;
#   7. a long video: the gap widens so the frames stay within 60;
#   8. bad calls are refused with exit 2, a non-video with exit 1;
#   9. the skill and the manifest that registers it;
#  10. NEGATIVE CONTROL: the pause split turned off (GAP 100 s, one piece) ->
#      arm 1's second line at 0:12 is gone, so arm 1 grades the split.
#  11. DIVE-11016: the Coverage line on every digest says what was heard and
#      how the pictures were taken; --review catches a 0.7 s shot at 0:18.2
#      that the default 2 s sampling misses; --checklist lists the owner's
#      notes and the verdict form; bad review calls are refused.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIGEST="$ROOT/voice/lib/5dive-video-digest.sh"
T="$(mktemp -d /tmp/voice-video-digest-test.XXXXXX)"
PASS=0; FAIL=0
trap 'rm -rf "$T"' EXIT

t_ok()   { printf '  ok   %s\n' "$1"; PASS=$((PASS+1)); }
t_fail() { printf '  FAIL %s\n' "$1"; [[ -n "${2:-}" ]] && printf '       %s\n' "$2"; FAIL=$((FAIL+1)); }
t_eq()   { [[ "$2" == "$3" ]] && t_ok "$1" || t_fail "$1" "want [$3] got [$2]"; }
t_has()  { [[ "$2" == *"$3"* ]] && t_ok "$1" || t_fail "$1" "output does not contain [$3]"; }
t_not()  { [[ "$2" != *"$3"* ]] && t_ok "$1" || t_fail "$1" "output contains [$3]"; }

for c in ffmpeg ffprobe jq awk; do command -v "$c" >/dev/null || { echo "missing $c — cannot run"; exit 2; }; done
ff() { ffmpeg -hide_banner -nostdin -loglevel error -y "$@" || { echo "ffmpeg could not build a fixture"; exit 2; }; }

# ---- fixtures ----------------------------------------------------------------
# Two tone bursts stand in for two sentences: 0:01-0:04 and 0:12-0:15.
ff -f lavfi -i testsrc2=s=320x180:r=25:d=10 -f lavfi -i smptebars=s=320x180:r=25:d=10 \
   -f lavfi -i "sine=f=440:d=3" -f lavfi -i "sine=f=660:d=3" -f lavfi -i anullsrc=r=44100:cl=mono \
   -filter_complex "[0:v][1:v]concat=n=2:v=1:a=0[v];[2:a]adelay=1000[a1];[3:a]adelay=12000[a2];[4:a][a1][a2]amix=inputs=3:duration=first:normalize=0,atrim=0:20[a]" \
   -map "[v]" -map "[a]" -c:v libx264 -pix_fmt yuv420p -c:a aac -t 20 "$T/clip.mp4"
ff -f lavfi -i testsrc2=s=320x180:r=25:d=6 -c:v libx264 -pix_fmt yuv420p "$T/mute.mp4"
ff -f lavfi -i testsrc2=s=320x180:r=25:d=6 -f lavfi -i anullsrc=r=44100:cl=mono -t 6 \
   -c:v libx264 -pix_fmt yuv420p -c:a aac "$T/hush.mp4"
ff -f lavfi -i testsrc2=s=160x90:r=5:d=130 -c:v libx264 -pix_fmt yuv420p "$T/long.mp4"
echo "not a video" > "$T/notes.txt"
# DIVE-11016: 25 s, a 0.7 s 'table' (smptebars) at 0:18.2-0:18.9 between two
# stretches of the same picture: no 2 s tick lands on it.
ff -f lavfi -i testsrc2=s=320x180:r=25:d=18.2 -f lavfi -i smptebars=s=320x180:r=25:d=0.7 \
   -f lavfi -i testsrc2=s=320x180:r=25:d=6.1 -filter_complex "[0:v][1:v][2:v]concat=n=3:v=1:a=0[v]" \
   -map "[v]" -c:v libx264 -pix_fmt yuv420p -t 25 "$T/table.mp4"
printf '# notes from the owner\n- No tables on screen\n\n* Logo stays top-left\nSubtitles stay readable\n' > "$T/review-checklist.md"

# ---- fake 5dive-transcribe ---------------------------------------------------
# FAKE_MODE: segments (local whisper's --json) | text (OpenRouter's json) |
# fail (nothing can hear it, exit 75). Every call is logged with the piece length.
cat > "$T/fake-transcribe" <<'SH'
#!/usr/bin/env bash
f="${@: -1}"
d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f")
echo "$d" >> "$FAKE_LOG"
case "${FAKE_MODE:-segments}" in
  segments) jq -nc --argjson d "$d" '{text:"piece", segments:[{start:0.2, end:($d-0.2), text:" a sentence "}]}' ;;
  text)     jq -nc '{text:"words without times"}' ;;
  fail)     echo "5dive voice: the transcriber is still installing on this box (first setup, a few minutes)." >&2; exit 75 ;;
esac
SH
chmod 755 "$T/fake-transcribe"
export VOICE_TRANSCRIBE_BIN="$T/fake-transcribe" FAKE_LOG="$T/calls"

run() { : > "$FAKE_LOG"; OUTPUT=$(bash "$DIGEST" "$@" 2>"$T/err"); RC=$?; CALLS=$(grep -c . "$FAKE_LOG"); }

echo "== 1. a clip with picture and sound =="
run "$T/clip.mp4"
t_eq  "exit 0" "$RC" "0"
t_has "video track reported" "$OUTPUT" "Video track: yes (h264 320x180)"
t_has "audio track reported" "$OUTPUT" "Audio track: yes (aac, 1 ch)"
t_has "10 frames every 2 s" "$OUTPUT" "Frames: 10, every 2s, in $T/clip-digest"
t_eq  "frame files carry their time" "$(cd "$T/clip-digest" && ls frame_*.jpg | head -3 | tr '\n' ' ')" "frame_0000.0s.jpg frame_0002.0s.jpg frame_0004.0s.jpg "
t_has "frame line points at its file" "$OUTPUT" "[00:12.0] frame $T/clip-digest/frame_0012.0s.jpg"
t_eq  "each sound piece heard on its own" "$CALLS" "2"
t_has "first line timed at 0:01" "$OUTPUT" '[00:01.0'
t_has "second line timed at 0:12" "$OUTPUT" '[00:12.0–'
t_eq  "frame before speech at the same second" "$(grep -n '^\[00:12.0' <<<"$OUTPUT" | head -1 | grep -c ' frame ')" "1"
t_eq  "the original AAC kept as it came" "$(ffprobe -v error -show_entries stream=codec_name -of csv=p=0 "$T/clip-digest/audio.m4a")" "aac"
t_eq  "timeline.md is what was printed" "$(cat "$T/clip-digest/timeline.md")" "$OUTPUT"
t_eq  "no work files left behind" "$(cd "$T/clip-digest" && ls -A | grep -c '^\.')" "0"

echo "== 2. no audio track =="
run "$T/mute.mp4"
t_has "says there is no audio track" "$OUTPUT" "Audio track: no audio track"
t_not "no speech line" "$OUTPUT" "Speech:"
t_eq  "hearing never called" "$CALLS" "0"

echo "== 3. a silent audio track =="
run "$T/hush.mp4"
t_has "the track is there" "$OUTPUT" "Audio track: yes"
t_has "no speech heard" "$OUTPUT" "Speech: no speech heard"
t_eq  "silence is never sent to hearing" "$CALLS" "0"

echo "== 4. a backend with no per-line times =="
FAKE_MODE=text run "$T/clip.mp4"
t_has "the piece's span carries the text" "$OUTPUT" '[00:11.8–00:15.2] speech: "words without times"'

echo "== 5. hearing fails =="
FAKE_MODE=fail run "$T/clip.mp4"
t_eq  "still exit 0" "$RC" "0"
t_has "the reason is in the timeline" "$OUTPUT" "Speech: not transcribed: 5dive voice: the transcriber is still installing"
t_eq  "stops after the first refusal" "$CALLS" "1"
t_has "frames are still there" "$OUTPUT" "Frames: 10"

echo "== 6. --scenes =="
run --scenes --no-speech "$T/clip.mp4"
t_eq  "a frame at 0:00 and at the cut" "$(grep -oE '^\[[0-9:.]+\] frame' <<<"$OUTPUT" | tr '\n' ' ')" "[00:00.0] frame [00:10.0] frame "
t_has "no speech when asked" "$OUTPUT" "Speech: not transcribed (--no-speech)"

echo "== 7. a long video =="
run --no-speech "$T/long.mp4"
n=$(grep -c ' frame ' <<<"$OUTPUT")
(( n <= 60 && n >= 55 )) && t_ok "frames stay within 60 ($n)" || t_fail "frames stay within 60" "got $n"
t_has "the gap widened" "$OUTPUT" "every 2.2s"

echo "== 8. bad calls =="
run --every=0 "$T/clip.mp4";      t_eq "--every=0 refused" "$RC" "2"
run --every=2 --scenes "$T/clip.mp4"; t_eq "--every with --scenes refused" "$RC" "2"
run "$T/nope.mp4";                t_eq "a missing file refused" "$RC" "2"
run "$T/notes.txt";               t_eq "a non-video refused" "$RC" "1"
t_has "and says why" "$(cat "$T/err")" "cannot read notes.txt"


echo "== 11. coverage, --review, --checklist (DIVE-11016) =="
run "$T/clip.mp4"
t_has "coverage: sound and sampling stated" "$OUTPUT" "Coverage: sound heard in full; pictures sampled every 2s (10 frames): anything on screen for less than 2s can be missed. A digest, not a continuous watch with sound."
run "$T/mute.mp4"
t_has "coverage: no sound said" "$OUTPUT" "Coverage: no sound: the file has no audio track"
run --no-speech "$T/clip.mp4"
t_has "coverage: sound not heard said" "$OUTPUT" "Coverage: sound NOT heard: (--no-speech)"
FAKE_MODE=fail run "$T/clip.mp4"
t_has "coverage: failed hearing said" "$OUTPUT" "Coverage: sound NOT heard: 5dive voice: the transcriber is still installing"
run --scenes --no-speech "$T/clip.mp4"
t_has "coverage: scene mode's blind spot said" "$OUTPUT" "pictures only at scene changes (2 frames): a change inside one shot can be missed"
run "$T/table.mp4"
t_eq  "default sampling misses the 0:18.2 table" "$(grep -c '^\[00:18\.[2-8]\] frame' <<<"$OUTPUT")" "0"
t_not "no verdict form outside review" "$OUTPUT" "## Your verdict"
run --review "$T/table.mp4"
t_eq  "--review exit 0" "$RC" "0"
t_eq  "--review has a frame on the table" "$(grep -c '^\[00:18\.2\] frame' <<<"$OUTPUT")" "1"
t_has "--review frames the last second too" "$OUTPUT" "[00:24.9] frame"
t_has "--review coverage" "$OUTPUT" "Coverage: no sound: the file has no audio track; pictures every 1s and at each scene change"
t_has "--review prints the verdict form" "$OUTPUT" "## Your verdict (fill in and send)"
t_has "the form quotes the coverage" "$OUTPUT" "- Coverage: no sound: the file has no audio track; pictures every 1s"
run --review --no-speech "$T/long.mp4"
n=$(grep -c ' frame ' <<<"$OUTPUT")
(( n >= 130 )) && t_ok "--review is never thinned for a long video ($n)" || t_fail "--review is never thinned" "got $n"
t_not "--review long: no cut-off" "$OUTPUT" "Stopped at"
run --review --max-frames=5 --no-speech "$T/long.mp4"
t_has "--review honours --max-frames and says the end has none" "$OUTPUT" "stopped at 5 frames, so the end has none"
run --checklist="$T/review-checklist.md" --no-speech "$T/clip.mp4"
t_has "checklist heading" "$OUTPUT" "## The owner's checklist ($T/review-checklist.md)"
t_has "a dash line" "$OUTPUT" "- [ ] No tables on screen: pass/fail, at mm:ss"
t_has "a star line" "$OUTPUT" "- [ ] Logo stays top-left: pass/fail, at mm:ss"
t_has "a bare line" "$OUTPUT" "- [ ] Subtitles stay readable: pass/fail, at mm:ss"
t_not "a comment line is not a note" "$OUTPUT" "notes from the owner: pass"
t_has "checklist row in the verdict form" "$OUTPUT" "- Checklist: each line above, pass or fail, at mm:ss"
run --checklist="$T/nope.md" "$T/clip.mp4";   t_eq "a missing checklist refused" "$RC" "2"
t_has "and says which" "$(cat "$T/err")" "cannot read the checklist $T/nope.md"
run --review --scenes "$T/clip.mp4";          t_eq "--review with --scenes refused" "$RC" "2"
t_eq  "die prints the message only, not the exit code" "$(cat "$T/err")" "5dive video: --review already takes a frame at each scene change; drop --scenes"
SKILL_TXT="$(cat "$ROOT/voice/skills/watch-video/SKILL.md")"
t_has "skill: never review your own cut" "$SKILL_TXT" "Never review your own cut."
t_has "skill: say up front when it cannot see or hear" "$SKILL_TXT" "Check you can see and hear it before you say yes to the review."
t_has "skill: review mode with the checklist" "$SKILL_TXT" "--review --checklist=<project>/review-checklist.md"
t_has "skill: owner notes become the checklist" "$SKILL_TXT" "## The owner's notes become the checklist"

echo "== 9. the skill is shipped and registered =="
SK="$ROOT/voice/skills/watch-video/SKILL.md"
t_eq  "skill named watch-video" "$(sed -n 's/^name: //p' "$SK")" "watch-video"
t_has "skill runs the tool" "$(cat "$SK")" "5dive-video-digest <video>"
t_eq  "manifest declares the skill capability" "$(jq -r '.fivedive.capabilities|index("skill") != null' "$ROOT/voice/.claude-plugin/plugin.json")" "true"
t_has "the installer writes the tool" "$(cat "$ROOT/voice/bin/5dive-setup-voice")" "payload 5dive-video-digest.sh"

echo "== 10. negative control: no pause split =="
VIDEO_DIGEST_GAP=100 run "$T/clip.mp4"
t_eq  "one piece only" "$CALLS" "1"
[[ "$OUTPUT" != *'[00:12.0–'* ]] && t_ok "arm 1's 0:12 line goes missing — arm 1 grades the split" \
  || t_fail "negative control" "the 0:12 line survived with the split off"

echo
echo "video-digest: $PASS passed, $FAIL failed"
(( FAIL == 0 ))
