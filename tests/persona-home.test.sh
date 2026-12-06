#!/usr/bin/env bash
# persona-home.test.sh — DIVE-10000 (box report 2203).
#
# An agent's persona voice is read from .claude/persona.yaml in the CALLING
# user's passwd home, whatever CLAUDE_CONFIG_DIR says. Box report: Felix (a
# marketplace persona, voice Charon, male) answered in the box default female
# voice because his shell had CLAUDE_CONFIG_DIR=/home/claude/.claude (profile.d
# exports it to every login shell) and the lookup read that folder first.
#
# Offline: a staged passwd (VOICE_PASSWD_FILE) maps THIS uid to a fixture home.
# Graded:
#   1. persona in the passwd home, CLAUDE_CONFIG_DIR=<claude's folder, no
#      persona>  -> Charon; the free voice is Charon's Microsoft voice;
#   2. the same with CLAUDE_CONFIG_DIR at an auth-profile folder -> Charon;
#   3. no persona anywhere -> rc 1 (the box default voice, as before);
#      an explicit VOICE_PERSONA_FILE still wins; a seat whose passwd home holds
#      none still finds one at CLAUDE_CONFIG_DIR, then at HOME (no regression);
#   4. NEGATIVE CONTROL: the pre-fix lookup line put back -> arm 1 goes red.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB_SRC="${VOICE_LIB_SRC:-$ROOT/voice/lib/voice-backend.sh}"
T="$(mktemp -d /tmp/voice-persona-home-test.XXXXXX)"
PASS=0; FAIL=0
trap 'rm -rf "$T"' EXIT

t_ok()   { printf '  ok   %s\n' "$1"; PASS=$((PASS+1)); }
t_fail() { printf '  FAIL %s\n' "$1"; [[ -n "${2:-}" ]] && printf '       %s\n' "$2"; FAIL=$((FAIL+1)); }
t_eq()   { [[ "$2" == "$3" ]] && t_ok "$1" || t_fail "$1" "want [$3] got [$2]"; }

python3 -c 'import yaml' 2>/dev/null || { echo "missing python3 yaml — cannot run"; exit 2; }

uid=$(id -u)
H="$T/home"
mkdir -p "$H/agent-felix/.claude" "$H/claude/.claude" "$H/agent-ada/.claude" "$T/auth-profiles/claude-max" "$T/profile-home/.claude"
persona() { printf 'name: %s\nvoice:\n  audio:\n    base: %s\n    style: %s\n' "$2" "$3" "calm" > "$1"; }
persona "$H/agent-felix/.claude/persona.yaml" felix Charon
persona "$T/explicit.yaml" other Kore
# The staged box: claude (uid 1000 unless that is us) and the caller, whose
# home is set per arm. Felix is the CALLER: this process's uid.
passwd_as() {  # passwd_as <caller-home>
  { [[ "$uid" != 1000 ]] && printf 'claude:x:1000:1000::%s:/bin/bash\n' "$H/claude"
    printf 'agent-caller:x:%s:%s::%s:/bin/bash\n' "$uid" "$uid" "$1"; } > "$T/passwd"
}

# run <lib> <env...> -- <bash snippet>: a fresh shell that sources the lib.
run() {
  local lib="$1"; shift; local -a envs=()
  while [[ "$1" != -- ]]; do envs+=("$1"); shift; done; shift
  env -u VOICE_PERSONA_FILE -u CLAUDE_CONFIG_DIR VOICE_PASSWD_FILE="$T/passwd" "${envs[@]}" \
    bash -c ". \"$lib\"; $1" 2>/dev/null
}
base_of() { run "$@" -- 'voice_persona_audio | head -1; echo "rc=${PIPESTATUS[0]}"' | tr '\n' ' ' | sed 's/ $//'; }

arms() {  # arms <lib> <label>
  local lib="$1" tag="$2" got
  passwd_as "$H/agent-felix"
  got=$(base_of "$lib" CLAUDE_CONFIG_DIR="$H/claude/.claude" HOME="$H/claude")
  t_eq "$tag 1. CLAUDE_CONFIG_DIR=claude's folder, persona in passwd home -> Charon" "$got" "Charon rc=0"
  got=$(run "$lib" CLAUDE_CONFIG_DIR="$H/claude/.claude" HOME="$H/claude" VOICE_AGENT_NAME=agent-caller -- \
        'voice_agent_edge_voice "hello there"' | awk '{print $1}')
  t_eq "$tag 1b. the free voice is Charon's Microsoft voice" "$got" "en-US-ChristopherNeural"
  got=$(base_of "$lib" CLAUDE_CONFIG_DIR="$T/auth-profiles/claude-max" HOME="$H/agent-felix")
  t_eq "$tag 2. CLAUDE_CONFIG_DIR=auth-profile folder -> Charon" "$got" "Charon rc=0"
  got=$(base_of "$lib" CLAUDE_CONFIG_DIR="$T/auth-profiles/claude-max" HOME="$T/profile-home")
  t_eq "$tag 2b. HOME at a profile folder too -> Charon" "$got" "Charon rc=0"
}

echo "== fixed lib: $LIB_SRC"
arms "$LIB_SRC" fixed

passwd_as "$H/agent-ada"
got=$(base_of "$LIB_SRC" CLAUDE_CONFIG_DIR="$H/claude/.claude" HOME="$H/agent-ada")
t_eq "fixed 3. no persona anywhere -> rc 1 (box default voice)" "$got" "rc=1"
passwd_as "$H/agent-felix"
got=$(base_of "$LIB_SRC" VOICE_PERSONA_FILE="$T/explicit.yaml" CLAUDE_CONFIG_DIR="$H/claude/.claude" HOME="$H/claude")
t_eq "fixed 3b. explicit VOICE_PERSONA_FILE still wins -> Kore" "$got" "Kore rc=0"
passwd_as "$H/agent-ada"
persona "$T/auth-profiles/claude-max/persona.yaml" cfg Puck
got=$(base_of "$LIB_SRC" CLAUDE_CONFIG_DIR="$T/auth-profiles/claude-max" HOME="$H/agent-ada")
t_eq "fixed 3c. none in passwd home -> CLAUDE_CONFIG_DIR's is still read" "$got" "Puck rc=0"
rm -f "$T/auth-profiles/claude-max/persona.yaml"
persona "$T/profile-home/.claude/persona.yaml" hm Sulafat
got=$(base_of "$LIB_SRC" CLAUDE_CONFIG_DIR="$H/claude/.claude" HOME="$T/profile-home")
t_eq "fixed 3d. then HOME's" "$got" "Sulafat rc=0"
rm -f "$T/profile-home/.claude/persona.yaml"
# No passwd entry for this uid at all (a container user): unchanged lookup.
printf 'claude:x:1:1::%s:/bin/bash\n' "$H/claude" > "$T/passwd"
[[ "$uid" == 1 ]] || {
  got=$(base_of "$LIB_SRC" CLAUDE_CONFIG_DIR="$H/agent-felix/.claude" HOME="$H/claude")
  t_eq "fixed 3e. caller not in passwd -> CLAUDE_CONFIG_DIR as before" "$got" "Charon rc=0"
}

# 4. NEGATIVE CONTROL: the pre-DIVE-10000 line. Arm 1 must go red.
OLD='VOICE_PERSONA_FILE="${VOICE_PERSONA_FILE:-${CLAUDE_CONFIG_DIR:-${HOME:-/nonexistent}/.claude}/persona.yaml}"'
python3 - "$LIB_SRC" "$T/old-lib.sh" "$OLD" <<'PY'
import sys
s = open(sys.argv[1]).read()
new = 'VOICE_PERSONA_FILE="${VOICE_PERSONA_FILE:-$(voice_default_persona_file)}"'
assert s.count(new) == 1, "the fixed lookup line is not in the lib"
open(sys.argv[2], "w").write(s.replace(new, sys.argv[3]))
PY
[[ $? -eq 0 ]] || { echo "could not build the pre-fix copy"; exit 2; }
P0=$PASS F0=$FAIL
echo "== negative control: pre-fix lookup (arms 1, 2 and 2b must go red)"
arms "$T/old-lib.sh" pre-fix >/dev/null
red=$(( FAIL - F0 )); PASS=$P0; FAIL=$F0
[[ $red -ge 3 ]] && t_ok "4. pre-fix lookup: $red arms red" || t_fail "4. pre-fix lookup should turn arms 1/2/2b red" "only $red red"

echo
echo "persona-home: $PASS pass, $FAIL fail"
[[ $FAIL -eq 0 ]]
