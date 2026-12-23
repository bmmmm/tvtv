#!/usr/bin/env bats
# The Makefile's rebuilds: what a dry run would compile after one thing changed, on a copy of the
# built tree. No Doom is compiled: its objects are empty stand-ins, newer than their sources (they
# have no dependency files). Run from the repo root: bats tests/build.bats
setup_file() {
  cd "$BATS_TEST_DIRNAME/.." || exit 1
  make -s bc101 tvctl build/preview > /dev/null
  cp -a . "$BATS_FILE_TMPDIR/tree"
  cd "$BATS_FILE_TMPDIR/tree" || exit 1
  rm -rf build/third_party
  make -s build/flags.doom
  mkdir -p build/third_party/fbdoom
  for c in third_party/fbdoom/*.c; do touch "build/${c%.c}.o"; done
}
setup() { cd "$BATS_FILE_TMPDIR/tree" || exit 1; }

# compiled <make args>: the sources a dry run of the show and Doom would compile, sorted
compiled() {
  local out
  out=$(make -n "$@" bc101 tvctl fbdoom) || return 1
  sed -n 's/.* -c -o [^ ]* \([^ ]*\) .*/\1/p' <<< "$out" | LC_ALL=C sort
}
show_sources() { printf '%s\n' src/*.c src/scenes/*.c build/visuals.c | LC_ALL=C sort; }
# -B: every Doom source the Makefile names
doom_sources() { compiled -B | grep '^third_party/'; }
stamps() { stat -c '%n %y' build/flags.show build/flags.doom build/visuals.c; }

@test "nothing changed, or only the Makefile: nothing is compiled, no stamp is written anew" {
  run compiled
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run compiled -W Makefile
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  before=$(stamps)
  run make bc101 tvctl
  [ "$status" -eq 0 ]
  [[ $output != *" -c "* ]]
  [ "$(stamps)" = "$before" ]
}

@test "a header newer: the sources that include it, no other" {
  for h in pages.h remote.h; do # remote.h: tvctl.o is in no list of the show's objects
    want=$(grep -l "#include \"$h\"" src/*.c src/scenes/*.c | LC_ALL=C sort)
    [ -n "$want" ]
    run compiled -W "src/$h"
    [ "$status" -eq 0 ]
    [ "$output" = "$want" ] || { echo "$h: $output"; return 1; }
  done
  run make -n -W src/pages.h build/preview
  [ "$status" -eq 0 ]
  [[ $output == *" tools/preview.c "* ]]
}

@test "a header gone: make goes on and compiles what included it" {
  cp -a . "$BATS_TEST_TMPDIR/gone"
  cd "$BATS_TEST_TMPDIR/gone"
  rm src/pages.h
  run compiled
  [ "$status" -eq 0 ]
  [[ $output == *src/pages.c* ]]
}

@test "src/core.h newer: its includers, also through another header, and no Doom object" {
  run compiled -W src/core.h
  [ "$status" -eq 0 ]
  [[ $output == *src/core.c* ]]
  [[ $output == *src/scenes.c* ]] # through scenes.h only
  [[ $output == *build/visuals.c* ]]
  [[ $output != *src/pages.c* ]]
  [[ $output != *third_party* ]]
}

@test "compiler or flags changed: what they build is compiled again, and a dry run writes nothing" {
  show=$(show_sources)
  doom=$(doom_sources)
  [ "$(wc -l <<< "$doom")" -gt 50 ]
  before=$(stamps)
  for change in "CFLAGS=-O1 -Wall" "INCLUDES=-Isrc -I." "DEM0FLAGS="; do
    run compiled "$change"
    [ "$status" -eq 0 ]
    [ "$output" = "$show" ] || { echo "$change: $output"; return 1; }
  done
  run compiled "DOOMFLAGS=-O1 -w"
  [ "$status" -eq 0 ]
  [ "$output" = "$doom" ] || { echo "DOOMFLAGS: $output"; return 1; }
  run compiled CC=gcc
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "$show" "$doom" | LC_ALL=C sort)" ] || { echo "CC: $output"; return 1; }
  [ "$(stamps)" = "$before" ]
}

@test "a new visual: the table is written anew, the other objects stay" {
  mkdir "$BATS_TEST_TMPDIR/vis"
  echo '// a visual' > "$BATS_TEST_TMPDIR/vis/ok.c"
  run compiled VISUALS="$BATS_TEST_TMPDIR/vis"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "$BATS_TEST_TMPDIR/vis/ok.c" build/visuals.c | LC_ALL=C sort)" ]
}

@test "objects from before the stamps, with no stamps and no .d files: everything is compiled" {
  all=$(compiled -B)
  cp -a . "$BATS_TEST_TMPDIR/old"
  cd "$BATS_TEST_TMPDIR/old"
  rm build/flags.show build/flags.doom
  find build -name '*.d' -delete
  run compiled
  [ "$status" -eq 0 ]
  [ "$output" = "$all" ]
}

@test "a compile cut short never leaves the old object looking current" {
  cp -a . "$BATS_TEST_TMPDIR/cut"
  cd "$BATS_TEST_TMPDIR/cut"
  mkdir "$BATS_TEST_TMPDIR/bin"
  # a compiler that dies after writing into its outputs: the dependency file stays as it was
  cat > "$BATS_TEST_TMPDIR/bin/dying-cc" << 'SH'
#!/bin/sh
while [ $# -gt 0 ]; do
  case $1 in -MF | -o) echo half > "$2" ;; esac
  shift
done
exit 1
SH
  # an mv that does the first rename only: the dependency file goes first, the object stays old
  cat > "$BATS_TEST_TMPDIR/bin/mv" << SH
#!/bin/sh
[ ! -e "$BATS_TEST_TMPDIR/moved" ] || exit 1
touch "$BATS_TEST_TMPDIR/moved"
exec $(command -v mv) "\$@"
SH
  chmod +x "$BATS_TEST_TMPDIR/bin/dying-cc" "$BATS_TEST_TMPDIR/bin/mv"
  before=$(stat -c %y build/src/core.o)
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run make -W src/core.c build/src/core.o
  [ "$status" -ne 0 ]
  [ -e "$BATS_TEST_TMPDIR/moved" ]
  [ "$(stat -c %y build/src/core.o)" = "$before" ]
  cp build/src/core.d "$BATS_TEST_TMPDIR/core.d"
  run make CC="$BATS_TEST_TMPDIR/bin/dying-cc" build/src/core.o
  [ "$status" -ne 0 ]
  cmp "$BATS_TEST_TMPDIR/core.d" build/src/core.d
  [ "$(stat -c %y build/src/core.o)" = "$before" ]
}
