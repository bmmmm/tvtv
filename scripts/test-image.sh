# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# What scripts/check.sh and scripts/mutants.sh share: the test image (tests/Dockerfile with the
# tree in it) and the containers of a run. Sourced at the top of the repo, with me=<name> for the
# messages. Sourcing checks CHECK_JOBS (jobs_max) and Docker, makes $work, which goes at exit with every
# container and image of the run, and lists the tree into files, shells and all_bats.
#   build_image <exit code>      sets $image, or ends the run with that code, the build's log shown
#   in_box <name> <command...>   see below
# The image has no name, only the label tvtv-check: runs in several checkouts build at the same
# time, and moving one shared tag failed the build (AlreadyExists) or took the image away from a
# run. The label's value is the run, and the image goes with it at exit, down to the layers that all
# runs share (tests/Dockerfile): those stay as the build cache, hence --no-prune.

: "${me:?}"

die() {
  echo "$me: $*" >&2
  exit 2
}

jobs_max=${CHECK_JOBS:-3}
[[ $jobs_max =~ ^[1-3]$ ]] || die "CHECK_JOBS: 1 to 3"

docker version --format '{{.Server.Version}}' > /dev/null ||
  die "Docker is not reachable (is the daemon or its VM running? DOCKER_HOST? a sandbox without the socket?)"

work=$(mktemp -d "${TMPDIR:-/tmp}/tvtv-$me.XXXXXX") || die "no directory for temporary files"
run_id=$$-${work##*.}
label=tvtv-check=$run_id
# Whether a docker client of this run is left. bash may go on listing a job as running that it has
# reaped, when a signal ended the wait for it: hence the look at the process.
clients() {
  local pid
  for pid in $(jobs -rp); do
    if kill -0 "$pid" 2> /dev/null; then return 0; fi
  done
  return 1
}
# An interrupted run: its clients may still be creating containers, so take them down until every
# client has gone and no container is left to hold the image. A finished run has none, --rm did it.
cleanup() {
  trap '' INT TERM HUP
  local ids tries=0
  while ids=$(docker ps -aq --filter "label=$label") || true; [[ -n $ids ]] || clients; do
    # shellcheck disable=SC2086 # one id per word
    [[ -z $ids ]] || docker rm -f $ids > /dev/null 2>&1 || true
    ((++tries < 60)) || { echo "$me: containers may be left: docker ps -a --filter label=$label" >&2; break; }
    sleep 0.5
  done
  ids=$(docker images -aq --no-trunc --filter "label=$label") || true
  # shellcheck disable=SC2086 # one id per word
  [[ -z $ids ]] || docker rmi --no-prune $ids > /dev/null 2>&1 ||
    echo "$me: images may be left: docker images -a --filter label=$label" >&2
  rm -rf "${work:?}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# What git would commit, from the working tree: new files count, ignored ones (.env, build/,
# fonts/, visuals/), top-level dot files, any .env* and a repo inside this one do not.
git ls-files -z --cached --others --exclude-standard -- . ':!.*' ':(exclude,glob)**/.env*' > "$work/listed" ||
  die "git cannot list the tree"
files=() shells=() all_bats=()
while IFS= read -r -d '' f; do
  [[ -e $f || -L $f ]] || continue # deleted, not yet committed
  [[ $f != */ ]] || { echo "$me: left out, a repo of its own: $f" >&2; continue; }
  files+=("$f")
  [[ $f == tests/*.bats ]] && all_bats+=("$f")
  first=
  [[ -L $f ]] || IFS= read -r first < "$f" 2> /dev/null || true # empty file, or no newline
  if [[ $f == *.sh || $first =~ ^'#!'.*[/\ ](ba|da)?sh([\ ]|$) ]]; then shells+=("$f"); fi
done < "$work/listed"
((${#all_bats[@]})) || die "no tests/*.bats"
((${#shells[@]})) || die "no shell scripts found"

build_image() {
  echo "== build"
  local start=$SECONDS
  # ustar: docker tells a tar on stdin from a Dockerfile by its first block, which pax headers spoil
  printf '%s\0' "${files[@]}" | COPYFILE_DISABLE=1 tar --format=ustar -cf "$work/context.tar" --null -T - ||
    die "the tree cannot be packed"
  if ! docker build --force-rm --build-arg "RUN=$run_id" --iidfile "$work/iid" \
    -f tests/Dockerfile - < "$work/context.tar" > "$work/build.log" 2>&1; then
    cat "$work/build.log"
    echo "FAIL  image build: $((SECONDS - start)) s"
    echo "$me: FAILED: the image or the tree in it does not build" >&2
    exit "$1"
  fi
  [[ -s $work/iid ]] || die "docker build left no image id"
  image=$(< "$work/iid")
  echo "PASS  image build: $((SECONDS - start)) s"
}

# in_box <name> <command...>: in a fresh container; output to $work/<name>.log, status to .rc,
# wall seconds to .secs
in_box() {
  local name=$1 rc=0 began=$SECONDS
  shift
  docker run --rm --init --network none --label "$label" "$image" "$@" \
    > "$work/$name.log" 2>&1 || rc=$?
  echo "$((SECONDS - began))" > "$work/$name.secs"
  echo "$rc" > "$work/$name.rc"
}
status_of() { cat "$work/$1.rc" 2> /dev/null || echo "none"; }
secs_of() { cat "$work/$1.secs" 2> /dev/null || echo "?"; }
