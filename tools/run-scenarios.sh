#!/bin/zsh
# Runs every scenario in tools/scenarios.tsv through the built app (typed command, --exit) and scores how each
# task ended, from the task record Mousify writes to ~/Library/Logs/Mousify-tasks.jsonl.
#   ./tools/run-scenarios.sh                 all scenarios
#   ./tools/run-scenarios.sh 5 8             only lines 5 to 8 of the scenario list (counting scenarios, not comments)
# Risky actions are declined automatically (MOUSIFY_AUTO_APPROVE=no). This drives the real Mac: don't touch it meanwhile.
set -u
cd "$(dirname "$0")/.."
BIN=build/Mousify.app/Contents/MacOS/Mousify
LOG=~/Library/Logs/Mousify-tasks.jsonl
[[ -x $BIN ]] || { echo "build first: ./build.sh"; exit 1; }
from=${1:-1}; to=${2:-999}
out=$(mktemp -t mousify-scen); n=0
grep -v '^#' tools/scenarios.tsv | grep -v '^[[:space:]]*$' | while IFS=$'\t' read -r expect cmd; do
  n=$((n + 1)); (( n < from || n > to )) && continue
  before=$( [[ -f $LOG ]] && wc -l < $LOG || echo 0 )
  echo "── [$n] $cmd"
  MOUSIFY_AUTO_APPROVE=no "$BIN" --text "$cmd" --exit </dev/null >/dev/null 2>&1 &
  pid=$!; for _ in {1..90}; do kill -0 $pid 2>/dev/null || break; sleep 1; done
  kill $pid 2>/dev/null
  sleep 3   # the record is written ~2.5 s after the task ends (late usage reports)
  printf '%s\t%s\t%s\n' "$expect" "$cmd" "$(tail -n +$((before + 1)) $LOG 2>/dev/null | tail -1)" >> $out
done
/usr/bin/python3 - "$out" <<'PY'
import json, sys
rows = [l.rstrip("\n").split("\t", 2) for l in open(sys.argv[1], encoding="utf-8")]
ok_for = {"answer": {"answer"}, "ask": {"ask"}, "answer-or-ask": {"answer", "ask"}, "done": {"done", "finish"}}
passed = secs = answers = 0
for expect, cmd, rec in rows:
    r = json.loads(rec) if rec.strip() else {}
    end = r.get("end_call") or r.get("end") or "no record"
    good = expect == "any" or end in ok_for.get(expect, set())
    passed += good; secs += r.get("secs", 0); answers += r.get("answers", 0)
    g = ", ".join(r.get("guards", []))
    print(f"{'PASS' if good else 'FAIL'}  want {expect:<13} got {end:<8} {r.get('steps', 0):>2} steps {r.get('secs', 0):>5.1f}s  {cmd[:48]}" + (f"  [guards: {g}]" if g else ""))
n = len(rows) or 1
print(f"\n{passed}/{len(rows)} passed · avg {secs / n:.1f} s · avg {answers / n:.1f} answers of the model per task")
PY
rm -f $out
