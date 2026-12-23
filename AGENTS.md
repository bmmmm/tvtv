# tvtv

A demoscene show for an old tube TV, computed live in C on a Raspberry Pi 1: scenes written into
the framebuffer, a remote over SSH, social channels fed from Mastodon by a bridge of its own.

## Commands

```sh
scripts/check.sh [file...]    # shellcheck and tests/*.bats on Linux, in Docker; e.g. ctl social
scripts/mutants.sh [area|area:line]...   # do the tests go red? tests/mutants/<area>.tsv, in Docker
make check-native             # the C benches of the tests with ASan and UBSan, no Docker; macOS too
make preview                  # build/preview, the scenes offscreen; needs the two fonts in fonts/
build/preview crt frames out 3.0 9.5   # <scene> frames|seq|bench|probe, see README.md
make sim                      # simulator in the browser on 127.0.0.1:8101 (SIM_PORT), needs Docker
make site check-site          # the website as CI builds it (emcc, pandoc, typst, node, python3, fonts/)
scripts/deploy.sh [-n]        # rsync to the Pi, make, restart there; -n: dry run
scripts/deploy.sh --setup     # after a change to units, sudo rules or root's programs (tv-dispatch)
```

## Layout

- `src/scenes/*.c`: one file per scene; `src/scenes.c` has the table (`scene_loop[]`,
  `scene_extra[]`, `scene_social[]`).
- Channels (`src/scenes.h`): 0 standby, 1.. the loop, 20.. extras, 24..26 social, 27 teletext, 30.. uploaded
  visuals (`visuals/`, state on the Pi, not in the repo).
- `src/main.c` sequencer, `src/ctl.c` control socket, `src/remote.c` zapper.
- `src/social.c` and `src/pages.c` (teletext) snapshot readers, `src/dem0.c` the VM for its programs.
- `web/` the website, `tools/` preview, dispatcher and the Pi's scripts, `scripts/` what runs on a
  workstation.
- `docs/pi.md`: where things live on the Pi, for this and every guest project there.
  `docs/remote.md`: remote, security model, social channels.

## Invariants

- The repo is public and `main` is mirrored to GitHub daily: no addresses, host names, personal
  names, no real snapshot.
- A frame takes less than 20 ms on a Pi 1; precompute tables in `init`.
- Whatever parses input from outside checks every byte and keeps the last good state.
- One build on the Pi at a time: a second deploy or an upload meanwhile shares its temporary files.
  Edits to the tree while it builds are fine, the next deploy sends them by content.
- Never run bats natively on macOS: it litters the tree (`-D`, `--server`, `&&`). Use
  `scripts/check.sh`.
- Code and comments are English.
