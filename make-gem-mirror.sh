#!/usr/bin/env bash
# Make (or extend) an offline gem mirror for the Ruby bundle built by build.sh.
# Run on the ONLINE machine after build.sh. Native gems are compiled here,
# in the build container, against the bundled ruby, and shipped precompiled:
# the target needs no compiler.
#
#   ./make-gem-mirror.sh [-n NAME] GEM[:VERSION]...      e.g.  asciidoctor
#   ./make-gem-mirror.sh [-n NAME] --gemfile path/to/Gemfile   (+ Gemfile.lock)
#   ./make-gem-mirror.sh [-n NAME] --local-gem my.gem ...      private .gem files
#   ./make-gem-mirror.sh -n NAME --reset ...            start NAME from scratch
#   ./make-gem-mirror.sh --list                         list mirrors in the volume
#
# Mirrors accumulate: running again with more gems adds them to NAME
# (default: "default"). Output: the whole mirror as
#   dist/gem-mirror-NAME-ruby-VERSION-YYYYMMDDTHHMMSSZ.tar  (UTC creation time)
# Copy it to the target and run:  tar xf gem-mirror-...tar &&
#                                 gem-mirror-.../install-gems.sh
# (the directory inside has the same name as the archive).
#
# Ruby version: that of the last successful ./build.sh, unless RUBY_VERSION
# is set. Gems that need system -dev packages to compile (pg -> libpq-dev, ...):
#   MIRROR_APT_PACKAGES="libpq-dev" ./make-gem-mirror.sh pg
# Their runtime libraries are vendored into the precompiled gem.
#   ./make-gem-mirror.sh --native ...   run on this host (no container)
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# Default Ruby version: the one of the last successful ./build.sh (a mirror
# must match the bundle's Ruby x.y); RUBY_VERSION=... overrides.
if [ -z "${RUBY_VERSION:-}" ] && [ -s "$HERE/dist/.last-ruby-version" ]; then
  RUBY_VERSION=$(cat "$HERE/dist/.last-ruby-version")
  echo ">> Ruby $RUBY_VERSION (last build; set RUBY_VERSION to choose another)" >&2
fi
. "$HERE/config.env"
DOCKER=${DOCKER:-docker}

name=default native=0 reset=0 list=0
args=() mounts=()
for a in "$@"; do if [ "$a" = --native ]; then native=1; fi; done
while [ $# -gt 0 ]; do
  case $1 in
    -n|--name) name=$2; shift 2 ;;
    --native) native=1; shift ;;
    --reset) reset=1; shift ;;
    --list) list=1; shift ;;
    --gemfile)
      gf=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
      [ -f "$gf" ] || { echo "no such Gemfile: $2" >&2; exit 1; }
      if [ $native = 1 ]; then args+=(--gemfile "$gf")
      else mounts+=(-v "$(dirname "$gf"):/rbo-in/gemfile:ro"); args+=(--gemfile "/rbo-in/gemfile/$(basename "$gf")"); fi
      shift 2 ;;
    --local-gem)
      lf=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
      [ -f "$lf" ] || { echo "no such file: $2" >&2; exit 1; }
      if [ $native = 1 ]; then args+=(--local-gem "$lf")
      else i=${#mounts[@]}; mounts+=(-v "$lf:/rbo-in/local$i/$(basename "$lf"):ro"); args+=(--local-gem "/rbo-in/local$i/$(basename "$lf")"); fi
      shift 2 ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
case $name in *[!A-Za-z0-9._-]*|"") echo "bad mirror name: $name" >&2; exit 2 ;; esac
mkdir -p "$HERE/dist"

inner=$(cat <<'EOF'
set -euo pipefail
if [ "$LIST" = 1 ]; then ls -1 "$RBO_WORK/mirrors" 2>/dev/null || echo "(none)"; exit 0; fi
if [ -n "${MIRROR_APT_PACKAGES:-}" ]; then
  apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $MIRROR_APT_PACKAGES
fi
[ "$RESET" = 1 ] && rm -rf "$RBO_WORK/mirrors/$NAME"
bash "$RBO_SRC/scripts/gem-mirror-inner.sh" --appdir "$RBO_WORK/AppDir" --work "$RBO_WORK" \
  --out "$RBO_DIST" --name "$NAME" "$@"
[ -n "${CHOWN_TO:-}" ] && chown "$CHOWN_TO" "$RBO_DIST"/gem-mirror-"$NAME"-ruby-*.tar || true
EOF
)

if [ $native = 1 ]; then
  export RBO_SRC=$HERE RBO_DIST=$HERE/dist RBO_WORK NAME=$name RESET=$reset LIST=$list
  exec bash -c "$inner" inner "${args[@]}"
fi

chown_to=""
"$DOCKER" --version 2>/dev/null | grep -qi podman || chown_to="$(id -u):$(id -g)"
envs=(-e "RBO_SRC=/rbo-src" -e "RBO_DIST=/rbo-dist" -e "RBO_DIST_SHOWN=$HERE/dist" -e "RBO_WORK=$RBO_WORK" -e "NAME=$name"
      -e "RESET=$reset" -e "LIST=$list" -e "CHOWN_TO=$chown_to")
for v in MIRROR_APT_PACKAGES http_proxy https_proxy no_proxy HTTP_PROXY HTTPS_PROXY NO_PROXY; do
  if [ -n "${!v:-}" ]; then envs+=(-e "$v=${!v}"); fi
done
exec "$DOCKER" run --rm -v "$VOLUME:$RBO_WORK" -v "$HERE:/rbo-src:ro" -v "$HERE/dist:/rbo-dist" \
  "${mounts[@]}" "${envs[@]}" "$BUILDER_IMAGE" bash -c "$inner" inner "${args[@]}"
