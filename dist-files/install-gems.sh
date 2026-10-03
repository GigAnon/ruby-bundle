#!/bin/sh
# Install gems from this offline mirror into the ruby-offline gem home.
#
#   ./install-gems.sh                 install everything listed in requested.txt
#   ./install-gems.sh GEM [GEM...]    install only these (dependencies come
#                                     from the mirror too)
# Options:
#   --ruby PATH   the ruby-offline launcher (default: $RUBY_OFFLINE,
#                 'ruby-offline' in PATH, then ~/.local/bin/ruby-offline)
#   --bin DIR     where to link gem executables (default ~/.local/bin)
#   --no-link     do not create executable links
#   --all         install every .gem file in the mirror (all versions)
#
# Gems go to $RUBY_OFFLINE_GEM_HOME (default ~/.local/share/ruby-offline/gems/<abi>).
# For a Bundler project: install here first, then in the project run
#   bundle install --local
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
L=${RUBY_OFFLINE:-} BIN="" LINK=1 ALL=0
while [ $# -gt 0 ]; do
  case $1 in
    --ruby) L=$2; shift 2 ;;
    --bin) BIN=$2; shift 2 ;;
    --no-link) LINK=0; shift ;;
    --all) ALL=1; shift ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    --) shift; break ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
if [ -z "$L" ]; then
  L=$(command -v ruby-offline 2>/dev/null || true)
  [ -z "$L" ] && [ -x "$HOME/.local/bin/ruby-offline" ] && L=$HOME/.local/bin/ruby-offline
fi
[ -n "$L" ] || { echo "ruby-offline not found: install the bundle first or pass --ruby PATH" >&2; exit 1; }

cd "$HERE/gems"
if [ $# -gt 0 ]; then
  for g in "$@"; do
    name=${g%%:*}; ver=""
    [ "$name" != "$g" ] && ver=${g#*:}
    "$L" gem install --local --no-document "$name" ${ver:+-v "$ver"}
  done
elif [ $ALL = 1 ] || [ ! -s "$HERE/requested.txt" ]; then
  "$L" gem install --local --no-document ./*.gem
else
  while IFS= read -r g; do
    [ -n "$g" ] || continue
    name=${g%%:*}; ver=""
    [ "$name" != "$g" ] && ver=${g#*:}
    "$L" gem install --local --no-document "$name" ${ver:+-v "$ver"}
  done < "$HERE/requested.txt"
fi

if [ $LINK = 1 ]; then
  "$L" --rb-link ${BIN:+"$BIN"}
fi
[ -f "$HERE/Gemfile.lock" ] && echo "Mirror built from a Gemfile: in your project run 'bundle install --local'."
echo "done. Installed gems: $("$L" gem list --no-versions 2>/dev/null | wc -l) visible to ruby-offline"
