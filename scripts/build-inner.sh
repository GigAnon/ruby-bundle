#!/usr/bin/env bash
# Inner build: runs inside the build container (or natively with --native).
# Steps are stamped in $RBO_WORK/stamps and resumable. Running a step
# invalidates the stamps of every later step.
#   FORCE=step[,step...]  rerun those steps (and everything after)
#   FORCE=all             rerun everything
set -euo pipefail

RBO_SRC=${RBO_SRC:?}
RBO_DIST=${RBO_DIST:?}
# shellcheck source=../config.env
. "$RBO_SRC/config.env"

STEPS=(fetch extract configure compile install appdir libs verify appimage fixture package selftest)

W=$RBO_WORK
LOGS=$W/logs
STAMPS=$W/stamps
DL=$W/downloads
BUILD=$W/build
DESTDIR=$W/destdir
APPDIR=$W/AppDir
OUT=$W/out
JOBS=${JOBS:-$(nproc 2>/dev/null || echo 2)}
SRCDIR=${RUBY_SRC_DIR:-$W/src/ruby-$RUBY_VERSION}
SELFTEST_DIR=/tmp/rbo-selftest
mkdir -p "$LOGS" "$STAMPS" "$DL" "$OUT" "$RBO_DIST"

if [ "${KEEP_LOGS:-0}" != 1 ]; then rm -f "$LOGS"/*; fi
# stale failure logs go; the self-test report stays (its step may be stamped)
find "$RBO_DIST/logs" -mindepth 1 ! -name selftest-report.txt -delete 2>/dev/null || true

msg() { printf '\n>> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

current_step=""
on_exit() {
  rc=$?
  if [ $rc -ne 0 ]; then
    mkdir -p "$RBO_DIST/logs"
    cp -a "$LOGS"/. "$RBO_DIST/logs/" 2>/dev/null || true
    [ -f "$SELFTEST_DIR/report.txt" ] && cp "$SELFTEST_DIR/report.txt" "$RBO_DIST/logs/selftest-report.txt"
    echo
    echo "BUILD FAILED in step '${current_step:-?}' (exit $rc)."
    if [ -n "$current_step" ] && [ -f "$LOGS/$current_step.log" ]; then
      echo "---- last 40 lines of $current_step.log"
      tail -n 40 "$LOGS/$current_step.log"
    fi
    echo "Logs copied to dist/logs/ - send them back."
  fi
  if [ -n "${CHOWN_TO:-}" ]; then chown -R "$CHOWN_TO" "$RBO_DIST" 2>/dev/null || true; fi
  exit $rc
}
trap on_exit EXIT

forced() {
  case ",${FORCE:-}," in *",all,"*|*",$1,"*) return 0 ;; esac
  return 1
}

invalidate_after() {
  local found=0 s
  for s in "${STEPS[@]}"; do
    if [ $found = 1 ]; then rm -f "$STAMPS/$s"; fi
    [ "$s" = "$1" ] && found=1
  done
  return 0
}

# A stamp is only valid while the step'"'"'s output in dist/ still exists
# (dist/ may have been cleaned or switched to another Ruby version).
output_missing() {
  case $1 in
    package) [ ! -f "$RBO_DIST/$DIST_NAME.tar" ] ;;
    selftest) [ "${SKIP_SELFTEST:-0}" != 1 ] && [ ! -f "$W/selftest-report.txt" ] ;;
    *) return 1 ;;
  esac
}

run_step() {
  local s=$1
  if [ -f "$STAMPS/$s" ] && output_missing "$s"; then
    echo ">> $s: stamp found but output missing in dist/, redoing"
    rm -f "$STAMPS/$s"
  fi
  if [ -f "$STAMPS/$s" ] && ! forced "$s"; then
    echo ">> $s: done (stamp), skipping"
    if [ "$s" = selftest ] && [ -f "$W/selftest-report.txt" ]; then   # this version's report
      mkdir -p "$RBO_DIST/logs"; cp "$W/selftest-report.txt" "$RBO_DIST/logs/selftest-report.txt"
    fi
    return 0
  fi
  current_step=$s
  rm -f "$STAMPS/$s"
  invalidate_after "$s"
  msg "$s (log: logs/$s.log)"
  local t0=$SECONDS
  # Subshell with errexit; NOT inside '||' (bash would disable -e there).
  local rc
  set +e
  ( set -euo pipefail; "step_$s" ) > "$LOGS/$s.log" 2>&1
  rc=$?
  set -e
  if [ $rc -ne 0 ]; then echo "   step $s failed"; return $rc; fi
  touch "$STAMPS/$s"
  echo "   ok ($((SECONDS - t0))s)"
  current_step=""
}

sha_check() { # file expected-sha name
  local got
  got=$(sha256sum "$1" | cut -d' ' -f1)
  if [ -z "$2" ]; then
    echo "UNPINNED $3 sha256=$got"
    echo "$3 $got" >> "$W/pins-unpinned.txt"
    if [ "$ALLOW_UNPINNED" != 1 ]; then
      die "$3 has no pinned SHA256 in config.env. Computed: $got
Set ${3}_SHA256=$got in config.env (after checking it), or ALLOW_UNPINNED=1."
    fi
  elif [ "$got" != "$2" ]; then
    die "$3: SHA256 mismatch: got $got expected $2"
  else
    echo "$3 sha256 ok"
  fi
}

fetch() { # url dest   (records where the file came from in DEST.source)
  local f=$2 base src
  base=$(basename "$f")
  if [ -f "$RBO_SRC/downloads/$base" ]; then
    echo "using local downloads/$base"
    cp "$RBO_SRC/downloads/$base" "$f"
    echo "local downloads/$base" > "$f.source"
    return 0
  fi
  # Reuse a cached file only if it came from the same URL.
  if [ -f "$f" ] && [ "$(head -1 "$f.source" 2>/dev/null | cut -d' ' -f1)" = "$1" ]; then
    echo "cached $base ($(cat "$f.source"))"; return 0
  fi
  src=$1
  case $1 in
    */releases/latest/*)
      # GitHub "latest": record the release it redirects to (first hop).
      src="$1 -> $(curl -fsS --retry 3 -o /dev/null -w '%{redirect_url}' "$1" || echo '?')" ;;
  esac
  echo "downloading $src"
  curl -fL --retry 3 -o "$f.part" "$1"
  mv "$f.part" "$f"
  echo "$src" > "$f.source"
}

# --------------------------------------------------------------------------
step_fetch() {
  rm -f "$W/pins-unpinned.txt"
  if [ -z "${RUBY_SRC_DIR:-}" ]; then
    fetch "$RUBY_URL" "$DL/ruby-$RUBY_VERSION.tar.gz"
    # The Ruby tarball is never accepted unpinned (ALLOW_UNPINNED is for the
    # AppImage tools): its SHA256 comes from config.env or the release index.
    [ -n "$RUBY_SHA256" ] || die "no SHA256 for ruby-$RUBY_VERSION.tar.gz (not in config.env, release index unreadable).
Computed: $(sha256sum "$DL/ruby-$RUBY_VERSION.tar.gz" | cut -d' ' -f1)
Check it against https://www.ruby-lang.org/en/downloads/releases/ and pass RUBY_SHA256=..."
    sha_check "$DL/ruby-$RUBY_VERSION.tar.gz" "$RUBY_SHA256" RUBY
  else
    echo "RUBY_SRC_DIR=$RUBY_SRC_DIR (source tree supplied, no download)"
  fi
  if [ -z "${APPIMAGETOOL:-}" ]; then
    fetch "$APPIMAGETOOL_URL" "$DL/appimagetool-x86_64.AppImage"
    sha_check "$DL/appimagetool-x86_64.AppImage" "$APPIMAGETOOL_SHA256" APPIMAGETOOL
    fetch "$RUNTIME_URL" "$DL/runtime-x86_64"
    sha_check "$DL/runtime-x86_64" "$RUNTIME_SHA256" RUNTIME
    chmod +x "$DL/appimagetool-x86_64.AppImage"
  else
    echo "APPIMAGETOOL=$APPIMAGETOOL (supplied, no download)"
  fi
}

step_extract() {
  if [ -n "${RUBY_SRC_DIR:-}" ]; then echo "using $RUBY_SRC_DIR"; return 0; fi
  rm -rf "$W/src"; mkdir -p "$W/src"
  tar -xzf "$DL/ruby-$RUBY_VERSION.tar.gz" -C "$W/src"
  [ -x "$SRCDIR/configure" ] || die "no configure in $SRCDIR"
}

step_configure() {
  rm -rf "$BUILD"; mkdir -p "$BUILD"
  cd "$BUILD"
  # JIT explicit either way, so the result does not depend on whether rustc
  # happens to be installed (configure ignores the option it does not know:
  # --disable-zjit on 3.x).
  local jit="--disable-yjit --disable-zjit"
  if [ "${ENABLE_YJIT:-0}" = 1 ]; then jit="--enable-yjit --disable-zjit"; fi
  # Flags follow Homebrew's portable-ruby (--enable-load-relative, no gmp,
  # no docs) with one difference: extensions stay shared objects
  # (no --with-static-linked-ext) so their library deps can be bundled and
  # checked like everything else. libruby is static (default, --disable-shared):
  # nothing to relocate, faster interpreter; native gems built by the mirror
  # tool resolve the C API from the ruby executable.
  "$SRCDIR/configure" \
    --prefix="$RBO_PREFIX" \
    --enable-load-relative \
    --disable-shared \
    --disable-install-doc \
    --disable-install-rdoc \
    --without-gmp \
    --with-out-ext=win32,win32ole \
    $jit \
    ${RUBY_CONFIGURE_EXTRA:-}
  grep -E '^(LIBRUBY|ENABLE_SHARED|LIBRUBY_RELATIVE|configure_args) ' Makefile || true
}

step_compile() {
  cd "$BUILD"
  make -j"$JOBS"
  ./miniruby -v
  # Every extension we promise must have been built.
  local missing=0 e
  for e in openssl psych fiddle zlib io/console ripper socket digest etc pty date_core json/ext/parser; do
    # (fiddle moved to the bundled gems in Ruby 4.0: search the whole tree)
    if ! find "$BUILD" -path "*/$e.so" | grep -q .; then
      echo "MISSING extension: $e"; missing=1
    fi
  done
  [ -f "$BUILD/ext/openssl/mkmf.log" ] && tail -5 "$BUILD/ext/openssl/mkmf.log" || true
  [ $missing = 0 ] || die "required extensions were not built (see configure/compile logs)"
}

step_install() {
  cd "$BUILD"
  rm -rf "$DESTDIR"
  make install DESTDIR="$DESTDIR" ${MAKE_INSTALL_EXTRA:-}
  ls -la "$(inst_root)/bin"
}

# Where 'make install' put the tree. Ruby 3.x: DESTDIR + prefix. Ruby >= 4.0
# with --enable-load-relative sets prefix to "/." and installs at DESTDIR's
# root (nothing of the prefix is baked in any more).
inst_root() {
  if [ -x "$DESTDIR$RBO_PREFIX/bin/ruby" ]; then echo "$DESTDIR$RBO_PREFIX"
  elif [ -x "$DESTDIR/bin/ruby" ]; then echo "$DESTDIR"
  else die "no bin/ruby under $DESTDIR"; fi
}

step_appdir() {
  local abi=$RUBY_ABI f
  rm -rf "$APPDIR"
  mkdir -p "$APPDIR/usr"
  cp -a "$(inst_root)/." "$APPDIR/usr/"
  cd "$APPDIR"
  # libruby-static.a stays: mkmf links its conftest programs against it, so
  # the gem mirror tool needs it to compile native gems against this bundle.
  # Debug info stripped (size). pkgconfig files only carry build paths.
  [ "${KEEP_DEBUG:-0}" = 1 ] || strip --strip-debug usr/lib/libruby-static.a
  rm -rf usr/lib/pkgconfig
  [ -d "usr/lib/ruby/$abi" ] || die "usr/lib/ruby/$abi missing (RUBY_ABI wrong?)"

  # Absolute shebangs (#!<prefix>/bin/ruby) -> '#!/usr/bin/env ruby'. The
  # launcher runs every script with 'ruby -x', so the shebang only matters if
  # someone executes the file directly with the bundle's bin dir in PATH.
  echo "--- shebang rewrites"
  while IFS= read -r -d '' f; do
    if head -c 2 "$f" 2>/dev/null | grep -q '^#!' && head -n1 "$f" | grep -qF "$RBO_PREFIX"; then
      echo "  $f: $(head -n1 "$f")"
      sed -i '1s|^#!.*$|#!/usr/bin/env ruby|' "$f"
    fi
  done < <(find usr -type f -print0)

  # Default-gem executables whose 'require_relative "../lib/x"' points into
  # the gem dir although the library lives in rubylibdir (seen with
  # syntax_suggest when building from git): use a plain require.
  for f in usr/lib/ruby/gems/$abi/gems/*/exe/*; do
    [ -f "$f" ] || continue
    rel=$(sed -n 's/^require_relative "\.\.\/lib\/\(.*\)"$/\1/p' "$f" | head -1)
    [ -n "$rel" ] || continue
    if [ ! -e "$(dirname "$f")/../lib/$rel.rb" ] && [ -e "usr/lib/ruby/$abi/$rel.rb" ]; then
      echo "fix require_relative in $f -> require \"$rel\""
      sed -i "s|^require_relative \"\.\./lib/$rel\"$|require \"$rel\"|" "$f"
    fi
  done

  # reline (irb's line editor) dlopen()s curses by unversioned name
  # (libncursesw.so ...) through fiddle. Ship ncursesw + tinfo so the host's
  # copies are never loaded; fiddle.so's RUNPATH makes dlopen find them.
  local n p
  for n in libncursesw.so.6 libtinfo.so.6; do
    p=$(ldconfig -p | awk -v n="$n" '$1 == n && /x86-64/ {print $NF; exit}')
    if [ -n "$p" ]; then cp -L "$p" "usr/lib/$n"; echo "curses: $n <- $p"
    else echo "WARNING: $n not found on build host (irb falls back to no terminfo)"; fi
  done
  [ -f usr/lib/libncursesw.so.6 ] && ln -sf libncursesw.so.6 usr/lib/libncursesw.so

  # Launcher + AppImage metadata
  sed -e "s|@RUBY_VERSION@|$RUBY_VERSION|g" -e "s|@RUBY_ABI@|$abi|g" \
      "$RBO_SRC/appdir/AppRun" > AppRun
  chmod 755 AppRun
  cp "$RBO_SRC/appdir/ruby-offline.desktop" "$RBO_SRC/appdir/ruby-offline.svg" .
  ln -sf ruby-offline.svg .DirIcon
  mkdir -p usr/share/applications usr/share/icons/hicolor/scalable/apps
  cp ruby-offline.desktop usr/share/applications/
  cp ruby-offline.svg usr/share/icons/hicolor/scalable/apps/

  install -D -m 644 "$RBO_SRC/appdir/operating_system.rb" \
    "usr/lib/ruby/$abi/rubygems/defaults/operating_system.rb"

  # OpenSSL: CA bundle, minimal config, provider modules.
  mkdir -p usr/ssl/certs
  echo "Empty on purpose: SSL_CERT_DIR points here so OpenSSL never reads the host's cert dir." > usr/ssl/certs/README
  cp "$RBO_SRC/appdir/openssl.cnf" usr/ssl/openssl.cnf
  if [ -f /etc/ssl/certs/ca-certificates.crt ]; then
    cp /etc/ssl/certs/ca-certificates.crt usr/ssl/cert.pem
  else
    echo "WARNING: no CA bundle on build host; usr/ssl/cert.pem missing"
  fi
  local crypto moddir
  crypto=$(ldd "usr/lib/ruby/$abi/x86_64-linux/openssl.so" | awk '/libcrypto/ {print $3}')
  echo "libcrypto: $crypto"
  moddir=$(strings "$crypto" 2>/dev/null | sed -n 's/^MODULESDIR: "\(.*\)"$/\1/p' | head -1)
  echo "OpenSSL MODULESDIR: ${moddir:-?}"
  if [ -n "$moddir" ] && [ -d "$moddir" ]; then
    mkdir -p usr/lib/ossl-modules
    cp -L "$moddir"/*.so usr/lib/ossl-modules/ 2>/dev/null || true
  fi

  mkdir -p usr/share/ruby-offline
  cp "$RBO_SRC/scripts/precompile_gem.rb" "$RBO_SRC/scripts/bundle_libs.py" usr/share/ruby-offline/
  write_build_info
}

write_build_info() {
  local bi="$APPDIR/usr/share/ruby-offline/build-info.txt" glibc_build _s
  glibc_build=$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}')
  {
    echo "ruby-version: $RUBY_VERSION"
    echo "ruby-abi: $RUBY_ABI"
    echo "ruby-source: $( [ -n "${RUBY_SRC_DIR:-}" ] && echo "tree $RUBY_SRC_DIR" || echo "$RUBY_URL sha256=$RUBY_SHA256")"
    echo "base-image: $BASE_IMAGE"
    echo "build-host: $( . /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-?}") glibc ${glibc_build:-?}"
    echo "build-date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "build-paths: $RBO_PREFIX $W"
    echo "libruby: static (--disable-shared), extensions shared, --enable-load-relative"
    echo "yjit: $( [ "${ENABLE_YJIT:-0}" = 1 ] && echo enabled || echo disabled)"
    [ -f "$W/pins-unpinned.txt" ] && sed 's/^/unpinned: /' "$W/pins-unpinned.txt"
    for _s in "$DL"/*.source; do
      [ -f "$_s" ] && echo "download: $(basename "$_s" .source) $(cat "$_s")"
    done
  } > "$bi"
  cat "$bi"
}

step_libs() {
  local strip=--strip
  [ "${KEEP_DEBUG:-0}" = 1 ] && strip=""
  python3 "$RBO_SRC/scripts/bundle_libs.py" bundle "$APPDIR" $strip -v
  ls -la "$APPDIR/usr/lib"
}

step_verify() {
  cd "$APPDIR"
  python3 "$RBO_SRC/scripts/bundle_libs.py" verify "$APPDIR"
  local g
  g=$(python3 "$RBO_SRC/scripts/bundle_libs.py" glibc "$APPDIR" -v)
  echo "highest GLIBC symbol version required: $g"
  sed -i '/^min-glibc:/d' usr/share/ruby-offline/build-info.txt
  echo "min-glibc: ${g%%	*}" >> usr/share/ruby-offline/build-info.txt
  sed -i '/^openssl:/d; /^libyaml:/d; /^rubygems:/d' usr/share/ruby-offline/build-info.txt
  env -i PATH=/usr/bin:/bin HOME=/tmp "$APPDIR/AppRun" -ropenssl -ryaml -rfiddle -e '
    puts "openssl: #{OpenSSL::OPENSSL_LIBRARY_VERSION} (bundled)", "libyaml: #{Psych::LIBYAML_VERSION}",
         "rubygems: #{Gem::VERSION}, bundler: #{Gem::Specification.find_by_name("bundler").version}"' \
    >> usr/share/ruby-offline/build-info.txt

  echo "--- files still containing build paths ($RBO_PREFIX, $W)"
  local f n_text=0 n_bin=0 bad=0
  : > "$LOGS/build-paths.txt"
  while IFS= read -r f; do
    if grep -qI . "$f"; then
      n_text=$((n_text+1)); echo "text   $f" >> "$LOGS/build-paths.txt"
      if head -n1 "$f" | grep -q "^#!.*\($RBO_PREFIX\|$W\)"; then
        echo "BAD shebang: $f"; bad=1
      fi
    else
      n_bin=$((n_bin+1)); echo "binary $f" >> "$LOGS/build-paths.txt"
      strings "$f" | grep -F -e "$RBO_PREFIX" -e "$W" | head -3 | sed 's/^/         /' >> "$LOGS/build-paths.txt"
    fi
  done < <(grep -rlF -e "$RBO_PREFIX" -e "$W" usr AppRun 2>/dev/null || true)
  cat "$LOGS/build-paths.txt"
  echo "text files: $n_text, binary files: $n_bin (run-time use is checked by run-tests.sh)"
  [ $bad = 0 ] || die "absolute build-path shebangs left"

  echo "--- bundled gems installed?"
  # Windows-only bundled gems: configure excludes them (--with-out-ext) and
  # 'make install' skips them on Linux, so they are expected to be absent.
  local want missing_gems="" windows_only=" win32ole "
  want=$(sed -n 's/^\([a-z0-9_-]*\)[[:space:]]\+\([0-9][^[:space:]]*\).*/\1-\2/p' "$SRCDIR/gems/bundled_gems")
  for g in $want; do
    if [ -d "usr/lib/ruby/gems/$RUBY_ABI/gems/$g" ]; then echo "  ok $g"
    elif [ "${windows_only#* ${g%-*} }" != "$windows_only" ]; then echo "  skip $g (Windows only)"
    else echo "  MISSING $g"; missing_gems="$missing_gems $g"; fi
  done
  [ -z "$missing_gems" ] || die "bundled gems not installed:$missing_gems (see install.log 'skipped bundled gems')"

  echo "--- smoke test from a moved copy"
  rm -rf /tmp/rbo-smoke; mkdir -p /tmp/rbo-smoke
  cp -a "$APPDIR" "/tmp/rbo-smoke/moved copy"
  env -i HOME=/tmp/rbo-smoke PATH=/usr/bin:/bin "/tmp/rbo-smoke/moved copy/AppRun" -e '
    require "openssl"; require "psych"; require "fiddle"; require "zlib"
    puts RUBY_DESCRIPTION, RbConfig.ruby, OpenSSL::OPENSSL_LIBRARY_VERSION,
         Psych::LIBYAML_VERSION, Zlib.zlib_version
    abort "RbConfig.ruby not in moved copy" unless RbConfig.ruby.start_with?("/tmp/rbo-smoke/moved copy/")'
  "/tmp/rbo-smoke/moved copy/AppRun" gem list
  rm -rf /tmp/rbo-smoke
}

step_appimage() {
  local tool runtime stub=$W/stub-bin
  mkdir -p "$stub"
  if ! command -v desktop-file-validate >/dev/null 2>&1; then
    printf '#!/bin/sh\nexit 0\n' > "$stub/desktop-file-validate"; chmod +x "$stub/desktop-file-validate"
  fi
  rm -f "$OUT/$APPIMAGE_NAME"
  if [ -n "${APPIMAGETOOL:-}" ]; then
    tool=$APPIMAGETOOL; runtime=${APPIMAGE_RUNTIME:-}
  else
    tool=$DL/appimagetool-x86_64.AppImage; runtime=$DL/runtime-x86_64
  fi
  # appimagetool runs extract-and-run: give it a private TMPDIR (its
  # appimage_extracted_* dir would otherwise stay in /tmp).
  rm -rf "$W/tmp-appimagetool"; mkdir -p "$W/tmp-appimagetool"
  ARCH=x86_64 APPIMAGE_EXTRACT_AND_RUN=1 PATH="$stub:$PATH" TMPDIR="$W/tmp-appimagetool" \
    "$tool" ${runtime:+--runtime-file "$runtime"} "$APPDIR" "$OUT/$APPIMAGE_NAME"
  rm -rf "$W/tmp-appimagetool"
  chmod +x "$OUT/$APPIMAGE_NAME"
  ls -la "$OUT/$APPIMAGE_NAME"
}

# A tiny native gem (C extension linked against zlib, with a pure-Ruby
# dependency and an executable) put through the mirror tool. It is shipped
# as selftest-gem-mirror.tar so run-tests.sh can check offline 'gem install'
# of a precompiled native gem on the target without any user gem list.
step_fixture() {
  local fx=$W/fixture
  rm -rf "$fx"; mkdir -p "$fx"
  cp -a "$RBO_SRC/tests/fixture-gems/." "$fx/"
  local ruby="$APPDIR/AppRun"
  (cd "$fx/rbo_selftest_pure" && "$ruby" gem build rbo_selftest_pure.gemspec)
  (cd "$fx/rbo_selftest_ext" && "$ruby" gem build rbo_selftest_ext.gemspec)
  rm -rf "$W/mirrors/selftest"
  bash "$RBO_SRC/scripts/gem-mirror-inner.sh" --appdir "$APPDIR" --work "$W" \
    --name selftest --plain-name --out "$OUT" \
    --local-gem "$fx/rbo_selftest_pure/rbo_selftest_pure-1.0.0.gem" \
    --local-gem "$fx/rbo_selftest_ext/rbo_selftest_ext-1.0.0.gem"
  ls -la "$OUT/gem-mirror-selftest.tar"
}

step_package() {
  local stage=$OUT/$DIST_NAME
  rm -rf "$stage"; mkdir -p "$stage"
  cp "$OUT/$APPIMAGE_NAME" "$stage/"
  cp "$RBO_SRC/dist-files/install.sh" "$RBO_SRC/dist-files/run-tests.sh" "$stage/"
  cp "$RBO_SRC/dist-files/README-offline.txt" "$stage/README.txt"
  cp "$OUT/gem-mirror-selftest.tar" "$stage/selftest-gem-mirror.tar"
  cp "$APPDIR/usr/share/ruby-offline/build-info.txt" "$stage/"
  chmod +x "$stage"/*.sh "$stage/$APPIMAGE_NAME"
  (cd "$stage" && sha256sum "$APPIMAGE_NAME" selftest-gem-mirror.tar > SHA256SUMS)
  tar -C "$OUT" -cf "$RBO_DIST/$DIST_NAME.tar" "$DIST_NAME"
  (cd "$RBO_DIST" && sha256sum "$DIST_NAME.tar" > "$DIST_NAME.tar.sha256")
  ls -la "$RBO_DIST"
}

step_selftest() {
  if [ "${SKIP_SELFTEST:-0}" = 1 ]; then echo "skipped (SKIP_SELFTEST=1)"; return 0; fi
  rm -rf "$SELFTEST_DIR"; mkdir -p "$SELFTEST_DIR"
  tar -C "$SELFTEST_DIR" -xf "$RBO_DIST/$DIST_NAME.tar"
  local rc=0
  (cd "$SELFTEST_DIR/$DIST_NAME" && ./run-tests.sh --report "$SELFTEST_DIR/report.txt") || rc=$?
  mkdir -p "$RBO_DIST/logs"
  cp "$SELFTEST_DIR/report.txt" "$RBO_DIST/logs/selftest-report.txt"
  cp "$SELFTEST_DIR/report.txt" "$W/selftest-report.txt"
  return $rc
}

for s in "${STEPS[@]}"; do
  run_step "$s"
done
echo
echo "$RUBY_VERSION" > "$RBO_DIST/.last-ruby-version"   # default for make-gem-mirror.sh
echo "DONE: ${RBO_DIST_SHOWN:-$RBO_DIST}/$DIST_NAME.tar"
echo "Self-test report: dist/logs/selftest-report.txt"
