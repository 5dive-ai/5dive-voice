#!/usr/bin/env bash
# stt-vocabulary.test.sh — DIVE-10107 (box report 2420).
#
# Hearing is told the box's own words. Local whisper `base` heard "5dive" as
# "Five Guys" and garbled four short dashboard notes in a row: nothing in a
# note's sound spells our brand or the agents' names. 5dive-transcribe now
# sends "5dive, <agent names>" (under 200 characters) as whisper-service's
# initial_prompt, and as OpenRouter's prompt.
#
# Offline: a staged passwd (VOICE_PASSWD_FILE), a fake whisper-service and a
# fake OpenRouter on free ports, and the REAL whisper-service.py against a stub
# faster_whisper. Graded:
#   1. local: the request carries initial_prompt "5dive, Felix, Maya" (the lead
#      seat, a system uid and a non-lowercase name left out), beside language;
#   2. 60 seats: whole names, oldest first, under 200 characters;
#   3. OpenRouter: the words ride as prompt; a model that refuses them is asked
#      once more without them, keeping the language;
#   4. whisper-service.py hands initial_prompt to transcribe(), cuts it at 200,
#      refuses a non-string, and lists it in /health's accepts;
#   5. NEGATIVE CONTROL: the engine with its names cap at 0 -> arm 1 goes red.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d /tmp/voice-stt-vocabulary-test.XXXXXX)"
PASS=0; FAIL=0
trap 'rm -rf "$T"; kill ${PIDS:-} 2>/dev/null' EXIT

t_ok()   { printf '  ok   %s\n' "$1"; PASS=$((PASS+1)); }
t_fail() { printf '  FAIL %s\n' "$1"; [[ -n "${2:-}" ]] && printf '       %s\n' "$2"; FAIL=$((FAIL+1)); }
t_eq()   { [[ "$2" == "$3" ]] && t_ok "$1" || t_fail "$1" "want [$3] got [$2]"; }
t_has()  { [[ "$2" == *"$3"* ]] && t_ok "$1" || t_fail "$1" "[$2] does not contain [$3]"; }

for c in jq python3 curl ffmpeg; do command -v "$c" >/dev/null || { echo "missing $c — cannot run"; exit 2; }; done

# The engine as a box has it, its lib repointed at the repo copy.
mkdir -p "$T/bin" "$T/state" "$T/connectors"
build_engine() {  # build_engine <transcribe source> <out>
  sed "s#^\. /usr/local/lib/5dive/voice-backend.sh\$#. $ROOT/voice/lib/voice-backend.sh#" "$1" > "$2"
  chmod 755 "$2"
  grep -q "^\. $ROOT/voice/lib/voice-backend.sh\$" "$2" || { echo "harness could not repoint the engine's lib"; exit 2; }
}
build_engine "$ROOT/voice/lib/5dive-transcribe.sh" "$T/bin/5dive-transcribe"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i anullsrc=r=48000:cl=mono -t 0.5 -c:a libopus "$T/note.ogg" </dev/null \
  || { echo "ffmpeg could not build a fixture"; exit 2; }

cat > "$T/passwd" <<'PW'
root:x:0:0::/root:/bin/bash
agent-sys:x:998:998::/nonexistent:/usr/sbin/nologin
claude:x:1000:1000::/home/claude:/bin/bash
agent-felix:x:1001:1001::/home/agent-felix:/bin/bash
agent-Bad:x:1002:1002::/home/agent-Bad:/bin/bash
agent-maya:x:1003:1003::/home/agent-maya:/bin/bash
PW
export VOICE_PASSWD_FILE="$T/passwd" VOICE_CONFIG="$T/state/config" VOICE_CONNECTORS_DIR="$T/connectors"

# ---- fake whisper-service and fake OpenRouter -----------------------------
python3 - "$T" <<'PY' &
import json, re, sys, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
T = sys.argv[1]
class WS(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get('Content-Length') or 0))
        open(T + '/ws.body', 'w').write(body.decode())
        out = json.dumps({"text": "hello from the box"}).encode()
        self.send_response(200); self.send_header('Content-Length', str(len(out))); self.end_headers(); self.wfile.write(out)
class OR(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get('Content-Length') or 0))
        lm = re.search(rb'name="language"\r\n\r\n([^\r]*)\r\n', body)
        pm = re.search(rb'name="prompt"\r\n\r\n([^\r]*)\r\n', body)
        with open(T + '/or.log', 'a') as f:
            f.write("language=%s prompt=%s\n" % (lm.group(1).decode() if lm else "absent", pm.group(1).decode() if pm else "absent"))
        try: mode = open(T + '/or.mode').read().strip()
        except OSError: mode = ''
        if mode == 'noprompt' and pm:
            out = json.dumps({"error": {"message": "prompt is not supported for this model", "code": 400}}).encode(); self.send_response(400)
        else:
            out = json.dumps({"text": "hello from openrouter"}).encode(); self.send_response(200)
        self.send_header('Content-Length', str(len(out))); self.end_headers(); self.wfile.write(out)
for name, h in (('ws', WS), ('or', OR)):
    s = ThreadingHTTPServer(('127.0.0.1', 0), h)
    open('%s/%s.port' % (T, name), 'w').write(str(s.server_address[1]))
    threading.Thread(target=s.serve_forever, daemon=True).start()
threading.Event().wait()
PY
PIDS="$!"
for _ in $(seq 1 50); do [[ -s "$T/ws.port" && -s "$T/or.port" ]] && break; sleep 0.1; done
[[ -s "$T/ws.port" && -s "$T/or.port" ]] || { echo "the fake services did not start"; exit 2; }
export VOICE_WHISPER_URL="http://127.0.0.1:$(cat "$T/ws.port")"
export VOICE_OPENROUTER_BASE="http://127.0.0.1:$(cat "$T/or.port")/api/v1"

cfg() { printf '%s\n' "$@" > "$VOICE_CONFIG"; }
ws_body() { rm -f "$T/ws.body"; "${ENGINE:-$T/bin/5dive-transcribe}" "$@" >/dev/null 2>&1; jq -c 'del(.path)' "$T/ws.body" 2>/dev/null; }

echo "== local hearing is told the box's own words =="
cfg "backend=local"
t_eq "1. 5dive, then each agent seat's name, oldest first" "$(ws_body "$T/note.ogg")" '{"initial_prompt":"5dive, Felix, Maya"}'
cfg "backend=local" "stt_language=en"
t_eq "...beside the language" "$(ws_body "$T/note.ogg")" '{"language":"en","initial_prompt":"5dive, Felix, Maya"}'
cfg "backend=local"
for i in $(seq 1 60); do printf 'agent-teammate%02d:x:%d:%d::/x:/bin/bash\n' "$i" $((1100 + i)) $((1100 + i)); done > "$T/passwd.big"
big=$(VOICE_PASSWD_FILE="$T/passwd.big" ws_body "$T/note.ogg" | jq -r .initial_prompt)
t_eq "2. 60 seats: under 200 characters" "$(( ${#big} > 0 && ${#big} <= 200 ))" "1"
[[ "$big" =~ ^5dive,\ Teammate01,\ Teammate02,\ .*,\ Teammate[0-9]{2}$ && "$big" != *Teammate60* ]] \
  && t_ok "...whole names, oldest first, the overflow left out" || t_fail "...whole names, oldest first, the overflow left out" "[$big]"

echo "== OpenRouter hearing is told them too =="
printf 'OPENROUTER_API_KEY=sk-or-testkeytestkeytestkey1234\n' > "$T/connectors/openrouter.env"
cfg "backend=openrouter"
or_try() { : > "$T/or.log"; "$T/bin/5dive-transcribe" "$@" >"$T/or.out" 2>"$T/or.err"; printf 'rc=%s %s' "$?" "$(tr '\n' '|' < "$T/or.log")"; }
t_eq "3. the words ride as prompt" "$(or_try "$T/note.ogg")" "rc=0 language=absent prompt=5dive, Felix, Maya|"
printf 'noprompt' > "$T/or.mode"
t_eq "...refused, the note is heard once more without them, keeping the language" "$(or_try --lang=en "$T/note.ogg")" \
  "rc=0 language=en prompt=5dive, Felix, Maya|language=en prompt=absent|"
t_eq "...the transcript is still the one line" "$(cat "$T/or.out")" "hello from openrouter"
t_has "...and stderr says so" "$(cat "$T/or.err")" "refused the prompt"
rm -f "$T/or.mode"

echo "== whisper-service decodes with initial_prompt =="
W="$T/wsvc"; mkdir -p "$W/stub/faster_whisper"
cat > "$W/stub/faster_whisper/__init__.py" <<'STUB'
import json, os
class _Info:
    language = "en"; duration = 1.0
class WhisperModel:
    def __init__(self, name, **k): pass
    def transcribe(self, path, **kw):
        with open(os.environ["STUB_CALLS"], "w") as f:
            f.write(json.dumps(kw.get("initial_prompt", "absent")))
        return iter([]), _Info()
STUB
printf '_LANGUAGE_CODES = ("en", "ru")\n' > "$W/stub/faster_whisper/tokenizer.py"
WP=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
STUB_CALLS="$W/calls" PYTHONPATH="$W/stub" WHISPER_PORT="$WP" python3 "$ROOT/voice/lib/whisper-service.py" >/dev/null 2>&1 &
PIDS="$PIDS $!"
for _ in $(seq 1 50); do curl -fsS --max-time 1 "http://127.0.0.1:$WP/health" >/dev/null 2>&1 && break; sleep 0.1; done
: > "$W/note"
wsv() { rm -f "$W/calls"; local code; code=$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' \
  --data "$1" "http://127.0.0.1:$WP/transcribe"); printf '%s %s' "$code" "$(cat "$W/calls" 2>/dev/null)"; }
t_eq "4. initial_prompt reaches transcribe()" "$(wsv "{\"path\":\"$W/note\",\"initial_prompt\":\"5dive, Felix\"}")" '200 "5dive, Felix"'
t_eq "...none sent: transcribe() gets None, as before" "$(wsv "{\"path\":\"$W/note\"}")" '200 null'
long=$(printf 'x%.0s' $(seq 1 300))
t_eq "...one over 200 characters is cut to 200" "$(wsv "{\"path\":\"$W/note\",\"initial_prompt\":\"$long\"}" | cut -d' ' -f2 | jq -r length)" "200"
t_eq "...one that is not a string is refused before decoding" "$(wsv "{\"path\":\"$W/note\",\"initial_prompt\":7}")" "400 "
t_has "...and /health lists it" "$(curl -fsS --max-time 2 "http://127.0.0.1:$WP/health")" '"initial_prompt"'

echo "== negative control: the engine with no room for names =="
sed 's/^STT_VOCABULARY_MAX=200$/STT_VOCABULARY_MAX=0/' "$ROOT/voice/lib/5dive-transcribe.sh" > "$T/mutant.sh"
cmp -s "$T/mutant.sh" "$ROOT/voice/lib/5dive-transcribe.sh" && t_fail "5. the mutation landed" "the cap line changed shape"
build_engine "$T/mutant.sh" "$T/bin/mutant"
cfg "backend=local"
got=$(ENGINE="$T/bin/mutant" ws_body "$T/note.ogg")
[[ "$got" != '{"initial_prompt":"5dive, Felix, Maya"}' ]] && t_ok "5. arm 1 goes red on the mutant ($got)" || t_fail "5. arm 1 goes red on the mutant" "[$got]"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
