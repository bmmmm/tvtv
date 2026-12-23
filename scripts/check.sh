#!/usr/bin/env bash
# The whole test suite on Linux, in Docker: from a Mac, a fresh worktree or a Linux box.
# Usage: scripts/check.sh [file...]   (names of tests/*.bats: ctl, ctl.bats or tests/ctl.bats)
# Builds tests/Dockerfile with the tree in it, runs shellcheck over the shell scripts and every
# bats file in a container of its own, CHECK_JOBS (1 to 3, default 3) at a time: several tests are
# timing sensitive. Red as well when a test is skipped, or a file has no TAP plan or runs another
# number of tests than it has @test lines. Exit 0 green, 1 red, 2 could not check (usage, no Docker).
# bats never runs on the host: on macOS it litters the tree.
set -euo pipefail
cd "$(dirname "$0")/.."

me=check
# shellcheck source=scripts/test-image.sh
source scripts/test-image.sh

bats=()
for a in "$@"; do
  a=tests/${a#tests/}
  a=${a%.bats}.bats
  [[ " ${all_bats[*]} " == *" $a "* ]] || die "no such test file: $a"
  [[ " ${bats[*]-} " == *" $a "* ]] || bats+=("$a")
done
(($#)) || bats=("${all_bats[@]}")

build_image 1

red=()

echo "== shellcheck: ${#shells[@]} scripts"
in_box shellcheck shellcheck --severity=warning "${shells[@]}"
if [[ $(status_of shellcheck) != 0 ]]; then
  cat "$work/shellcheck.log"
  echo "FAIL  shellcheck: exit $(status_of shellcheck), $(secs_of shellcheck) s"
  red+=("shellcheck (exit $(status_of shellcheck))")
else
  echo "PASS  shellcheck: ${#shells[@]} scripts, $(secs_of shellcheck) s"
fi

echo "== bats: ${#bats[@]} files, $jobs_max at a time"
for f in "${bats[@]}"; do
  name=${f//\//-}
  while (($(jobs -rp | wc -l) >= jobs_max)); do sleep 1; done
  in_box "$name" timeout -k 10 600 bats --tap "$f" & # a hanging test: exit 124
done
wait

run=0 passed=0 skipped=0 expected=0
for f in "${bats[@]}"; do
  name=${f//\//-}
  log=$work/$name.log
  [[ -f $log ]] || : > "$log"
  want=$(grep -c '^@test ' "$f" || true)
  plan=$(sed -n 's/^1\.\.\([0-9][0-9]*\)$/\1/p' "$log")
  ok=$(grep -cE '^ok [0-9]+ ' "$log" || true)
  nok=$(grep -cE '^not ok [0-9]+ ' "$log" || true)
  skip=$(grep -cE '^ok [0-9]+ .* # skip( |$)' "$log" || true)
  run=$((run + ok + nok)) passed=$((passed + ok - skip)) skipped=$((skipped + skip))
  expected=$((expected + want))
  why=
  if [[ $(status_of "$name") != 0 ]]; then
    why="exit $(status_of "$name"), $nok failed"
  elif [[ ! $plan =~ ^[0-9]+$ ]]; then # none, or several
    why="no single TAP plan"
  elif ((want == 0)); then
    why="no @test in it"
  elif ((plan != want || ok + nok != want || nok > 0)); then
    why="$want @test lines, plan $plan, $ok ok, $nok not ok"
  elif ((skip)); then
    why="$skip skipped: the image lacks what they need"
  fi
  if [[ -z $why ]]; then
    echo "PASS  $f: $ok of $want, $(secs_of "$name") s"
  else
    echo "FAIL  $f: $why, $(secs_of "$name") s"
    sed 's/^/      /' "$log"
    red+=("$f")
  fi
done

((run == expected)) || red+=("$run tests run, $expected @test lines")
((run > 0)) || red+=("no test ran")
summary="$run tests run, $passed passed, $skipped skipped, of $expected"
if ((${#red[@]})); then
  printf 'check: FAILED: %s\n' "$(printf '%s; ' "${red[@]}")$summary"
  exit 1
fi
echo "check: OK: $summary"
