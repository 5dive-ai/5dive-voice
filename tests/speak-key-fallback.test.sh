#!/usr/bin/env bash
# speak-key-fallback.test.sh — DIVE-9950.
#
# Offline arms for "a reply whose key fails is spoken in the free voice": no
# box, no credential, no spend. A fake OpenRouter answers 402 (a capped key with
# under $0.50 left) or 200 on demand; a stand-in edge-tts logs the voice it was
# handed. Graded:
#
#   * key works  -> OpenRouter speaks, edge-tts is never called;
#   * key fails  -> THIS reply is an OGG made by edge-tts in the agent's own
#     Microsoft voice (never the OpenRouter voice name), one stderr line names
#     the switch and carries neither the key nor the reply text, and the voice
#     config is byte-for-byte untouched;
#   * the next reply, key topped up -> back on OpenRouter, no edge-tts;
#   * both fail -> exit 1, as before; fallback_local=0 -> exit 1, no edge-tts;
#     an explicit --backend=openrouter (a test of the key) -> exit 1, no edge-tts;
#   * backend=local is unchanged.
#
# Then the fallback arm runs again on a copy with the fallback cut out (the
# pre-DIVE-9950 `openrouter) speak_openrouter || exit 1`): it must go red, or
# the arm proves nothing.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SPEAK_SRC="$ROOT/voice/lib/5dive-speak.sh"
LIB_SRC="$ROOT/voice/lib/voice-backend.sh"
T="$(mktemp -d /tmp/voice-key-fallback-test.XXXXXX)"
PASS=0; FAIL=0
trap 'rm -rf "$T"; [[ -n "${OR_PID:-}" ]] && kill "$OR_PID" 2>/dev/null' EXIT

t_ok()   { printf '  ok   %s\n' "$1"; PASS=$((PASS+1)); }
t_fail() { printf '  FAIL %s\n' "$1"; [[ -n "${2:-}" ]] && printf '       %s\n' "$2"; FAIL=$((FAIL+1)); }

for c in ffmpeg jq python3 curl; do
  command -v "$c" >/dev/null || { echo "missing $c — cannot run"; exit 2; }
done

mkdir -p "$T/bin" "$T/lib" "$T/state/voice" "$T/state/plugins" "$T/connectors"
install -m644 "$LIB_SRC" "$T/lib/voice-backend.sh"
repoint() {  # repoint <src> <dest>
  sed "s#^\. \"\{0,1\}\(\${VOICE_LIB:-\)\{0,1\}/usr/local/lib/5dive/voice-backend.sh}\{0,1\}\"\{0,1\}\$#. $T/lib/voice-backend.sh#" "$1" > "$2"
  chmod 755 "$2"
  grep -q "^\. $T/lib/voice-backend.sh$" "$2" || { echo "harness could not repoint 5dive-speak"; exit 2; }
}
repoint "$SPEAK_SRC" "$T/bin/5dive-speak"

ffmpeg -hide_banner -loglevel error -y -f lavfi -i anullsrc=r=24000:cl=mono -t 0.4 "$T/fx.mp3" </dev/null \
  || { echo "ffmpeg could not build the fixture"; exit 2; }

# edge-tts stand-in: logs the voice; fails while $T/edge-fail exists.
cat > "$T/bin/edge-tts" <<EOF
#!/usr/bin/env bash
out=""; voice=""
while [[ \$# -gt 0 ]]; do case "\$1" in --voice) voice="\$2"; shift 2;; --write-media) out="\$2"; shift 2;; *) shift;; esac; done
printf '%s\n' "\$voice" >> "$T/edge.log"
[[ -e "$T/edge-fail" ]] && { echo "NoAudioReceived: stand-in" >&2; exit 1; }
cp "$T/fx.mp3" "\$out"
EOF
chmod 755 "$T/bin/edge-tts"

# Fake OpenRouter: 402 with OpenRouter's body while $T/or-402 exists, else MP3.
python3 - "$T/or.log" "$T/or.port" "$T/fx.mp3" "$T/or-402" <<'PY' &
import sys, json, os
from http.server import BaseHTTPRequestHandler, HTTPServer
log, portfile, mp3, flag = sys.argv[1:5]
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get('Content-Length') or 0))
        with open(log, 'a') as f: f.write(json.dumps(json.loads(body or b'{}')) + "\n")
        if os.path.exists(flag):
            out = b'{"error":{"message":"This request requires more credits, or fewer max_tokens.","code":402}}'
            self.send_response(402); self.send_header('Content-Type', 'application/json')
        else:
            out = open(mp3, 'rb').read(); self.send_response(200); self.send_header('Content-Type', 'audio/mpeg')
        self.send_header('Content-Length', str(len(out))); self.end_headers(); self.wfile.write(out)
srv = HTTPServer(('127.0.0.1', 0), H)
open(portfile, 'w').write(str(srv.server_address[1]))
srv.serve_forever()
PY
OR_PID=$!
for _ in $(seq 1 50); do [[ -s "$T/or.port" ]] && break; sleep 0.1; done
OR_PORT=$(cat "$T/or.port" 2>/dev/null)
[[ -n "$OR_PORT" ]] || { echo "fake OpenRouter did not start"; exit 2; }

KEY="sk-or-v1-fallbacktestkeyfallbacktestkey99"
printf 'OPENROUTER_API_KEY=%s\n' "$KEY" > "$T/connectors/openrouter.env"
export VOICE_CONFIG="$T/state/voice/config" VOICE_STATE_DIR="$T/state/voice" STATE_DIR="$T/state"
export VOICE_CONNECTORS_DIR="$T/connectors" VOICE_OPENROUTER_BASE="http://127.0.0.1:${OR_PORT}/api/v1"
export VOICE_SEEDED_ACCOUNT_ENV="$T/none.env" VOICE_PERSONA_FILE="$T/none.yaml"
export VOICE_PASSWD_FILE="$T/passwd" VOICE_AGENT_NAME=claude
printf 'claude:x:1000:1000::%s/home/claude:/bin/bash\n' "$T" > "$VOICE_PASSWD_FILE"
export VOICE_EDGE_BACKOFF="" VOICE_EDGE_HEAL="$T/no-heal" FIVE_LOCAL_ONLY_FILE="$T/no-local-only"
export PATH="$T/bin:$PATH"

TEXT="Секретный ответ голосом номер семь."
cfg() { printf '%s\n' "$@" > "$VOICE_CONFIG"; }
# speak <bin> [args...] -> RC, ERR, OR (OpenRouter calls), EDGE (voices handed to edge-tts), OGG
speak() {
  local bin="$1"; shift
  : > "$T/or.log"; : > "$T/edge.log"; rm -f "$T/out.ogg"
  ERR=$("$bin" --out="$T/out.ogg" "$@" "$TEXT" 2>&1 >/dev/null); RC=$?
  OR=$(wc -l < "$T/or.log"); EDGE=$(paste -sd, "$T/edge.log")
  [[ -s "$T/out.ogg" ]] && OGG=1 || OGG=0
}
show() { printf 'rc=%s or=%s edge=[%s] ogg=%s err=[%s]' "$RC" "$OR" "$EDGE" "$OGG" "$ERR"; }

echo "== the agent's own free voice (the reference the fallback must use)"
cfg backend=local
speak "$T/bin/5dive-speak"
AGENT_VOICE="$EDGE"
[[ $RC -eq 0 && $OGG -eq 1 && $OR -eq 0 && -n "$AGENT_VOICE" && "$AGENT_VOICE" != *,* ]] \
  && t_ok "backend=local speaks on edge-tts only, voice $AGENT_VOICE" || t_fail "backend=local unchanged" "$(show)"

echo "== key works: OpenRouter, no edge-tts"
cfg backend=openrouter; rm -f "$T/or-402"
speak "$T/bin/5dive-speak"
[[ $RC -eq 0 && $OGG -eq 1 && $OR -ge 1 && -z "$EDGE" && "$ERR" != *"free voice"* ]] \
  && t_ok "key answers 200 -> OpenRouter voice, edge-tts never called" || t_fail "key answers 200" "$(show)"

echo "== key fails (402): this reply on edge-tts, backend untouched"
cfg backend=openrouter "# fallback_local=0"; cp "$VOICE_CONFIG" "$T/config.before"; : > "$T/or-402"
speak "$T/bin/5dive-speak"
[[ $RC -eq 0 && $OGG -eq 1 && $OR -ge 1 && "$EDGE" == "$AGENT_VOICE" ]] \
  && t_ok "402 -> voice note made by edge-tts in the agent's voice ($AGENT_VOICE)" || t_fail "402 falls back to edge-tts" "$(show)"
n=$(grep -c "speaking it in the free voice (edge-tts) instead" <<<"$ERR")
[[ $n -eq 1 ]] && t_ok "one stderr line names the fallback" || t_fail "one fallback line" "count=$n err=[$ERR]"
[[ "$ERR" != *"$KEY"* && "$ERR" != *"Секретный"* ]] && t_ok "stderr carries neither the key nor the reply text" || t_fail "no key/text on stderr" "$ERR"
cmp -s "$VOICE_CONFIG" "$T/config.before" && t_ok "voice config byte-identical (backend stays openrouter; a commented fallback_local=0 is unset)" \
  || t_fail "config untouched" "$(cat "$VOICE_CONFIG")"

echo "== the next reply, key topped up: back on OpenRouter"
rm -f "$T/or-402"
speak "$T/bin/5dive-speak"
[[ $RC -eq 0 && $OGG -eq 1 && $OR -ge 1 && -z "$EDGE" ]] \
  && t_ok "next reply tries the key again and is back on OpenRouter" || t_fail "returns to the key" "$(show)"

echo "== an OpenRouter voice name never reaches edge-tts"
: > "$T/or-402"
speak "$T/bin/5dive-speak" --voice=alloy
[[ $RC -eq 0 && $OGG -eq 1 && "$EDGE" == "$AGENT_VOICE" ]] \
  && t_ok "--voice=alloy on 402 -> edge-tts gets $AGENT_VOICE, not alloy" || t_fail "override dropped on fallback" "$(show)"

echo "== where it must NOT fall back"
: > "$T/edge-fail"
speak "$T/bin/5dive-speak"
[[ $RC -eq 1 && "$EDGE" == "$AGENT_VOICE" && "$ERR" == *"edge-tts failed"* && "$ERR" != *"sudo 5dive voice backend openrouter"* ]] \
  && t_ok "key and free voice both fail -> exit 1, text reply (no 'switch to OpenRouter' tip)" || t_fail "both fail" "$(show)"
rm -f "$T/edge-fail"
cfg backend=openrouter fallback_local=0
speak "$T/bin/5dive-speak"
[[ $RC -eq 1 && -z "$EDGE" && $OR -ge 1 ]] && t_ok "fallback_local=0 -> exit 1, edge-tts never called" || t_fail "opt-out" "$(show)"
cfg backend=openrouter
speak "$T/bin/5dive-speak" --backend=openrouter
[[ $RC -eq 1 && -z "$EDGE" && $OR -ge 1 ]] && t_ok "explicit --backend=openrouter -> exit 1, edge-tts never called" || t_fail "explicit backend" "$(show)"
cfg backend=local
speak "$T/bin/5dive-speak"
[[ $RC -eq 0 && $OR -eq 0 && "$EDGE" == "$AGENT_VOICE" && "$ERR" != *"free voice"* ]] \
  && t_ok "backend=local with the key failing never calls OpenRouter" || t_fail "local untouched" "$(show)"

echo "== the fallback arm must go red without the fallback"
python3 - "$SPEAK_SRC" "$T/mutant.sh" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
m = re.sub(r'  openrouter\)\n    if ! speak_openrouter; then\n.*?\n    fi ;;\n', '  openrouter) speak_openrouter || exit 1 ;;\n', s, count=1, flags=re.S)
assert m != s, "fallback not found in the source"
open(sys.argv[2], "w").write(m)
PY
repoint "$T/mutant.sh" "$T/bin/5dive-speak-mutant"
cfg backend=openrouter; : > "$T/or-402"
speak "$T/bin/5dive-speak-mutant"
[[ $RC -eq 0 && $OGG -eq 1 && "$EDGE" == "$AGENT_VOICE" ]] \
  && t_fail "mutant (no fallback) still passes the 402 arm — the arm proves nothing" "$(show)" \
  || t_ok "mutant (no fallback) fails the 402 arm (rc=$RC edge=[$EDGE])"

echo
echo "$PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
