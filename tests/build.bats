#!/usr/bin/env bats
# The Makefile's rebuilds: what a dry run would compile after one thing changed, on a copy of the
# built tree. No Doom is compiled: its objects are stand-ins, newer than their sources (they have
# no dependency files). Run from the repo root: bats tests/build.bats
setup_file() {
  cd "$BATS_TEST_DIRNAME/.." || exit 1
  make -s bc101 tvctl build/preview > /dev/null
  cp -a . "$BATS_FILE_TMPDIR/tree"
  cd "$BATS_FILE_TMPDIR/tree" || exit 1
  rm -rf build/third_party
  make -s build/flags.doom
  mkdir -p build/third_party/fbdoom
  for c in third_party/fbdoom/*.c; do echo stand-in > "build/${c%.c}.o"; done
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
  mkdir "$BATS_TEST_TMPDIR/mv" "$BATS_TEST_TMPDIR/cc"
  # an mv that does the first rename only: the dependency file goes first, the object stays old
  cat > "$BATS_TEST_TMPDIR/mv/mv" << SH
#!/bin/sh
[ ! -e "$BATS_TEST_TMPDIR/moved" ] || exit 1
touch "$BATS_TEST_TMPDIR/moved"
exec $(command -v mv) "\$@"
SH
  # a compiler that dies after writing into its outputs: the dependency file stays as it was. On
  # the PATH, not as CC=, which would change the stamp and rebuild everything afterwards
  cat > "$BATS_TEST_TMPDIR/cc/cc" << 'SH'
#!/bin/sh
while [ $# -gt 0 ]; do
  case $1 in -MF | -o) echo half > "$2" ;; esac
  shift
done
exit 1
SH
  chmod +x "$BATS_TEST_TMPDIR/mv/mv" "$BATS_TEST_TMPDIR/cc/cc"
  for cut in mv cc; do
    before=$(stat -c %y build/src/core.o)
    sleep 0.1 # file times are coarse: equal to the object's counts as current
    echo "// changed, then cut short by $cut" >> src/core.c
    cp build/src/core.d "$BATS_TEST_TMPDIR/core.d"
    PATH="$BATS_TEST_TMPDIR/$cut:$PATH" run make build/src/core.o
    [ "$status" -ne 0 ]
    [ "$(stat -c %y build/src/core.o)" = "$before" ]
    [ "$cut" = mv ] || cmp "$BATS_TEST_TMPDIR/core.d" build/src/core.d
    run make build/src/core.o
    [ "$status" -eq 0 ]
    [[ $output == *" -c -o build/src/core.o.tmp src/core.c "* ]]
  done
  [ -e "$BATS_TEST_TMPDIR/moved" ]
}

# during_compile <header>: a cc on the PATH that lets $COMPILER write the object, then has the
# header synced over, and only then is done with the object
during_compile() {
  mkdir "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/cc" << SH
#!/bin/sh
$COMPILER "\$@" || exit 1
while [ \$# -gt 0 ]; do [ "\$1" != -o ] || out=\$2; shift; done
sleep 0.1
echo '// synced meanwhile' >> $1
sleep 0.1
touch "\$out"
SH
  chmod +x "$BATS_TEST_TMPDIR/bin/cc"
}

@test "a header that changes while its includer compiles: the next make compiles it again, once" {
  cp -a . "$BATS_TEST_TMPDIR/mid"
  cd "$BATS_TEST_TMPDIR/mid"
  COMPILER=$(command -v cc) during_compile src/pages.h
  rm build/src/pages.o
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run make build/src/pages.o
  [ "$status" -eq 0 ]
  [ -z "$(find build -name '*.start')" ]
  run make build/src/pages.o
  [ "$status" -eq 0 ]
  [[ $output == *" -c -o build/src/pages.o.tmp src/pages.c "* ]]
  run make -n build/src/pages.o
  [ "$status" -eq 0 ]
  [[ $output != *" -c "* ]]
}

@test "the same for a Doom object" {
  cp -a . "$BATS_TEST_TMPDIR/mid"
  cd "$BATS_TEST_TMPDIR/mid"
  # no Doom is compiled: the stand-in's own compiler writes it
  cat > "$BATS_TEST_TMPDIR/stand-in-cc" << 'SH'
#!/bin/sh
while [ $# -gt 0 ]; do [ "$1" != -o ] || echo stand-in > "$2"; shift; done
SH
  chmod +x "$BATS_TEST_TMPDIR/stand-in-cc"
  COMPILER="$BATS_TEST_TMPDIR/stand-in-cc" during_compile third_party/fbdoom/doomdef.h
  rm build/third_party/fbdoom/dummy.o
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run make build/third_party/fbdoom/dummy.o
  [ "$status" -eq 0 ]
  [ -z "$(find build -name '*.start')" ]
  run make -n build/third_party/fbdoom/dummy.o
  [ "$status" -eq 0 ]
  [[ $output == *" -c -o build/third_party/fbdoom/dummy.o.tmp "* ]]
}

@test "an empty object, or a show object without its .d or with an empty one, is compiled again" {
  cp -a . "$BATS_TEST_TMPDIR/empty"
  cd "$BATS_TEST_TMPDIR/empty"
  cp -p build/src/core.d "$BATS_TEST_TMPDIR/keep"
  rm build/src/core.d
  [ "$(compiled)" = src/core.c ] # no .d
  : > build/src/core.d
  [ "$(compiled)" = src/core.c ] # an empty .d
  cp -p "$BATS_TEST_TMPDIR/keep" build/src/core.d
  : > build/src/remote.o
  [ "$(compiled)" = src/remote.c ] # an empty object, newer than its sources
  echo stand-in > build/src/remote.o
  : > build/third_party/fbdoom/dummy.o
  [ "$(compiled)" = third_party/fbdoom/dummy.c ] # an empty Doom object
}

@test "an empty binary is linked again" {
  cp -a . "$BATS_TEST_TMPDIR/bin"
  cd "$BATS_TEST_TMPDIR/bin"
  echo stand-in > fbdoom
  for bin in bc101 tvctl fbdoom build/preview; do
    run make -n "$bin"
    [[ $output != *" -o "* ]] || { echo "$bin is not current to begin with"; return 1; }
    : > "$bin" # newer than its objects, as after a power cut once the clock is right
    run make -n "$bin"
    [ "$status" -eq 0 ]
    [[ $output == *" -o $bin.tmp "* ]] || { echo "$bin: $output"; return 1; }
    [[ $output != *FORCE* ]] || { echo "$bin: $output"; return 1; } # not a file to link
    echo stand-in > "$bin"
  done
}

# files: every file of the tree with its time
files() { find . -type f -printf '%p %T@\n' | LC_ALL=C sort; }

@test "what is dated after the clock is built again, once: objects, stamps, binaries" {
  cp -a . "$BATS_TEST_TMPDIR/later"
  cd "$BATS_TEST_TMPDIR/later"
  make -s bc101 tvctl build/preview > /dev/null
  echo stand-in > fbdoom
  [ -z "$(compiled)" ]
  for o in src/core build/visuals src/tvctl tools/preview third_party/fbdoom/dummy; do
    obj=build/${o#build/}.o
    run make -n "$obj"
    [[ $output != *" -c "* ]] || { echo "$obj is not current to begin with"; return 1; }
    touch -d '+1 hour' "$obj"
    before=$(files)
    run make -n "$obj"
    [ "$status" -eq 0 ]
    [[ $output == *" -c -o $obj.tmp "* ]] || { echo "$obj: $output"; return 1; }
    [ "$(files)" = "$before" ] # and the dry run wrote nothing
    touch "$obj"
  done
  for stamp in build/flags.show build/flags.doom; do
    touch -d '+1 hour' "$stamp"
    make -s "$stamp"
    touch "$BATS_TEST_TMPDIR/now"
    [ ! "$stamp" -nt "$BATS_TEST_TMPDIR/now" ] || { echo "$stamp is still dated later"; return 1; }
  done
  make -s bc101 tvctl build/preview > /dev/null
  touch build/third_party/fbdoom/*.o # newer than the stamp written anew above
  echo stand-in > fbdoom
  for bin in bc101 tvctl fbdoom build/preview; do
    run make -n "$bin"
    [[ $output != *" -o "* ]] || { echo "$bin is not current to begin with"; return 1; }
    touch -d '+1 hour' "$bin"
    run make -n "$bin"
    [ "$status" -eq 0 ]
    [[ $output == *" -o $bin.tmp "* ]] || { echo "$bin: $output"; return 1; }
    [[ $output != *FORCE* ]] || { echo "$bin: $output"; return 1; } # not a file to link
    touch "$bin"
  done
  # for real: the link must not see what was added to the prerequisites
  touch -d '+1 hour' bc101 tvctl build/preview build/src/core.o
  run make bc101 tvctl build/preview
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run make bc101 tvctl build/preview
  [ "$status" -eq 0 ]
  [[ $output != *" -o "* ]] # an object or binary made a moment ago is not dated later
  # no time to compare with: say so instead of taking everything as current
  TMPDIR=/nonexistent run make -n bc101
  [ "$status" -ne 0 ]
  [[ $output == *"no temporary file to take the time from"* ]]
}
