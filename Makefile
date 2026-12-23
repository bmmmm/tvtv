# Build on the Pi: `make` produces ./bc101 and the fonts it needs.
# From a workstation use scripts/deploy.sh, which syncs and runs this remotely.
CFLAGS  ?= -O2 -Wall
INCLUDES := -Isrc
# dem0 is float32 to the bit, see below.
DEM0FLAGS := -ffp-contract=off
LDLIBS  := -lm
FONTSRC := /usr/share/consolefonts

# Uploaded visuals live outside the repo (visuals/, see tools/tv-dispatch); their table is generated.
# The show's own names are never a visual's (one uploaded before a name was taken would clash with
# the built-in scene_<name>); tools/gen-visuals.sh skips them too.
VISUALS ?= visuals
RESERVED := pixel dem0 text teletext
VSRCS := $(filter-out $(RESERVED:%=$(VISUALS)/%.c),$(sort $(wildcard $(VISUALS)/*.c)))
SRCS := $(filter-out src/tvctl.c,$(wildcard src/*.c src/scenes/*.c)) $(VSRCS)
OBJS := $(SRCS:%.c=build/%.o) build/visuals.o

all: bc101 tvctl fonts/big.psf fonts/small.psf $(if $(wildcard third_party/fbdoom),fbdoom)

# A failed recipe (e.g. zcat on a corrupt .gz) must not leave a half-written target.
.DELETE_ON_ERROR:

# Every target is written to a temporary name and renamed: a crash mid-write then leaves a .tmp
# behind instead of a truncated file with a fresh mtime that make takes as current (2026-10-17:
# a reboot during make left a 0-byte crt.o and the link failed with an undefined reference).
# (filter: a binary can have FORCE among its prerequisites, see the end of the rules)
bc101: $(OBJS)
	$(CC) -o $@.tmp $(filter %.o,$^) $(LDLIBS) && mv $@.tmp $@

# The remote's client (control socket and zapper), no scenes: uploads cannot break it.
tvctl: build/src/tvctl.o build/src/ctl.o build/src/remote.o
	$(CC) -o $@.tmp $(filter %.o,$^) $(LDLIBS) && mv $@.tmp $@

# A show object depends on its source, the headers the compiler saw in it (build/**.d, included
# below) and the compiler and flags (build/flags.show), not on this file. The .d is renamed before
# the object: after a crash in between, the old object is rebuilt once more, never taken as current.
# Every object gets the time its compile began, from a marker (.start) made just before: a source
# or header that changes while the compiler runs is newer than the object and is compiled again.
COMPILE = touch $@.start && \
	$(CC) $(CFLAGS) $(INCLUDES) -MMD -MP -MF $(@:.o=.d).tmp -MT $@ -c -o $@.tmp $< && \
	touch -r $@.start $@.tmp && rm -f $@.start && \
	mv $(@:.o=.d).tmp $(@:.o=.d) && mv $@.tmp $@

build/%.o: %.c build/flags.show
	@mkdir -p $(dir $@)
	$(COMPILE)

# dem0 is float32 to the bit (docs/remote.md, "Social channels"): no fused multiply-add, which
# rounds once where dem0 rounds twice, on a CPU that has one.
build/src/dem0.o: override CFLAGS += $(DEM0FLAGS)

# Regenerated only when the table would differ (FORCE, see the stamps below), so nothing relinks
# needlessly; a removed visual (or a removed directory) therefore drops out of the table as well.
ifneq ($(shell LC_ALL=C sh tools/gen-visuals.sh $(VISUALS) 2>/dev/null | cmp -s - build/visuals.c || echo differs),)
build/visuals.c: FORCE
endif
build/visuals.c:
	@mkdir -p build
	@LC_ALL=C sh tools/gen-visuals.sh $(VISUALS) > $@.tmp && { cmp -s $@.tmp $@ && rm -f $@.tmp || mv $@.tmp $@; }
FORCE:

build/visuals.o: build/visuals.c build/flags.show
	$(COMPILE)

# Doom on the framebuffer, started by the remote (tools/tv-dispatch: doom). Vendored, see
# third_party/fbdoom/ORIGIN; its own Makefile is not used. Its warnings are upstream's.
DOOMDIR := third_party/fbdoom
DOOMSRC := $(addprefix $(DOOMDIR)/,i_main.c dummy.c am_map.c doomdef.c doomstat.c dstrings.c \
	d_event.c d_items.c d_iwad.c d_loop.c d_main.c d_mode.c d_net.c f_finale.c f_wipe.c g_game.c \
	hu_lib.c hu_stuff.c info.c i_cdmus.c i_endoom.c i_joystick.c i_scale.c i_sound.c i_system.c \
	i_timer.c memio.c m_argv.c m_bbox.c m_cheat.c m_config.c m_controls.c m_fixed.c m_menu.c \
	m_misc.c m_random.c p_ceilng.c p_doors.c p_enemy.c p_floor.c p_inter.c p_lights.c p_map.c \
	p_maputl.c p_mobj.c p_plats.c p_pspr.c p_saveg.c p_setup.c p_sight.c p_spec.c p_switch.c \
	p_telept.c p_tick.c p_user.c r_bsp.c r_data.c r_draw.c r_main.c r_plane.c r_segs.c r_sky.c \
	r_things.c sha1.c sounds.c statdump.c st_lib.c st_stuff.c s_sound.c tables.c v_video.c \
	wi_stuff.c w_checksum.c w_file.c w_file_stdc_unbuffered.c w_main.c w_wad.c z_zone.c \
	i_video_fbdev.c i_input_tty.c i_input_term.c)
DOOMOBJS := $(DOOMSRC:%.c=build/%.o)
DOOMFLAGS := -O2 -w -DNORMALUNIX -DLINUX -DSNDSERV

fbdoom: $(DOOMOBJS)
	$(CC) -o $@.tmp $(filter %.o,$^) -lm && mv $@.tmp $@

# a static pattern rule: beats the generic build/%.o above in every make version
$(DOOMOBJS): build/$(DOOMDIR)/%.o: $(DOOMDIR)/%.c $(wildcard $(DOOMDIR)/*.h) build/flags.doom
	@mkdir -p $(dir $@)
	touch $@.start && $(CC) $(DOOMFLAGS) -c -o $@.tmp $< && \
		touch -r $@.start $@.tmp && rm -f $@.start && mv $@.tmp $@

# What decides an object besides its files: the compiler and the flags, each set written to a stamp
# that the objects depend on. A stamp gets FORCE only when it differs from what make has now: an
# unchanged one keeps its time, and make -n is right without writing anything. A flag written into a
# recipe instead of one of these variables goes unnoticed.
SHOWSTAMP := $(strip $(CC) $(CFLAGS) $(INCLUDES) $(DEM0FLAGS))
DOOMSTAMP := $(strip $(CC) $(DOOMFLAGS))
build/flags.show: STAMP := $(SHOWSTAMP)
build/flags.doom: STAMP := $(DOOMSTAMP)
ifneq ($(strip $(shell cat build/flags.show 2>/dev/null)),$(SHOWSTAMP))
build/flags.show: FORCE
endif
ifneq ($(strip $(shell cat build/flags.doom 2>/dev/null)),$(DOOMSTAMP))
build/flags.doom: FORCE
endif
build/flags.show build/flags.doom:
	@mkdir -p build
	@printf '%s\n' '$(subst ','\'',$(STAMP))' > $@.tmp && mv $@.tmp $@

# Offscreen renderer and benchmark, see tools/preview.c; builds on the Mac too (no fbdev).
preview: build/preview

build/preview: build/tools/preview.o $(filter-out build/src/main.o build/src/ctl.o build/src/remote.o,$(OBJS))
	$(CC) -o $@.tmp $(filter %.o,$^) $(LDLIBS) && mv $@.tmp $@

# The benches of the tests (tests/*-check.c), with ASan and UBSan. check-native builds them with
# the host compiler and runs what needs no Linux (macOS too, no Docker); the bats files build the
# same ones into their own directory (NATIVE=...). Built anew every time, so never a stale one;
# that also makes the .tmp of the other targets needless.
NATIVE := build/native
SAN := -fsanitize=address,undefined,float-cast-overflow -fno-sanitize-recover=all
CHECKERS := $(addprefix $(NATIVE)/,pages-check social-check dem0-check)

$(NATIVE)/pages-check: src/pages.c src/scenes/teletext.c src/teletext-font.c src/core.c
$(NATIVE)/social-check: src/social.c src/dem0.c src/core.c
$(NATIVE)/dem0-check: src/dem0.c src/core.c
# as dem0.o above: no fused multiply-add
$(NATIVE)/social-check $(NATIVE)/dem0-check: FPFLAGS := $(DEM0FLAGS)

$(CHECKERS): $(NATIVE)/%: tests/%.c FORCE
	@mkdir -p $(NATIVE)
	$(CC) -std=gnu11 -O1 -g -Wall -Wextra -Werror $(FPFLAGS) -Isrc $(SAN) $(filter %.c,$^) $(LDLIBS) -o $@

check-native: $(CHECKERS)
	rm -f $(addprefix $(NATIVE)/,full.pages pause.pages ads-off.pages max.pages full.social py-vectors.txt)
	python3 tests/mkpages.py $(NATIVE)/full.pages --kind full
	python3 tests/mkpages.py $(NATIVE)/pause.pages --kind pause
	python3 tests/mkpages.py $(NATIVE)/ads-off.pages --kind ads-off
	python3 tests/mkpages.py $(NATIVE)/max.pages --kind max
	$(NATIVE)/pages-check $(addprefix $(NATIVE)/,full.pages pause.pages ads-off.pages max.pages)
	$(NATIVE)/pages-check fuzz $(NATIVE)/full.pages 3000 101
	python3 tests/mksnap.py $(NATIVE)/full.social --full
	$(NATIVE)/social-check $(NATIVE)/full.social
	$(NATIVE)/social-check fuzz $(NATIVE)/full.social 20000 101
	$(NATIVE)/dem0-check vectors tests/dem0-vectors.txt
	python3 tests/mksnap.py vectors > $(NATIVE)/py-vectors.txt
	$(NATIVE)/dem0-check vectors $(NATIVE)/py-vectors.txt
	$(NATIVE)/dem0-check fuzz 2000 1

.PHONY: check-native

fonts/big.psf: $(FONTSRC)/Lat15-TerminusBold32x16.psf.gz Makefile
	@mkdir -p fonts
	zcat $< > $@.tmp && mv $@.tmp $@

fonts/small.psf: $(FONTSRC)/Lat15-TerminusBold16.psf.gz Makefile
	@mkdir -p fonts
	zcat $< > $@.tmp && mv $@.tmp $@

clean:
	rm -rf build bc101 tvctl fbdoom fonts

.PHONY: all clean preview FORCE

# What make must not take as current, whatever its time says, gets FORCE:
# - an object, stamp or binary dated after now. The Pi has no clock: it boots with an old saved
#   time, and a source changed since can be dated before what was built shortly before the power
#   cut. "Now" is the time of a file made outside the tree: make -n stays right and writes nothing
#   here.
# - an empty object or binary, or a show object whose .d is missing or empty (a power cut leaves
#   such files; -include takes an empty .d without a word, and the object would depend on no header).
SHOWOBJS := $(OBJS) build/src/tvctl.o build/tools/preview.o
BINS := bc101 tvctl fbdoom build/preview
DATED := $(wildcard $(SHOWOBJS) $(DOOMOBJS) build/flags.show build/flags.doom $(BINS))
SIZED := $(wildcard $(SHOWOBJS) $(DOOMOBJS) $(SHOWOBJS:.o=.d) $(BINS))
LATER := $(if $(DATED),$(shell now=$$(mktemp) || { echo no-clock; exit; }; find $(DATED) -newer "$$now"; rm -f "$$now"))
EMPTY := $(if $(SIZED),$(patsubst %.d,%.o,$(shell find $(SIZED) -size 0)))
NODEPS := $(filter-out $(patsubst %.d,%.o,$(wildcard $(SHOWOBJS:.o=.d))),$(wildcard $(SHOWOBJS)))
ifneq ($(filter no-clock,$(LATER)),)
$(error no temporary file to take the time from)
endif
$(sort $(LATER) $(EMPTY) $(NODEPS)): FORCE

# The headers of every show object, as the compiler wrote them down at its last build.
-include $(SHOWOBJS:.o=.d)

# Website (GitHub Pages), needs emcc, pandoc, typst: see web/site.mk. Optional, because
# deploy.sh does not send web/ to the Pi and `make` there must not die on a missing file.
-include web/site.mk
