# ruby-offline — build scripts

Relocatable, offline CRuby (default: latest stable) as an AppImage + extractable AppDir,
plus a gem-mirror tool so gems can be added later without rebuilding.

## Online machine (Debian 13 + Docker)

    ./build.sh                       # -> dist/ruby-<latest>-offline-x86_64.tar
    ./make-gem-mirror.sh asciidoctor # -> dist/gem-mirror-default-ruby-<same>-<UTC time>.tar

    RUBY_VERSION=3.3.4 ./build.sh                            # a given version
    RUBY_VERSION=3.3.4 ./make-gem-mirror.sh -n docs3 asciidoctor

`RUBY_VERSION=latest` (default) reads the ruby-lang.org release index
(`RUBY_INDEX_URL`) and builds the highest stable X.Y.Z, checked against the
SHA256 published there. If the index cannot be read, `RUBY_FALLBACK_VERSION`
(4.0.7) is built. For an explicit version the SHA256 comes from the table in
`config.env` (3.3.4, 4.0.7), else from the index, else `RUBY_SHA256=...`.
`make-gem-mirror.sh` uses the version of the last successful build
(`dist/.last-ruby-version`) unless `RUBY_VERSION` is set. Each version has its own build volume, dist
name, install dir and gem home (`gems/3.3.0`, `gems/4.0.0`). Command links
are not versioned: to keep two versions on one target, give the second
`install.sh --bin DIR` (existing links to the other version are left alone).
Gem mirrors are per ABI: build them with the same `RUBY_VERSION`.

appimagetool and the type2 runtime: by default the GitHub release each
project marks as latest at build time (for both, currently their
`continuous` build). The release behind the "latest" link and the SHA256 of
each file are recorded in `build-info.txt` (`download:` and `unpinned:`
lines). To pin: set `APPIMAGETOOL_URL`/`RUNTIME_URL` to a release URL and
their `_SHA256` (or drop the files into `./downloads/`); a set SHA256 is
always checked, and `ALLOW_UNPINNED=0` makes a missing one an error. A file
cached in the build volume is reused only if it came from the same URL
(`FORCE=fetch` fetches the latest again).

Knobs (env or `config.env`): `RUBY_VERSION` (`latest`) + `RUBY_SHA256`, `BASE_IMAGE`
(`ubuntu:22.04` → glibc 2.35, `ubuntu:20.04` → 2.31), `FORCE=step|all`,
`KEEP_LOGS=1`, `KEEP_DEBUG=1`, `JOBS`, `SKIP_SELFTEST=1`.
Steps: fetch extract configure compile install appdir libs verify appimage
fixture package selftest. `FORCE=x` reruns x and everything after it.
On failure: `dist/logs/` (step logs + self-test report). `./build.sh --shell`
opens the build container; `./build.sh --clean` drops the volume.

## Gem mirror

    ./make-gem-mirror.sh GEM[:VERSION]...          # adds to mirror "default"
    ./make-gem-mirror.sh -n web --gemfile app/Gemfile
    ./make-gem-mirror.sh --local-gem private.gem
    MIRROR_APT_PACKAGES="libpq-dev" ./make-gem-mirror.sh pg

Presets (`presets/`): ready-made gem lists. `presets/asciidoctor-bundle.sh`
mirrors the Asciidoctor toolchain listed in `presets/asciidoctor-202502.1.json`
(asciidoctor, -pdf, -diagram*, -mathematical, prawn*, rouge, ...) **unpinned**:
only the gem names are read, versions are ignored, so the latest releases
for the bundle's Ruby are taken. `--no-native` skips mathematical,
asciidoctor-mathematical and prawn-gmagick (C extensions needing cmake/bison/
cairo/pango/GraphicsMagick -dev packages, installed in the build container).
The JSON `deps` (java, graphicsmagick, pandoc) are not gems and not bundled.

Resolution and downloads use the bundled ruby (same platform/ABI as the
target). Native gems are compiled in the build container and repackaged
precompiled (platform stays `ruby`, `extensions` emptied, non-glibc shared
libs vendored into `<require_path>/.rbo-libs` with `$ORIGIN` RUNPATH,
`required_ruby_version ~> 3.3.0`). Upstream binary gems
(e.g. `nokogiri-x86_64-linux-gnu`) are kept as is; `MIRROR-INFO.txt` lists
each gem's kind, required glibc, and anything that would not resolve.

Output: `dist/gem-mirror-NAME-ruby-VERSION-YYYYMMDDTHHMMSSZ.tar` (Ruby version
of the bundle, UTC creation time; the same time is the `updated:` line of
`MIRROR-INFO.txt`). Each run writes a new archive; older ones stay in `dist/`.
The directory inside has the same name as the archive.

Target: `tar xf gem-mirror-….tar && gem-mirror-…/install-gems.sh`.

## Design notes

- `--enable-load-relative`, static libruby (`--disable-shared`), extensions as
  shared objects, `--without-gmp`, no docs (flags from Homebrew portable-ruby,
  minus `--with-static-linked-ext` so every native dep is bundled/verified the
  same way). `libruby-static.a` + headers stay in the bundle: mkmf needs them
  to compile native gems for the mirror.
- Build-path leftovers, verified: `RbConfig::CONFIG["configure_args"]`
  (informational) and `Etc.sysconfdir` in etc.so (RubyGems reads
  `<sysconfdir>/gemrc`) — overridden in `rubygems/defaults/operating_system.rb`
  to `<bundle>/usr/etc`. Ruby's own bin scripts use a relative `#!/bin/sh`
  trampoline; the launcher runs every script with `ruby -x` anyway.
- Gem paths: bundle gem dir read-only; `GEM_HOME` =
  `~/.local/share/ruby-offline/gems/3.3.0` (or `RUBY_OFFLINE_GEM_HOME`);
  `gem install` defaults to `--env-shebang --no-document`.
- OpenSSL: `SSL_CERT_FILE`/`SSL_CERT_DIR`/`OPENSSL_CONF`/`OPENSSL_MODULES`
  point inside the bundle unless the user set them.
- Locale: none or C → `LC_CTYPE=C.UTF-8` + `RUBYOPT=-Eutf-8`.
- irb/reline dlopen()s curses by name: ncursesw + tinfo are bundled.
- Known upstream limit (3.3 only): `bundle exec` under a path containing
  spaces (Bundler 2.5 puts `-r<path>/bundler/setup` into RUBYOPT). Fixed in
  Bundler 4 (Ruby 4.0).
- Ruby 4.0 differences handled: with `--enable-load-relative` configure sets
  prefix to `/.` and installs at the DESTDIR root (no build prefix left in
  any binary); irb, reline, rdoc, fiddle, logger ... became bundled gems
  (their extensions are bundled/verified the same way; gems that relied on
  them as default gems still work outside Bundler, inside Bundler they must
  be in the Gemfile — upstream behaviour). `ENABLE_YJIT=1` adds rustc to the
  builder image and builds with YJIT (default off; ZJIT always off).

## Native gems ON the target (not done)

Would need gcc/cc1, binutils (as, ld), glibc + kernel headers and crt files
matching the bundle's minimum glibc, make, and a wrapper forcing
`--sysroot`/`-nostdinc` — roughly 150–250 MB.
The mirror's precompile path avoids that.

## Testing in a no-Docker workspace

`tests/mock/appimagetool-mock` mimics the AppImage runtime contract
(APPDIR/APPIMAGE/ARGV0, per-run mount dir, `--appimage-extract`,
`APPIMAGE_EXTRACT_AND_RUN`, `MOCK_NO_FUSE=1`, no FUSE mount inside a user
namespace, like the real runtime) so `build.sh --native` can run the real
pipeline with `RUBY_SRC_DIR=<tree>` and `APPIMAGETOOL=<mock>`.
`DEV_REAL_APPIMAGE=1 tests/dev-native-build.sh VER` uses the real
appimagetool and runtime from `downloads/` instead.
