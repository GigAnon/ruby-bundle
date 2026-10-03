#!/usr/bin/env bash
# Build/extend an offline gem mirror for the bundled ruby (runs where the
# AppDir is: inside the build container, with network and a C compiler).
#
# gem-mirror-inner.sh --appdir DIR --work DIR --out DIR --name NAME [--plain-name]
#                     [--gemfile Gemfile] [--local-gem FILE]... [GEM[:VERSION]]...
#
# Gems are installed into a scratch GEM_HOME with the bundled ruby (so
# dependency resolution and platform selection match the target), then every
# downloaded .gem is copied into the mirror. Gems with C extensions are
# replaced by a precompiled build (precompile_gem.rb). Mirrors accumulate in
# WORK/mirrors/NAME across runs. The whole mirror is written to
# OUT/gem-mirror-NAME-ruby-VERSION-YYYYMMDDTHHMMSSZ.tar (UTC creation time; the
# directory inside has the same name). --plain-name writes OUT/gem-mirror-NAME.tar
# instead (used for the build's self-test fixture).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)

APPDIR="" WORK="" OUTDIR="" NAME="" GEMFILE="" PLAIN_NAME=0
LOCAL=() GEMS=()
while [ $# -gt 0 ]; do
  case $1 in
    --appdir) APPDIR=$2; shift 2 ;;
    --work) WORK=$2; shift 2 ;;
    --out) OUTDIR=$2; shift 2 ;;
    --name) NAME=$2; shift 2 ;;
    --plain-name) PLAIN_NAME=1; shift ;;
    --gemfile) GEMFILE=$2; shift 2 ;;
    --local-gem) LOCAL+=("$2"); shift 2 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) GEMS+=("$1"); shift ;;
  esac
done
[ -n "$APPDIR" ] && [ -n "$WORK" ] && [ -n "$OUTDIR" ] && [ -n "$NAME" ] || {
  echo "missing --appdir/--work/--out/--name" >&2; exit 2; }
[ -x "$APPDIR/AppRun" ] || { echo "no AppDir at $APPDIR (run build.sh first)" >&2; exit 1; }

RUBY_ABI=$(sed -n 's/^ruby-abi: //p' "$APPDIR/usr/share/ruby-offline/build-info.txt")
RUBY_VER=$(sed -n 's/^ruby-version: //p' "$APPDIR/usr/share/ruby-offline/build-info.txt")
MIN_GLIBC=$(sed -n 's/^min-glibc: //p' "$APPDIR/usr/share/ruby-offline/build-info.txt")
# One creation time for the whole run: archive name and MIRROR-INFO agree.
NOW=$(date -u +%s)
STAMP_ISO=$(date -u -d "@$NOW" +%Y-%m-%dT%H:%M:%SZ)
STAMP_FILE=$(date -u -d "@$NOW" +%Y%m%dT%H%M%SZ)
if [ "$PLAIN_NAME" = 1 ]; then ARCHIVE=gem-mirror-$NAME
else ARCHIVE=gem-mirror-$NAME-ruby-$RUBY_VER-$STAMP_FILE; fi
MIRROR=$WORK/mirrors/$NAME
mkdir -p "$MIRROR/gems" "$OUTDIR"
TMP=$(mktemp -d /tmp/rbo-mirror.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
INST=$TMP/inst
mkdir -p "$INST" "$TMP/home"

# The launcher cleans GEM_*/BUNDLE_* itself; RUBY_OFFLINE_GEM_HOME is how we
# point 'gem install' at the scratch dir. HOME is isolated so the caller's
# ~/.gemrc / ~/.bundle do not change what gets resolved.
rb() { HOME=$TMP/home RUBY_OFFLINE_GEM_HOME=$INST "$APPDIR/AppRun" "$@"; }

echo ">> mirror '$NAME' for ruby $RUBY_VER (abi $RUBY_ABI)"

# 1. Install (resolve + download + compile).
if [ ${#LOCAL[@]} -gt 0 ]; then
  # Local .gem files (private gems, fixtures): resolved against each other.
  mkdir -p "$TMP/local"
  cp "${LOCAL[@]}" "$TMP/local/"
  (cd "$TMP/local" && rb gem install --local --no-document ./*.gem)
fi
for g in "${GEMS[@]}"; do
  name=${g%%:*}; ver=""
  [ "$name" != "$g" ] && ver=${g#*:}
  rb gem install --no-document "$name" ${ver:+-v "$ver"}
done
if [ -n "$GEMFILE" ]; then
  mkdir -p "$TMP/proj"
  cp "$GEMFILE" "$TMP/proj/Gemfile"
  [ -f "$GEMFILE.lock" ] && cp "$GEMFILE.lock" "$TMP/proj/Gemfile.lock"
  # Bundler installs into INST through GEM_HOME (no 'path' setting), so the
  # cache/ and extensions/ layout is the same as for 'gem install'.
  (cd "$TMP/proj" && rb bundle install)
  cp "$TMP/proj/Gemfile" "$MIRROR/Gemfile"
  cp "$TMP/proj/Gemfile.lock" "$MIRROR/Gemfile.lock"
fi

# 2. Copy downloaded gems; replace native ones by precompiled builds.
declare -A KIND
shopt -s nullglob
for gemfile in "$INST"/cache/*.gem; do
  base=$(basename "$gemfile")
  info=$(rb ruby -rrubygems/package -e '
    s = Gem::Package.new(ARGV[0]).spec
    puts [s.name, s.version, s.platform, s.extensions.empty? ? "pure" : "native"].join(" ")' "$gemfile")
  read -r gname gver gplat gkind <<<"$info"
  if [ "$gkind" = native ] && [ "$gplat" = ruby ]; then
    rb ruby "$HERE/precompile_gem.rb" "$gemfile" "$MIRROR/gems" \
      "$HERE/bundle_libs.py" "$APPDIR/usr/lib"
    KIND[$base]="precompiled"
  else
    cp "$gemfile" "$MIRROR/gems/$base"
    if [ "$gplat" != ruby ]; then KIND[$base]="binary($gplat)"; else KIND[$base]="pure"; fi
  fi
done

# 3. Check every shared object in the mirror: highest glibc symbol version
#    and libraries that would not resolve on the target.
echo ">> checking compiled code in the mirror"
CHK=$TMP/check
report=$MIRROR/MIRROR-INFO.txt.new
{
  echo "gem mirror: $NAME"
  echo "ruby: $RUBY_VER (abi $RUBY_ABI), bundle min glibc: ${MIN_GLIBC:-?}"
  echo "updated: $STAMP_ISO"
  echo
  printf '%-48s %-22s %s\n' GEM KIND "NEEDS GLIBC / PROBLEMS"
} > "$report"
problems=0
for gf in "$MIRROR"/gems/*.gem; do
  base=$(basename "$gf")
  rm -rf "$CHK"; mkdir -p "$CHK"
  rb ruby -rfileutils -rrubygems/package -e 'Gem::Package.new(ARGV[0]).extract_files(ARGV[1])' "$gf" "$CHK"
  kind=${KIND[$base]:-}
  if [ -z "$kind" ]; then
    kind=$(grep -q . <(find "$CHK" -name '*.so*' -type f) && echo "compiled(earlier)" || echo "pure")
  fi
  note=""
  if find "$CHK" -name '*.so*' -type f | grep -q .; then
    g=$(python3 "$HERE/bundle_libs.py" glibc "$CHK")
    note="glibc $g"
    if [ -n "$MIN_GLIBC" ] && [ "$(printf '%s\n%s\n' "$g" "$MIN_GLIBC" | sort -V | tail -1)" != "$MIN_GLIBC" ]; then
      note="$note > bundle's $MIN_GLIBC !"; problems=$((problems+1))
    fi
    v=$(python3 "$HERE/bundle_libs.py" verify "$CHK" --extra-lib "$APPDIR/usr/lib" | grep -E '^(UNRESOLVED|OUTSIDE)' || true)
    if [ -n "$v" ]; then
      # Upstream binary gems may rely on host libs; list them.
      note="$note; unresolved: $(echo "$v" | awk '{print $3}' | sort -u | tr '\n' ' ')"
      problems=$((problems+1))
    fi
  fi
  printf '%-48s %-22s %s\n' "$base" "$kind" "$note" >> "$report"
done
mv "$report" "$MIRROR/MIRROR-INFO.txt"
cat "$MIRROR/MIRROR-INFO.txt"

# Record what was asked for (cumulative) so install-gems.sh can install it.
{
  [ -f "$MIRROR/requested.txt" ] && cat "$MIRROR/requested.txt"
  for g in "${GEMS[@]}"; do echo "$g"; done
  for f in "${LOCAL[@]}"; do basename "$f" .gem | sed 's/-\([0-9][^-]*\)$/:\1/'; done
} | sort -u > "$TMP/req" && mv "$TMP/req" "$MIRROR/requested.txt"

cp "$HERE/../dist-files/install-gems.sh" "$MIRROR/install-gems.sh" 2>/dev/null \
  || cp "$HERE/install-gems.sh" "$MIRROR/install-gems.sh"
chmod +x "$MIRROR/install-gems.sh"
(cd "$MIRROR" && sha256sum gems/*.gem > SHA256SUMS)

rm -rf "$TMP/pkg"; mkdir -p "$TMP/pkg"
cp -a "$MIRROR" "$TMP/pkg/$ARCHIVE"
tar -C "$TMP/pkg" -cf "$OUTDIR/$ARCHIVE.tar" "$ARCHIVE"
# In a container, show the host path of dist/ rather than /rbo-dist.
shown=$OUTDIR
if [ -n "${RBO_DIST_SHOWN:-}" ] && [ "$OUTDIR" = "${RBO_DIST:-}" ]; then shown=$RBO_DIST_SHOWN; fi
echo ">> $shown/$ARCHIVE.tar ($(ls "$MIRROR"/gems | wc -l) gems, $problems problem(s))"
[ $problems = 0 ] || echo "WARNING: see MIRROR-INFO.txt for gems that may not work on the target"
