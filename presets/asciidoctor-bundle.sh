#!/usr/bin/env bash
# Gem bundle (gem mirror) for the Asciidoctor toolchain, from the gem list in
# presets/asciidoctor-202502.1.json. Versions in that file are NOT pinned:
# only the gem names are used, so the newest releases that fit the bundle's
# Ruby are mirrored. Run on the ONLINE machine after ./build.sh.
#
#   presets/asciidoctor-bundle.sh [options] [-- extra make-gem-mirror.sh args]
#
#   -l, --list FILE   gem list (default: asciidoctor-202502.1.json next to this script)
#   -n, --name NAME   mirror name (default: asciidoctor)
#   --no-native       skip the gems with C extensions (mathematical,
#                     asciidoctor-mathematical, prawn-gmagick) and their -dev packages
#   --print           only print the gem names, then exit
#   --native          passed to make-gem-mirror.sh (run on this host, no container;
#                     then install the -dev packages listed below yourself)
#
# Environment: RUBY_VERSION (default: Ruby of the last build), RBO_WORK,
# MIRROR_APT_PACKAGES (appended to the packages needed by the native gems).
# Output: dist/gem-mirror-asciidoctor-ruby-<ver>-<UTC time>.tar
#
# NOT in the bundle (the JSON "deps" are not gems): java (asciidoctor-diagram
# plantuml/batik/ditaa), graphicsmagick (prawn-gmagick uses its shared libs,
# which are vendored; the gm tool is not needed), pandoc. Provide them on the target.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$HERE")
list=$HERE/asciidoctor-202502.1.json name=asciidoctor native=1 print=0 pass=()
while [ $# -gt 0 ]; do
  case $1 in
    -l|--list) list=$2; shift 2 ;;
    -n|--name) name=$2; shift 2 ;;
    --no-native) native=0; shift ;;
    --print) print=1; shift ;;
    --native) pass+=(--native); shift ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    --) shift; pass+=("$@"); break ;;
    *) echo "unknown option $1 (see --help)" >&2; exit 2 ;;
  esac
done
[ -f "$list" ] || { echo "no such file: $list" >&2; exit 1; }

# "Ruby/<name>-<version>.gem" -> <name>  (no jq needed; the version is dropped)
mapfile -t gems < <(grep -o '"Ruby/[^"]*\.gem"' "$list" | tr -d '"' \
  | sed -e 's|^Ruby/||' -e 's|\.gem$||' -e 's|-[0-9][0-9A-Za-z._]*$||')
[ "${#gems[@]}" -gt 0 ] || { echo "no gems found in $list" >&2; exit 1; }

nativegems=" mathematical asciidoctor-mathematical prawn-gmagick "
sel=()
for g in "${gems[@]}"; do
  if [ "$native" = 0 ] && [[ $nativegems == *" $g "* ]]; then continue; fi
  sel+=("$g")
done
if [ "$print" = 1 ]; then printf '%s\n' "${sel[@]}"; exit 0; fi

if [ "$native" = 1 ] && [[ " ${pass[*]:-} " != *" --native "* ]]; then
  # (with --native nothing is apt-installed: install these on this host yourself)
  # build tools + headers for mathematical (lasem/mtex2MML) and prawn-gmagick
  apt="build-essential pkg-config cmake bison flex libglib2.0-dev libcairo2-dev \
libpango1.0-dev libgdk-pixbuf2.0-dev libxml2-dev libpng-dev libffi-dev libgraphicsmagick1-dev"
  export MIRROR_APT_PACKAGES="$apt ${MIRROR_APT_PACKAGES:-}"
fi
echo ">> ${#sel[@]} gems, unpinned: ${sel[*]}" >&2
exec "$ROOT/make-gem-mirror.sh" -n "$name" ${pass[@]+"${pass[@]}"} "${sel[@]}"
