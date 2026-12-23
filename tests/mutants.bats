#!/usr/bin/env bats
# The mutant runner on made-up trees: scripts/mutant.py, which applies a mutant and decides the
# verdict, and scripts/mutants.sh, which counts them, with stand-ins for docker (a container is a
# copy of the tree) and git. Run from the repo root: bats tests/mutants.bats   (needs python3)
setup() {
  cd "$BATS_TEST_DIRNAME/.." || exit 1
  T=$BATS_TEST_TMPDIR
  mkdir -p "$T/tree/src" "$T/tree/tests/mutants" "$T/tree/scripts" "$T/bin"
  cp scripts/mutant.py scripts/mutants.sh scripts/test-image.sh "$T/tree/scripts/"
  cd "$T/tree" || exit 1
  LIST=tests/mutants/thing.tsv
  printf '%s\n' '# the thing' 'limit=3' 'name=thing' 'twice=1; twice=1' 'text="a\n	b"' > src/thing.sh
  # what the image has built; a tree with UNBUILDABLE in it does not build
  printf 'bc101 tvctl build/preview fonts/big.psf fonts/small.psf: FORCE\n\t@! grep -q UNBUILDABLE src/thing.sh\nFORCE:\n' > Makefile
  bats_file thing << 'BATS'
setup() { source src/thing.sh; }
%test "the limit is 3" { [ "$limit" = 3 ]; }
%test "the name is thing" { [ "$name" = thing ]; }
BATS
}

# bats_file <area>: tests/<area>.bats from stdin; %test for @test, which bats would rewrite here
bats_file() { sed 's/^%test/@test/' > "tests/$1.bats"; }

# mutant <expected> <old> <new> [tests] [file] [reason]: one more line in the list
mutant() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "${5-src/thing.sh}" "$2" "$3" "${4-the limit is 3}" "${6-a reason}" >> "$LIST"
}
control() { mutant SURVIVED '# the thing' '# The thing' -; }

# try <line>: the verdict of that line in $verdict, the reason in $why, all output in $output
try() {
  run python3 scripts/mutant.py try "thing:$1"
  echo "$output"
  [ "$status" -eq 0 ]
  local tag
  IFS=$'\t' read -r tag verdict why <<< "${lines[${#lines[@]} - 1]}"
  [ "$tag" = verdict ]
}

# is <verdict> <why>
is() {
  [ "$verdict" = "$1" ] || return 1
  [ "$why" = "$2" ] || return 1
}

# ---------- one mutant ----------

@test "a test that fails: killed, by its name; the mutant is in the file once, the rest as it was" {
  control
  mutant killed 'limit=3' 'limit=4'
  cp src/thing.sh "$T/before"
  try 2
  is killed 'by "the limit is 3"'
  [ "$(diff "$T/before" src/thing.sh | grep -c '^[<>]')" -eq 2 ]
  grep -qx 'limit=4' src/thing.sh
}

@test "all tests pass: SURVIVED" {
  control
  try 1
  is SURVIVED 'all 2 tests passed'
  grep -qx '# The thing' src/thing.sh
}

@test "old not there, there twice, or its file gone: STALE, nothing changed, no test run" {
  control
  mutant killed 'limit=5' 'limit=4'
  mutant killed 'twice=1' 'twice=2'
  mutant killed 'limit=3' 'limit=4' 'a test' src/gone.sh
  cp src/thing.sh "$T/before"
  try 2
  is STALE 'old occurs 0 times in src/thing.sh'
  [[ $output != *"ok "* ]]
  try 3
  is STALE 'old occurs 2 times in src/thing.sh'
  [[ $output != *"ok "* ]]
  try 4
  is STALE 'old occurs 0 times in src/gone.sh'
  cmp "$T/before" src/thing.sh
}

@test "tabs, newlines and backslashes in old and new" {
  control
  mutant killed 'twice=1\ntext="a\\n\tb"' 'twice=1\ntext="\\\\\tn"\nlimit=2'
  try 2
  is killed 'by "the limit is 3"'
  [ "$(tail -n 2 src/thing.sh)" = 'text="\\	n"'$'\n''limit=2' ]
}

@test "setup_file, setup, teardown or teardown_file that dies: BROKEN, not killed" {
  control
  mutant killed 'limit=3' 'limit=4'
  cp src/thing.sh "$T/before"
  local f
  for f in setup_file setup teardown teardown_file; do
    cp "$T/before" src/thing.sh
    bats_file thing << BATS
helper() { source src/thing.sh; [ "\$limit" = 3 ]; }
$f() { helper; }
%test "a test" { true; }
BATS
    try 2
    [ "$verdict" = BROKEN ]
    [[ $why == "setup or teardown died: "* ]]
  done
}

@test "the setup of one test dies, another one fails by itself: BROKEN, listed or not" {
  control
  mutant killed 'limit=3' 'limit=4' second
  mutant killed 'limit=3' 'limit=4' 'second | first'
  cp src/thing.sh "$T/before"
  bats_file thing << 'BATS'
setup() { source src/thing.sh; [ "$limit" = 3 ] || [ "$BATS_TEST_NUMBER" -eq 2 ]; }
%test "first" { true; }
%test "second" { [ "$limit" = 3 ]; }
BATS
  try 2
  is BROKEN 'setup or teardown died: "first"'
  cp "$T/before" src/thing.sh
  try 3
  is BROKEN 'setup or teardown died: "first"'
}

@test "other tests red than the listed ones, one more, one less: MISMATCH, both sets shown" {
  control
  mutant killed 'limit=3' 'limit=4' 'the name is thing'
  mutant killed 'limit=3\nname=thing' 'limit=4\nname=other'
  mutant killed 'limit=3' 'limit=4' 'the name is thing | the limit is 3'
  cp src/thing.sh "$T/before"
  try 2
  is MISMATCH 'listed: "the name is thing"; red: "the limit is 3"'
  cp "$T/before" src/thing.sh
  try 3
  is MISMATCH 'listed: "the limit is 3"; red: "the limit is 3", "the name is thing"'
  cp "$T/before" src/thing.sh
  try 4
  is MISMATCH 'listed: "the limit is 3", "the name is thing"; red: "the limit is 3"'
}

@test "a hanging test: BROKEN by the timeout, although another one failed" {
  control
  mutant killed 'limit=3' 'limit=4'
  bats_file thing << 'BATS'
setup() { source src/thing.sh; }
%test "fails" { [ "$limit" = 3 ]; }
%test "hangs" { sleep 60; }
BATS
  export MUTANT_SECS=3
  try 2
  is BROKEN 'timeout: bats took more than 3 s'
  [[ $output == *"not ok 1 fails"* ]]
}

@test "what does not build, or is no shell or python any more: BROKEN, no test run" {
  control
  mutant killed 'limit=3' 'limit=4 # UNBUILDABLE'
  mutant killed 'limit=3' 'limit=(4'
  mutant killed 'x = 1' 'x = (1' 'a test' src/thing.py
  mutant killed 'x=1' 'x=(1' 'a test' src/thing
  mutant killed 'x = 2' 'x = (2' 'a test' src/tool
  cp src/thing.sh "$T/before"
  echo 'x = 1' > src/thing.py
  printf '#!/bin/sh\nx=1\n' > src/thing
  printf '#!/usr/bin/env python3\nx = 2\n' > src/tool
  local n
  for n in 2 3 4 5 6; do
    cp "$T/before" src/thing.sh
    try "$n"
    [ "$verdict" = BROKEN ]
    [[ $why == "does not build: exit "* ]]
    [[ $output != *"ok "* ]]
  done
}

@test "skipped tests, a test that is not run, no tests, no bats file any more: BROKEN, not SURVIVED" {
  control
  bats_file thing << 'BATS'
%test "a" { true; }
%test "b" { skip "no reason"; }
BATS
  try 1
  is BROKEN 'bats exit 0, 1 of 2 tests passed, 1 skipped, 0 red'
  bats_file thing <<< '# nothing'
  printf '# the thing\n' > src/thing.sh # the control is in it by now
  try 1
  is BROKEN 'bats exit 0, 0 of 0 tests passed, 0 skipped, 0 red'
  printf '# the thing\n' > src/thing.sh
  bats_file thing <<< '%test "a" { if; }'
  try 1
  [ "$verdict" = BROKEN ]
  # a line that looks like a test but that bats does not take for one
  printf '# the thing\n' > src/thing.sh
  bats_file thing << 'BATS'
%test "a" { true; }
cat > /dev/null << 'X'
%test  no test
X
BATS
  try 1
  is BROKEN 'bats exit 0, 1 of 2 tests passed, 0 skipped, 0 red'
}

@test "what bats says has to add up: its exit code and its plan count too" {
  control
  cp src/thing.sh "$T/before"
  printf '#!/bin/sh\nprintf "$TAP"\nexit "$CODE"\n' > "$T/bin/bats"
  chmod +x "$T/bin/bats"
  export PATH="$T/bin:$PATH" TAP='1..2\nok 1 a\nok 2 b\n' CODE=0
  try 1
  is SURVIVED 'all 2 tests passed'
  cp "$T/before" src/thing.sh
  CODE=1 try 1
  is BROKEN 'bats exit 1, 2 of 2 tests passed, 0 skipped, 0 red'
  cp "$T/before" src/thing.sh
  TAP='1..3\nok 1 a\nok 2 b\n' try 1
  is BROKEN 'bats exit 0, 2 of 2 tests passed, 0 skipped, 0 red'
}

@test "what bats says has to add up when a listed test is red, too: every other one was run" {
  control
  mutant killed 'limit=3' 'limit=4'
  mutant killed 'limit=3' 'limit=4' 'the limit is 3 | the name is thing'
  cp src/thing.sh "$T/before"
  printf '#!/bin/sh\nprintf "$TAP"\n[ "$CODE" != KILL ] || kill -9 $$\nexit "$CODE"\n' > "$T/bin/bats"
  chmod +x "$T/bin/bats"
  export PATH="$T/bin:$PATH" TAP='1..2\nnot ok 1 the limit is 3\nok 2 b\n' CODE=1
  try 2
  is killed 'by "the limit is 3"'
  cp "$T/before" src/thing.sh
  CODE=0 try 2
  is BROKEN 'bats exit 0, 1 of 2 tests passed, 0 skipped, 1 red'
  cp "$T/before" src/thing.sh
  CODE=KILL try 2
  is BROKEN 'bats exit -9, 1 of 2 tests passed, 0 skipped, 1 red'
  cp "$T/before" src/thing.sh
  TAP='1..2\nnot ok 1 the limit is 3\n' try 2
  is BROKEN 'bats exit 1, 0 of 2 tests passed, 0 skipped, 1 red'
  cp "$T/before" src/thing.sh
  TAP='1..2\nnot ok 1 the limit is 3\n' try 3 # the listed one that is not red was not run
  is BROKEN 'bats exit 1, 0 of 2 tests passed, 0 skipped, 1 red'
}

@test "everything the image has built is made again" {
  control
  printf 'bc101 tvctl build/preview fonts/big.psf fonts/small.psf:\n\t@echo $@ >> built\n' > Makefile
  try 1
  is SURVIVED 'all 2 tests passed'
  [ "$(sort built | tr '\n' ' ')" = "bc101 build/preview fonts/big.psf fonts/small.psf tvctl " ]
}

@test "bytes that are no UTF-8 stay as they are" {
  control
  printf '# caf\351 \377\n' >> src/thing.sh
  sed 's/^# the thing/# The thing/' src/thing.sh > "$T/want"
  try 1
  is SURVIVED 'all 2 tests passed'
  cmp "$T/want" src/thing.sh
}

# ---------- the lists ----------

@test "list: every mutant of every list, one area, one line, each once" {
  control
  printf '\n# a remark\n' >> "$LIST"
  mutant killed 'limit=3' 'limit=4'
  cp "$LIST" tests/mutants/other.tsv
  cp tests/thing.bats tests/other.bats
  run python3 scripts/mutant.py list
  [ "$status" -eq 0 ]
  [ "$output" = $'other:1\tSURVIVED\nother:4\tkilled\nthing:1\tSURVIVED\nthing:4\tkilled' ]
  run python3 scripts/mutant.py list thing:4 thing
  [ "$status" -eq 0 ]
  [ "$output" = $'thing:1\tSURVIVED\nthing:4\tkilled' ]
}

@test "list: with one line come the controls of its area, and no other mutant" {
  mutant killed 'limit=3' 'limit=4'
  control
  mutant killed 'limit=3' 'limit=5'
  control
  run python3 scripts/mutant.py list thing:3
  [ "$status" -eq 0 ]
  [ "$output" = $'thing:2\tSURVIVED\nthing:3\tkilled\nthing:4\tSURVIVED' ]
}

@test "list: no lists, an empty one, no bats file for it, no such area or line: an error each" {
  mv tests/thing.bats "$T/"
  run python3 scripts/mutant.py list
  [ "$status" -eq 2 ]
  [ "$output" = "no lists in tests/mutants/" ]
  mv "$T/thing.bats" tests/
  echo '# nothing yet' > "$LIST"
  run python3 scripts/mutant.py list
  [ "$status" -eq 2 ]
  [ "$output" = "tests/mutants/thing.tsv: no mutants in it" ]
  control
  run python3 scripts/mutant.py list nowhere
  [ "$status" -eq 2 ]
  [[ $output == *"tests/mutants/nowhere.tsv: no such list"* ]]
  run python3 scripts/mutant.py list thing:1
  [ "$status" -eq 2 ]
  [ "$output" = "tests/mutants/thing.tsv: no mutant in line 1" ]
  mv tests/thing.bats tests/else.bats
  run python3 scripts/mutant.py list thing
  [ "$status" -eq 2 ]
  [ "$output" = "tests/mutants/thing.tsv: no tests/thing.bats to catch them" ]
}

@test "list: every bats file needs a list, unless some are asked for by name" {
  control
  cp tests/thing.bats tests/bare.bats
  cp tests/thing.bats tests/bald.bats
  run python3 scripts/mutant.py list
  [ "$status" -eq 2 ]
  [ "$output" = $'tests/mutants/bald.tsv: no such list\ntests/mutants/bare.tsv: no such list' ]
  run python3 scripts/mutant.py list thing
  [ "$status" -eq 0 ]
}

@test "list: a line with a mistake is an error with its number, and so is a list without a control" {
  mutant killed 'limit=3' 'limit=4'
  run python3 scripts/mutant.py list
  [ "$status" -eq 2 ]
  [[ $output == "tests/mutants/thing.tsv: no control: "* ]]
  control
  printf 'killed\tsrc/thing.sh\tlimit=3\tlimit=4\ta reason\n' >> "$LIST" # as before the tests were listed
  mutant dead 'limit=3' 'limit=4' -
  mutant killed '' 'limit=4'
  mutant killed 'limit=3' 'limit=4' 'a test' ''
  mutant killed 'limit=3' 'limit=4' 'a test' src/thing.sh ' '
  mutant killed 'limit=3' 'limit=3'
  mutant killed 'a\d' 'b'
  mutant killed 'a' 'b\'
  mutant killed 'limit=3' 'limit=4' -
  mutant killed 'limit=3' 'limit=4' 'a test | '
  mutant SURVIVED 'limit=3' 'limit=4' 'a test'
  run python3 scripts/mutant.py list
  [ "$status" -eq 2 ]
  local n
  for n in {3..13}; do
    [[ $output == *"tests/mutants/thing.tsv:$n: "* ]] || { echo "line $n passed"; return 1; }
  done
  [ "${#lines[@]}" -eq 11 ]
  [ "${lines[0]}" = "tests/mutants/thing.tsv:3: 5 fields, not 6" ]
}

# ---------- the run ----------

# stand-ins: docker builds by unpacking the tree and runs a command in a copy of that; the
# container of the mutant $NO_CONTAINER cannot start, that of $KILLED_CONTAINER dies after its
# verdict, that of $NO_LOG leaves no output, that of $SLOW runs until it is removed, that of $ORPHAN
# stays when its client has gone, that of $LATE is a $SLOW one that is there only 2 s after the test
# says so; with $NO_BUILD the build fails after its first layers, with $NO_GIT git does. Containers
# and images are files with their label in them, one each belongs to another run.
fakes() {
  mkdir "$T/containers" "$T/images"
  echo tvtv-check=another-run | tee "$T/containers/foreign" > "$T/images/foreign"
  cat > "$T/bin/docker" << SH
#!/usr/bin/env bash
cd "$T" || exit 1
# labelled <dir> <arguments>: the files there with the label that --filter names, all without it
labelled() {
  local dir=\$1 want= f label
  while shift; ((\$#)); do [[ \$1 != --filter ]] || want=\${2#label=}; done
  for f in "\$dir"/*; do
    [[ -e \$f ]] || continue
    label=\$(< "\$f")
    [[ -n \$want && \$label != "\$want" && \${label%%=*} != "\$want" ]] || echo "\${f##*/}"
  done
}
case \$1 in
  version) echo 1 ;;
  # only the forms a run needs: without -a a container that is created but not started is not
  # listed, without -f a running one is not removed
  ps) [[ \$2 == -aq ]] || exit 125; labelled containers "\$@" ;;
  images) labelled images "\$@" ;;
  rm) [[ \$2 == -f ]] || exit 125; shift 2 && cd containers && rm "\$@" ;;
  rmi)
    # a container holds its image
    [[ \$2 == --no-prune && -z \$(labelled containers --filter "label=\$(< images/an-image)") ]] || exit 1
    shift 2 && cd images && rm "\$@" ;;
  build)
    run=none
    while ((\$#)); do
      case \$1 in --iidfile) echo an-image > "\$2" ;; --build-arg) run=\${2#RUN=} ;; esac
      shift
    done
    echo "tvtv-check=\$run" > images/an-image
    echo "\$run" >> runs
    rm -rf tree-in-image && mkdir tree-in-image && tar -xf - -C tree-in-image
    [[ -z \${NO_BUILD-} ]] || { echo "it does not build"; exit 1; } ;;
  run)
    label=
    while [[ \$1 != an-image ]]; do [[ \$1 != --label ]] || label=\$2; shift; done
    shift
    what=\${*: -1} me=c\$\$
    [[ \$what != "\${NO_CONTAINER-}" ]] || { echo "docker: no space left" >&2; exit 125; }
    if [[ \$what == "\${LATE-}" ]]; then
      exec 3>&-
      touch waiting
      until [[ -e go ]]; do sleep 0.1; done
      sleep 2
      touch late
    fi
    echo "\$label" > "containers/\$me"
    if [[ \$what == "\${LATE-}" || \$what == "\${SLOW-}" ]]; then
      exec 3>&-
      # or until the run has ended without that
      while [[ -e containers/\$me ]] && compgen -G 'tvtv-mutants.*' > /dev/null; do sleep 0.1; done
      exit 137
    fi
    [[ \$what != "\${ORPHAN-}" ]] || exit 1
    box=\$(mktemp -d "$T/box.XXXXXX")
    cp -a tree-in-image/. "\$box"
    [[ \$what != "\${NO_LOG-}" ]] || rm tvtv-mutants.*/"\$NO_LOG.log"
    rc=0
    (cd "\$box" && "\$@") || rc=\$?
    rm "containers/\$me"
    [[ \$what != "\${KILLED_CONTAINER-}" ]] || rc=137
    exit "\$rc" ;;
  # a call no test knows (a prune, say) is kept for only_the_foreign: cleanup drops exit codes
  *) echo "\$*" >> unexpected; exit 125 ;;
esac
SH
  printf '#!/bin/sh\n[ -z "$NO_GIT" ] || exit 128\nfind . -type f -printf "%%P\\0"\n' > "$T/bin/git"
  chmod +x "$T/bin/docker" "$T/bin/git"
  export PATH="$T/bin:$PATH" TMPDIR="$T"
  unset CHECK_JOBS
}

# nothing is left of a run, what belongs to the other one is still there, and docker was asked
# for nothing but what the stand-in knows
only_the_foreign() {
  [ ! -e "$T/unexpected" ] || { cat "$T/unexpected"; return 1; }
  [ "$(cd "$T" && echo containers/* images/*)" = "containers/foreign images/foreign" ] || return 1
  [ -z "$(find "$T" -maxdepth 1 -name 'tvtv-mutants.*')" ]
}

@test "mutants.sh: every verdict as expected: OK, exit 0, the tree as it was" {
  fakes
  control
  mutant killed 'limit=3' 'limit=4'
  mutant killed 'name=thing' 'name=other' 'the name is thing'
  cp -a "$T/tree" "$T/before"
  run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 0 ]
  [[ $output == *$'\n'"PASS  thing:1 SURVIVED, "*" s, all 2 tests passed"* ]]
  [[ $output == *$'\n'"PASS  thing:2 killed, "*' s, by "the limit is 3"'* ]]
  [[ $output == *$'\n'"PASS  thing:3 killed, "*' s, by "the name is thing"'* ]]
  [[ $output == *$'\n'"mutants: OK: 3 mutants: 2 killed, 1 SURVIVED, 0 MISMATCH, 0 BROKEN, 0 STALE, "*" s" ]]
  diff -r "$T/before" "$T/tree"
  run scripts/mutants.sh thing:3
  [ "$status" -eq 0 ]
  [[ $output == *$'\n'"mutants: OK: 2 mutants: 1 killed, 1 SURVIVED, "* ]]
  # a label of its own for each of the two runs, or one would clean up after the other
  [ "$(sort -u "$T/runs" | wc -l)" -eq 2 ]
}

@test "mutants.sh: a mutant that survives, is stale or broken or turns other tests red: exit 1 for each" {
  fakes
  control
  mutant killed '# the thing' '# The thing'
  mutant killed 'limit=5' 'limit=4'
  mutant killed 'limit=3' 'limit=(4'
  mutant killed 'limit=3' 'limit=4' 'the name is thing'
  local n want=("" "" SURVIVED STALE BROKEN MISMATCH)
  for n in 2 3 4 5; do
    run scripts/mutants.sh "thing:$n"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $output == *$'\n'"FAIL  thing:$n ${want[n]}, not killed, "* ]]
    [[ $output == *$'\n'"mutants: FAILED: thing:$n ${want[n]}; 2 mutants: "* ]]
  done
  run scripts/mutants.sh
  [ "$status" -eq 1 ]
  [[ $output == *"; 5 mutants: 0 killed, 2 SURVIVED, 1 MISMATCH, 1 BROKEN, 1 STALE, "* ]]
}

@test "mutants.sh: a file that is red without a mutant fails the run of one line, too" {
  fakes
  control
  mutant killed 'limit=3' 'limit=4' 'the limit is 3 | always red'
  echo '@test "always red" { false; }' >> tests/thing.bats
  run scripts/mutants.sh thing:2
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *$'\n'"PASS  thing:2 killed, "* ]]
  [[ $output == *$'\n'"FAIL  thing:1 killed, not SURVIVED, "*' s, by "always red"'* ]]
}

@test "mutants.sh: no image, no list of the tree or no temporary files: exit 2 and the reason" {
  fakes
  control
  NO_BUILD=1 run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 2 ]
  [[ $output == *"it does not build"*"mutants: FAILED: the image or the tree in it does not build"* ]]
  NO_GIT=1 run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 2 ]
  [ "$output" = "mutants: git cannot list the tree" ]
  TMPDIR=$T/gone run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 2 ]
  [[ $output == *"mutants: no directory for temporary files" ]]
}

@test "mutants.sh: the image goes with the run, also when it does not build or the run is stopped" {
  fakes
  control
  run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 0 ]
  only_the_foreign
  NO_BUILD=1 run scripts/mutants.sh
  [ "$status" -eq 2 ]
  only_the_foreign
  # the signal for the script only: with its client gone, too, it is chance which one ends first
  SLOW=thing:1 run timeout --foreground 5 scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 124 ]
  [[ $output == *"== mutants: 1, "* ]]
  [[ $output != *"may be left"* ]]
  only_the_foreign
}

@test "mutants.sh: a container whose client has gone is taken down, one that comes late, too" {
  fakes
  control
  ORPHAN=thing:1 run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output != *"may be left"* ]]
  only_the_foreign
  # its client goes on after the signal and creates the container
  LATE=thing:1 scripts/mutants.sh > "$T/out" 2>&1 3>&- &
  local pid=$! rc=0
  for _ in $(seq 100); do [ -e "$T/waiting" ] && break; sleep 0.1; done
  kill "$pid"
  touch "$T/go"
  wait "$pid" || rc=$?
  cat "$T/out"
  [ "$rc" -eq 143 ]
  [ -e "$T/late" ]
  only_the_foreign
}

@test "mutants.sh: a job that bash lists although its process has gone does not hold up the end" {
  fakes
  control
  jobs() { echo 99999999; } # above any pid
  export -f jobs
  run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 0 ]
  [[ $output != *"may be left"* ]]
}

@test "mutants.sh: a container that does not start or dies after its verdict: BROKEN" {
  fakes
  control
  mutant killed 'limit=3' 'limit=4'
  NO_CONTAINER=thing:2 run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"FAIL  thing:2 BROKEN, not killed, "*"the container ended with exit 125: docker: no space left"* ]]
  [[ $output == *"1 SURVIVED, 0 MISMATCH, 1 BROKEN"* ]]
  KILLED_CONTAINER=thing:2 run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"FAIL  thing:2 BROKEN, not killed, "*"the container ended with exit 137: "* ]]
}

@test "mutants.sh: a list that cannot be used or is empty: exit 2, nothing tried" {
  fakes
  echo '# nothing yet' > "$LIST"
  run scripts/mutants.sh
  [ "$status" -eq 2 ]
  [[ $output == *"tests/mutants/thing.tsv: no mutants in it"* ]]
  [[ $output != *"mutants: OK"* ]]
}

@test "mutants.sh: no verdict, or something else in its place: BROKEN; no mutants: exit 2" {
  fakes
  control
  mutant killed 'limit=3' 'limit=4'
  NO_LOG=thing:2 run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *$'\n'"mutants: FAILED: thing:2 BROKEN; 2 mutants: 0 killed, 1 SURVIVED, 0 MISMATCH, 1 BROKEN, "* ]]
  cat > scripts/mutant.py << 'PY'
import sys
print("thing:2\tkilled" if sys.argv[1] == "list" else "a line\tkilled\tby nothing")
PY
  run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *$'\n'"FAIL  thing:2 BROKEN, not killed, "* ]]
  echo > scripts/mutant.py
  run scripts/mutants.sh
  [ "$status" -eq 2 ]
  [[ $output == *"mutants: no mutants" ]]
}
