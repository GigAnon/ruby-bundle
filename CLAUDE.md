# CLAUDE.md — ruby-offline

Handover notes for future sessions. Read this first, then `BUILD.md`
(user-facing build doc) and `dist-files/README-offline.txt` (target-side doc).

## What this is

A **standalone, fully offline, path-independent CRuby for Linux x86_64**,
delivered as an AppImage plus an extractable AppDir, with a **gem-mirror
tool** so gems (e.g. asciidoctor) can be added later on the offline machine
without rebuilding the AppImage.

## How the user works (important)

- **Online build machine**: Debian 13, Docker available. Builds run in a
  throw-away container with a named volume (incremental, resumable).
- **Offline target**: no Docker, no network, no root, unknown distro, maybe
  no FUSE. Install must be `./install.sh`.
- **Loop**: you ship scripts → the user runs build + tests → the user sends back
  `dist/logs/` and the `ruby-offline-test-report-*.txt` → you fix. Expect
  several rounds. **Never assume the user's run succeeded.**
- **Messages**: short. State what failed, the cause, what changed, what to run, and what to
  send back. Ship scripts as one `tar.gz` (or, now, as commits/PR).
- **Before sending anything, test end to end** in the sandbox
  (`tests/dev-native-build.sh`, below). When the user reports a failure, first
  make the mocks/harness **reproduce it**, then fix.

## Status (as of 2026-10-03, end of session)

**Real runs on the user's machines (2026-10-03, Docker build on Debian 13,
`ALLOW_UNPINNED=1`, appimagetool 1.9.0 + runtime `continuous`; tests run as
uid 1000 on Debian 13, glibc 2.41, real FUSE, no strace):**

| Ruby  | build self-test (container, root, no FUSE) | target run-tests (FUSE, asciidoctor 2.0.26 mirror) |
|-------|-----------------|---------------------------------|
| 3.3.4 | (not sent) | 129 pass / 0 fail / 1 warn / 1 skip |
| 4.0.7 | 88/0/2 (incl. strace: 0 leaks); after PR #3: 89/0/1 (only WARN: no FUSE in the container) | 132/0/2/1 skip before PR #3; after PR #3+#4: **134/0/0/1 skip** (stamped mirror, asciidoctor 2.0.26) |

Both builds: min glibc 2.35 (ubuntu:22.04), OpenSSL 3.0.2, libyaml 0.2.2.
The skip is the strace check (strace absent on the target; the build self-test
ran it). Real FUSE mount, two concurrent mounts and the user-namespace
fallback all passed. Found and fixed in this round:
- 4.0.7 `verify` failed on `win32ole` (Windows-only bundled gem, listed but
  never installed on Linux) → verify skips Windows-only bundled gems.
- 4.0.7 WARN `cmd minitest` (minitest 6: no `--version`, `--help` exits 1)
  → a `Usage:` line from `--help` counts as working.
- `DONE:` and the mirror message printed the container path `/rbo-dist` →
  they now print the host `dist/` path (`RBO_DIST_SHOWN`).

**Sandbox (no Docker daemon, git sources), after these fixes:**

| Ruby  | self-test (build) | target-like run (build tree hidden, asciidoctor mirror) |
|-------|-------------------|------------------------------------------------|
| 3.3.4 | 121/0/1 | non-root 124/0/1; no-FUSE 86/0/2 |
| 4.0.7 | 124/0/0 | non-root 127/0/0; no-FUSE 88/0/1 |

Earlier in the same day the real appimagetool 1.9.0 + runtime `20251108` were
also tested in the sandbox (root+FUSE and non-root without FUSE; `install.sh`
FUSE path and automatic `--extract` fallback).

Known WARNs: no-FUSE runs ("appimage runs (FUSE)": use `--extract`); 3.3
only, `bundle exec` from a path containing spaces (upstream Bundler 2.5
limitation, fixed in Bundler 4).

**Never run yet:**
- the asciidoctor preset **on a target**: the mirror itself was built for real
  (2026-10-04, Ruby 3.3.4, container: 42 gems, 0 problems; mathematical 1.6.20
  and prawn-gmagick 0.0.9 precompiled, glibc 2.35, mathematical 1.7.0 binary,
  strace-less); the install/run-tests on the offline target is pending (user,
  later this week). Java/pandoc are not bundled;
- the user's `install.sh` on the target (output not sent yet);
- appimagetool/runtime **pinned** by the user (runs so far used
  `ALLOW_UNPINNED=1`; the runtime came from `continuous`, sha256
  `156f4bdbde9c52d01814600013e0a273f0118dc2de98975f3c8c63427ec79074`;
  tag `20251108` was `2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d`
  and appimagetool 1.9.0 `46fdd785094c7f6e545b61afcfb0f3d98d8eab243f644b4b17698c01d06083d1`
  when downloaded 2026-10-03 — the user pins their own);
- a target **without** FUSE or with strace (only simulated / in the build
  self-test);
- `make-gem-mirror.sh` with `--gemfile` and `MIRROR_APT_PACKAGES`, and a
  native gem with non-glibc deps to vendor (only json, needing glibc only,
  was precompiled for real);
- `ENABLE_YJIT=1`.

**Open items / next steps**
1. **Implemented (2026-10-03, user's decision): latest by default.**
   `RUBY_VERSION=latest` (default) → highest stable X.Y.Z in the ruby-lang.org
   release index (`RUBY_INDEX_URL`), SHA256 from the same index; the parser
   does not rely on column positions (a `…/ruby-X.Y.Z.tar.gz` URL + a 64-hex
   field on the line). Index unreachable → `RUBY_FALLBACK_VERSION=4.0.7`.
   Resolved once in `config.env` and exported (the container gets it through
   build.sh's env list). Explicit versions not in the table also take their
   SHA256 from the index. `make-gem-mirror.sh` defaults to
   `dist/.last-ruby-version` (written by build-inner at DONE).
   appimagetool/runtime URLs → `releases/latest/download/…`;
   `ALLOW_UNPINNED=1` by default; `fetch()` records the release behind
   "latest" (first redirect) in `downloads/<file>.source` → `download:` lines
   in build-info, and reuses a cached file only if its recorded URL matches.
   Upstream currently marks **`continuous` as latest for both** appimagetool
   (sha256 a6d71e2b…, 15 MB) and the runtime (156f4bdb…). **User's first run
   (2026-10-03, plain `./build.sh`): the real index resolved to 4.0.7 and the
   whole Docker build completed** (self-test result not sent).
2. Optional checks left: a target without FUSE, and one with strace.
3. Also verified for real (2026-10-03, 4.0.7): `install.sh --dir/--bin` (FUSE
   install, ruby via symlink); a mirror with json 3.0.2 (precompiled, glibc
   2.14) + nokogiri 1.19.4 `x86_64-linux-gnu` (upstream binary, glibc 2.29),
   built for 3.3.4 and 4.0.7, 0 problems; target run-tests with it 133/0/0/1
   skip (no compilation on target, `nokogiri --version` OK). Still optional:
   a target without FUSE, and one with strace.
4. Possible improvements: `BUILDER_IMAGE` tag ignores `ENABLE_YJIT` (the image is
   rebuilt when the arg changes, which is harmless).

## Repository layout

```
README.md                project front page (what it is, quick start, limits)
build.sh                 host driver: docker build + run (or --native/--shell/--clean)
make-gem-mirror.sh       host driver for the gem mirror (container or --native)
config.env               all versions/URLs/hashes/names (env-overridable)
docker/Dockerfile        builder image (BASE_IMAGE arg; rustc only if ENABLE_YJIT=1)
scripts/build-inner.sh   the stamped, resumable build steps (runs in container)
scripts/bundle_libs.py   copy non-glibc deps + $ORIGIN RUNPATHs; verify; max GLIBC
scripts/gem-mirror-inner.sh  install → collect .gem → precompile native → check → tar
scripts/precompile_gem.rb    repackage a compiled native gem (no extensions, libs vendored)
appdir/AppRun            multi-call launcher (POSIX sh) — the heart of runtime behaviour
appdir/operating_system.rb   RubyGems defaults hook (env-shebang; Etc.sysconfdir fix)
appdir/openssl.cnf, *.desktop, *.svg
dist-files/install.sh    target install/uninstall (FUSE probe → --extract fallback)
dist-files/run-tests.sh  offline acceptance tests → report file
dist-files/install-gems.sh   shipped inside every gem mirror
dist-files/README-offline.txt  shipped as README.txt in the delivery tar
presets/                 wrapper scripts over make-gem-mirror.sh (asciidoctor-bundle.sh:
                         unpinned gem list inside; --print, --no-native)
tests/fixture-gems/      tiny pure + native (zlib) gems used by the self-test mirror
tests/mock/appimagetool-mock  fake appimagetool/runtime for sandbox testing
tests/dev-native-build.sh     sandbox harness (git sources, no Docker) — see below
```

Outputs: `dist/ruby-<ver>-offline-x86_64.tar` (AppImage, install.sh,
run-tests.sh, selftest-gem-mirror.tar, build-info.txt, README.txt,
SHA256SUMS) and `dist/gem-mirror-<name>-ruby-<version>-<YYYYMMDDTHHMMSSZ>.tar`
(UTC creation time, same as `updated:` in MIRROR-INFO.txt; the directory inside
has the same name; the build's fixture mirror uses `--plain-name` and stays
`gem-mirror-selftest.tar`). On failure: `dist/logs/`.

## Build steps (scripts/build-inner.sh)

`fetch extract configure compile install appdir libs verify appimage fixture
package selftest` — each stamped in `$RBO_WORK/stamps`; running a step
invalidates the later ones. `FORCE=step` (or `all`), `KEEP_LOGS=1`,
`KEEP_DEBUG=1`, `JOBS`, `SKIP_SELFTEST=1`. Failure → logs + self-test report
copied to `dist/logs/`, tail of the failing log printed. Work dir in the
container: `RBO_WORK=/rbo-work` (named volume), install prefix
`RBO_PREFIX=/opt/rbo-prefix/ruby-<ver>` — deliberately unusual so greps and
strace can spot leaks.

## Key design decisions (and why)

- **configure**: `--enable-load-relative --disable-shared --disable-install-doc
  --disable-install-rdoc --without-gmp --with-out-ext=win32,win32ole`, JIT
  explicit (`--disable-yjit --disable-zjit` unless `ENABLE_YJIT=1`). Flags
  follow Homebrew portable-ruby, except that it uses
  `--with-static-linked-ext` and we do not: extensions stay `.so`, so their
  deps are bundled and verified like everything else.
- **Static libruby**: nothing to relocate, so there is no libruby RUNPATH. `libruby-static.a`
  (debug-stripped) and headers **stay in the bundle**, because mkmf links its
  conftests against libruby-static.a, which the mirror tool needs to compile native gems.
- **Libraries**: `bundle_libs.py bundle` copies every non-glibc `ldd` dep into
  `usr/lib`, sets `$ORIGIN/...` RUNPATH (patchelf), strips; `verify` resolves
  every NEEDED via the file's own RUNPATH only and requires it to be inside the bundle.
  Bundled typically: libssl/libcrypto 3, libyaml, libffi, libz, libcrypt,
  libgcc_s, **plus libncursesw.so.6 + libtinfo.so.6** (reline/irb dlopen()s
  `libncursesw.so` by name through fiddle; without these the host's copies
  were loaded — caught by strace). OpenSSL provider modules →
  `usr/lib/ossl-modules`.
- **Launcher `AppRun`** (POSIX sh, multi-call):
  - command = symlink name, or `$ARGV0` when started by the AppImage runtime
    for *this* bundle (check: `readlink -f "$APPDIR"` == root); else first arg
    if it names a command (bundled bin or `$GEM_HOME/bin`); else `ruby`.
  - **`unset ARGV0 APPDIR APPIMAGE OWD`** after reading (an inherited
    ARGV0 would re-dispatch child processes).
  - runs every script as `usr/bin/ruby -x <script>` (shebangs are irrelevant).
  - unsets `GEM_*`, `BUNDLE_*`, `BUNDLER_*`, `RUBYLIB`, `RUBYOPT`, … and
    `LD_LIBRARY_PATH` (saved as `RUBY_OFFLINE_HOST_LD_LIBRARY_PATH`);
    `RUBY_OFFLINE_HOST_ENV=1` keeps the Ruby ones.
  - `GEM_HOME=${RUBY_OFFLINE_GEM_HOME:-~/.local/share/ruby-offline/gems/<abi>}`,
    `GEM_PATH=$GEM_HOME:<bundle gem dir>` (bundle dir read-only).
  - `SSL_CERT_FILE`+`SSL_CERT_DIR` (both, so OpenSSL never falls back to the
    host's compiled-in dir), `OPENSSL_CONF`, `OPENSSL_MODULES` → bundle,
    unless the user set them.
  - no locale / C / POSIX → `LC_CTYPE=C.UTF-8` (unless LC_ALL set) +
    `RUBYOPT=-Eutf-8`. (`-Ku` was tried and rejected: prints a warning.)
  - launcher options `--rb-help|info|list|env|run CMD|link [DIR]`.
- **Shebangs**: build-time absolute shebangs (`#!<prefix>/bin/ruby`) are
  rewritten to `#!/usr/bin/env ruby`; `verify` fails on any left.
  `operating_system.rb` makes `gem install` default to
  `--env-shebang --no-document`.
- **`Etc.sysconfdir`** is compiled into etc.so as `<prefix>/etc` even with
  load-relative (Ruby 3.3); RubyGems reads `<sysconfdir>/gemrc`.
  `operating_system.rb` overrides it to `<bundle>/usr/etc`.
- **Remaining build path**: only `RbConfig::CONFIG["configure_args"]`
  (informational). Ruby 4.0 with load-relative sets `prefix=/.` and installs
  at the DESTDIR root (`inst_root()` in build-inner handles both layouts).
- **Gem mirror**: gems are resolved and downloaded by the *bundled* ruby into a scratch
  GEM_HOME (same platform/ABI as the target). Native gems with platform `ruby` are
  **precompiled**: compiled files are copied under the first raw require path,
  non-glibc libs are vendored into `<require_path>/.rbo-libs` with `$ORIGIN` RUNPATH,
  `extensions=[]`, `required_ruby_version += "~> X.Y.0"`, metadata
  `ruby_offline_precompiled`. The platform stays `ruby`, so `Gemfile.lock`
  files keep resolving. `MIRROR-INFO.txt` lists each gem's kind, required glibc and
  unresolved libs. Mirrors accumulate per name in `$RBO_WORK/mirrors/<name>`.
- **Compiling native gems on the target**: out of scope (it would need gcc,
  binutils, glibc/kernel headers and a sysroot wrapper, roughly 150–250 MB).

## Tests (dist-files/run-tests.sh)

Modes: extracted (`--appimage-extract`), mounted (FUSE) or
`APPIMAGE_EXTRACT_AND_RUN=1` when FUSE is missing, plus symlink dispatch.
Covered: strict location checks (every RbConfig dir, `$LOAD_PATH`,
`Gem.*`; each path must exist **and** contain what it should); loading every
extension (bundled-gem `.so`s only `dlopen`ed — debug.so needs its Ruby part
first); functional openssl/psych/fiddle/zlib/json/…; irb/erb/rake/gem/bundle;
dispatch + ARGV0/APPDIR leak; host env ignored; locale; precompiled native
fixture gem via `install-gems.sh` (FAILs if anything compiles on target) and
`bundle install --local`; user mirrors via `--mirror` (asciidoctor converts a
doc); relocation (renamed copy, original moved away, path with spaces = WARN);
offline under `unshare -rn` (AppImage via extract-and-run when FUSE cannot
mount in the user namespace); two concurrent mounts; **strace** leak check
(accesses are attributed per process; only processes running a bundle
executable are judged; FAIL only on *successful* access to build paths,
host ruby/gems, host libssl/libyaml/…/curses, host OpenSSL config/certs);
files created in the isolated `$HOME`. The report holds the environment, build-info, results,
the access report, and full logs of FAIL/WARN.

## Sandbox testing: tests/dev-native-build.sh

Earlier sandboxes could reach **only GitHub via git** (clone/ls-remote). The
2026-10-03 one could also download **GitHub release assets** (not the
GitHub API), had `/dev/fuse` (root only) and fusermount, a docker client but
**no daemon**, and still could **not** reach ruby-lang.org, rubygems.org,
Docker Hub, PyPI or Debian/Ubuntu mirrors. Fresh sandboxes lack patchelf:
build it first (below). Check reachability every session. The harness:

```
tests/dev-native-build.sh 4.0.7            # full pipeline, ~10 min
tests/dev-native-build.sh 3.3.4 --prepare-only
FORCE=appdir tests/dev-native-build.sh 3.3.4
DEV_REAL_APPIMAGE=1 FORCE=appimage tests/dev-native-build.sh 4.0.7
                                           # real appimagetool + runtime from downloads/
```

It clones the ruby tag (`v3_3_4` style ≤3.4, `v4.0.7` style ≥4.0), keeps a
subset of bundled gems built from their git tags (3.3: rake debug; 4.0: rake
debug irb reline rdoc fiddle readline logger win32ole minitest; racc cannot
be built from git; gems without a gemspec in git, like minitest (Hoe), get a
generated minimal one); the tree is re-prepared when that list changes,
then runs `build.sh --native` with `RUBY_SRC_DIR`, the mock appimagetool,
`HAVE_BASERUBY=no` and `--with-baseruby=<host ruby>`. Work dir:
`/rbo-work-<ver>`. Needs a host ruby, a C toolchain, the -dev headers, patchelf ≥ 0.18
(it was built from NixOS/patchelf tag 0.18.0 into /opt/patchelf), python3 and
strace. To simulate the target afterwards: hide `RBO_WORK` (`mv`), extract
`dist/*.tar` somewhere, and run `run-tests.sh` as a non-root user with
`env -i HOME=… PATH=/usr/bin:/bin`; add `MOCK_NO_FUSE=1` for the no-FUSE path.
Mirror test: `RUBY_VERSION=… RBO_WORK=… ./make-gem-mirror.sh --native -n X
--local-gem asciidoctor-2.0.23.gem` (gem built from the asciidoctor git tag
`v2.0.23`).

## Lessons learned — don't repeat

- Verify that "relocatable" really is: parse real files from a **moved copy**
  with the original hidden; prefix-only checks miss baked paths
  (e.g. `Etc.sysconfdir`).
- Check **every** search-path entry, not just the first.
- Interpreters spawn/dlopen helpers (e.g. curses via fiddle). strace finds them; attribute accesses per process or host
  shell tools create false leaks.
- Check reachability before relying on any host.
- `set -e` is disabled inside `cmd || …` and functions called from there: the
  step runner runs steps in a subshell **outside** any `||`.
- RubyGems `spec.require_paths` prepends the extension dir for native gems;
  use `raw_require_paths`.
- `Gem::Package#extract_files` needs `require "fileutils"` in a bare `-e`.
- `Gem.ruby` is quoted when the path has spaces.
- Ruby built from git: some default-gem exes use `require_relative
  "../lib/x"` that doesn't exist in the gem dir (syntax_suggest); build-inner
  rewrites them to `require`.
- Bash: `local a=$1 b=$W/x-$a` does **not** see the new `$a`; split `local`s.
- The real type2 runtime **cannot FUSE-mount inside a user namespace**
  (`unshare -rn` → `open dir error: No such file or directory`, exit 127);
  the mock passed it, so the offline AppImage check was a spurious WARN on
  every FUSE machine. The mock now fails the same way (non-identity
  `/proc/self/uid_map`) and run-tests falls back to extract-and-run there.
  Same message when a symlink to the AppImage runs without FUSE.
- The harness keeps only a subset of bundled gems, so checks over the
  **whole** list can pass in the sandbox and fail on a real tarball. Keep at
  least one gem of every kind the checks treat specially (win32ole: listed,
  never installed on Linux; minitest: exe with no `--version` whose
  `--help` exits 1).
- The AppImage runtime's extract-and-run dir is
  `$TMPDIR/appimage_extracted_<md5 of the AppImage>`, left behind after the
  run; a dir owned by another user makes it fail (`fopen error: Permission
  denied`, exit 127). Showed up as a non-root WARN after the root build
  self-test. The mock now does the same; run-tests.sh and the appimage step
  use a private TMPDIR.
- Ruby 4.0: tag style `v4.0.7`; logger/irb/reline/rdoc/fiddle are bundled
  gems; RubyGems/Bundler 4.0.x (`bundle --version` prints just the number).

- Stamps live in the work volume, outputs in `dist/`: if `dist/` is cleaned, an
  all-stamped `./build.sh` used to print DONE for a missing tar and a deleted
  report (user, 2026-10-04). `package` is now redone when the tar is missing;
  `selftest` keeps a per-version copy of its report in `$RBO_WORK` and restores it.

- Gem mirrors built by `gem install` one name at a time keep several versions
  of shared deps (prawn 2.4.0+2.5.0, prawn-icon 3.0.0+4.1.0, ...); on the target
  `gem install --local asciidoctor-pdf` then died with "Activated prawn-2.4.0 which
  does not match conflicting dependency" (user, 2026-10-05; reproduced with fake
  gems). The asciidoctor preset now writes a Gemfile and uses `--gemfile` (one
  Bundler resolution, `--reset`). Plain `GEM...` mirrors can still have this
  problem; prefer `--gemfile` for big lists. `--gemfile` mode verified only in the
  sandbox with a fake file:// index, not yet against rubygems.org.

## Conventions

- Shell: bash for build/test scripts, **POSIX sh** for `AppRun`,
  `install.sh`, `install-gems.sh` (target may lack bash… run-tests.sh needs
  bash). Keep `set -euo pipefail` (bash) / `set -eu` (sh).
- All tunables in `config.env`, overridable from the environment, and
  forwarded into the container by `build.sh` (add new vars to its list).
- Every download is checked or recorded: the Ruby tarball against the
  SHA256 from the table / ruby-lang.org index (always required);
  appimagetool/runtime against a set `_SHA256`, otherwise their hash and
  source release are recorded in build-info (`ALLOW_UNPINNED=1` default).
- Before handing anything to the user: `bash -n`/`sh -n` all scripts, run
  `tests/dev-native-build.sh` for the affected version(s), and do a
  target-like run. Report the pass/fail/warn counts.
