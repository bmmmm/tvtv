#!/usr/bin/env bash
# The whole test suite on Linux, in Docker: from a Mac, a fresh worktree or a Linux box.
# Usage: scripts/check.sh [file...]   (names of tests/*.bats: ctl, ctl.bats or tests/ctl.bats)
# Builds tests/Dockerfile with the tree in it, runs shellcheck over the shell scripts and every
# bats file in a container of its own, CHECK_JOBS (1 to 3, default 3) at a time: several tests are
# timing sensitive. Red as well when a file has no TAP plan or runs another number of tests than
# it has @test lines. Exit 0 green, 1 red, 2 could not check (usage, no Docker).
# bats never runs on the host: on macOS it litters the tree.
set -euo pipefail
cd "$(dirname "$0")/.."

die() {
  echo "check: $*" >&2
  exit 2
}

jobs_max=${CHECK_JOBS:-3}
[[ $jobs_max =~ ^[1-3]$ ]] || die "CHECK_JOBS: 1 to 3"

docker version --format '{{.Server.Version}}' > /dev/null ||
  die "Docker is not reachable (is the daemon or its VM running? DOCKER_HOST? a sandbox without the socket?)"

work=$(mktemp -d "${TMPDIR:-/tmp}/tvtv-check.XXXXXX")
running=() # container names, to take down those an interrupted run leaves
cleanup() {
  local c
  for c in ${running[@]+"${running[@]}"}; do
    docker rm -f "$c" > /dev/null 2>&1 || true # gone already: --rm
  done
  rm -rf "${work:?}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# What git would commit, from the working tree: new files count, ignored ones (.env, build/,
# fonts/, visuals/) and top-level dot files do not.
git ls-files -z --cached --others --exclude-standard -- . ':!.*' > "$work/listed"
files=() shells=() all_bats=()
while IFS= read -r -d '' f; do
  [[ -e $f || -L $f ]] || continue # deleted, not yet committed
  files+=("$f")
  [[ $f == tests/*.bats ]] && all_bats+=("$f")
  first=
  [[ -L $f ]] || IFS= read -r first < "$f" 2> /dev/null || true # empty file, or no newline
  if [[ $f == *.sh || $first =~ ^'#!'.*[/\ ](ba|da)?sh([\ ]|$) ]]; then shells+=("$f"); fi
done < "$work/listed"
((${#all_bats[@]})) || die "no tests/*.bats"
((${#shells[@]})) || die "no shell scripts found"

bats=()
for a in "$@"; do
  a=tests/${a#tests/}
  a=${a%.bats}.bats
  [[ " ${all_bats[*]} " == *" $a "* ]] || die "no such test file: $a"
  [[ " ${bats[*]-} " == *" $a "* ]] || bats+=("$a")
done
(($#)) || bats=("${all_bats[@]}")

echo "== build"
# ustar: docker tells a tar on stdin from a Dockerfile by its first block, which pax headers spoil
printf '%s\0' "${files[@]}" | COPYFILE_DISABLE=1 tar --format=ustar -cf "$work/context.tar" --null -T -
if ! docker build -t tvtv-check --iidfile "$work/iid" -f tests/Dockerfile - < "$work/context.tar" \
  > "$work/build.log" 2>&1; then
  cat "$work/build.log"
  echo "check: FAILED: the image or the tree in it does not build" >&2
  exit 1
fi
image=$(< "$work/iid") # by id: a run in another worktree may move the tag
[[ -n $image ]] || die "docker build left no image id"

red=()

# in_box <name> <command...>: in a fresh container; output to $work/<name>.log, status to .rc
in_box() {
  local name=$1 rc=0
  shift
  docker run --rm --init --network none --name "tvtv-check-$$-$name" "$image" "$@" \
    > "$work/$name.log" 2>&1 || rc=$?
  echo "$rc" > "$work/$name.rc"
}
status_of() { cat "$work/$1.rc" 2> /dev/null || echo "none"; }

echo "== shellcheck: ${#shells[@]} scripts"
running+=("tvtv-check-$$-shellcheck")
in_box shellcheck shellcheck --severity=warning "${shells[@]}"
if [[ $(status_of shellcheck) != 0 ]]; then
  cat "$work/shellcheck.log"
  red+=("shellcheck (exit $(status_of shellcheck))")
fi

echo "== bats: ${#bats[@]} files, $jobs_max at a time"
for f in "${bats[@]}"; do
  name=$(basename "$f" .bats)
  while (($(jobs -rp | wc -l) >= jobs_max)); do sleep 1; done
  running+=("tvtv-check-$$-$name")
  in_box "$name" bats --tap "$f" &
done
wait

run=0 passed=0 skipped=0 expected=0
for f in "${bats[@]}"; do
  name=$(basename "$f" .bats)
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
  elif [[ -z $plan ]]; then
    why="no TAP plan"
  elif ((want == 0)); then
    why="no @test in it"
  elif ((plan != want || ok + nok != want || nok > 0)); then
    why="$want @test lines, plan $plan, $ok ok, $nok not ok"
  fi
  if [[ -z $why ]]; then
    echo "PASS  $f: $ok of $want, $skip skipped"
    grep -E '^ok [0-9]+ .* # skip( |$)' "$log" || true
  else
    echo "FAIL  $f: $why"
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
