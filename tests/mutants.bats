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

# mutant <expected> <old> <new> [file] [reason]: one more line in the list
mutant() { printf '%s\t%s\t%s\t%s\t%s\n' "$1" "${4-src/thing.sh}" "$2" "$3" "${5-a reason}" >> "$LIST"; }
control() { mutant SURVIVED '# the thing' '# The thing'; }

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
  mutant killed 'limit=3' 'limit=4' src/gone.sh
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

@test "a test that fails counts although another one's setup dies" {
  control
  mutant killed 'limit=3' 'limit=4'
  bats_file thing << 'BATS'
setup() { source src/thing.sh; [ "$limit" = 3 ] || [ "$BATS_TEST_NUMBER" -eq 2 ]; }
%test "first" { true; }
%test "second" { [ "$limit" = 3 ]; }
BATS
  try 2
  is killed 'by "second"'
}

@test "more than three failing tests: three names and how many more" {
  control
  mutant killed 'limit=3' 'limit=4'
  bats_file thing << 'BATS'
setup() { source src/thing.sh; }
%test "a" { [ "$limit" = 3 ]; }
%test "b" { [ "$limit" = 3 ]; }
%test "c" { [ "$limit" = 3 ]; }
%test "d" { [ "$limit" = 3 ]; }
%test "e" { [ "$limit" = 3 ]; }
BATS
  try 2
  is killed 'by "a", "b", "c" and 2 more'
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
  mutant killed 'x = 1' 'x = (1' src/thing.py
  mutant killed 'x=1' 'x=(1' src/thing
  mutant killed 'x = 2' 'x = (2' src/tool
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
  is BROKEN 'bats exit 0, 1 of 2 tests passed, 1 skipped, none failed'
  bats_file thing <<< '# nothing'
  printf '# the thing\n' > src/thing.sh # the control is in it by now
  try 1
  is BROKEN 'bats exit 0, 0 of 0 tests passed, 0 skipped, none failed'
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
  is BROKEN 'bats exit 0, 1 of 2 tests passed, 0 skipped, none failed'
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
  is BROKEN 'bats exit 1, 2 of 2 tests passed, 0 skipped, none failed'
  cp "$T/before" src/thing.sh
  TAP='1..3\nok 1 a\nok 2 b\n' try 1
  is BROKEN 'bats exit 0, 2 of 2 tests passed, 0 skipped, none failed'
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
  [ "$output" = $'thing:4\tkilled\nthing:1\tSURVIVED' ]
}

@test "list: no lists, an empty one, no bats file for it, no such area or line: an error each" {
  run python3 scripts/mutant.py list
  [ "$status" -eq 2 ]
  [ "$output" = "no lists in tests/mutants/" ]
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

@test "list: a line with a mistake is an error with its number, and so is a list without a control" {
  mutant killed 'limit=3' 'limit=4'
  run python3 scripts/mutant.py list
  [ "$status" -eq 2 ]
  [[ $output == "tests/mutants/thing.tsv: no control: "* ]]
  control
  printf 'killed\tsrc/thing.sh\tlimit=3\tlimit=4\n' >> "$LIST"
  mutant dead 'limit=3' 'limit=4'
  mutant killed '' 'limit=4'
  mutant killed 'limit=3' 'limit=4' ''
  mutant killed 'limit=3' 'limit=4' src/thing.sh ' '
  mutant killed 'limit=3' 'limit=3'
  mutant killed 'a\d' 'b'
  mutant killed 'a' 'b\'
  run python3 scripts/mutant.py list
  [ "$status" -eq 2 ]
  local n
  for n in 3 4 5 6 7 8 9 10; do
    [[ $output == *"tests/mutants/thing.tsv:$n: "* ]] || { echo "line $n passed"; return 1; }
  done
  [ "${#lines[@]}" -eq 8 ]
  [ "${lines[0]}" = "tests/mutants/thing.tsv:3: 4 fields, not 5" ]
}

# ---------- the run ----------

# stand-ins: docker builds by unpacking the tree and runs a command in a copy of that; the
# container of the mutant $NO_CONTAINER cannot start, that of $KILLED_CONTAINER dies after its
# verdict, that of $NO_LOG leaves no output
fakes() {
  cat > "$T/bin/docker" << SH
#!/usr/bin/env bash
case \$1 in
  version) echo 1 ;;
  build)
    while [[ \$1 != --iidfile ]]; do shift; done
    echo an-image > "\$2"
    rm -rf "$T/image" && mkdir "$T/image" && tar -xf - -C "$T/image" ;;
  run)
    while [[ \$1 != an-image ]]; do shift; done
    shift
    [[ \${*: -1} != "\${NO_CONTAINER-}" ]] || { echo "docker: no space left" >&2; exit 125; }
    box=\$(mktemp -d "$T/box.XXXXXX")
    cp -a "$T/image/." "\$box" && cd "\$box" || exit 1
    [[ \${*: -1} != "\${NO_LOG-}" ]] || rm "$T"/tvtv-mutants.*/"\$NO_LOG.log"
    [[ \${*: -1} != "\${KILLED_CONTAINER-}" ]] || { "\$@"; exit 137; }
    "\$@" ;;
esac
SH
  printf '#!/bin/sh\nfind . -type f -printf "%%P\\0"\n' > "$T/bin/git"
  chmod +x "$T/bin/docker" "$T/bin/git"
  export PATH="$T/bin:$PATH" TMPDIR="$T"
  unset CHECK_JOBS
}

@test "mutants.sh: every verdict as expected: OK, exit 0, the tree as it was" {
  fakes
  control
  mutant killed 'limit=3' 'limit=4'
  mutant killed 'name=thing' 'name=other'
  cp -a "$T/tree" "$T/before"
  run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 0 ]
  [[ $output == *$'\n'"PASS  thing:1 SURVIVED, "*" s, all 2 tests passed"* ]]
  [[ $output == *$'\n'"PASS  thing:2 killed, "*' s, by "the limit is 3"'* ]]
  [[ $output == *$'\n'"PASS  thing:3 killed, "*' s, by "the name is thing"'* ]]
  [[ $output == *$'\n'"mutants: OK: 3 mutants: 2 killed, 1 SURVIVED, 0 BROKEN, 0 STALE, "*" s" ]]
  diff -r "$T/before" "$T/tree"
  run scripts/mutants.sh thing:3
  [ "$status" -eq 0 ]
  [[ $output == *$'\n'"mutants: OK: 1 mutants: 1 killed, 0 SURVIVED, "* ]]
}

@test "mutants.sh: a mutant that survives, is stale or broken, a control that is killed: exit 1 for each" {
  fakes
  mutant SURVIVED 'limit=3' 'limit=4'
  mutant killed '# the thing' '# The thing'
  mutant killed 'limit=5' 'limit=4'
  mutant killed 'limit=3' 'limit=(4'
  local n want=("" "killed, not SURVIVED" "SURVIVED, not killed" "STALE, not killed" "BROKEN, not killed")
  for n in 1 2 3 4; do
    run scripts/mutants.sh "thing:$n"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ $output == *$'\n'"FAIL  thing:$n ${want[n]}, "* ]]
    [[ $output == *$'\n'"mutants: FAILED: thing:$n ${want[n]%%,*}; 1 mutants: "* ]]
  done
  run scripts/mutants.sh
  [ "$status" -eq 1 ]
  [[ $output == *"; 4 mutants: 1 killed, 1 SURVIVED, 1 BROKEN, 1 STALE, "* ]]
}

@test "mutants.sh: a container that does not start or dies after its verdict: BROKEN" {
  fakes
  control
  mutant killed 'limit=3' 'limit=4'
  NO_CONTAINER=thing:2 run scripts/mutants.sh
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"FAIL  thing:2 BROKEN, not killed, "*"the container ended with exit 125: docker: no space left"* ]]
  [[ $output == *"1 SURVIVED, 1 BROKEN"* ]]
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
  [[ $output == *$'\n'"mutants: FAILED: thing:2 BROKEN; 2 mutants: 0 killed, 1 SURVIVED, 1 BROKEN, "* ]]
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
