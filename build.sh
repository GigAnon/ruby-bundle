#!/usr/bin/env bash
# Host-side build driver. Runs the build in a throw-away container that keeps
# its state in a named volume, so re-running only redoes what changed.
#
#   ./build.sh                 build (resumable)
#   FORCE=configure ./build.sh rerun one step (and everything after it)
#   FORCE=all ./build.sh       rerun everything
#   KEEP_LOGS=1 ./build.sh     do not clear logs at start
#   ./build.sh --shell         interactive shell in the build container
#   ./build.sh --clean         delete the build volume
#   ./build.sh --native        run the inner build on this host (no container;
#                              needs root or a writable RBO_WORK/RBO_PREFIX)
#
# Output: dist/ruby-<ver>-offline-x86_64.tar ; on failure logs in dist/logs/.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=config.env
. "$HERE/config.env"
DOCKER=${DOCKER:-docker}
mkdir -p "$HERE/dist"

mode=build
case "${1:-}" in
  --shell) mode=shell ;;
  --clean) "$DOCKER" volume rm -f "$VOLUME"; exit 0 ;;
  --native) mode=native ;;
  -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
  "") ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
esac

if [ "$mode" = native ]; then
  export RBO_SRC="$HERE" RBO_DIST="$HERE/dist"
  exec bash "$HERE/scripts/build-inner.sh"
fi

echo ">> builder image $BUILDER_IMAGE (from $BASE_IMAGE)"
"$DOCKER" build -q -t "$BUILDER_IMAGE" --build-arg "BASE_IMAGE=$BASE_IMAGE" \
  --build-arg "ENABLE_YJIT=$ENABLE_YJIT" \
  ${http_proxy:+--build-arg http_proxy=$http_proxy} \
  ${https_proxy:+--build-arg https_proxy=$https_proxy} \
  "$HERE/docker" >/dev/null

# Rootless podman maps container root to the caller already: no chown there.
chown_to=""
if ! "$DOCKER" --version 2>/dev/null | grep -qi podman; then
  chown_to="$(id -u):$(id -g)"
fi

envs=()
for v in RUBY_VERSION RUBY_ABI RUBY_URL RUBY_SHA256 RUBY_INDEX_URL RUBY_FALLBACK_VERSION BASE_IMAGE APPIMAGETOOL_URL \
         APPIMAGETOOL_SHA256 RUNTIME_URL RUNTIME_SHA256 ALLOW_UNPINNED FORCE \
         KEEP_LOGS KEEP_DEBUG JOBS SKIP_SELFTEST ENABLE_YJIT http_proxy https_proxy no_proxy \
         HTTP_PROXY HTTPS_PROXY NO_PROXY; do
  if [ -n "${!v:-}" ]; then envs+=(-e "$v=${!v}"); fi
done
envs+=(-e "RBO_SRC=/rbo-src" -e "RBO_DIST=/rbo-dist" -e "RBO_DIST_SHOWN=$HERE/dist" -e "CHOWN_TO=$chown_to")

tty=(); [ -t 0 ] && tty=(-it)
cmd=(bash /rbo-src/scripts/build-inner.sh)
[ "$mode" = shell ] && cmd=(bash)

exec "$DOCKER" run --rm "${tty[@]}" --cap-add SYS_PTRACE \
  --security-opt seccomp=unconfined \
  -v "$VOLUME:$RBO_WORK" -v "$HERE:/rbo-src:ro" -v "$HERE/dist:/rbo-dist" \
  "${envs[@]}" -w "$RBO_WORK" "$BUILDER_IMAGE" "${cmd[@]}"
