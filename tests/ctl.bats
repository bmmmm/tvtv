#!/usr/bin/env bats
# The sequencer and its control socket, headless (no framebuffer needed). Run from the repo root:
#   bats tests/ctl.bats
setup_file() {
  cd "$BATS_TEST_DIRNAME/.." || exit 1
  make -s bc101 tvctl fonts/big.psf fonts/small.psf > /dev/null
  export SOCK="$BATS_FILE_TMPDIR/ctl"
  ./bc101 -x -s "$SOCK" -t 300 > /dev/null 2> "$BATS_FILE_TMPDIR/show.err" &
  echo $! > "$BATS_FILE_TMPDIR/pid"
  for _ in $(seq 25); do ./bc101 ctl -s "$SOCK" ping > /dev/null 2>&1 && break; sleep 0.2; done
}
teardown_file() { kill "$(cat "$BATS_FILE_TMPDIR/pid")" 2> /dev/null || true; }
setup() { cd "$BATS_TEST_DIRNAME/.." || exit 1; }
teardown() { if [[ -n ${ACT_PID:-} ]]; then kill "$ACT_PID" 2> /dev/null || true; fi; }
ctl() { ./bc101 ctl -s "$SOCK" "$@"; }

@test "status reports the running loop" {
  run ctl status
  [ "$status" -eq 0 ]
  [[ $output == ok* ]]
  [[ $output == *"mode=auto"* ]]
  [[ $output == *"ino="* ]]
}

@test "list has standby, the loop and the extras with channel numbers" {
  run ctl list
  [[ $output == *" 0 black "*"standby"* ]]
  [[ $output == *" 1 boot "*"loop"* ]]
  [[ $output == *"20 explain"*"extra"* ]]
}

@test "tune by number holds the channel after the fade" {
  run ctl tune 7
  [ "$status" -eq 0 ]
  [ "$output" = "ok 7 plasma hold" ]
  sleep 1
  run ctl status
  [[ $output == *"scene=plasma ch=7"* ]]
  [[ $output == *"mode=hold next=plasma"* ]]
}

@test "tune by name" {
  ctl tune fire > /dev/null
  sleep 1
  run ctl status
  [[ $output == *"scene=fire ch=13"* ]]
}

@test "play shows a scene once and returns to the loop" {
  ctl play testcard 2 > /dev/null
  sleep 1
  run ctl status
  [[ $output == *"scene=testcard"* ]]
  [[ $output == *"mode=once"* ]]
  sleep 2.5
  run ctl status
  [[ $output == *"mode=auto"* ]]
  [[ $output != *"scene=testcard"* ]]
}

@test "next leaves hold, auto is the loop" {
  ctl tune 0 > /dev/null
  sleep 1
  run ctl status
  [[ $output == *"scene=black ch=0"* ]]
  run ctl next
  [ "$status" -eq 0 ]
  sleep 1
  run ctl status
  [[ $output == *"mode=auto"* ]]
  [[ $output != *"scene=black"* ]]
}

@test "unknown channel, bad seconds and unknown command are errors" {
  run ctl tune 99
  [ "$status" -eq 1 ]
  [ "$output" = "err no such channel: 99" ]
  run ctl play 7 99999
  [ "$status" -eq 1 ]
  run ctl bogus
  [ "$status" -eq 1 ]
  [[ $output == "err unknown command: bogus" ]]
}

@test "log lists the channels played so far" {
  run ctl log
  [ "$status" -eq 0 ]
  [[ $output =~ " 7 plasma "\ *[0-9.]+" fps  avg "\ *[0-9.]+"  worst "\ *[0-9.]+" ms  "[0-9]+/[0-9]+" late" ]]
}

@test "ctl without a show says so" {
  run ./bc101 ctl -s "$BATS_FILE_TMPDIR/nothing" status
  [ "$status" -eq 2 ]
  [[ $output == *"not reachable"* ]]
}

@test "tvctl is the same client without the show" {
  run ./tvctl -s "$SOCK" status
  [ "$status" -eq 0 ]
  [[ $output == *"mode="* ]]
  run ./tvctl -s "$SOCK"
  [ "$status" -eq 2 ]
}

@test "the zapper draws a frame" {
  run env COLUMNS=80 LINES=24 ./tvctl remote -s "$SOCK" --frame --no-color --ascii --name alice --admin
  [ "$status" -eq 0 ]
  [[ $output == *"ZAPPER"*"alice (admin)"* ]]
  [[ $output == *"PROGRAMME"* ]]
  [[ $output == *"07 plasma"* ]]
  [[ $output == *"0-9 Programm"* ]]
}

# zapper <keys> [--no-fork]: the keys on the zapper, its dispatcher a stand-in that ends as $END says
zapper() {
  printf '#!/bin/sh\necho "ran $*"\neval "$END"\n' > "$BATS_TEST_TMPDIR/dispatch"
  chmod +x "$BATS_TEST_TMPDIR/dispatch"
  TVTV_DISPATCH=$BATS_TEST_TMPDIR/dispatch timeout 20 python3 tests/zapper.py ./tvctl "$BATS_TEST_TMPDIR/sock" "$@"
}

@test "zapper: deleting a visual and Doom run the dispatcher; its exit code is shown, for Doom only a refusal" {
  END="exit 0" run zapper xy
  [[ $output == *"ran rm blink"*"[rc 0]  weiter"* ]]
  rm "$BATS_TEST_TMPDIR/sock"
  END='kill -TERM $$' run zapper xy
  [[ $output == *"ran rm blink"*"[rc 1]  weiter"* ]]
  rm "$BATS_TEST_TMPDIR/sock"
  END="exit 3" run zapper d
  [[ $output == *"ran doom"*"[rc 3]  weiter"* ]]
  rm "$BATS_TEST_TMPDIR/sock"
  for END in "exit 0" 'kill -TERM $$'; do
    export END
    run zapper d
    [[ $output == *"ran doom"* && $output != *"[rc "* ]]
    rm "$BATS_TEST_TMPDIR/sock"
  done
}

@test "zapper: a dispatcher that cannot be started is an error, for deleting and for Doom" {
  END="exit 0" run zapper xy --no-fork
  [[ $output == *"Resource temporarily unavailable"*"[rc 1]  weiter"* && $output != *"ran "* ]]
  rm "$BATS_TEST_TMPDIR/sock"
  END="exit 0" run zapper d --no-fork
  [[ $output == *"Resource temporarily unavailable"*"[rc 1]  weiter"* && $output != *"ran "* ]]
}

@test "reexec keeps the mode and the channel" {
  ctl tune 9 > /dev/null
  sleep 4
  local before after
  before=$(ctl status | grep -o 'up=[0-9]*' | cut -d= -f2)
  run ctl reexec
  [ "$status" -eq 0 ]
  sleep 1.5
  run ctl status
  [ "$status" -eq 0 ]
  [[ $output == *"scene=hippie ch=9"* ]]
  [[ $output == *"mode=hold"* ]]
  # the uptime starts over with the new process image; a fixed value was too tight for the Pi 1
  after=$(grep -o 'up=[0-9]*' <<< "$output" | cut -d= -f2)
  [ "$after" -lt "$before" ]
}

fps() { ctl status | grep -o 'fps=[0-9.]*' | cut -d= -f2; }

@test "yield hands the screen over until the process is gone" {
  ctl tune 7 > /dev/null
  sleep 1.5
  sleep 30 &
  local p=$!
  run ctl yield "$p"
  [ "$status" -eq 0 ]
  run ctl status
  [[ $output == *"yield=$p"* ]]
  # no frames while yielded: the scene's fps (frames / time on air) falls instead of holding
  local f1 f2
  f1=$(fps)
  sleep 1
  f2=$(fps)
  awk -v a="$f1" -v b="$f2" 'BEGIN { exit !(b < 0.75 * a) }'
  run env COLUMNS=80 LINES=24 ./tvctl remote -s "$SOCK" --frame --no-color --ascii
  [[ $output == *" DOOM "*"Fernseher"* ]]
  run ctl yield $$
  [ "$status" -eq 1 ]
  [[ $output == *"taken"* ]]
  kill "$p"
  wait "$p" 2> /dev/null || true
  sleep 0.5
  run ctl status
  [[ $output == *"yield=0"* ]]
  ctl auto > /dev/null
}

@test "a channel change takes the screen back" {
  sleep 30 &
  local p=$!
  ctl yield "$p" > /dev/null
  run ctl tune 7
  [ "$status" -eq 0 ]
  sleep 0.5
  # sleep 30 cannot end on its own by now: gone, or a zombie until this shell reaps it, means
  # the show killed it
  [[ ! -e /proc/$p ]] || [[ $(awk '{ print $3 }' "/proc/$p/stat") == Z ]]
  wait "$p" 2> /dev/null || true
  sleep 0.5
  run ctl status
  [[ $output == *"yield=0"* ]]
  ctl auto > /dev/null
}

@test "yield refuses what is not a running process" {
  run ctl yield 1
  [ "$status" -eq 1 ]
  run ctl yield abc
  [ "$status" -eq 1 ]
  run ctl yield 999999999
  [ "$status" -eq 1 ]
  run ctl yield "$(cat "$BATS_FILE_TMPDIR/pid")" # the show itself
  [ "$status" -eq 1 ]
  if [ "$(id -u)" -ne 0 ]; then # pid 2 is the kernel's kthreadd: alive, but not ours to end
    run ctl yield 2
    [ "$status" -eq 1 ]
  fi
  run ctl status
  [[ $output == *"yield=0"* ]]
}

@test "socket activation: the first request starts the show, reexec keeps the socket" {
  command -v systemd-socket-activate > /dev/null || skip "no systemd-socket-activate"
  # as under systemd: RUNTIME_DIRECTORY set and the socket at its default place in it, so a show
  # that took the path for its own would unlink systemd's socket at exit
  local s=$BATS_TEST_TMPDIR/ctl
  systemd-socket-activate -E RUNTIME_DIRECTORY="$BATS_TEST_TMPDIR" -l "$s" ./bc101 -x -t 30 > /dev/null 2>&1 &
  local pid=$!
  ACT_PID=$pid
  # The file is there from bind() on, but connections are refused until listen(): wait for that flag
  # (__SO_ACCEPTCON), as asking the socket would start the show. A wait that never saw the flag
  # fails here: it would have left the request below to the race it is there to end.
  local listening=" 00010000 .* $s\$"
  for _ in $(seq 25); do grep -q "$listening" /proc/net/unix && break; sleep 0.2; done
  grep -q "$listening" /proc/net/unix
  # Nothing runs yet: this request starts the show, and it is this one that gets the answer, however
  # long the start takes (ctl gives up after 3 s).
  run python3 - "$s" << 'PY'
import socket, sys
client = socket.socket(socket.AF_UNIX)
client.settimeout(30)
client.connect(sys.argv[1])
client.sendall(b"status\n")
print(client.makefile().read())
PY
  [ "$status" -eq 0 ]
  [[ $output == ok*"mode=auto"* ]]
  ./bc101 ctl -s "$s" tune 9 > /dev/null
  sleep 1
  run ./bc101 ctl -s "$s" reexec
  [ "$status" -eq 0 ]
  sleep 0.5 # the old show is gone by then; the new one may take longer to start
  for _ in $(seq 25); do ./bc101 ctl -s "$s" ping > /dev/null 2>&1 && break; sleep 0.2; done
  sleep 1
  run ./bc101 ctl -s "$s" status
  [[ $output == *"scene=hippie ch=9"* ]]
  local fps=${output##* fps=}
  [ "${fps%%.*}" -ge 5 ] # the inherited socket does not block the frame loop (blocking: 0)
  kill "$pid"
  wait "$pid" 2> /dev/null || true
  [ -S "$s" ] # systemd's socket: the show leaves it in place
}

# A show of its own, with a visual that sleeps in three frames of four: 60 ms in its first play,
# which so holds the worst frame, and 21 ms in the second, just over a frame. Which frames must be
# late follows from their number, how long they take at least from the sleep. What still depends on
# the box: each play has to reach four frames and one of its other frames has to be on time, the
# black scene has to idle for more than a tenth of its time, and, as in every test of this file,
# a request's line has to arrive within the 200 ms of ctl_accept.
@test "log and anim.log count the late frames and average the frame times" {
  local d=$BATS_TEST_TMPDIR/show
  mkdir -p "$d/vis"
  cp -a Makefile src tools build fonts "$d/"
  cat > "$d/vis/slow.c" <<'C'
#include "scenes.h"
#include <time.h>

static int n, plays;
static void init(void) { n = 0, plays++; }
static void frame(float t, float dt) {
    (void)t, (void)dt;
    struct timespec ts = {0, plays == 1 ? 60000000 : 21000000};
    if (++n % 4) nanosleep(&ts, NULL);
}
const Scene scene_slow = {"slow", 2.0f, init, frame, 0};
C
  make -s -C "$d" VISUALS=vis bc101
  local s=$d/ctl
  RUNTIME_DIRECTORY=$d "$d/bc101" -x -s "$s" -t 120 black > /dev/null 2>&1 &
  ACT_PID=$!
  # an answer, not the file: that is there before the show listens
  for _ in $(seq 50); do "$d/bc101" ctl -s "$s" ping > /dev/null 2>&1 && break; sleep 0.2; done
  local play
  for play in 1 2; do # two plays: the channel's figures are sums over both
    "$d/bc101" ctl -s "$s" play slow 2 > /dev/null
    for _ in $(seq 150); do
      [ "$(grep -c '^slow ' "$d/anim.log")" -ge "$play" ] && break
      sleep 0.2
    done
  done
  run "$d/bc101" ctl -s "$s" log
  [ "$status" -eq 0 ]
  local total idle
  total=$(grep '^30 slow ' <<< "$output")
  idle=$(grep '^ 0 black ' <<< "$output")
  # anim.log: name fps "fps" "avg" avg "worst" worst "ms" late/frames "late"; `log` has the
  # channel in front. A frame's time is at least its sleep, their sum at most the scene's time.
  { grep '^slow ' "$d/anim.log"; echo "${total#30 }"; } | awk '
    function bad(why) { print why ": " $0; failed = 1 }
    NF != 10 || $4 != "avg" || $10 != "late" { bad("format"); next }
    {
      split($9, a, "/"); late = a[1]; frames = a[2]; avg = $5; worst = $7
      slept = frames - int(frames / 4)
      if (worst < 21) bad("worst below a sleep")
      if (avg > worst) bad("average above the worst")
      # both are rounded to 0.1
      if (avg * $2 > 1001 + 0.05 * (avg + $2)) bad("average times fps above a second")
    }
    NR <= 2 {
      if (late < slept) bad("a sleeping frame not counted as late")
      if (late >= frames) bad("every frame late")
      if (avg < 21 * slept / frames - 0.1) bad("average below what the sleeps add up to")
      F += frames; L += late; S += avg * frames; if (worst > W) W = worst
    }
    NR == 3 {
      if (frames != F || late != L) bad("frames or late not the sum of the two plays, " L "/" F)
      d = avg * frames - S
      if (d < -0.11 * F || d > 0.11 * F) bad("average not over both plays")
      if (worst != W) bad("worst not the larger of the two plays")
    }
    END { if (NR != 3) { print "lines: " NR; failed = 1 }; exit failed }'
  # black idles most of each frame: an average that counted the wait would come to 1000 / fps
  { grep '^black ' "$d/anim.log"; echo "${idle# 0 }"; } | awk '
    NF != 10 || $4 != "avg" { print "format: " $0; failed = 1; next }
    $5 * $2 >= 900 { print "the wait counted in the average: " $0; failed = 1 }
    END { if (NR < 2) { print "lines: " NR; failed = 1 }; exit failed }'
}
