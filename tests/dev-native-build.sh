#!/usr/bin/env bash
# Developer harness: run the REAL build pipeline without Docker and without
# ruby-lang.org / rubygems.org, using only git access to GitHub. This is how
# the scripts were tested in a sandbox whose network only reached GitHub git.
#
#   tests/dev-native-build.sh RUBY_VERSION [--prepare-only] [build.sh env...]
#   e.g. tests/dev-native-build.sh 4.0.7
#        FORCE=appdir tests/dev-native-build.sh 3.3.4
#
# What it does differently from the real build (and why):
#   - source: git tag instead of the release tarball (tarball unreachable).
#     A git tree has no generated files, so a host ruby is needed as
#     BASERUBY (--with-baseruby) and 'make install' must not try to download
#     bundled gems (HAVE_BASERUBY=no).
#   - bundled gems: a SUBSET, built from their own git tags with 'gem build'
#     (rubygems.org unreachable). Gems whose gemspec cannot be built from
#     git (racc needs generated files) are dropped. Default subset below.
#   - AppImage: tests/mock/appimagetool-mock (no appimagetool download, no
#     FUSE): same runtime contract (APPDIR/APPIMAGE/ARGV0, per-run mount dir,
#     --appimage-extract, APPIMAGE_EXTRACT_AND_RUN, MOCK_NO_FUSE=1, no mount
#     in a user namespace). DEV_REAL_APPIMAGE=1 uses the real appimagetool
#     and runtime from downloads/ instead (appimagetool-x86_64.AppImage,
#     runtime-x86_64), when GitHub release assets are reachable.
#   - runs as root on the host with RBO_WORK=/rbo-work-<ver> (build.sh --native).
#
# Needs: git, gcc/make/autoconf, bison, host ruby >= 3.1 (BASERUBY),
# libssl/libyaml/libffi/zlib/libcrypt dev headers, patchelf >= 0.18
# (patchelf from Ubuntu 24.04 works; older ones mis-handle RUNPATH on some
# objects — build NixOS/patchelf tag 0.18.0 if in doubt), python3, strace.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
VER=${1:?usage: $0 RUBY_VERSION [--prepare-only]}
shift
PREP_ONLY=0
[ "${1:-}" = --prepare-only ] && PREP_ONLY=1

CACHE=${DEV_CACHE:-$HOME/.cache/ruby-offline-dev}
SRC=$CACHE/ruby-$VER
GEMSRC=$CACHE/gem-src
# Bundled gems to keep (others are removed from gems/bundled_gems).
# 3.3: rake + debug (debug has a C extension). 4.0: irb/reline/rdoc/fiddle/
# logger moved from default to bundled gems and are needed by irb/asciidoctor.
case $VER in
  3.*) KEEP=${DEV_BUNDLED_GEMS:-"rake debug"} ;;
  # win32ole (4.0): Windows-only, skipped by make install on Linux; kept so
  # verify sees a bundled gem that is listed but not installed, like a real build.
  # minitest: its exe has no --version and "--help" exits 1 (see run-tests).
  *)   KEEP=${DEV_BUNDLED_GEMS:-"rake debug irb reline rdoc fiddle readline logger win32ole minitest"} ;;
esac
# Ruby tag naming changed: v3_3_4 up to 3.4, v4.0.7 from 4.0.
case $VER in
  [0-3].*) TAG=v$(echo "$VER" | tr . _) ;;
  *)       TAG=v$VER ;;
esac

command -v ruby >/dev/null || { echo "host ruby needed as BASERUBY" >&2; exit 1; }
mkdir -p "$CACHE" "$GEMSRC"

# Re-prepare when the kept-gem list changes.
if [ "$(cat "$SRC/.dev-prepared" 2>/dev/null)" != "$KEEP" ]; then
  rm -rf "$SRC"
  echo ">> cloning ruby $TAG"
  git -c advice.detachedHead=false clone -q --depth 1 --branch "$TAG" https://github.com/ruby/ruby.git "$SRC"
  cd "$SRC"
  # Keep only the chosen bundled gems; build each .gem from its git tag.
  {
    grep '^#' gems/bundled_gems || true
    for g in $KEEP; do
      line=$(grep -E "^$g[[:space:]]" gems/bundled_gems || true)
      if [ -z "$line" ]; then
        case $g in
          logger) line="logger 1.7.0 https://github.com/ruby/logger" ;;  # 4.0: ensure present
          *) echo "   (no bundled gem '$g' in $VER, skipped)" >&2; continue ;;
        esac
      fi
      echo "$line"
    done
  } > gems/bundled_gems.dev
  mv gems/bundled_gems.dev gems/bundled_gems
  while read -r name ver url _; do
    case $name in ''|'#'*) continue ;; esac
    d=$GEMSRC/$name-$ver
    if [ ! -d "$d" ]; then
      echo ">> gem $name $ver"
      git -c advice.detachedHead=false clone -q --depth 1 --branch "v$ver" "$url.git" "$d" 2>/dev/null \
        || git -c advice.detachedHead=false clone -q --depth 1 --branch "$ver" "$url.git" "$d"
    fi
    # Gems released with Hoe (minitest) have no gemspec in git: write a
    # minimal one (files from Manifest.txt or git, executables from bin/).
    if ! ls "$d"/*.gemspec >/dev/null 2>&1; then
      (cd "$d" && ruby -e '
        name, ver = ARGV
        files = File.exist?("Manifest.txt") ? File.readlines("Manifest.txt", chomp: true) : `git ls-files`.split("\n")
        File.write("#{name}.gemspec", <<~S)
          Gem::Specification.new do |s|
            s.name = #{name.inspect}; s.version = #{ver.inspect}
            s.summary = "#{name} (built from git by dev-native-build.sh)"; s.authors = ["dev"]
            s.files = #{files.inspect}
            s.bindir = "bin"; s.executables = #{Dir["bin/*"].map { |f| File.basename(f) }.inspect}
          end
        S' "$name" "$ver")
    fi
    (cd "$d" && rm -f ./*.gem && gem build ./*.gemspec >/dev/null 2>&1 && cp ./*.gem "$SRC/gems/") \
      || { echo "   cannot build $name from git; dropping it" >&2
           sed -i "/^$name[[:space:]]/d" gems/bundled_gems; }
  done < gems/bundled_gems
  ./autogen.sh >/dev/null
  ruby -C . -Itool/lib -rbundled_gem -e 'Dir["gems/*.gem"].each { |g| BundledGem.unpack(g, ".bundle") }'
  printf %s "$KEEP" > .dev-prepared
fi
echo ">> source tree: $SRC"
grep -v '^#' "$SRC/gems/bundled_gems" | awk '{print "   bundled: "$1" "$2}'
[ $PREP_ONLY = 1 ] && exit 0

export RUBY_VERSION=$VER
export RBO_WORK=${RBO_WORK:-/rbo-work-$VER}
export RUBY_SRC_DIR=$SRC
if [ "${DEV_REAL_APPIMAGE:-0}" = 1 ]; then
  # Real appimagetool + type2 runtime, pre-downloaded into downloads/ (no hash
  # check here: compare them with config.env yourself).
  export APPIMAGETOOL=$HERE/downloads/appimagetool-x86_64.AppImage
  export APPIMAGE_RUNTIME=$HERE/downloads/runtime-x86_64
  for f in "$APPIMAGETOOL" "$APPIMAGE_RUNTIME"; do
    [ -f "$f" ] || { echo "DEV_REAL_APPIMAGE=1 needs $f" >&2; exit 1; }
  done
  chmod +x "$APPIMAGETOOL"
else
  export APPIMAGETOOL=$HERE/tests/mock/appimagetool-mock
fi
export MAKE_INSTALL_EXTRA="HAVE_BASERUBY=no"
export RUBY_CONFIGURE_EXTRA="--with-baseruby=$(command -v ruby) ${RUBY_CONFIGURE_EXTRA:-}"
export BASE_IMAGE="dev-native($( . /etc/os-release; echo "$ID-$VERSION_ID"))"
mkdir -p "$RBO_WORK"
exec "$HERE/build.sh" --native
