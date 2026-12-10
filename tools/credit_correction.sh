#!/usr/bin/env bash
# Maintainer-only credit correction for one already-merged proof.
#
# Why this file exists: PR #226185 merged proofs/oeis-a085298.R1.H1.lean at
# 2026-12-09T23:00:51Z and the site credited it to adammcarter. The correction
# requested in issues #243312 / #241889 / #241929 is to credit that same merged
# proof to cyzlmh instead. Two writes are needed, and they are not equally
# authenticated (app/api/verdict/route.ts, app/api/ledger/route.ts, lib/ghoidc.ts):
#
#   1. POST /api/verdict  {"problem","pr","handle","verdict":"rejected","points"}
#      Only the maintainer branch accepts a verdict other than "accepted"
#      (header x-oma-secret == OMA_VERDICT_SECRET). A GitHub OIDC token cannot:
#      the OIDC branch of that route always records verdict="accepted".
#   2. POST /api/ledger   {"oidc": <token>, "entries":[ ... handle=cyzlmh ... ]}
#      The ledger upserts the entry of a pull request with no cross-check of the
#      handle, so this write is accepted with EITHER the maintainer secret OR a
#      token of a trusted workflow on main (verdict.yml / backlog.yml /
#      batch-pr.yml, lib/ghoidc.ts). No secret is needed for this half.
#
# Running inside .github/workflows/verdict.yml (workflow_dispatch):
#   * the ledger write always works (OIDC, `id-token: write`), and
#   * the verdict flip works when the repository secret OMA_VERDICT_SECRET is
#     set and equals the site's Worker secret; otherwise this script still
#     writes the ledger, prints the exact remaining action and exits 3
#     (partial), instead of a click that silently does nothing.
#
# Invariants (executable replay, evidence/i085/replay/replay-poststate.mjs, and
# evidence/i088/replay):
#   * verdict alone does not change the handle (the ledger still says adammcarter);
#   * ledger alone does not change the handle (the accepted DB row wins:
#     lib/ledgercore.ts extraCredits / mergeSolved);
#   * both writes change solution.handle to cyzlmh while solution.pr_url stays
#     /pull/226185;
#   * H2 is still unproved, so the 16 points remain held in escrow. Acceptance
#     is therefore handle-only: solution.points == 0 is not a failure.
#
# Usage:
#   tools/credit_correction.sh                          # dry run (read-only, default)
#   tools/credit_correction.sh --execute                # both writes (verdict needs the secret)
#   tools/credit_correction.sh --mode ledger --execute  # ledger only (OIDC; no secret needed)
#   tools/credit_correction.sh --verify                 # read-only; 0 = DONE, 3 = ledger-only
#   tools/credit_correction.sh --rollback               # dry run of the inverse writes
#   OMA_VERDICT_SECRET=... tools/credit_correction.sh --rollback --execute
#
# Exit codes: 0 done and verified; 3 ledger corrected, verdict flip still needed
# (no OMA_VERDICT_SECRET); 1 error; 20 acceptance timeout. The secret is never
# printed; every write first saves the pre-write site state under
# credit-correction-<UTC timestamp>/.
#
# This is deliberately a one-case tool: the problem, PR, path, original handle
# and corrected handle are constants below. Do not turn it into a generic
# handle-rewriting endpoint without a separate review.
set -euo pipefail

SITE="${OMA_SITE:-https://lefttosolve.com}"
PROBLEM="oeis-a085298.R1.H1"
PR_NUMBER=226185
PR_URL="https://github.com/lefttosolve2/open-math-agents/pull/${PR_NUMBER}"
PROOF_PATH="proofs/oeis-a085298.R1.H1.lean"
MERGED_AT="2026-12-09T23:00:51.000Z"
ORIGINAL_HANDLE="adammcarter"
CORRECTED_HANDLE="cyzlmh"
POINTS=16
ACCEPT_TIMEOUT="${ACCEPT_TIMEOUT:-360}"
OIDC_AUDIENCE="lefttosolve.com"

MODE=correct
WRITES=both
EXECUTE=0
VERIFY=0
while (( $# )); do
  case "$1" in
    --execute) EXECUTE=1 ;;
    --rollback) MODE=rollback ;;
    --verify) VERIFY=1 ;;
    --mode=both|--mode=ledger|--mode=verdict) WRITES="${1#--mode=}" ;;
    --mode)
      [[ $# -ge 2 ]] || { echo "--mode needs both|ledger|verdict" >&2; exit 2; }
      WRITES="$2"; shift
      ;;
    -h|--help)
      sed -n '2,/^set -euo pipefail$/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
  shift
done
case "$WRITES" in both|ledger|verdict) ;; *) echo "--mode must be both, ledger or verdict (got '$WRITES')" >&2; exit 2 ;; esac
if [[ "$EXECUTE" -eq 1 && "$VERIFY" -eq 1 ]]; then
  echo "--execute and --verify are mutually exclusive" >&2
  exit 2
fi

die() { echo "ERROR: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"; }
need curl
need jq

if [[ "$MODE" == rollback ]]; then
  TARGET_HANDLE="$ORIGINAL_HANDLE"
  TARGET_VERDICT="accepted"
else
  TARGET_HANDLE="$CORRECTED_HANDLE"
  TARGET_VERDICT="rejected"
fi

SECRET_PRESENT=no
[[ -n "${OMA_VERDICT_SECRET:-}" ]] && SECRET_PRESENT=yes
OIDC_AVAILABLE=no
[[ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" && -n "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-}" ]] && OIDC_AVAILABLE=yes

# A GitHub Actions OIDC token for the site. Only a workflow on main of this
# repository gets one that lib/ghoidc.ts accepts; a dispatch of verdict.yml on
# main is such a workflow (workflow_ref .../verdict.yml@refs/heads/main).
# Read-only: minting a token writes nothing.
oidc_token() {
  [[ "$OIDC_AVAILABLE" == yes ]] || { printf ''; return 0; }
  local tok
  tok=$(curl -sS --max-time 30 \
    -H "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
    "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=${OIDC_AUDIENCE}" 2>/dev/null \
    | jq -r '.value // ""' 2>/dev/null) || tok=""
  [[ "$tok" == *.*.* ]] || tok=""
  printf '%s' "$tok"
}

# Exact payloads validated by the i067 packet and by the live maintainer routes.
# The verdict write cannot look up step points, so it must carry points=16;
# otherwise the row's stored points would be overwritten with the fallback 1.
verdict_payload() {
  jq -n \
    --arg problem "$PROBLEM" \
    --arg pr "$PR_URL" \
    --arg handle "$ORIGINAL_HANDLE" \
    --arg verdict "$1" \
    --argjson points "$POINTS" \
    '{problem:$problem, pr:$pr, handle:$handle, verdict:$verdict, points:$points}'
}

# /api/ledger upserts by PR and has no delete endpoint: overwriting this one
# entry is the supported correction. Keep path/kind/id/merged_at exactly as the
# live entry has them (merged_at is the original merge time and is preserved by
# ledgercore even if a later copy differs).
ledger_payload() {
  jq -n \
    --argjson pr "$PR_NUMBER" \
    --arg path "$PROOF_PATH" \
    --arg id "$PROBLEM" \
    --arg handle "$1" \
    --arg merged_at "$MERGED_AT" \
    '{entries:[{pr:$pr, path:$path, kind:"proof", id:$id, handle:$handle,
                agent:"Claude Code", model:"claude-opus-5-5",
                merged_at:$merged_at, polarity:"proof", hyps:null}]}'
}

fetch_state() {
  local dir="$1"
  curl -fsS --max-time 30 "$SITE/api/problems/$PROBLEM" -o "$dir/problem.json" \
    || die "cannot read $SITE/api/problems/$PROBLEM"
  curl -fsS --max-time 30 "$SITE/api/ledger?pr=$PR_NUMBER" -o "$dir/ledger.json" \
    || die "cannot read $SITE/api/ledger?pr=$PR_NUMBER"
}

# Preflight is deliberately strict about identity but tolerant of a partial
# previous run: after the verdict write the problem endpoint can still show the
# old handle (ledger not written) or the new one (both written). The ledger
# entry is always required and identifies the case.
preflight() {
  local dir="$1"
  jq -e --argjson pr "$PR_NUMBER" --arg path "$PROOF_PATH" \
    '.entry != null and .entry.pr == $pr and .entry.path == $path' \
    "$dir/ledger.json" >/dev/null \
    || die "ledger entry for PR $PR_NUMBER / $PROOF_PATH not found; refusing to guess"

  local sol_handle sol_pr sol_points ledger_handle
  sol_handle=$(jq -r '.solution.handle // ""' "$dir/problem.json")
  sol_pr=$(jq -r '.solution.pr_url // ""' "$dir/problem.json")
  sol_points=$(jq -r '.solution.points // "null"' "$dir/problem.json")
  ledger_handle=$(jq -r '.entry.handle // ""' "$dir/ledger.json")

  if [[ -n "$sol_pr" && "$sol_pr" != "$PR_URL" ]]; then
    die "solution.pr_url is '$sol_pr', expected $PR_URL; this is not the reviewed case"
  fi
  case "$sol_handle" in
    ""|"$ORIGINAL_HANDLE"|"$CORRECTED_HANDLE") ;;
    *) die "solution.handle is '$sol_handle'; refusing to touch an unrelated handle" ;;
  esac
  case "$ledger_handle" in
    "$ORIGINAL_HANDLE"|"$CORRECTED_HANDLE") ;;
    *) die "ledger handle is '$ledger_handle'; refusing to touch an unrelated handle" ;;
  esac

  echo "preflight: solution.handle=${sol_handle:-<none>} solution.points=$sol_points solution.pr_url=${sol_pr:-<none>}"
  echo "preflight: ledger.handle=$ledger_handle ledger.path=$PROOF_PATH merged_at=$MERGED_AT"
}

# State of the correction, as the site reports it. Mirrors evidence/i085's
# judgement table: DONE needs both stores, ledger-only is LEDGER_CORRECTED.
# Prints the state on stdout; returns 0 for DONE, 3 for LEDGER_CORRECTED.
assert_state() {
  local dir="$1" target="$2" sol led
  curl -fsS --max-time 30 "$SITE/api/problems/$PROBLEM" -o "$dir/problem.json" || return 1
  curl -fsS --max-time 30 "$SITE/api/ledger?pr=$PR_NUMBER" -o "$dir/ledger.json" || return 1
  sol=$(jq -r '.solution.handle // ""' "$dir/problem.json")
  led=$(jq -r '.entry.handle // ""' "$dir/ledger.json")
  jq -e --argjson pr "$PR_NUMBER" --arg path "$PROOF_PATH" \
     '.entry.path == $path and .entry.pr == $pr' "$dir/ledger.json" >/dev/null 2>&1 || {
    echo "OTHER(ledger entry missing)"; return 1; }
  if [[ "$sol" == "$target" && "$led" == "$target" ]]; then
    echo "DONE(solution.handle=$target, ledger.handle=$target)"; return 0
  fi
  if [[ "$target" == "$CORRECTED_HANDLE" && "$led" == "$target" ]]; then
    echo "LEDGER_CORRECTED(ledger.handle=$target, solution.handle=${sol:-<none>})"; return 3
  fi
  echo "PRE_OR_PARTIAL(solution.handle=${sol:-<none>}, ledger.handle=$led)"
  return 1
}

if [[ "$VERIFY" -eq 1 ]]; then
  d=$(mktemp -d)
  trap 'rm -rf "$d"' EXIT
  fetch_state "$d"
  preflight "$d"
  rc=0; state=$(assert_state "$d" "$TARGET_HANDLE") || rc=$?
  echo "VERIFY: $state"
  if [[ "$rc" -eq 0 ]]; then
    jq -r '"note: solution.points=" + ((.solution.points // "null")|tostring) + " (16 held while sibling H2 is unproved; handle-only acceptance)"' "$d/problem.json"
    exit 0
  fi
  if [[ "$rc" -eq 3 ]]; then
    cat >&2 <<EOF
VERIFY: PARTIAL — the ledger is corrected, the accepted database row is not.
The verdict flip (POST /api/verdict verdict=rejected) is the only write that needs
OMA_VERDICT_SECRET; set that repository secret to the site's Worker secret and
re-run: tools/credit_correction.sh --execute   (or dispatch verdict.yml again).
EOF
    exit 3
  fi
  echo "VERIFY FAILED: expected handle $TARGET_HANDLE" >&2
  exit 1
fi

stamp=$(date -u +%Y%m%dT%H%M%SZ)
out="${CREDIT_CORRECTION_OUT:-credit-correction-$stamp}"
mkdir -p "$out"
verdict_json="$out/verdict-$TARGET_VERDICT.json"
ledger_json="$out/ledger-$TARGET_HANDLE.json"
verdict_payload "$TARGET_VERDICT" > "$verdict_json"
ledger_payload "$TARGET_HANDLE" > "$ledger_json"

wants() { # both|ledger|verdict -> is this half in WRITES?
  [[ "$WRITES" == both || "$WRITES" == "$1" ]]
}

if [[ "$EXECUTE" -eq 0 ]]; then
  fetch_state "$out"
  preflight "$out"
  ledger_auth='-H "x-oma-secret: $OMA_VERDICT_SECRET"'
  [[ "$OIDC_AVAILABLE" == yes ]] && ledger_auth='(body {"oidc": <GitHub OIDC token, audience '"$OIDC_AUDIENCE"'>}, no header)'
  cat <<EOF

DRY RUN: no writes.
  credentials this run can use: oidc_available=$OIDC_AVAILABLE repo_secret_present=$SECRET_PRESENT
  mode=$WRITES target_handle=$TARGET_HANDLE
EOF
  if wants verdict; then
    cat <<EOF

1) verdict flip (needs the maintainer secret; an OIDC token cannot record it):
   curl -sS -D - -X POST $SITE/api/verdict \\
     -H 'content-type: application/json' \\
     -H "x-oma-secret: \$OMA_VERDICT_SECRET" \\
     --data-binary @$verdict_json
EOF
  fi
  if wants ledger; then
    cat <<EOF

2) ledger overwrite (OIDC is enough; the header also works):
   curl -sS -D - -X POST $SITE/api/ledger \\
     -H 'content-type: application/json' \\
     $ledger_auth \\
     --data-binary @$ledger_json
EOF
  fi
  printf '\nPayloads saved under %s/.\n' "$out"
  if [[ "$SECRET_PRESENT" != yes ]] && wants verdict; then
    cat <<'EOF'
WARNING: OMA_VERDICT_SECRET is empty in this environment, so step 1 cannot run
here. The ledger write alone leaves solution.handle unchanged (the accepted
database row wins: lib/ledgercore.ts mergeSolved/extraCredits).
EOF
  fi
  exit 0
fi

if ! wants verdict && ! wants ledger; then
  die "nothing to write (mode=$WRITES)"
fi
if wants verdict && [[ "$SECRET_PRESENT" != yes ]]; then
  if ! wants ledger; then
    die "--mode verdict needs OMA_VERDICT_SECRET (only the maintainer branch of /api/verdict accepts verdict=rejected)"
  fi
  echo "NOTE: OMA_VERDICT_SECRET is empty -> the verdict flip is skipped; writing the ledger only (mode=ledger)."
fi

# Save the before state before the first write, so a failed second write can be
# diagnosed or rolled back without relying on memory.
fetch_state "$out"
cp "$out/problem.json" "$out/problem-before.json"
cp "$out/ledger.json" "$out/ledger-before.json"
preflight "$out"

post_json() { # url body response extra-curl-arg...
  local url="$1" body="$2" response="$3" code
  shift 3
  code=$(curl -sS --max-time 30 -o "$response" -w '%{http_code}' -X POST "$url" \
    -H 'content-type: application/json' "$@" --data-binary @"$body") \
    || die "network error writing $url"
  echo "POST $url -> HTTP $code $(head -c 400 "$response" 2>/dev/null || true)"
  [[ "$code" == 200 ]] || return 1
  jq -e '.ok == true' "$response" >/dev/null 2>&1 \
    || die "POST $url returned HTTP 200 without {\"ok\":true}: $(cat "$response")"
  return 0
}

post_verdict() {
  [[ "$SECRET_PRESENT" == yes ]] || return 1
  post_json "$SITE/api/verdict" "$1" "$2" -H "x-oma-secret: $OMA_VERDICT_SECRET"
}

post_ledger() {
  local body="$1" response="$2" tok req="$out/ledger-request.json"
  if tok=$(oidc_token) && [[ -n "$tok" ]]; then
    jq --arg oidc "$tok" '. + {oidc:$oidc}' "$body" > "$req"
    ( umask 077; : ) ; chmod 600 "$req" 2>/dev/null || true
    post_json "$SITE/api/ledger" "$req" "$response"
  elif [[ "$SECRET_PRESENT" == yes ]]; then
    post_json "$SITE/api/ledger" "$body" "$response" -H "x-oma-secret: $OMA_VERDICT_SECRET"
  else
    die "the ledger write needs either a GitHub OIDC token (run it from verdict.yml on main) or OMA_VERDICT_SECRET"
  fi
}

verdict_ok=0
if wants verdict; then
  if [[ "$SECRET_PRESENT" == yes ]]; then
    if [[ "$MODE" == rollback ]]; then
      post_verdict "$verdict_json" "$out/verdict-response.json" \
        || die "rollback verdict write failed; nothing else was attempted"
    else
      post_verdict "$verdict_json" "$out/verdict-response.json" \
        || die "verdict rejection failed (HTTP != 200). The ledger was NOT written, so nothing changed. If the body says {error:trusted_caller_required, why:no_token} the repository secret OMA_VERDICT_SECRET does not match the site's Worker secret."
    fi
    verdict_ok=1
  else
    echo "SKIP: verdict flip needs OMA_VERDICT_SECRET (ledger will still be written)."
  fi
fi

if wants ledger; then
  post_ledger "$ledger_json" "$out/ledger-response.json" \
    || die "ledger write failed; artifacts: $out (rerun --execute is idempotent)"
fi

if [[ "$MODE" == rollback && "$verdict_ok" -eq 1 ]]; then
  : # the accepted row is back; the ledger write above restored adammcarter
fi

end=$((SECONDS + ACCEPT_TIMEOUT))
while (( SECONDS < end )); do
  rc=0; state=$(assert_state "$out" "$TARGET_HANDLE" 2>/dev/null) || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    echo "ACCEPTANCE PASS: $state"
    jq -r '"note: solution.points=" + ((.solution.points // "null")|tostring) + " (16 held while sibling H2 is unproved; handle-only acceptance)"' "$out/problem.json"
    exit 0
  fi
  if [[ "$rc" -eq 3 && "$MODE" == correct ]]; then
    cat >&2 <<EOF
PARTIAL (exit 3): the ledger now says $TARGET_HANDLE ($state).
The verdict flip is the only remaining write and it is the only one that needs the
maintainer secret. Remaining action (one command, then re-dispatch this workflow):
    gh secret set OMA_VERDICT_SECRET --repo lefttosolve2/open-math-agents
value = the site Worker's OMA_VERDICT_SECRET (cloudflare.config.ts: bindings.secret()).
Then: tools/credit_correction.sh --execute   (idempotent; or dispatch verdict.yml, correction=execute)
Artifacts: $out
EOF
    exit 3
  fi
  sleep 10
done
echo "ACCEPTANCE FAILED after ${ACCEPT_TIMEOUT}s (artifacts: $out)" >&2
echo "Last state: $(assert_state "$out" "$TARGET_HANDLE" 2>&1 || true)" >&2
cat "$out/problem.json" >&2 2>/dev/null || true
echo >&2
cat "$out/ledger.json" >&2 2>/dev/null || true
exit 20
