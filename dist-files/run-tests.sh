#!/usr/bin/env bash
# Offline acceptance tests for the ruby-offline bundle. Needs bash; uses
# strace and unshare when available. Writes a report file to send back.
#
#   ./run-tests.sh [--report FILE] [--appimage FILE] [--mirror gem-mirror-X.tar]...
#                  [--keep] [--no-strace]
#
# Runs in a scratch dir with an isolated $HOME; nothing outside it is changed.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
AI="" REPORT="" KEEP=0 STRACE_OK=1
MIRRORS=()
while [ $# -gt 0 ]; do
  case $1 in
    --report) REPORT=$2; shift 2 ;;
    --appimage) AI=$2; shift 2 ;;
    --mirror) MIRRORS+=("$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"); shift 2 ;;
    --keep) KEEP=1; shift ;;
    --no-strace) STRACE_OK=0; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done
[ -n "$AI" ] || AI=$(ls "$HERE"/ruby-*-x86_64.AppImage 2>/dev/null | head -1)
[ -n "$AI" ] && [ -f "$AI" ] || { echo "no AppImage found (use --appimage)" >&2; exit 2; }
AI=$(cd "$(dirname "$AI")" && pwd)/$(basename "$AI")
chmod +x "$AI" 2>/dev/null || true
if [ ${#MIRRORS[@]} -eq 0 ]; then
  for m in "$HERE"/gem-mirror-*.tar; do [ -f "$m" ] && MIRRORS+=("$m"); done
fi
SELFTEST_MIRROR=$HERE/selftest-gem-mirror.tar
[ -n "$REPORT" ] || REPORT=$PWD/ruby-offline-test-report-$(hostname 2>/dev/null || echo host)-$(date +%Y%m%d-%H%M%S).txt
case $REPORT in /*) ;; *) REPORT=$PWD/$REPORT ;; esac

W=$(mktemp -d "${TMPDIR:-/tmp}/rbo-test.XXXXXX")
W=$(cd "$W" && pwd -P)
LOGD=$W/logs; mkdir -p "$LOGD"
cleanup() {
  if [ $KEEP = 1 ]; then echo "work dir kept: $W"
  else chmod -R u+w "$W" 2>/dev/null; rm -rf "$W"; fi
}
trap cleanup EXIT

# --- isolated, clean environment ------------------------------------------------
export HOME=$W/home; mkdir -p "$HOME"
# Private TMPDIR: the AppImage runtime's extract-and-run dir
# ($TMPDIR/appimage_extracted_<hash>) stays behind after a run and cannot be
# reused by another user; FUSE mount points also go here. Removed with $W.
export TMPDIR=$W/tmp; mkdir -p "$TMPDIR"
unset XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_STATE_HOME
for v in $(env | sed -n 's/^\(GEM_[A-Za-z0-9_]*\|BUNDLE_[A-Za-z0-9_]*\|BUNDLER_[A-Za-z0-9_]*\|RUBY_OFFLINE_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
unset RUBYOPT RUBYLIB RUBYPATH APPDIR APPIMAGE ARGV0 APPIMAGE_EXTRACT_AND_RUN
# The bundle's own CA/OpenSSL defaults are what we test (a separate test checks overrides).
unset SSL_CERT_FILE SSL_CERT_DIR OPENSSL_CONF OPENSSL_MODULES LD_LIBRARY_PATH
TO=""; command -v timeout >/dev/null 2>&1 && TO="timeout 300"

# --- results ---------------------------------------------------------------------------
R_ST=() R_NAME=() R_DET=() R_LOG=()
NLOG=0
result() { # STATUS NAME DETAIL [LOGFILE]
  R_ST+=("$1"); R_NAME+=("$2"); R_DET+=("${3:-}"); R_LOG+=("${4:-}")
  printf '%-5s %-46s %s\n' "$1" "$2" "${3:-}"
}
newlog() { NLOG=$((NLOG+1)); printf '%s/%03d-%s.log' "$LOGD" "$NLOG" "$(printf %s "$1" | tr -c 'A-Za-z0-9._-' '_')"; }
# run NAME CMD... -> stdout+stderr in log; sets OUT (log path) and RC
run() {
  local name=$1; shift
  OUT=$(newlog "$name")
  { printf '$'; printf ' %q' "$@"; echo; } > "$OUT"
  $TO "$@" >> "$OUT" 2>&1
  RC=$?
  echo "[exit $RC]" >> "$OUT"
  return $RC
}
check() { # check STATUS_ON_FAIL NAME CMD...  (pass = exit 0)
  local onfail=$1 name=$2; shift 2
  if run "$name" "$@"; then result PASS "$name" "" "$OUT"
  else result "$onfail" "$name" "exit $RC: $(grep -v '^\[exit\|^\$ ' "$OUT" | tail -1 | cut -c1-90)" "$OUT"; fi
}
expect() { # expect STATUS_ON_FAIL NAME FIXED_STRING CMD...  (exit 0 and output contains string)
  local onfail=$1 name=$2 want=$3; shift 3
  if run "$name" "$@" && grep -qF -- "$want" "$OUT"; then result PASS "$name" "" "$OUT"
  else result "$onfail" "$name" "want '$want', exit $RC: $(grep -v '^\[exit\|^\$ ' "$OUT" | tail -1 | cut -c1-80)" "$OUT"; fi
}

echo "ruby-offline tests in $W"
echo

# --- environment -----------------------------------------------------------------------
ENVREP=$W/env.txt
{
  echo "date:      $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "kernel:    $(uname -srm)"
  echo "distro:    $( (. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unknown}") )"
  echo "glibc:     $(getconf GNU_LIBC_VERSION 2>/dev/null || ldd --version 2>&1 | head -1)"
  echo "user:      uid=$(id -u) $( [ "$(id -u)" = 0 ] && echo '(root!)')"
  echo "bash:      $BASH_VERSION"
  echo "locale:    LANG=${LANG:-} LC_ALL=${LC_ALL:-} LC_CTYPE=${LC_CTYPE:-}"
  echo "fuse:      /dev/fuse $( [ -e /dev/fuse ] && echo present || echo absent); fusermount: $(command -v fusermount fusermount3 2>/dev/null | tr '\n' ' ')"
  echo "strace:    $(command -v strace 2>/dev/null || echo absent)"
  echo "unshare:   $(command -v unshare 2>/dev/null || echo absent)"
  echo "host ruby: $(command -v ruby 2>/dev/null || echo none) $(command -v gcc cc 2>/dev/null | tr '\n' ' ')"
  echo "appimage:  $AI ($(du -h "$AI" | cut -f1))"
  echo "sha256:    $(sha256sum "$AI" 2>/dev/null | cut -d' ' -f1)"
} > "$ENVREP"
cat "$ENVREP"; echo

# --- extracted bundle -------------------------------------------------------------------
mkdir -p "$W/x"
if (cd "$W/x" && "$AI" --appimage-extract >"$LOGD/000-extract.log" 2>&1) && [ -x "$W/x/squashfs-root/AppRun" ]; then
  mv "$W/x/squashfs-root" "$W/x/AppDir"
  EXT=$W/x/AppDir
  result PASS "appimage --appimage-extract" ""
else
  result FAIL "appimage --appimage-extract" "see log" "$LOGD/000-extract.log"
  EXT=""
fi
BUILDINFO=""
[ -n "$EXT" ] && BUILDINFO=$EXT/usr/share/ruby-offline/build-info.txt
[ -f "${BUILDINFO:-/nonexistent}" ] || BUILDINFO=$HERE/build-info.txt
BUILD_PATHS=$(sed -n 's/^build-paths: //p' "$BUILDINFO" 2>/dev/null)
RVER=$(sed -n 's/^ruby-version: //p' "$BUILDINFO" 2>/dev/null)
RABI=$(sed -n 's/^ruby-abi: //p' "$BUILDINFO" 2>/dev/null)
export RBO_BUILD_PATHS="$BUILD_PATHS"
DEFAULT_GH=$HOME/.local/share/ruby-offline/gems/$RABI

# The extracted bundle's ruby runs the helper scripts (no host ruby needed).
HR=""
[ -n "$EXT" ] && HR=$EXT/AppRun

# --- helper Ruby scripts -------------------------------------------------------------------
cat > "$W/paths.rb" <<'RUBY'
# Strict location checks: every path must be inside the bundle (or the gem
# home), exist, and contain what it should.
root = File.realpath(ENV.fetch("RUBY_OFFLINE_ROOT"))
build = ENV.fetch("RBO_BUILD_PATHS", "").split
exp_root = ENV["RBO_EXPECT_ROOT"].to_s.then { |v| v.empty? ? nil : v }
exp_gh = ENV["RBO_EXPECT_GEM_HOME"].to_s.then { |v| v.empty? ? nil : v }
bad = []
info = []
inside = ->(p, r) { (File.expand_path(p) + "/").start_with?(r + "/") }
chk = lambda do |key, path, must_exist: true, &content|
  if path.nil? || path.to_s.empty?
    bad << "#{key}: empty"; next
  end
  rp = File.expand_path(path.to_s)
  if (b = build.find { |x| rp.start_with?(x) })
    bad << "#{key}: build path #{rp}"
  elsif !inside.(rp, root) && !(File.exist?(rp) && inside.(File.realpath(rp), root))
    bad << "#{key}: outside bundle: #{rp}"
  elsif !File.exist?(rp)
    must_exist ? bad << "#{key}: missing: #{rp}" : info << "#{key}: (absent) #{rp}"
  elsif content && !content.call(rp)
    bad << "#{key}: unexpected content: #{rp}"
  else
    info << "#{key}: #{rp}"
  end
end
bad << "root #{root} != expected #{exp_root}" if exp_root && File.realpath(exp_root) != root
c = RbConfig::CONFIG
chk.("RbConfig.ruby", RbConfig.ruby) { |p| File.realpath(p) == File.join(root, "usr/bin/ruby") }
chk.("prefix", c["prefix"]) { |p| File.directory?(File.join(p, "lib/ruby/#{c['ruby_version']}")) }
chk.("bindir", c["bindir"]) { |p| File.executable?(File.join(p, "ruby")) }
chk.("libdir", c["libdir"]) { |p| File.directory?(File.join(p, "ruby")) }
chk.("rubylibprefix", c["rubylibprefix"]) { |p| File.directory?(File.join(p, "gems")) }
chk.("rubylibdir", c["rubylibdir"]) { |p| File.file?(File.join(p, "rubygems.rb")) }
chk.("archdir", c["archdir"]) { |p| File.file?(File.join(p, "rbconfig.rb")) && !Dir[File.join(p, "*.so")].empty? }
chk.("rubyhdrdir", c["rubyhdrdir"]) { |p| File.file?(File.join(p, "ruby.h")) }
chk.("rubyarchhdrdir", c["rubyarchhdrdir"]) { |p| File.file?(File.join(p, "ruby/config.h")) }
%w[sitedir sitelibdir sitearchdir vendordir vendorlibdir vendorarchdir datadir sysconfdir].each do |k|
  chk.(k, c[k], must_exist: false)
end
$LOAD_PATH.each_with_index { |p, i| chk.("$LOAD_PATH[#{i}]", p, must_exist: false) }
bad << "$LOAD_PATH lacks rubylibdir" unless $LOAD_PATH.include?(c["rubylibdir"])
bad << "$LOAD_PATH lacks archdir" unless $LOAD_PATH.include?(c["archdir"])
chk.("Gem.default_dir", Gem.default_dir) { |p| File.directory?(File.join(p, "specifications")) }
chk.("Gem.default_specifications_dir", Gem.default_specifications_dir) { |p| !Dir[File.join(p, "*.gemspec")].empty? }
chk.("Gem.default_bindir", Gem.default_bindir) { |p| File.executable?(File.join(p, "ruby")) }
# RubyGems quotes Gem.ruby when the path contains spaces (for shell use).
chk.("Gem.ruby", Gem.ruby.delete_prefix('"').delete_suffix('"')) { |p| File.realpath(p) == File.join(root, "usr/bin/ruby") }
if exp_gh
  bad << "Gem.dir #{Gem.dir} != #{exp_gh}" unless File.expand_path(Gem.dir) == File.expand_path(exp_gh)
end
Gem.path.each do |p|
  next if inside.(p, root) || File.expand_path(p) == File.expand_path(Gem.dir)
  bad << "Gem.path entry outside bundle/gem home: #{p}"
end
bad << "Gem.path lacks default dir" unless Gem.path.include?(Gem.default_dir)
# Every gem (default + bundled) must load from the bundle and have its files.
Gem::Specification.each do |s|
  dir = s.full_gem_path
  next if inside.(dir, File.expand_path(Gem.dir))
  if build.any? { |b| dir.start_with?(b) } || !inside.(dir, root)
    bad << "gem #{s.full_name}: #{dir}"
  elsif !s.default_gem? && !File.directory?(dir)
    bad << "gem #{s.full_name}: missing #{dir}"
  elsif !s.default_gem? && s.require_paths.none? { |rp| File.directory?(File.join(dir, rp)) }
    bad << "gem #{s.full_name}: no require path dir in #{dir}"
  end
end
info << "Gem.user_dir (unused, GEM_HOME set): #{Gem.user_dir}"
leaks = c.select { |_, v| v.is_a?(String) && build.any? { |b| v.include?(b) } }.keys
info << "RbConfig keys still holding build paths (informational): #{leaks.sort.join(' ')}"
info.each { |l| puts "INFO #{l}" }
bad.each { |l| puts "BAD  #{l}" }
puts "#{bad.empty? ? 'OK' : 'FAILED'}: #{info.size} checked, #{bad.size} bad"
exit(bad.empty? ? 0 : 1)
RUBY

cat > "$W/exts.rb" <<'RUBY'
# Load every compiled extension of the bundle (stdlib + bundled gems).
arch = RbConfig::CONFIG["archdir"]
fails = []
n = 0
Dir.glob("**/*.so", base: arch).sort.each do |rel|
  feat = rel.delete_suffix(".so")
  begin
    require feat
    n += 1
  rescue Exception => e
    fails << "#{feat}: #{e.class}: #{e.message.lines.first}"
  end
end
# Bundled gems' extensions may need their gem's Ruby code loaded first
# (debug.so does): only check that they link (all symbols resolve).
require "fiddle"
Dir.glob(File.join(Gem.default_dir, "extensions", "**", "*.so")).sort.each do |so|
  begin
    Fiddle::Handle.new(so, Fiddle::RTLD_NOW | Fiddle::RTLD_GLOBAL)
    n += 1
  rescue Exception => e
    fails << "#{so}: #{e.class}: #{e.message.lines.first}"
  end
end
puts "loaded #{n} extension(s)"
fails.each { |f| puts "FAIL #{f}" }
exit(fails.empty? ? 0 : 1)
RUBY

cat > "$W/func.rb" <<'RUBY'
# Functional checks of the native-backed stdlib.
$ok = true
def t(name)
  r = yield
  puts "ok   #{name}: #{r}"
rescue Exception => e
  $ok = false
  puts "FAIL #{name}: #{e.class}: #{e.message}"
end
t("openssl") do
  require "openssl"
  raise "digest" unless OpenSSL::Digest::SHA256.hexdigest("") ==
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  c = OpenSSL::Cipher.new("aes-256-gcm").encrypt; c.key = "k" * 32; c.iv = "i" * 12
  c.update("x") + c.final
  OpenSSL::PKey::RSA.new(2048)
  ctx = OpenSSL::SSL::SSLContext.new; ctx.set_params
  store = OpenSSL::X509::Store.new; store.set_default_paths
  f = ENV["SSL_CERT_FILE"].to_s
  raise "SSL_CERT_FILE #{f.inspect} missing" unless File.file?(f)
  root = ENV["RUBY_OFFLINE_ROOT"].to_s
  raise "SSL_CERT_FILE #{f} not in bundle" unless f.start_with?(root + "/")
  raise "OPENSSL_CONF #{ENV['OPENSSL_CONF']} not in bundle" unless File.file?(ENV["OPENSSL_CONF"].to_s) && ENV["OPENSSL_CONF"].start_with?(root + "/")
  n = File.read(f).scan("BEGIN CERTIFICATE").size
  raise "no CA certs in #{f}" if n.zero?
  "#{OpenSSL::OPENSSL_LIBRARY_VERSION}, #{n} CA certs, compiled-in dir #{OpenSSL::X509::DEFAULT_CERT_DIR}"
end
t("openssl-legacy-provider (optional)") do
  begin
    OpenSSL::Provider.load("legacy"); "loaded"
  rescue => e
    "not available (#{e.message.lines.first.strip}) - only needed for old ciphers"
  end
end
t("psych") { require "yaml"; raise unless YAML.load(YAML.dump({ "a" => [1, "é"] })) == { "a" => [1, "é"] }; Psych::LIBYAML_VERSION }
t("fiddle") do
  require "fiddle"
  f = Fiddle::Function.new(Fiddle::Handle::DEFAULT["strlen"], [Fiddle::TYPE_VOIDP], Fiddle::TYPE_SIZE_T)
  raise unless f.call("hello") == 5
  "strlen ok"
end
t("zlib") { require "zlib"; raise unless Zlib::Inflate.inflate(Zlib::Deflate.deflate("x" * 100)) == "x" * 100; Zlib.zlib_version }
t("json") { require "json"; JSON.generate(JSON.parse('{"a":[1,"é"]}')) }
t("digest/securerandom") { require "digest"; require "securerandom"; Digest::MD5.hexdigest("a")[0, 8] + " " + SecureRandom.hex(4) }
t("ripper/date/bigdecimal") { require "ripper"; require "date"; Ripper.sexp("1+1") && Date.today.to_s }
t("socket (no network)") { require "socket"; Socket.gethostname }
t("io/console, pty, etc") { require "io/console"; require "pty"; require "etc"; Etc.getpwuid.name rescue "etc ok" }
t("reline") { require "reline"; Reline::VERSION }
t("encoding") do
  s = "héllo wörld"
  raise "len" unless s.length == 11
  raise "utf16" unless s.encode("UTF-16LE").encode("UTF-8") == s
  "#{Encoding.default_external} / #{__ENCODING__}"
end
exit($ok ? 0 : 1)
RUBY

cat > "$W/strace_check.rb" <<'RUBY'
# strace_check.rb LOG ROOT TESTDIR
# FAIL only on SUCCESSFUL accesses to build paths or host Ruby/toolchain/
# library paths. Failed probes are listed but do not fail.
log, root, testdir = ARGV
root = File.realpath(root)
build = ENV.fetch("RBO_BUILD_PATHS", "").split
libs = "libssl|libcrypto|libyaml|libffi|libz|libcrypt|libgmp|libreadline|libruby|libedit|libncurses|libtinfo"
deny = build.map { |b| /\A#{Regexp.escape(b)}(\/|\z)/ } + [
  %r{\A/usr/(local/)?s?bin/(ruby|irb|gem|bundle|bundler|rake|erb|rdoc|ri|gcc|cc|c\+\+|g\+\+|ld|as|make|clang|pkg-config)[^/]*\z},
  %r{\A/usr/(local/)?lib(64)?/(x86_64-linux-gnu/)?ruby(/|\z)},
  %r{\A/usr/(local/)?share/(ruby|rubygems)},
  %r{\A/var/lib/gems(/|\z)},
  %r{/\.(rbenv|rvm|rubies|gem)(/|\z)},
  %r{\A/opt/rubies(/|\z)},
  %r{\A(/usr)?/lib(64)?/(x86_64-linux-gnu/)?(#{libs})[.-]},
  %r{\A/usr/local/lib(64)?/(#{libs})[.-]},
  %r{\A/usr/lib/ssl(/|\z)}, %r{\A/etc/ssl/openssl\.cnf\z}, %r{\A/etc/pki/tls(/|\z)},
  %r{\A/etc/ssl/certs(/|\z)}, %r{\A/usr/lib(64)?/(x86_64-linux-gnu/)?(ossl-modules|engines-3)(/|\z)},
]
pending = {}
acc = Hash.new { |h, k| h[k] = { ok: 0, fail: 0, calls: [] } }
rel = Hash.new(0)
# Attribute every access to the executable of the process that made it:
# host programs (bash, sed, env ...) loading host libraries are not leaks;
# only processes running a bundle executable are judged.
exe = {}
host_only = Hash.new(0)
inside_root = ->(p) { (p + "/").start_with?(root + "/") }
File.foreach(log, chomp: true) do |line|
  pid = line[/\A(\d+) /, 1]
  body = pid ? line.sub(/\A\d+\s+/, "") : line
  if body.end_with?("<unfinished ...>")
    pending[pid] = body.sub(/\s*<unfinished \.\.\.>\z/, ""); next
  end
  if (m = body.match(/\A<\.\.\. \w+ resumed>(.*)\z/))
    body = (pending.delete(pid) || "") + m[1]
  end
  m = body.match(/\A(\w+)\((.*)\)\s+=\s+(-?\d+|\?|0x[0-9a-f]+)/) or next
  sc, args, ret = m[1], m[2], m[3]
  okcall = !ret.start_with?("-")
  if %w[clone clone3 fork vfork].include?(sc) && ret =~ /\A\d+\z/
    exe[ret] = exe[pid]; next
  end
  paths = args.scan(/"((?:[^"\\]|\\.)*)"/).flatten.first(2).map { |p| p.gsub(/\\(.)/, '\1') }
  if sc == "execve" && okcall && paths[0]
    exe[pid] = File.expand_path(paths[0])
  end
  in_bundle_proc = exe[pid] && inside_root.(exe[pid])
  paths.each do |p|
    next if p.empty?
    unless p.start_with?("/")
      rel[p] += 1; next
    end
    p = File.expand_path(p)
    unless in_bundle_proc || sc == "execve"
      host_only[p] += 1; next
    end
    acc[p][okcall ? :ok : :fail] += 1
    acc[p][:calls] << sc unless acc[p][:calls].include?(sc) || acc[p][:calls].size > 4
  end
end
cat = Hash.new { |h, k| h[k] = [] }
acc.each do |p, a|
  pr = (p + "/")
  if pr.start_with?(root + "/") || (File.exist?(p) && (File.realpath(p) + "/").start_with?(root + "/") rescue false)
    cat[:bundle] << p
  elsif (root + "/").start_with?(pr) || p == "/"
    cat[:ancestor] << p
  elsif testdir && pr.start_with?(testdir + "/")
    cat[:testdir] << p
  elsif deny.any? { |d| d.match?(p) }
    (a[:ok] > 0 ? cat[:denied_ok] : cat[:denied_probe]) << p
  else
    (a[:ok] > 0 ? cat[:host_ok] : cat[:host_probe]) << p
  end
end
fmt = ->(p) { a = acc[p]; "    #{p}  [#{a[:calls].join(',')}] ok=#{a[:ok]} fail=#{a[:fail]}" }
puts "bundle paths accessed: #{cat[:bundle].size}, test dir: #{cat[:testdir].size}, ancestors: #{cat[:ancestor].size}"
puts "LEAKS (successful access to build/host-ruby/host-lib paths): #{cat[:denied_ok].size}"
cat[:denied_ok].sort.each { |p| puts fmt.(p) }
puts "failed probes of build/host-ruby paths (harmless): #{cat[:denied_probe].size}"
cat[:denied_probe].sort.first(60).each { |p| puts fmt.(p) }
puts "other host paths used successfully: #{cat[:host_ok].size}"
cat[:host_ok].sort.first(150).each { |p| puts fmt.(p) }
puts "other host paths probed (failed): #{cat[:host_probe].size}"
cat[:host_probe].sort.first(60).each { |p| puts fmt.(p) }
puts "relative paths (not classified): #{rel.size}: #{rel.keys.first(20).join(' ')}"
puts "paths touched only by host programs (shell, coreutils; not judged): #{host_only.size}"
host_only.keys.sort.first(40).each { |p| puts "    #{p}" }
exit(cat[:denied_ok].empty? ? 0 : 1)
RUBY

# --- test suites --------------------------------------------------------------------------
# core MODE LAUNCHER [EXPECTED_ROOT]
core() {
  local m=$1
  local L=$2
  local er=${3:-}
  expect FAIL "$m: ruby version" "$RVER" "$L" -e 'print RUBY_VERSION'
  expect FAIL "$m: locations (strict)" "OK:" env RBO_EXPECT_ROOT="$er" RBO_EXPECT_GEM_HOME="$DEFAULT_GH" "$L" "$W/paths.rb"
  expect FAIL "$m: load all extensions" "loaded" "$L" "$W/exts.rb"
  check FAIL "$m: stdlib functional" "$L" "$W/func.rb"
}

commands() { # MODE LAUNCHER
  local m=$1 L=$2 c args st
  run "$m: --rb-list" "$L" --rb-list
  local list; list=$(grep -v '^\[exit\|^\$ ' "$OUT")
  [ -n "$list" ] && result PASS "$m: --rb-list" "$(echo $list | wc -w) commands" "$OUT" \
                 || result FAIL "$m: --rb-list" "empty" "$OUT"
  for c in $list; do
    case $c in ruby|irb|gem|bundle|bundler|rake|erb) st=FAIL ;; *) st=WARN ;; esac
    case $c in
      ruby) args=(-v) ;;
      bundle|bundler) args=(--version) ;;
      *) args=(--version) ;;
    esac
    if run "$m: cmd $c" "$L" "$c" "${args[@]}"; then result PASS "$m: cmd $c ${args[*]}" "$(grep -v '^\[exit\|^\$ ' "$OUT" | head -1 | cut -c1-60)" "$OUT"
    elif run "$m: cmd $c --help" "$L" "$c" --help; then result PASS "$m: cmd $c --help" "" "$OUT"
    # Some tools (minitest 6) have no --version and exit 1 after printing
    # their help: a usage line means the command itself started fine.
    elif grep -qi '^usage:' "$OUT"; then result PASS "$m: cmd $c --help" "usage shown (exit $RC)" "$OUT"
    else result $st "$m: cmd $c" "exit $RC" "$OUT"; fi
  done
  local d=$W/proj-$m; mkdir -p "$d"
  printf 'task(:hello) { puts "rake-ok" }\n' > "$d/Rakefile"
  printf 'source "https://rubygems.org"\ngem "rake"\n' > "$d/Gemfile"
  expect FAIL "$m: irb (stdin)" "42" bash -c "printf 'puts 6*7\n' | \"\$1\" irb -f --noprompt --nocolorize" _ "$L"
  expect FAIL "$m: erb" "3" bash -c "printf '<%%= 1+2 %%>\n' | \"\$1\" erb" _ "$L"
  expect FAIL "$m: rake task" "rake-ok" bash -c 'cd "$1" && "$2" rake hello' _ "$d" "$L"
  expect FAIL "$m: gem list (bundled gems)" "rake (" "$L" gem list
  expect FAIL "$m: gem env" "INSTALLATION DIRECTORY: $DEFAULT_GH" "$L" gem env
  expect FAIL "$m: bundle install --local" "Bundle complete" bash -c 'cd "$1" && "$2" bundle install --local' _ "$d" "$L"
  expect FAIL "$m: bundle exec rake" "rake-ok" bash -c 'cd "$1" && "$2" bundle exec rake hello' _ "$d" "$L"
}

dispatch() { # MODE LINK_TARGET (what a symlink should point to)
  local m=$1 T=$2 c
  local ld=$W/links-$m
  mkdir -p "$ld"
  for c in ruby irb gem bundle rake erb whatever-name; do ln -sf "$T" "$ld/$c"; done
  expect FAIL "$m: symlink ruby" "sym-ruby" "$ld/ruby" -e 'print "sym-ruby"'
  expect FAIL "$m: symlink gem" "." "$ld/gem" --version
  expect FAIL "$m: symlink irb" "irb " "$ld/irb" --version
  expect FAIL "$m: symlink bundle" "$("$T" ruby -e 'print Gem::Specification.find_by_name("bundler").version' 2>/dev/null || echo Bundler)" "$ld/bundle" --version
  expect FAIL "$m: symlink rake" "rake, version" "$ld/rake" --version
  expect FAIL "$m: unknown name -> ruby" "default-ruby" "$ld/whatever-name" -e 'print "default-ruby"'
  expect FAIL "$m: first-arg dispatch (gem)" "." "$T" gem --version
  expect FAIL "$m: no ARGV0/APPDIR/APPIMAGE leak" "clean" "$ld/ruby" -e 'print(%w[ARGV0 APPDIR APPIMAGE OWD].any? { |k| ENV.key?(k) } ? "LEAK #{ENV.to_h.slice("ARGV0","APPDIR","APPIMAGE")}" : "clean")'
  expect FAIL "$m: nested: irb symlink from ruby" "irb " "$ld/ruby" -e 'system(ARGV[0], "--version") or exit 1' "$ld/irb"
  expect FAIL "$m: stale ARGV0/APPDIR ignored" "ran-ruby" env ARGV0=/x/irb APPDIR=/nonexistent "$T" -e 'print "ran-ruby"'
  expect FAIL "$m: --rb-info" "GEM_HOME" "$T" --rb-info
}

hostenv() { # MODE LAUNCHER
  local m=$1
  local L=$2
  expect FAIL "$m: host RUBY*/GEM_*/BUNDLE_* ignored" "gemdir=$DEFAULT_GH|none" \
    env RUBYOPT=-rbogus_rbo_nonexistent RUBYLIB=/nonexistent/lib GEM_HOME=/nonexistent/gh \
        GEM_PATH=/nonexistent/gp BUNDLE_GEMFILE=/nonexistent/Gemfile LD_LIBRARY_PATH=/nonexistent \
        "$L" -e 'print "gemdir=#{Gem.dir}|", (ENV.keys.grep(/\A(BUNDLE_|RUBYLIB)/) + [ENV["LD_LIBRARY_PATH"]].compact).then { |a| a.empty? ? "none" : a.join(",") }'
  mkdir -p "$W/hostlib"; echo 'puts "hostlib-ok"' > "$W/hostlib/rbo_hostlib_marker.rb"
  expect FAIL "$m: RUBY_OFFLINE_HOST_ENV=1 keeps RUBYLIB" "hostlib-ok" \
    env RUBY_OFFLINE_HOST_ENV=1 RUBYLIB="$W/hostlib" "$L" -e 'require "rbo_hostlib_marker"'
  echo dummy > "$W/my-ca.pem"
  expect FAIL "$m: user SSL_CERT_FILE honored" "$W/my-ca.pem|" env SSL_CERT_FILE="$W/my-ca.pem" "$L" -e 'print ENV["SSL_CERT_FILE"], "|", ENV["SSL_CERT_DIR"]'
  expect FAIL "$m: no locale -> UTF-8" "UTF-8" env -u LANG -u LC_ALL -u LC_CTYPE "$L" -e 'print Encoding.default_external'
  expect FAIL "$m: LANG=C -> UTF-8" "UTF-8" env -u LC_ALL -u LC_CTYPE LANG=C "$L" -e 'print Encoding.default_external'
  printf 'h\303\251llo\n' > "$W/utf8.txt"
  expect FAIL "$m: LANG=C reads UTF-8 file" "len=5" env -u LC_ALL -u LC_CTYPE LANG=C "$L" -e 'print "len=#{File.read(ARGV[0]).chomp.length}" if File.read(ARGV[0]) =~ /é/' "$W/utf8.txt"
  expect FAIL "$m: LC_ALL=C -> UTF-8 external" "UTF-8" env LC_ALL=C "$L" -e 'print Encoding.default_external'
  expect FAIL "$m: no locale: -e with UTF-8 literal" "len=2" env -u LANG -u LC_ALL -u LC_CTYPE "$L" -e 'print "len=#{"é!".length}"'
  expect WARN "$m: LANG=C RUBY_OFFLINE_NO_UTF8=1 (info)" "US-ASCII" env -u LC_ALL -u LC_CTYPE LANG=C RUBY_OFFLINE_NO_UTF8=1 "$L" -e 'print Encoding.default_external'
}

gemtests() { # MODE LAUNCHER  (offline install of the precompiled native fixture gem)
  local m=$1
  local L=$2
  local gh=$W/gemhome-$m
  local bin=$W/gembin-$m
  local md=$W/mirror-$m
  if [ ! -f "$SELFTEST_MIRROR" ]; then result SKIP "$m: gem install (fixture)" "no selftest-gem-mirror.tar"; return; fi
  mkdir -p "$md"; tar -C "$md" -xf "$SELFTEST_MIRROR"
  if run "$m: install-gems.sh (fixture mirror)" env RUBY_OFFLINE_GEM_HOME="$gh" "$md/gem-mirror-selftest/install-gems.sh" --ruby "$L" --bin "$bin"; then
    if grep -q "Building native extensions" "$OUT"; then result FAIL "$m: install-gems.sh (fixture mirror)" "compiled on target!" "$OUT"
    else result PASS "$m: install-gems.sh (fixture mirror)" "" "$OUT"; fi
  else result FAIL "$m: install-gems.sh (fixture mirror)" "exit $RC" "$OUT"; fi
  expect FAIL "$m: gem executable via link" "rbo-selftest native-ok pure-ok zlib=" env RUBY_OFFLINE_GEM_HOME="$gh" "$bin/rbo-selftest"
  expect FAIL "$m: gem executable via first arg" "native-ok" env RUBY_OFFLINE_GEM_HOME="$gh" "$L" rbo-selftest
  expect FAIL "$m: native gem metadata + vendored libz" "precompiled=" env RUBY_OFFLINE_GEM_HOME="$gh" "$L" -e '
    s = Gem::Specification.find_by_name("rbo_selftest_ext")
    v = Dir[File.join(s.full_gem_path, "**/.rbo-libs/libz.so*")]
    abort "no vendored libz in #{s.full_gem_path}" if v.empty?
    require "rbo_selftest_ext"
    so = $LOADED_FEATURES.grep(/rbo_selftest_ext\.so\z/).first
    abort "ext not loaded from gem home" unless so&.start_with?(Gem.dir)
    maps = File.read("/proc/self/maps")
    lz = maps.lines.map { |l| l.split[5] }.compact.grep(/libz\.so/).uniq
    puts "precompiled=#{s.metadata["ruby_offline_precompiled"]} libz=#{lz.join(",")}"'
  local d=$W/proj-ext-$m; mkdir -p "$d"
  printf 'source "https://rubygems.org"\ngem "rbo_selftest_ext"\n' > "$d/Gemfile"
  expect FAIL "$m: bundle install --local (native fixture)" "Bundle complete" env RUBY_OFFLINE_GEM_HOME="$gh" bash -c 'cd "$1" && "$2" bundle install --local' _ "$d" "$L"
  expect FAIL "$m: bundle exec gem executable" "native-ok" env RUBY_OFFLINE_GEM_HOME="$gh" bash -c 'cd "$1" && "$2" bundle exec rbo-selftest' _ "$d" "$L"
  expect FAIL "$m: gem uninstall" "Successfully uninstalled rbo_selftest_ext" env RUBY_OFFLINE_GEM_HOME="$gh" "$L" gem uninstall -x rbo_selftest_ext
}

usermirrors() { # LAUNCHER
  local L=$1 t name gh bin before e
  for t in "${MIRRORS[@]}"; do
    [ -f "$t" ] || { result FAIL "mirror $(basename "$t")" "not found"; continue; }
    name=$(basename "$t" .tar)
    gh=$W/gemhome-$name; bin=$W/gembin-$name
    mkdir -p "$W/$name.d"; tar -C "$W/$name.d" -xf "$t"
    local inst; inst=$(ls -d "$W/$name.d"/*/install-gems.sh | head -1)
    check FAIL "mirror $name: install-gems.sh" env RUBY_OFFLINE_GEM_HOME="$gh" "$inst" --ruby "$L" --bin "$bin"
    grep -q "Building native extensions" "$OUT" && result FAIL "mirror $name: no compilation on target" "a gem was compiled" "$OUT"
    [ -f "$(dirname "$inst")/MIRROR-INFO.txt" ] && cp "$(dirname "$inst")/MIRROR-INFO.txt" "$LOGD/$name-MIRROR-INFO.txt"
    for e in "$gh"/bin/*; do
      [ -f "$e" ] || continue
      e=$(basename "$e")
      if run "mirror $name: $e --version" env RUBY_OFFLINE_GEM_HOME="$gh" "$L" "$e" --version; then
        result PASS "mirror $name: $e --version" "$(grep -v '^\[exit\|^\$ ' "$OUT" | head -1 | cut -c1-60)" "$OUT"
      else result WARN "mirror $name: $e --version" "exit $RC (may not support --version)" "$OUT"; fi
    done
    if [ -f "$gh/bin/asciidoctor" ]; then
      printf '= Offline Test\n\nHello *offline* world, h\303\251.\n\n== Section\n\n* item\n' > "$W/t.adoc"
      expect FAIL "mirror $name: asciidoctor converts" "Offline Test" env RUBY_OFFLINE_GEM_HOME="$gh" bash -c '"$1" asciidoctor -o - "$2"' _ "$L" "$W/t.adoc"
    fi
  done
}

# --- run ----------------------------------------------------------------------------------
if [ -n "$EXT" ]; then
  echo "== extracted bundle"
  core ext "$EXT/AppRun" "$EXT"
  commands ext "$EXT/AppRun"
  dispatch ext "$EXT/AppRun"
  hostenv ext "$EXT/AppRun"
  gemtests ext "$EXT/AppRun"
  [ ${#MIRRORS[@]} -gt 0 ] && usermirrors "$EXT/AppRun"
fi

echo "== AppImage (mounted with FUSE)"
MOUNT=0
if run "appimage mount probe" "$AI" --rb-info; then
  MOUNT=1; result PASS "appimage runs (FUSE)" "" "$OUT"
else
  result WARN "appimage runs (FUSE)" "not usable here; install with --extract. $(grep -v '^\[exit\|^\$ ' "$OUT" | head -1 | cut -c1-60)" "$OUT"
fi
if [ $MOUNT = 1 ]; then
  cp "$AI" "$W/ruby.AppImage"
  core mnt "$W/ruby.AppImage"
  commands mnt "$W/ruby.AppImage"
  dispatch mnt "$W/ruby.AppImage"
  hostenv mnt "$W/ruby.AppImage"
  gemtests mnt "$W/ruby.AppImage"
  # Concurrency: two mounts at once
  ( "$W/ruby.AppImage" -e 'sleep 3; print ENV["RUBY_OFFLINE_ROOT"]' > "$W/c1.out" 2>&1; echo $? > "$W/c1.rc" ) &
  ( "$W/ruby.AppImage" -e 'sleep 3; print ENV["RUBY_OFFLINE_ROOT"]' > "$W/c2.out" 2>&1; echo $? > "$W/c2.rc" ) &
  wait
  if [ "$(cat "$W/c1.rc")" = 0 ] && [ "$(cat "$W/c2.rc")" = 0 ] && [ -n "$(cat "$W/c1.out")" ] && [ "$(cat "$W/c1.out")" != "$(cat "$W/c2.out")" ]; then
    result PASS "mnt: two concurrent mounts" "$(cat "$W/c1.out") / $(cat "$W/c2.out")"
  else
    result FAIL "mnt: two concurrent mounts" "rc=$(cat "$W/c1.rc"),$(cat "$W/c2.rc") out=$(cat "$W/c1.out" "$W/c2.out" | tr '\n' ' ' | cut -c1-80)"
  fi
  mkdir -p "$W/ai copy"; cp "$AI" "$W/ai copy/my ruby.AppImage"
  expect WARN "mnt: renamed copy in path with spaces" "$RVER" "$W/ai copy/my ruby.AppImage" -e 'print RUBY_VERSION'
else
  echo "== AppImage (APPIMAGE_EXTRACT_AND_RUN, no FUSE)"
  if run "appimage extract-and-run probe" env APPIMAGE_EXTRACT_AND_RUN=1 "$AI" --rb-info; then
    result PASS "appimage runs (APPIMAGE_EXTRACT_AND_RUN=1)" "" "$OUT"
    export APPIMAGE_EXTRACT_AND_RUN=1
    cp "$AI" "$W/ruby.AppImage"
    core earun "$W/ruby.AppImage"
    dispatch earun "$W/ruby.AppImage"
    unset APPIMAGE_EXTRACT_AND_RUN
  else
    result WARN "appimage runs (APPIMAGE_EXTRACT_AND_RUN=1)" "exit $RC" "$OUT"
  fi
fi

# --- relocation -----------------------------------------------------------------------------
if [ -n "$EXT" ]; then
  echo "== relocation"
  mkdir -p "$W/reloc"
  cp -a "$EXT" "$W/reloc/renamed-copy"
  mv "$EXT" "$W/x/AppDir.moved-away"
  core reloc "$W/reloc/renamed-copy/AppRun" "$W/reloc/renamed-copy"
  expect FAIL "reloc: gem list from copy, original gone" "rake (" "$W/reloc/renamed-copy/AppRun" gem list
  expect FAIL "reloc: irb from copy" "42" bash -c "printf 'puts 6*7\n' | \"\$1\" irb -f --noprompt" _ "$W/reloc/renamed-copy/AppRun"
  mv "$W/x/AppDir.moved-away" "$EXT"
  mkdir -p "$W/dir with spaces"
  cp -a "$EXT" "$W/dir with spaces/App Dir"
  SP="$W/dir with spaces/App Dir"
  expect WARN "spaces: ruby version" "$RVER" "$SP/AppRun" -e 'print RUBY_VERSION'
  expect WARN "spaces: locations (strict)" "OK:" env RBO_EXPECT_ROOT="$SP" RBO_EXPECT_GEM_HOME="$DEFAULT_GH" "$SP/AppRun" "$W/paths.rb"
  expect WARN "spaces: stdlib functional" "ok   openssl" "$SP/AppRun" "$W/func.rb"
  expect WARN "spaces: gem list" "rake (" "$SP/AppRun" gem list
  # Bundler puts '-r<abs path>/bundler/setup' in RUBYOPT, which Ruby splits on spaces (upstream).
  expect WARN "spaces: bundle exec rake (bundler upstream limit)" "rake-ok" bash -c 'cd "$1" && "$2" bundle exec rake hello' _ "$W/proj-ext" "$SP/AppRun"
  expect WARN "spaces: fixture gem install" "rbo-selftest native-ok" bash -c '
    d=$(mktemp -d "$3/sp gh.XXXX"); mkdir -p "$3/sp mirror"; tar -C "$3/sp mirror" -xf "$2" &&
    RUBY_OFFLINE_GEM_HOME="$d" "$3/sp mirror/gem-mirror-selftest/install-gems.sh" --ruby "$1" --no-link >/dev/null &&
    RUBY_OFFLINE_GEM_HOME="$d" "$1" rbo-selftest' _ "$SP/AppRun" "$SELFTEST_MIRROR" "$W"
fi

# --- offline (no network namespace) ------------------------------------------------------------
echo "== offline (unshare -rn)"
if command -v unshare >/dev/null 2>&1 && unshare -rn true 2>/dev/null; then
  if [ -n "$EXT" ]; then
    expect FAIL "offline: ruby version" "$RVER" unshare -rn "$EXT/AppRun" -e 'print RUBY_VERSION'
    check FAIL "offline: stdlib functional" unshare -rn "$EXT/AppRun" "$W/func.rb"
    expect FAIL "offline: bundle install --local" "Bundle complete" unshare -rn bash -c 'cd "$1" && rm -f Gemfile.lock && "$2" bundle install --local' _ "$W/proj-ext" "$EXT/AppRun"
    if [ -f "$SELFTEST_MIRROR" ]; then
      expect FAIL "offline: fixture gem install + run" "rbo-selftest native-ok" unshare -rn bash -c '
        mkdir -p "$3/off-mirror" && tar -C "$3/off-mirror" -xf "$2" &&
        RUBY_OFFLINE_GEM_HOME="$3/off-gh" "$3/off-mirror/gem-mirror-selftest/install-gems.sh" --ruby "$1" --no-link >/dev/null &&
        RUBY_OFFLINE_GEM_HOME="$3/off-gh" "$1" rbo-selftest' _ "$EXT/AppRun" "$SELFTEST_MIRROR" "$W"
    fi
  fi
  if [ $MOUNT = 1 ]; then
    # The AppImage runtime usually cannot FUSE-mount inside a user namespace
    # (unshare -r): a limit of the test method, not of the bundle. Then check
    # offline AppImage use through extract-and-run instead.
    if run "offline: AppImage (FUSE in user ns)" unshare -rn "$W/ruby.AppImage" -e 'print RUBY_VERSION' \
       && grep -qF -- "$RVER" "$OUT"; then
      result PASS "offline: AppImage (FUSE in user ns)" "" "$OUT"
    else
      ns_log=$OUT
      if run "offline: AppImage (extract-and-run)" env APPIMAGE_EXTRACT_AND_RUN=1 unshare -rn "$W/ruby.AppImage" -e 'print RUBY_VERSION' \
         && grep -qF -- "$RVER" "$OUT"; then
        result PASS "offline: AppImage (extract-and-run)" "no FUSE mount in user ns (expected): $(grep -v '^\[exit\|^\$ ' "$ns_log" | tail -1 | cut -c1-50)" "$OUT"
      else
        result WARN "offline: AppImage (extract-and-run)" "want '$RVER', exit $RC: $(grep -v '^\[exit\|^\$ ' "$OUT" | tail -1 | cut -c1-80)" "$OUT"
      fi
    fi
  fi
else
  result SKIP "offline (unshare -rn)" "unshare -rn not permitted here"
fi

# --- file access leak check --------------------------------------------------------------------
echo "== strace file-access check"
ACCESS=$W/access-report.txt
: > "$ACCESS"
if [ $STRACE_OK = 1 ] && [ -n "$EXT" ] && command -v strace >/dev/null 2>&1 && strace -f -o /dev/null true 2>/dev/null; then
  cat > "$W/workload.sh" <<'SH'
L=$1 W=$2
"$L" -v
"$L" "$W/func.rb"
"$L" "$W/exts.rb"
printf 'puts 6*7\n' | "$L" irb -f --noprompt --nocolorize
printf '<%%= 1+2 %%>\n' | "$L" erb
"$L" gem list
"$L" gem env
(cd "$W/proj-ext" && "$L" bundle exec rake hello)
RUBY_OFFLINE_GEM_HOME="$W/gemhome-ext" "$L" -e 'require "rbo_selftest_pure"; puts RboSelftestPure.greeting' || true
exit 0
SH
  # Re-install the fixture (gemtests uninstalled the ext) so the workload uses a native gem.
  if [ -f "$SELFTEST_MIRROR" ]; then
    RUBY_OFFLINE_GEM_HOME="$W/gemhome-ext" "$W/mirror-ext/gem-mirror-selftest/install-gems.sh" --ruby "$EXT/AppRun" --no-link >/dev/null 2>&1
    printf 'RUBY_OFFLINE_GEM_HOME="$W/gemhome-ext" "$L" rbo-selftest\n' >> "$W/workload.sh"
  fi
  if run "strace workload" strace -f -qq -e trace=file,process -o "$W/strace.log" bash "$W/workload.sh" "$EXT/AppRun" "$W"; then
    if run "strace analysis" "$EXT/AppRun" "$W/strace_check.rb" "$W/strace.log" "$EXT" "$W"; then
      result PASS "no build/host-ruby path accessed (strace)" "$(grep -m1 '^bundle paths' "$OUT")" "$OUT"
    else
      result FAIL "no build/host-ruby path accessed (strace)" "$(grep -m1 '^LEAKS' "$OUT")" "$OUT"
    fi
    grep -v '^\[exit\|^\$ ' "$OUT" > "$ACCESS"
  else
    result FAIL "strace workload" "exit $RC" "$OUT"
  fi
else
  result SKIP "strace file-access check" "strace not available/permitted (or --no-strace)"
fi

# --- files created in HOME --------------------------------------------------------------------
HOMEFILES=$(cd "$HOME" && find . -mindepth 1 \( -path ./.local/share/ruby-offline/gems -prune -o -print \) 2>/dev/null | sort | head -200)
GEMHOME_FILES=$(find "$DEFAULT_GH" -maxdepth 1 2>/dev/null | sed "s|$HOME|~|" | sort)

# --- report ---------------------------------------------------------------------------------------
NP=0 NF=0 NW=0 NS=0
for s in "${R_ST[@]}"; do
  case $s in PASS) NP=$((NP+1)) ;; FAIL) NF=$((NF+1)) ;; WARN) NW=$((NW+1)) ;; SKIP) NS=$((NS+1)) ;; esac
done
{
  echo "ruby-offline acceptance test report"
  echo "===================================="
  echo "RESULT: $([ $NF = 0 ] && echo PASS || echo FAIL)   pass=$NP fail=$NF warn=$NW skip=$NS"
  echo
  echo "## Environment"; cat "$ENVREP"; echo
  echo "## Build info"; cat "$BUILDINFO" 2>/dev/null || echo "(missing)"; echo
  echo "## Results"
  for i in "${!R_ST[@]}"; do printf '%-5s %-50s %s\n' "${R_ST[$i]}" "${R_NAME[$i]}" "${R_DET[$i]}"; done
  echo
  echo "## File access report (strace)"; cat "$ACCESS"; [ -s "$ACCESS" ] || echo "(not run)"; echo
  echo "## Files created in isolated HOME (gem home listed separately)"
  echo "${HOMEFILES:-(none)}"
  echo "default gem home: ${GEMHOME_FILES:-(not created)}"
  echo
  echo "## Details of locations check (ext)"
  f=$(ls "$LOGD"/*ext__locations* 2>/dev/null | head -1); [ -n "$f" ] && cat "$f"
  echo
  for f in "$LOGD"/*MIRROR-INFO.txt; do [ -f "$f" ] && { echo "## $(basename "$f")"; cat "$f"; echo; }; done
  echo "## Logs of failed / warned tests"
  for i in "${!R_ST[@]}"; do
    case ${R_ST[$i]} in FAIL|WARN) ;; *) continue ;; esac
    lf=${R_LOG[$i]}
    echo "----- ${R_ST[$i]}: ${R_NAME[$i]}"
    if [ -n "$lf" ] && [ -f "$lf" ]; then head -n 300 "$lf"; [ "$(wc -l < "$lf")" -gt 300 ] && echo "... (truncated)"; fi
  done
} > "$REPORT"
echo
echo "RESULT: $([ $NF = 0 ] && echo PASS || echo FAIL)  pass=$NP fail=$NF warn=$NW skip=$NS"
echo "report: $REPORT"
[ $NF = 0 ]
