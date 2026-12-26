# Website build for GitHub Pages: the show as WebAssembly, the flipbooks, the whitepaper as HTML
# and PDF, in English and German. Needs emcc (Emscripten), pandoc, typst, python3 and node on
# top of the C toolchain. `make` on the Pi never touches any of this. Output: build/site/.
SITE   := build/site
EMCC   ?= emcc
PANDOC ?= pandoc
# Resolved through the shell: make's own PATH search trips over emsdk's node/ directory.
NODE   ?= $(shell command -v node)
BASE   := https://bmmmm.github.io/tvtv

# build/visuals.c is the generated table of uploaded visuals (empty here), see the Makefile. The
# social channels and teletext are not on the website, but their scenes link against the snapshot
# readers and the dem0 VM; only the simulator gives teletext a snapshot to show.
WEB_SRCS    := src/core.c src/scenes.c src/social.c src/dem0.c src/pages.c src/teletext-font.c $(wildcard src/scenes/*.c) build/visuals.c web/shim.c
WEB_EXPORTS := _web_init,_web_w,_web_h,_web_scene_count,_web_loop_count,_web_scene_name,_web_scene_dur,_web_start,_web_current,_web_time,_web_length,_web_step,_web_snapshot_buf,_web_snapshot
PAGES := index.html index.de.html whitepaper.html whitepaper.de.html flipbook.html flipbook.de.html
SOCIAL_AVATARS := $(addprefix $(SITE)/img/,social-roehre.png social-einwurf.png social-videotext.png)
SITE_FILES := $(addprefix $(SITE)/,$(PAGES) 404.html whitepaper.en.pdf whitepaper.de.pdf bc101.js \
              player.js style.css favicon.svg robots.txt sitemap.xml img/.stamp) $(SOCIAL_AVATARS)

site: $(SITE_FILES)

# Markdown page -> HTML through the one template. $1 = source, $2 = target.
page = $(PANDOC) $(1) -f markdown-smart -t html5 --syntax-highlighting=none --template web/template.html -o $(2)

$(SITE)/index.html: web/index.en.md web/template.html web/site.mk | $(SITE)
	$(call page,$<,$@)
$(SITE)/index.de.html: web/index.de.md web/template.html web/site.mk | $(SITE)
	$(call page,$<,$@)
$(SITE)/404.html: web/404.md web/template.html web/site.mk | $(SITE)
	$(call page,$<,$@)
$(SITE)/whitepaper.html: docs/whitepaper.en.md web/template.html web/site.mk $(SITE)/img/.stamp $(SOCIAL_AVATARS) | $(SITE)
	$(call page,$<,$@)
$(SITE)/whitepaper.de.html: docs/whitepaper.de.md web/template.html web/site.mk $(SITE)/img/.stamp $(SOCIAL_AVATARS) | $(SITE)
	$(call page,$<,$@)
$(SITE)/whitepaper.en.pdf: docs/whitepaper.en.md web/site.mk $(SITE)/img/.stamp $(SOCIAL_AVATARS) | $(SITE)
	$(PANDOC) $< -f markdown-smart --pdf-engine=typst --resource-path=$(SITE) -o $@
$(SITE)/whitepaper.de.pdf: docs/whitepaper.de.md web/site.mk $(SITE)/img/.stamp $(SOCIAL_AVATARS) | $(SITE)
	$(PANDOC) $< -f markdown-smart --pdf-engine=typst --resource-path=$(SITE) -o $@

# The whitepaper's figures, rendered from the scenes (tools/figures.py lists them).
$(SITE)/img/.stamp: tools/figures.py tools/flipbook.py build/preview | $(SITE)
	python3 tools/figures.py $(SITE)/img && touch $@

# The social avatar concepts are documentation assets, not rendered show scenes.
$(SOCIAL_AVATARS): $(SITE)/img/%: docs/img/% | $(SITE)
	@mkdir -p $(dir $@)
	cp $< $@

# The scenes as WebAssembly; fonts and slides travel inside the module. Needs fonts/*.psf,
# which `make` extracts on Debian/Ubuntu (console-setup) and the README explains for the Mac.
$(SITE)/bc101.js: $(WEB_SRCS) src/core.h src/scenes.h src/social.h src/snapio.h src/dem0.h src/pages.h src/teletext-font.h web/site.mk $(wildcard slides/*.txt) | $(SITE)
	@test -f fonts/big.psf -a -f fonts/small.psf || { echo "fonts/*.psf missing: run make (Linux) or copy them from the Pi (see README)" >&2; exit 1; }
	$(EMCC) -O2 -Wall -Isrc $(WEB_SRCS) -o $@ --embed-file fonts --embed-file slides \
	  -sEXPORTED_FUNCTIONS=$(WEB_EXPORTS) -sEXPORTED_RUNTIME_METHODS=cwrap,HEAPU8 \
	  -sMODULARIZE=1 -sEXPORT_NAME=createBC101 -sENVIRONMENT=web,node

$(SITE)/flipbook.html: tools/flipbook.en.json tools/flipbook.py tools/flipbook.tpl.html web/style.css build/preview | $(SITE)
	python3 tools/flipbook.py $< $@
$(SITE)/flipbook.de.html: tools/flipbook.de.json tools/flipbook.py tools/flipbook.tpl.html web/style.css build/preview | $(SITE)
	python3 tools/flipbook.py $< $@

$(SITE)/player.js $(SITE)/style.css $(SITE)/favicon.svg $(SITE)/robots.txt: $(SITE)/%: web/% | $(SITE)
	cp $< $@

$(SITE)/sitemap.xml: web/site.mk $(addprefix $(SITE)/,$(PAGES)) | $(SITE)
	{ echo '<?xml version="1.0" encoding="UTF-8"?>'; echo '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">'; \
	  for p in $(PAGES); do echo "  <url><loc>$(BASE)/$$p</loc><lastmod>$$(date -u +%F)</lastmod></url>"; done; \
	  echo '</urlset>'; } > $@

$(SITE):
	@mkdir -p $(SITE)

# Smoke test of the WebAssembly build: every scene draws, no frame is slow.
check-site: $(SITE)/bc101.js
	$(NODE) web/check.js $<

# Local simulator: the same player, built in a container (web/sim.Dockerfile), so the host needs
# Docker instead of emcc and its build/*.o never meet Linux ones. A failed build stops make before
# anything is served. Uploaded visuals are not included. By image id, as another worktree may move
# the tag; touched, as docker cp keeps the image's older times and the browser would get a 304.
SIM      := build/sim
SIM_PORT ?= 8101

# SNAPSHOT=<file> gives teletext a snapshot. It is only copied next to the page the browser loads,
# never into the image or its build context; without it an empty file replaces an earlier copy.
sim-build:
	@test -z "$$SNAPSHOT" || { test -f "$$SNAPSHOT" && test -s "$$SNAPSHOT"; } || \
	  { echo "SNAPSHOT: no such file, or empty: $$SNAPSHOT" >&2; exit 1; }
	@mkdir -p $(SIM)
	cat "$${SNAPSHOT:-/dev/null}" > $(SIM)/show.bin
	docker build --force-rm -f web/sim.Dockerfile -t tvtv-sim --iidfile build/sim.iid .
	id=$$(docker create "$$(cat build/sim.iid)" true)&& { docker cp $$id:/bc101.js $(SIM)/ && docker cp $$id:/bc101.wasm $(SIM)/; \
	  rc=$$?; docker rm $$id >/dev/null; exit $$rc; }
	touch $(SIM)/bc101.js $(SIM)/bc101.wasm
	cp web/player.js web/style.css web/favicon.svg $(SIM)/
	cp web/sim.html $(SIM)/index.html

# Foreground until Ctrl-C, loopback only.
sim: sim-build
	@echo "tvtv simulator: http://127.0.0.1:$(SIM_PORT)/  (Ctrl-C stops)"
	python3 -m http.server $(SIM_PORT) --bind 127.0.0.1 --directory $(SIM)

check-sim: sim-build
	$(NODE) web/check.js $(SIM)/bc101.js $${SNAPSHOT:+"$$SNAPSHOT"}

.PHONY: site check-site sim-build sim check-sim
