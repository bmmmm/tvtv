#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Do the tests notice? One mutant after the other is put into a copy of the tree, and its bats file
# has to go red. Everything runs in the test image of scripts/check.sh, built once, a container per
# mutant, CHECK_JOBS (1 to 3, default 3) at a time; the working tree is never touched.
# Usage: scripts/mutants.sh [area | area:line]...   (default: every list; e.g. ctl env:7)
# With one line run the controls of its area. By default every tests/*.bats must have a list.
# The mutants are data: tests/mutants/<area>.tsv for tests/<area>.bats, which alone runs. A new
# list needs nothing else. One mutant per line, six fields with a tab between them; empty lines
# and lines that begin with # do not count:
#   expected   killed, or SURVIVED for a control: a change that means nothing (in a comment). Every
#              list needs one, as a file that is red anyway kills everything.
#   file       from the top of the repo
#   old        the text to replace; it occurs exactly once in the file
#   new        what replaces it; may be empty
#   tests      the names of the tests that go red, all of them and no other, with | between them;
#              - for a control
#   reason     what it would mean if this survived
# In old and new a tab is \t, a newline \n and a backslash \\ (so the \n of a C string is \\n).
# Verdicts:
#   killed     tests failed, exactly those that are listed
#   MISMATCH   tests failed, but not exactly those: one that also fails without the mutant, under
#              load for instance, or a show that never came up, which turns every test red, proves
#              nothing. Both sets are shown.
#   SURVIVED   all tests of the file ran and passed
#   BROKEN     not every test gave a verdict: the mutant does not parse or build, setup or teardown
#              died (of one test is enough: that one checked nothing), a timeout (600 s), tests
#              skipped or missing, a Docker error. A mutant that does not build is BROKEN and not
#              killed: that would measure the compiler, not the tests.
#   STALE      old does not occur exactly once any more
# Exit 0 if every mutant has the verdict its line expects, 1 if not, 2 if nothing could be said
# (usage, a list with mistakes or missing, no Docker, an image that does not build). MISMATCH,
# BROKEN and STALE are never expected.
set -euo pipefail
cd "$(dirname "$0")/.."

me=mutants
# shellcheck source=scripts/test-image.sh
source scripts/test-image.sh

build_image 2
in_box list python3 scripts/mutant.py list "$@"
if [[ $(status_of list) != 0 ]]; then
  cat "$work/list.log"
  die "the lists cannot be used (exit $(status_of list))"
fi
ids=() expected=()
while IFS=$'\t' read -r id want; do
  ids+=("$id") expected+=("$want")
done < "$work/list.log"
((${#ids[@]})) || die "no mutants"

# try <id> <expected>: the verdict to $work/<id>.verdict, "PASS" or "FAIL" with it to stdout
try() {
  local id=$1 want=$2 last tag verdict why
  in_box "$id" python3 scripts/mutant.py try "$id"
  last=$(tail -n 1 "$work/$id.log")
  IFS=$'\t' read -r tag verdict why <<< "$last"
  if [[ $(status_of "$id") != 0 || $tag != verdict ]]; then
    verdict=BROKEN why="the container ended with exit $(status_of "$id"): $last"
  fi
  echo "$verdict" > "$work/$id.verdict"
  if [[ $verdict == "$want" ]]; then
    echo "PASS  $id $verdict, $(secs_of "$id") s, $why"
  else
    { echo "FAIL  $id $verdict, not $want, $(secs_of "$id") s, $why"
      sed -n "${id##*:}s/^/      /p" "tests/mutants/${id%:*}.tsv"
      tail -n 40 "$work/$id.log" | sed 's/^/      | /'; } > "$work/$id.fail"
    cat "$work/$id.fail"
  fi
}

echo "== mutants: ${#ids[@]}, $jobs_max at a time"
for ((i = 0; i < ${#ids[@]}; i++)); do
  while (($(jobs -rp | wc -l) >= jobs_max)); do sleep 1; done
  try "${ids[i]}" "${expected[i]}" &
done
wait

killed=0 survived=0 mismatch=0 broken=0 stale=0 red=()
for ((i = 0; i < ${#ids[@]}; i++)); do
  verdict=$(cat "$work/${ids[i]}.verdict" 2> /dev/null || echo BROKEN)
  case $verdict in
    killed) killed=$((killed + 1)) ;;
    SURVIVED) survived=$((survived + 1)) ;;
    MISMATCH) mismatch=$((mismatch + 1)) ;;
    STALE) stale=$((stale + 1)) ;;
    *) broken=$((broken + 1)) ;;
  esac
  [[ $verdict == "${expected[i]}" ]] || red+=("${ids[i]} $verdict")
done
summary="${#ids[@]} mutants: $killed killed, $survived SURVIVED, $mismatch MISMATCH, $broken BROKEN, $stale STALE, $SECONDS s"
if ((${#red[@]})); then
  echo "mutants: FAILED: $(printf '%s; ' "${red[@]}")$summary"
  exit 1
fi
echo "mutants: OK: $summary"
