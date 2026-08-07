# Build the rfxgen WASM engine for browser + node.
#
# Requires emscripten (emcc on PATH). Install via:
#   git clone https://github.com/emscripten-core/emsdk ~/emsdk
#   ~/emsdk/emsdk install latest && ~/emsdk/emsdk activate latest
#   source ~/emsdk/emsdk_env.sh
#
# Targets:
#   make           - build dist/rfxgen-engine.mjs
#   make test      - build then run the node test suite
#   make serve     - build then serve at http://localhost:8723
#   make clean     - remove all build artifacts

EMCC ?= emcc

OUT_DIR     := dist
ENGINE_MJS  := $(OUT_DIR)/rfxgen-engine.mjs

# Functions exposed to JS. Underscore prefix is the C-symbol convention emscripten uses.
EXPORTED_FUNCTIONS := \
  '_malloc','_free',\
  '_engine_params_size',\
  '_engine_seed',\
  '_engine_reset',\
  '_engine_preset_coin',\
  '_engine_preset_laser',\
  '_engine_preset_explosion',\
  '_engine_preset_powerup',\
  '_engine_preset_hit',\
  '_engine_preset_jump',\
  '_engine_preset_blip',\
  '_engine_preset_random',\
  '_engine_mutate',\
  '_engine_generate',\
  '_engine_free'

EXPORTED_RUNTIME := 'HEAPU8','HEAPU32','HEAPF32'

CFLAGS := -O2 -I../src

# SINGLE_FILE=1 inlines the .wasm as base64 in the .mjs so there's no separate file
# to fetch — keeps node tests and any deployment trivial. Toggle off later if size matters.
LDFLAGS := \
  -s MODULARIZE=1 \
  -s EXPORT_ES6=1 \
  -s EXPORT_NAME=createRfxgenEngine \
  -s ENVIRONMENT=web,node \
  -s SINGLE_FILE=1 \
  -s ALLOW_MEMORY_GROWTH=1 \
  -s INITIAL_MEMORY=16MB \
  -s "EXPORTED_FUNCTIONS=[$(EXPORTED_FUNCTIONS)]" \
  -s "EXPORTED_RUNTIME_METHODS=[$(EXPORTED_RUNTIME)]"

.PHONY: all clean test serve

PORT ?= 8723

all: $(ENGINE_MJS)

$(ENGINE_MJS): wasm_bindings.c ../src/rfxgen.h | $(OUT_DIR)
	$(EMCC) $(CFLAGS) wasm_bindings.c $(LDFLAGS) -o $@

$(OUT_DIR):
	mkdir -p $(OUT_DIR)

test: all
	node --test test.mjs notes.test.mjs audio.test.mjs wav.test.mjs

# Local dev server. Registers .mjs as text/javascript first — Python's
# mimetypes DB doesn't always know about .mjs (varies by Python version)
# and browsers refuse to import ESM modules with octet-stream MIME.
serve: all
	@python3 -c "import mimetypes, http.server, socketserver; \
	mimetypes.add_type('text/javascript', '.mjs'); \
	print('rfxgen serving at http://localhost:$(PORT)/'); \
	socketserver.TCPServer(('', $(PORT)), http.server.SimpleHTTPRequestHandler).serve_forever()"

clean:
	rm -rf $(OUT_DIR) rfxgen.ico

# ---------------------------------------------------------------------------
# Publish to the FUSE satellite-apps bucket.
#
# Publishing IS the deploy: the assets land on [dev.]satellite.fusestudio.net
# and the Laravel app re-reads sfx/index.html from the bucket within its ~5 min
# cache, so a release goes live at my.fusestudio.net/sfx without a Laravel
# deploy. Laravel no longer syncs this into its own public/.
# ---------------------------------------------------------------------------

AWS_PROFILE            ?= terraform-dev
PROD_AWS_PROFILE       ?= terraform-prod
SATELLITE_BUCKET_PARAM ?= /laravel/satellite-apps-bucket

# S3 key prefix. Matches the Laravel route (/sfx) rather than this repo's name,
# per the publisher conventions in fuse-laravel modules/satellite-cdn/README.md.
# The old builds under the bucket's rfxgen/ prefix are superseded by this.
APP ?= sfx

DEV_CDN  ?= https://dev.satellite.fusestudio.net
PROD_CDN ?= https://satellite.fusestudio.net

# Output is unhashed and keeps the same filenames every build, so the version
# DIRECTORY is what makes a long cache lifetime safe, and what gives rollback by
# re-publishing an older index.html. Uncommitted publishes get a timestamp so a
# dirty tree can't reuse a path browsers hold a year-long copy of.
GIT_SHA   := $(shell git rev-parse --short HEAD)
GIT_DIRTY := $(shell git diff --quiet || echo -dirty-$(shell date -u +%Y%m%dT%H%M%SZ))
VERSION   ?= $(GIT_SHA)$(GIT_DIRTY)

NOT_SHIPPED = --exclude "index.html" --exclude "Makefile" --exclude ".gitignore" \
              --exclude "*.test.mjs" --exclude "test.mjs" --exclude "wasm_bindings.c" \
              --exclude "euxoi.ttf" --exclude "node_modules/*"

.PHONY: publish-dev publish-prod publish

# VERSION is passed down explicitly: GIT_DIRTY stamps the current time, so a
# sub-make left to compute it would pick a different one than the parent baked in.
publish-dev:
	$(MAKE) publish CDN=$(DEV_CDN) AWS_PROFILE=$(AWS_PROFILE) VERSION=$(VERSION)

publish-prod:
	$(MAKE) publish CDN=$(PROD_CDN) AWS_PROFILE=$(PROD_AWS_PROFILE) VERSION=$(VERSION)

# index.html is the only file needing a rewrite: its "./" asset references
# resolve against my.fusestudio.net, where Laravel serves it. Everything else
# resolves correctly on its own — ES imports resolve against the importing
# module's URL, and styles.css's url() against the stylesheet's, both on the
# CDN. Deliberately no <base> tag: it would also retarget the header's href="/"
# link to the CDN root, and re-arm the fragment-link footgun documented in the
# Laravel repo's docs/adding-satellite-apps.md.
#
# Assets go to a versioned, immutable prefix; index.html sits at the app root
# where Laravel reads it, and must never be cached. No --delete: a briefly-stale
# index.html has to keep finding the assets it references.
publish: all
	@test -n "$(CDN)" || { echo "error: use publish-dev or publish-prod"; exit 1; }
	@# Every relative reference must start with "./" for the rewrite below to
	@# catch it. A bare src="foo.png" would silently resolve against Laravel.
	@! grep -qE '(src|href)="[a-zA-Z][^":]*"' index.html \
		|| { echo "error: index.html has a relative reference the publish rewrite will miss:"; \
		     grep -oE '(src|href)="[a-zA-Z][^":]*"' index.html; exit 1; }
	@BUCKET=$$(aws ssm get-parameter \
		--name $(SATELLITE_BUCKET_PARAM) \
		--query Parameter.Value \
		--output text \
		--profile $(AWS_PROFILE)); \
	echo "Publishing $(APP)/$(VERSION) to s3://$$BUCKET (profile: $(AWS_PROFILE))"; \
	aws s3 sync . s3://$$BUCKET/$(APP)/$(VERSION)/ \
		$(NOT_SHIPPED) --exclude "*.mjs" \
		--cache-control "public, max-age=31536000, immutable" \
		--profile $(AWS_PROFILE); \
	aws s3 sync . s3://$$BUCKET/$(APP)/$(VERSION)/ \
		--exclude "*" --include "*.mjs" --exclude "*.test.mjs" --exclude "test.mjs" \
		--content-type "text/javascript" \
		--cache-control "public, max-age=31536000, immutable" \
		--profile $(AWS_PROFILE); \
	sed 's|="\./|="$(CDN)/$(APP)/$(VERSION)/|g' index.html \
		| aws s3 cp - s3://$$BUCKET/$(APP)/index.html \
			--cache-control "no-cache" \
			--content-type "text/html; charset=utf-8" \
			--profile $(AWS_PROFILE); \
	echo; \
	echo "Published. Laravel reads s3://$$BUCKET/$(APP)/index.html at request time,"; \
	echo "so no Laravel deploy is needed."
