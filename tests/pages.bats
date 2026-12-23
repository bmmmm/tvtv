#!/usr/bin/env bats
# Channel 27, teletext: the snapshot reader (src/pages.c) against files that tests/mkpages.py
# writes from the guest's documents, one broken rule at a time, on the bench of
# tests/pages-check.c with ASan and UBSan, and fuzzed; then the pictures through build/preview,
# pixel by pixel, and the channel in a headless show. Run from the repo root: bats tests/pages.bats
# (needs python3 and the sanitizers: without them it fails, it does not go on).
setup_file() {
  cd "$BATS_TEST_DIRNAME/.." || exit 1
  make -s bc101 tvctl build/preview fonts/big.psf fonts/small.psf > /dev/null
  local cc=${CC:-cc} san=("-fsanitize=address,undefined,float-cast-overflow" -fno-sanitize-recover=all)
  local flags=(-std=gnu11 -O1 -g -Wall -Wextra -Werror -Isrc)
  "$cc" "${flags[@]}" "${san[@]}" tests/pages-check.c src/pages.c src/scenes/teletext.c src/teletext-font.c \
    src/core.c -lm -o "$BATS_FILE_TMPDIR/pages-check"
  python3 tests/mkpages.py "$BATS_FILE_TMPDIR/full.bin" --kind full
}
setup() {
  cd "$BATS_TEST_DIRNAME/.." || exit 1
  T=$BATS_FILE_TMPDIR
  CHECK=$T/pages-check
  export TZ=UTC
}

# render <file> <page> <t> [now]: the BMP of the 360x288 canvas in $BMP
render() {
  local d=$T/r/${BATS_TEST_NUMBER}-$RANDOM$RANDOM
  mkdir -p "$d"
  BC101_PAGES=$1 BC101_PAGE=$2 BC101_NOW=${4:-1800000000} build/preview -1x teletext frames "$d" "$3" > /dev/null
  BMP=$(echo "$d"/*.bmp)
}

# cell <bmp> <col> <row> <r g b>: the 12 lines of a 9x12 cell, 9 bits each, 1 where it has that colour
cell() {
  python3 - "$@" << 'PY'
import struct, sys
d = open(sys.argv[1], "rb").read()
off, = struct.unpack_from("<I", d, 10)
w, h = struct.unpack_from("<ii", d, 18)
col, row = int(sys.argv[2]), int(sys.argv[3])
want = tuple(int(v) for v in sys.argv[4].split())
lines = []
for y in range(row * 12, row * 12 + 12):
    o = off + (h - 1 - y) * ((w * 3 + 3) & ~3) + 3 * col * 9
    px = [tuple(d[o + 3 * x:o + 3 * x + 3][::-1]) for x in range(9)]
    lines.append("%03x" % sum(0x100 >> x for x in range(9) if px[x] == want))
print(" ".join(lines))
PY
}

# glyph <byte> [upper|lower]: the same from the font's source, whole or as a half of double height
glyph() {
  python3 - "$@" << 'PY'
import re, sys
src = open("src/teletext-font.c", encoding="utf-8").read()
rows = re.findall(r"\{((?:0x[0-9A-F]{3}, ){11}0x[0-9A-F]{3})\}", src)
assert len(rows) == 96
g = [int(v, 16) for v in rows[int(sys.argv[1], 0) - 0x20].split(", ")]
half = sys.argv[2] if len(sys.argv) > 2 else ""
if half:
    g = [g[(y + (12 if half == "lower" else 0)) // 2] for y in range(12)]
print(" ".join("%03x" % v for v in g))
PY
}

# blocks <tl> <tr> <ml> <mr> <bl> <br>: a mosaic from its six blocks, 1 or 0 (5 and 4 wide, 4 high)
blocks() {
  local out=() l r i
  while (($#)); do
    l=$((0x1F0 * $1)) r=$((0x00F * $2))
    for i in 1 2 3 4; do out+=("$(printf '%03x' $((l | r)))"); done
    shift 2
  done
  echo "${out[*]}"
}

WHITE="248 252 248" BLACK="0 0 0" RED="248 0 0" GREEN="0 252 0" YELLOW="248 252 0" BLUE="0 0 248" MAGENTA="248 0 248"
FULL="1ff 1ff 1ff 1ff 1ff 1ff 1ff 1ff 1ff 1ff 1ff 1ff"
NONE="000 000 000 000 000 000 000 000 000 000 000 000"

# is <col> <row> <colour> <lines>: that cell of $BMP has exactly these pixels in the colour
is() {
  local got
  got=$(cell "$BMP" "$1" "$2" "$3")
  [ "$got" = "$4" ] || { echo "cell $1,$2 in $3: $got (want $4)"; return 1; }
}

# testpage <file> <json rows>: one page 100 with these rows
testpage() {
  python3 tests/mkpages.py "$1" - <<< '{"pages": [{"number": 100, "rows": '"$2"'}]}'
}

# ---------- the reader ----------

@test "every kind of snapshot is read" {
  run "$CHECK" "$T/full.bin"
  [ "$output" = "ok written=1800000000 state=1 count=17 composed=11 code=000000" ]
  for k in pause ads-off max; do python3 tests/mkpages.py "$T/$k.bin" --kind "$k"; done
  run "$CHECK" "$T/pause.bin" "$T/ads-off.bin" "$T/max.bin"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "ok written=1800000000 state=2 count=0 composed=0 code=-" ]
  [ "${lines[1]}" = "ok written=1800000000 state=3 count=4 composed=0 code=-" ]
  [ "${lines[2]}" = "ok written=1800000000 state=1 count=192 composed=64 code=000000" ]
  # no code is a code too: six zero bytes in state pages
  python3 tests/mkpages.py "$T/nocode.bin" - <<< '{"code": "\u0000\u0000\u0000\u0000\u0000\u0000", "pages": [{"number": 100}]}'
  run "$CHECK" "$T/nocode.bin"
  [ "$output" = "ok written=1800000000 state=1 count=1 composed=0 code=-" ]
  # the ends of the ranges are in them
  python3 tests/mkpages.py "$T/ends.bin" - <<< '{"written_at": 253402300799, "code": "09AHJZ", "pages": [
    {"number": 100, "sub": 1, "dwell": 5}, {"number": 899, "sub": 99, "dwell": 120}]}'
  run "$CHECK" "$T/ends.bin"
  [ "$output" = "ok written=253402300799 state=1 count=2 composed=0 code=09AHJZ" ]
}

@test "every rule of the snapshot turns the file down, each with its reason" {
  local table=$T/rules seen=$T/seen
  cat > "$table" << 'EOF'
truncated snapshot has the wrong size
one-byte-more snapshot has the wrong size
checksum checksum is wrong
magic magic is wrong
version version is unknown
size-field snapshot has the wrong size
written-zero written_at is out of range
written-negative written_at is out of range
written-huge written_at is out of range
state-0 state is unknown
state-4 state is unknown
reserved-25 reserved byte is not zero
reserved-63 reserved byte is not zero
code-letter code is malformed or does not fit the state
code-letter-i code is malformed or does not fit the state
code-letter-l code is malformed or does not fit the state
code-letter-o code is malformed or does not fit the state
code-lower code is malformed or does not fit the state
code-short code is malformed or does not fit the state
code-first-nul code is malformed or does not fit the state
code-ads-off code is malformed or does not fit the state
code-pause code is malformed or does not fit the state
count-193 too many pages
pause-with-page pages do not fit the state
ads-off-with-ads pages do not fit the state
page-99 page number is out of range
page-900 page number is out of range
page-order pages are not in ascending order
page-twice pages are not in ascending order
subpage-0 subpage is out of range
subpage-100 subpage is out of range
dwell-4 dwell time is out of range
dwell-121 dwell time is out of range
page-reserved reserved byte is not zero
page-reserved-7 reserved byte is not zero
byte-00 byte is not allowed on a page
byte-esc byte is not allowed on a page
byte-80 byte is not allowed on a page
header-row row 0 is not blank
double-height-last-row double height in the last row
unused-entry unused page entry is not zero
unused-last-byte unused page entry is not zero
composed-65 too many pages
fixed-129 too many pages
EOF
  while read -r rule want; do
    python3 tests/mkpages.py "$T/bad.bin" --break "$rule"
    run "$CHECK" "$T/bad.bin"
    [[ $status -eq 1 && $output == "bad: $want" ]] || { echo "$rule: $output (want: bad: $want)"; return 1; }
    echo "$rule" >> "$seen"
  done < "$table"
  # and no rule of mkpages' is left out here
  run diff <(LC_ALL=C sort "$seen") <(python3 tests/mkpages.py breaks | LC_ALL=C sort)
  [ "$status" -eq 0 ]
}

@test "a cell takes exactly the bytes of the format, every one of the 256 tried" {
  local b want=""
  for ((b = 1; b < 128; b++)); do
    ((b <= 9 || b == 12 || b == 13 || (b >= 17 && b <= 23) || b >= 28)) && want+="$(printf '%02X' "$b") "
  done
  run "$CHECK" bytes "$T/full.bin"
  [ "$output" = "${want% }" ] || [ "$output" = "$want" ]
}

@test "the clock: shown from 300 s before written_at to 900 s after, not a second more" {
  run "$CHECK" clock "$T/full.bin" 1799999699 1799999700 1800000000 1800000900 1800000901
  [ "${lines[*]}" = "none pages pages pages none" ]
  # also a file that gets old while it is on the screen
  run "$CHECK" age "$T/full.bin" 1800000000 1800000900 1800000901 1800000000
  [ "${lines[*]}" = "pages pages none pages" ]
}

@test "the last valid snapshot stays after a bad one; a file that is gone takes it with it" {
  python3 tests/mkpages.py "$T/s5.bin" - <<< '{"written_at": 5, "pages": [{"number": 100}]}'
  python3 tests/mkpages.py "$T/s7.bin" - <<< '{"written_at": 7, "pages": [{"number": 100}]}'
  python3 tests/mkpages.py "$T/crc.bin" --break checksum
  python3 tests/mkpages.py "$T/last.bin" --break page-twice
  watch() { "$CHECK" watch "$@" 2> "$T/watch.err"; }
  run watch "$T/watched.bin" "$T/s5.bin" "$T/crc.bin" "$T/last.bin" "$T/s7.bin" - "$T/crc.bin"
  [ "${lines[0]}" = "5 ok" ]
  [ "${lines[1]}" = "5 checksum is wrong" ]
  [ "${lines[2]}" = "5 pages are not in ascending order" ]
  [ "${lines[3]}" = "7 ok" ]
  [[ ${lines[4]} == "none No such file"* ]]
  [ "${lines[5]}" = "none checksum is wrong" ]
  run cat "$T/watch.err"
  [ "${#lines[@]}" -eq 4 ]
  [ "${lines[0]}" = "pages: $T/watched.bin turned down: checksum is wrong; the last valid one stays" ]
  [[ ${lines[2]} == *"No such file or directory; the channel goes blank" ]]
}

@test "the reader takes only a regular file: a FIFO, a directory, a device, a symlink are turned down at once" {
  mkfifo "$T/fifo"
  mkdir -p "$T/dir"
  ln -sfn "$T/full.bin" "$T/link"
  local want="none not a regular file"
  for p in "$T/fifo" "$T/dir" /dev/zero "$T/link"; do
    [[ $p != */link ]] || want="none Too many levels of symbolic links"
    run timeout 5 "$CHECK" poll "$p"
    echo "$p: $output"
    [ "$status" -eq 0 ]
    [ "${lines[${#lines[@]} - 1]}" = "$want" ]
  done
  # a path that cannot be looked at is said, a missing file is not: the guest may just not run
  run "$CHECK" poll "$T/full.bin/x"
  [[ $output == "pages: $T/full.bin/x: Not a directory; the channel goes blank"* ]]
  run "$CHECK" poll "$T/nothing"
  [ "$output" = "none No such file or directory" ]
  run timeout 5 "$CHECK" poll "$T/full.bin"
  [ "$output" = "1800000000 ok" ]
}

@test "the check is spread over frames: a new file is taken after several calls, not one" {
  run "$CHECK" slices "$T/full.bin"
  [ "$status" -eq 0 ]
  ((output >= 10 && output < 30))
}

@test "the reader survives mutated files, with the CRC made right and without" {
  run "$CHECK" fuzz "$T/full.bin" 3000 101
  echo "$output"
  [ "$status" -eq 0 ]
  # some have to pass, or the check of what is readable never ran
  [[ $output =~ ^fuzz\ 3000\ rounds,\ [1-9][0-9]*\ passed$ ]]
}

@test "only preview and the simulator can set the channel's clock" {
  run grep -rlE "pages_set_clock *\(" src tools web
  [ "$(printf '%s\n' "${lines[@]}" | LC_ALL=C sort | tr '\n' ' ')" = "src/pages.c src/pages.h tools/preview.c web/shim.c " ]
  # src/pages.c defines it and nothing under src calls it
  run grep -cE "pages_set_clock *\(" src/pages.c
  [ "$output" = 1 ]
  run grep -rn "BC101_NOW\|BC101_PAGE\b" src
  [ "$status" -eq 1 ]
}

# ---------- the picture ----------

# The two cards are drawn with the console fonts: their hashes hold for the image of tests/Dockerfile.
@test "picture: a page matches its checked-in hash, without a snapshot it is KEIN EMPFANG instead" {
  python3 tests/mkpages.py "$T/hash.bin" - << 'EOF'
{"pages": [{"number": 100, "rows": {
  "1": [13, 3, "PRUEFBILD", 12, 7, " normal"],
  "4": [1, "rot ", 2, "grün ", 3, "gelb ", 4, "blau"],
  "6": [1, 29, 7, "auf Rot ", 28, "auf Schwarz"],
  "9": [18, 30, "5j", 17, 19, 20, "7k", 31, 21, 22, 23, "s"],
  "10": [19, "ABC§ÄÖÜ°äöüß■"],
  "22": [13, 2, "unten doppelt"]}}]}
EOF
  render "$T/hash.bin" 100 2.0
  local shown=$BMP
  run sha256sum "$shown"
  [ "${output%% *}" = "bd6b9d159e763e3ca35d7d4114aaedfd27c2b4882db0df3cdac03ace3a59518b" ] || { echo "page: ${output%% *}"; return 1; }
  render "$T/nothing" 100 2.0
  run cmp -s "$shown" "$BMP"
  [ "$status" -eq 1 ]
  local card=$BMP
  run sha256sum "$card"
  [ "${output%% *}" = "37ff27948c553bac3469b8edb4932ffe5e9cb4b2d92f47018c567c2cc0d2a2f3" ] || { echo "card: ${output%% *}"; return 1; }
  # the same card for a file that is too old, another one for SENDEPAUSE
  render "$T/hash.bin" 100 2.0 1800000901
  cmp "$card" "$BMP"
  python3 tests/mkpages.py "$T/pause.bin" --kind pause
  render "$T/pause.bin" 100 2.0
  run cmp -s "$card" "$BMP"
  [ "$status" -eq 1 ]
  run sha256sum "$BMP"
  [ "${output%% *}" = "e53272eec87865e5555da49a51172db65fb7785ba33b1ede4eb6a3f0d6ec3824" ] || { echo "pause: ${output%% *}"; return 1; }
}

@test "picture: double height covers its row and the one below, which is not read" {
  testpage "$T/dh.bin" '{"2": ["a", 13, "B", 12, "c"], "3": ["XXXXXXXXXXXX"], "5": [2, 29, 4, 13, "d", 12, 28, "e"],
    "6": ["YYYYYYYY"]}'
  render "$T/dh.bin" 100 2.0
  is 0 2 "$WHITE" "$(glyph 0x61)"
  is 2 2 "$WHITE" "$(glyph 0x42 upper)"
  is 2 3 "$WHITE" "$(glyph 0x42 lower)"
  is 4 2 "$WHITE" "$(glyph 0x63)"
  # under all other cells: a blank, whatever row 3 says
  is 0 3 "$WHITE" "$NONE"
  is 4 3 "$WHITE" "$NONE"
  is 9 3 "$WHITE" "$NONE"
  # in the colour of the background of the cell above
  is 1 6 "$GREEN" "$FULL"
  is 5 6 "$GREEN" "$FULL"
  is 7 6 "$BLACK" "$FULL"
  is 4 5 "$BLUE" "$(glyph 0x64 upper)"
  is 4 6 "$BLUE" "$(glyph 0x64 lower)"
}

@test "picture: mosaics, block by block, 0x40 to 0x5F stay characters" {
  testpage "$T/mo.bin" '{"2": [23, "!\"$(0`", 127, 32, "A", "5j"], "4": [23, 13, "`!"]}'
  render "$T/mo.bin" 100 2.0
  is 1 2 "$WHITE" "$(blocks 1 0 0 0 0 0)" # 0x21 top left
  is 2 2 "$WHITE" "$(blocks 0 1 0 0 0 0)" # 0x22 top right
  is 3 2 "$WHITE" "$(blocks 0 0 1 0 0 0)" # 0x24 middle left
  is 4 2 "$WHITE" "$(blocks 0 0 0 1 0 0)" # 0x28 middle right
  is 5 2 "$WHITE" "$(blocks 0 0 0 0 1 0)" # 0x30 bottom left
  is 6 2 "$WHITE" "$(blocks 0 0 0 0 0 1)" # 0x60 bottom right
  is 7 2 "$WHITE" "$FULL"
  is 8 2 "$WHITE" "$NONE"
  is 9 2 "$WHITE" "$(glyph 0x41)"
  is 10 2 "$WHITE" "$(blocks 1 0 1 0 1 0)" # 0x35
  is 11 2 "$WHITE" "$(blocks 0 1 0 1 0 1)" # 0x6A
  # in double height the blocks are 8 high
  is 2 4 "$WHITE" "000 000 000 000 000 000 000 000 000 000 000 000"
  is 2 5 "$WHITE" "000 000 000 000 00f 00f 00f 00f 00f 00f 00f 00f" # 0x60
  is 3 4 "$WHITE" "1f0 1f0 1f0 1f0 1f0 1f0 1f0 1f0 000 000 000 000"
}

@test "picture: hold shows the last mosaic on control codes; mode and size forget it" {
  testpage "$T/ho.bin" '{"2": [17, "5", 30, 18, 19, 31, 20, 21], "4": [23, "5", 7, 23, 30, "a"],
    "6": [23, "5", 13, 30], "8": [23, "5", 30, 12, 8]}'
  render "$T/ho.bin" 100 2.0
  local five
  five=$(blocks 1 0 1 0 1 0)
  is 1 2 "$RED" "$five"
  is 2 2 "$RED" "$five"    # hold, at its own cell
  is 3 2 "$RED" "$five"    # mosaic green: still red on its own cell
  is 4 2 "$GREEN" "$five"  # in the colour of the cell
  is 5 2 "$YELLOW" "$five" # release acts after
  is 6 2 "$YELLOW" "$NONE"
  is 7 2 "$BLUE" "$NONE"
  # alpha white, then mosaic white again: forgotten
  is 4 4 "$WHITE" "$NONE"
  # double height forgets it
  is 3 6 "$WHITE" "$NONE"
  is 3 7 "$WHITE" "$NONE"
  # a normal size that changes nothing keeps it
  is 3 8 "$WHITE" "$five"
  is 4 8 "$WHITE" "$five"
}

@test "picture: new background takes the foreground, black background takes it back" {
  testpage "$T/bg.bin" '{"2": [4, 29, 3, "X", 28, "Y", 5, 29]}'
  render "$T/bg.bin" 100 2.0
  is 0 2 "$BLACK" "$FULL"
  is 1 2 "$BLUE" "$FULL" # at its own cell
  is 2 2 "$BLUE" "$FULL"
  is 3 2 "$YELLOW" "$(glyph 0x58)"
  is 4 2 "$BLACK" "$FULL"
  is 5 2 "$YELLOW" "$(glyph 0x59)"
  is 7 2 "$MAGENTA" "$FULL"
}

@test "picture: the German national characters are those of the font, not of ASCII" {
  testpage "$T/um.bin" '{"2": ["ÄÖÜäöüß§°■"]}'
  render "$T/um.bin" 100 2.0
  local i=0 b
  for b in 0x5B 0x5C 0x5D 0x7B 0x7C 0x7D 0x7E 0x40 0x60 0x7F; do
    is "$i" 2 "$WHITE" "$(glyph "$b")"
    i=$((i + 1))
  done
  [ "$(glyph 0x5B)" != "$(glyph 0x41)" ]
}

@test "picture: flash blinks the foreground, steady stops it" {
  testpage "$T/fl.bin" '{"2": [8, "X", 9, "Y"]}'
  render "$T/fl.bin" 100 2.0
  is 1 2 "$WHITE" "$(glyph 0x58)"
  render "$T/fl.bin" 100 2.6
  is 1 2 "$WHITE" "$NONE"
  is 3 2 "$WHITE" "$(glyph 0x59)"
}

@test "picture: the tube code goes into row 12 of 777, on every subpage, before the control codes" {
  python3 tests/mkpages.py "$T/code.bin" - << 'EOF'
{"code": "000000", "pages": [
  {"number": 777, "sub": 1, "dwell": 5, "rows": {"12": ["               ", 1, "------"]}},
  {"number": 777, "sub": 2, "dwell": 5},
  {"number": 778, "rows": {"12": ["                 ------"]}}]}
EOF
  local i
  for t in 2.0 7.0; do # the first subpage, then the second
    render "$T/code.bin" 777 "$t"
    for i in 0 5; do is $((17 + i)) 12 "$([[ $t == 2.0 ]] && echo "$RED" || echo "$WHITE")" "$(glyph 0x30)"; done
  done
  render "$T/code.bin" 778 2.0
  is 17 12 "$WHITE" "$(glyph 0x2D)"
  # without a code the page stays as it is
  python3 tests/mkpages.py "$T/plain.bin" - <<< '{"code": "\u0000\u0000\u0000\u0000\u0000\u0000", "pages":
    [{"number": 777, "rows": {"12": ["                 ------"]}}]}'
  render "$T/plain.bin" 777 2.0
  is 17 12 "$WHITE" "$(glyph 0x2D)"
}

@test "picture: the counter runs up in the header, then the page; subpages take turns by dwell" {
  python3 tests/mkpages.py "$T/sub.bin" - << 'EOF'
{"pages": [{"number": 200, "sub": 1, "dwell": 5, "rows": {"2": ["A"]}},
  {"number": 200, "sub": 2, "dwell": 7, "rows": {"2": ["B"]}}]}
EOF
  render "$T/sub.bin" 200 0.5 # 50 numbers to go: 150
  is 0 2 "$WHITE" "$NONE"
  is 7 0 "$GREEN" "$(glyph 0x31)"
  is 8 0 "$GREEN" "$(glyph 0x35)"
  is 9 0 "$GREEN" "$(glyph 0x30)"
  is 2 0 "$WHITE" "$(glyph 0x32)" # P200 stands
  for want in 2.0:0x41 6.4:0x41 6.6:0x42 13.4:0x42 13.6:0x41; do
    render "$T/sub.bin" 200 "${want%:*}"
    is 0 2 "$WHITE" "$(glyph "${want#*:}")"
    is 7 0 "$GREEN" "$(glyph 0x32)"
  done
}

@test "picture: the header has date and time of the channel's clock" {
  render "$T/full.bin" 100 2.0
  local i s="Fr 15.01."
  for ((i = 0; i < ${#s}; i++)); do
    is $((22 + i)) 0 "$WHITE" "$(glyph "$(printf '0x%X' "'${s:i:1}")")"
  done
  is 32 0 "$YELLOW" "$(glyph 0x30)"
  is 33 0 "$YELLOW" "$(glyph 0x38)" # 08:00:00 UTC
}

# ---------- which page ----------

@test "each appearance takes the next number with all its subpages, then from the start again" {
  python3 tests/mkpages.py "$T/turn.bin" - << 'EOF'
{"pages": [{"number": 100, "dwell": 5}, {"number": 101, "dwell": 6}, {"number": 300, "sub": 1, "dwell": 7},
  {"number": 300, "sub": 2, "dwell": 8}]}
EOF
  run "$CHECK" turns "$T/turn.bin" 5
  [ "$output" = "6.5 7.5 16.5 6.5 7.5" ]
  run "$CHECK" turns "$T/turn.bin" 3 300 # the simulator starts with the ads
  [ "$output" = "16.5 6.5 7.5" ]
  run "$CHECK" turns "$T/turn.bin" 2 301 # none from there on: the first one
  [ "$output" = "6.5 7.5" ]
  python3 tests/mkpages.py "$T/pause.bin" --kind pause
  run "$CHECK" turns "$T/pause.bin" 2
  [ "$output" = "10 10" ]
}

# ---------- the show ----------

# first_scene <file> [arg...]: what a show with this snapshot puts on first
first_scene() {
  local sock=$T/first.$RANDOM file=$1 pid s=
  shift
  BC101_PAGES=$file ./bc101 -x -s "$sock" -t 30 "$@" > /dev/null 2>&1 &
  pid=$!
  for _ in $(seq 25); do
    s=$(./tvctl -s "$sock" status 2> /dev/null) && [[ $s == *scene=* ]] && break
    sleep 0.2
  done
  kill "$pid"
  [[ $s =~ scene=([a-z0-9_]+) ]] && echo "${BASH_REMATCH[1]}"
}

@test "the show: teletext is last in the default loop, while there are fresh pages; a choice replaces the loop" {
  python3 tests/mkpages.py "$T/lnow.bin" - <<< '{"written_at": '"$(date +%s)"', "pages": [{"number": 100}]}'
  python3 tests/mkpages.py "$T/lpause.bin" - <<< '{"written_at": '"$(date +%s)"', "state": 2, "code": "\u0000\u0000\u0000\u0000\u0000\u0000"}'
  python3 tests/mkpages.py "$T/lold.bin" - <<< '{"written_at": '"$(($(date +%s) - 1000))"', "pages": [{"number": 100}]}'
  # -r starts the loop at a position: 22 comes after 19 scenes and 3 social channels
  [ "$(first_scene "$T/lnow.bin" -r 22:0:-1)" = teletext ]
  [ "$(first_scene "$T/lnow.bin" -r 19:0:-1)" = teletext ] # the social channels have nothing
  [ "$(first_scene "$T/lpause.bin" -r 22:0:-1)" = boot ]
  [ "$(first_scene "$T/lold.bin" -r 22:0:-1)" = boot ]
  [ "$(first_scene "$T/nothing" -r 22:0:-1)" = boot ]
  [ "$(first_scene "$T/nothing" 27 herz plasma)" = herz ]
}

@test "the show: channel 27, and teletext is no visual's name" {
  local sock=$T/show.ctl
  # the show has the real clock; 1.5 s of counter and 20 s of page tell that it read the file
  python3 tests/mkpages.py "$T/now.bin" - <<< '{"written_at": '"$(date +%s)"', "pages": [{"number": 100, "dwell": 20}]}'
  BC101_PAGES="$T/now.bin" ./bc101 -x -s "$sock" -t 60 > /dev/null 2> "$T/show.err" &
  local pid=$! ok=0
  for _ in $(seq 25); do ./tvctl -s "$sock" ping > /dev/null 2>&1 && break; sleep 0.2; done
  run ./tvctl -s "$sock" list
  [[ $output == *"27 teletext     - pages"* ]] || ok=1
  ./tvctl -s "$sock" tune 27 > /dev/null || ok=1
  for _ in $(seq 25); do
    [[ $(./tvctl -s "$sock" status) == *"scene=teletext ch=27"* ]] && break
    sleep 0.2
  done
  sleep 1
  run ./tvctl -s "$sock" status
  kill "$pid"
  [ "$ok" -eq 0 ]
  [[ $output == *"scene=teletext ch=27"*"dur=21.5 mode=hold"* ]]
  mkdir -p "$T/vis"
  for n in teletext ok; do echo "// $n" > "$T/vis/$n.c"; done
  run sh tools/gen-visuals.sh "$T/vis"
  [[ $output == *"teletext' is the show's own name"* && $output == *"scene_ok"* && $output != *"scene_teletext"* ]]
  run make -s -n VISUALS="$T/vis" bc101
  [[ $output == *"$T/vis/ok.c"* && $output != *"$T/vis/teletext.c"* ]]
}
