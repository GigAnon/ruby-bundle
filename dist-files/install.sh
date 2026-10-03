#!/bin/sh
# Install the offline Ruby bundle for the current user (no root, no network).
#
#   ./install.sh [--dir DIR] [--bin DIR] [--extract]
#   ./install.sh --uninstall [--dir DIR] [--bin DIR] [--purge-gems]
#
#   --dir DIR     install location   (default ~/.local/opt/ruby-@VERSION@-offline)
#   --bin DIR     command symlinks   (default ~/.local/bin)
#   --extract     unpack the AppImage instead of running it through FUSE
#                 (chosen automatically when FUSE does not work)
#   --uninstall   remove the install dir and every symlink in --bin pointing to it
#   --purge-gems  with --uninstall: also delete gems installed with 'gem install'
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
AI=$(ls "$HERE"/ruby-*-x86_64.AppImage 2>/dev/null | head -1)
[ -n "$AI" ] || { echo "no ruby-*-x86_64.AppImage next to install.sh" >&2; exit 1; }
VER=$(basename "$AI" | sed 's/^ruby-\(.*\)-x86_64\.AppImage$/\1/')
DIR=$HOME/.local/opt/ruby-$VER-offline
BIN=$HOME/.local/bin
EXTRACT=0 UNINSTALL=0 PURGE=0
while [ $# -gt 0 ]; do
  case $1 in
    --dir) DIR=$2; shift 2 ;;
    --bin) BIN=$2; shift 2 ;;
    --extract) EXTRACT=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    --purge-gems) PURGE=1; shift ;;
    -h|--help) sed -n '2,13p' "$0" | sed "s/@VERSION@/$VER/"; exit 0 ;;
    *) echo "unknown option $1 (see --help)" >&2; exit 2 ;;
  esac
done
case $DIR in /*) ;; *) DIR=$(pwd)/$DIR ;; esac
case $BIN in /*) ;; *) BIN=$(pwd)/$BIN ;; esac

remove_links() { # remove symlinks in $BIN that point into $DIR
  [ -d "$BIN" ] || return 0
  n=0
  for l in "$BIN"/* "$BIN"/.[!.]*; do
    [ -L "$l" ] || continue
    t=$(readlink "$l")
    case $t in "$DIR"/*) rm -f "$l"; n=$((n+1)) ;; esac
  done
  echo "removed $n symlink(s) from $BIN"
}

if [ $UNINSTALL = 1 ]; then
  if [ ! -d "$DIR" ]; then echo "nothing installed in $DIR (use --dir)"; exit 0; fi
  DIR=$(cd "$DIR" && pwd -P)
  if [ -f "$DIR/.ruby-offline-install" ]; then
    # shellcheck disable=SC1091
    . "$DIR/.ruby-offline-install"   # sets INSTALLED_BIN
    [ "$BIN" = "$HOME/.local/bin" ] && BIN=${INSTALLED_BIN:-$BIN}
  fi
  remove_links
  gemhome=""
  [ -x "$DIR/launcher" ] && gemhome=$("$DIR/launcher" ruby -e 'print Gem.dir' 2>/dev/null || true)
  rm -rf "$DIR"
  echo "removed $DIR"
  if [ -n "$gemhome" ] && [ -d "$gemhome" ]; then
    if [ $PURGE = 1 ]; then rm -rf "$gemhome"; echo "removed installed gems $gemhome"
    else echo "installed gems kept in $gemhome (--purge-gems removes them)"; fi
  fi
  exit 0
fi

if [ -e "$DIR" ]; then
  echo "replacing existing installation in $DIR"
  "$0" --uninstall --dir "$DIR" --bin "$BIN" >/dev/null
fi
mkdir -p "$DIR" "$BIN"
DIR=$(cd "$DIR" && pwd -P)

if [ $EXTRACT = 0 ]; then
  cp "$AI" "$DIR/"
  LAUNCHER=$DIR/$(basename "$AI")
  chmod 755 "$LAUNCHER"
  if ! "$LAUNCHER" --rb-info >/dev/null 2>"$DIR/.fuse-check.log"; then
    echo "The AppImage cannot run here (FUSE missing?):"
    sed 's/^/   /' "$DIR/.fuse-check.log" | head -5
    echo "-> switching to --extract"
    rm -f "$LAUNCHER"
    EXTRACT=1
  fi
  rm -f "$DIR/.fuse-check.log"
fi
if [ $EXTRACT = 1 ]; then
  tmp=$DIR/.extract.$$
  mkdir -p "$tmp"
  (cd "$tmp" && "$AI" --appimage-extract >/dev/null)
  mv "$tmp/squashfs-root" "$DIR/AppDir"
  rm -rf "$tmp"
  LAUNCHER=$DIR/AppDir/AppRun
  "$LAUNCHER" --rb-info >/dev/null || { echo "extracted bundle does not run" >&2; exit 1; }
fi
# Stable name used by --uninstall and by the README.
ln -sfn "$LAUNCHER" "$DIR/launcher"
printf 'INSTALLED_BIN=%s\nLAUNCHER=%s\n' "'$BIN'" "'$LAUNCHER'" > "$DIR/.ruby-offline-install"
cp "$HERE/build-info.txt" "$DIR/" 2>/dev/null || true

"$LAUNCHER" --rb-link "$BIN"
echo
echo "installed: $LAUNCHER"
case ":$PATH:" in
  *":$BIN:"*) ;;
  *) echo "NOTE: $BIN is not in PATH. Add:  export PATH=\"$BIN:\$PATH\"" ;;
esac
echo "try:  ruby -v ; gem list ; ruby-offline --rb-help"
