# ruby-offline

A standalone, fully offline, path-independent **CRuby for Linux x86_64**,
packaged as an AppImage that also works extracted (no FUSE needed), plus a
**gem-mirror tool** to add gems later on the offline machine without
rebuilding Ruby.

- Runs from any directory, can be moved or renamed after install.
- No network, no root, no Docker and no compiler on the target.
- Every non-glibc library is bundled (OpenSSL 3, libyaml, libffi, zlib,
  libcrypt, ncurses); minimum glibc **2.35** (built on Ubuntu 22.04).
- Gems with C extensions are precompiled on the build machine and shipped
  in the mirror, so `gem install` / `bundle install --local` never compile
  on the target.
- By default the **latest stable Ruby** at build time (4.0.7 if ruby-lang.org
  cannot be reached); any version with `RUBY_VERSION`, e.g. `3.3.4`.

## Quick start

### 1. Build machine (Linux with Docker and network)

```sh
./build.sh                                  # latest stable Ruby
RUBY_VERSION=3.3.4 ./build.sh               # or a given version
```

Output: `dist/ruby-<version>-offline-x86_64.tar`. The build runs in a
container with a named volume and resumes where it stopped; on failure the
logs are in `dist/logs/`.

The Ruby tarball is checked against the SHA256 published by ruby-lang.org.
appimagetool and the AppImage runtime are the releases marked "latest" on
GitHub at build time; the release and SHA256 actually used are recorded in
`build-info.txt`. To pin them, set their URLs and SHA256 in `config.env`;
`ALLOW_UNPINNED=0` makes any download without a SHA256 an error.

### 2. Gems for the target (optional)

```sh
./make-gem-mirror.sh asciidoctor                      # for the Ruby last built
RUBY_VERSION=3.3.4 ./make-gem-mirror.sh -n web --gemfile app/Gemfile
```

Preset: `presets/asciidoctor-bundle.sh` builds the Asciidoctor toolchain
(PDF, diagrams, math; unpinned) (gem list inside the script).

Output: `dist/gem-mirror-<name>-ruby-<version>-<UTC time>.tar`, e.g.
`gem-mirror-default-ruby-4.0.7-20261003T121849Z.tar`. It is built for the
Ruby of the last successful `./build.sh` unless `RUBY_VERSION` is set; the
target needs a bundle with the same Ruby x.y. `MIRROR-INFO.txt` inside lists every gem, its
kind (pure, precompiled, binary) and the glibc it needs.

### 3. Offline target

```sh
tar xf ruby-4.0.7-offline-x86_64.tar
cd ruby-4.0.7-offline-x86_64
./install.sh            # ~/.local/opt/... + links in ~/.local/bin
                        # falls back to an extracted install when FUSE is missing
./run-tests.sh --mirror ../gem-mirror-default-ruby-4.0.7-....tar   # optional
```

Then `ruby`, `irb`, `gem`, `bundle`, `rake`, … work as usual. To install
gems from a mirror:

```sh
tar xf gem-mirror-default-ruby-4.0.7-20261003T121849Z.tar
gem-mirror-default-ruby-4.0.7-20261003T121849Z/install-gems.sh
```

Gems go to `~/.local/share/ruby-offline/gems/<abi>` and their commands are
linked into `~/.local/bin`. `./install.sh --uninstall [--purge-gems]`
removes everything.

## Documentation

| File | For |
|---|---|
| [`BUILD.md`](BUILD.md) | build options, gem mirrors, design notes |
| [`dist-files/README-offline.txt`](dist-files/README-offline.txt) | the target (shipped as `README.txt` in the delivery tar) |
| [`CLAUDE.md`](CLAUDE.md) | maintainer notes: status, design decisions, tests, lessons learned |

## Testing

`run-tests.sh` (shipped with the bundle) checks the bundle on the target
and writes a report: every Ruby path stays inside the bundle, all extensions
load, the commands and symlinks work, host Ruby settings are ignored,
relocation, offline use, the FUSE / extracted / no-FUSE modes, precompiled
gem installation, and (with `strace`) that nothing is read from the build
paths or from host Ruby and libraries. The build runs the same tests on its
output.

`tests/dev-native-build.sh` runs the whole build pipeline without Docker
and from git sources only, for development.

## Limits

- Linux x86_64 only.
- Gems with C extensions must come from a mirror built on the build machine;
  there is no compiler on the target.
- Ruby 3.3 only: `bundle exec` from a directory whose path contains spaces
  fails (Bundler 2.5 limitation, fixed in Bundler 4 / Ruby 4.0).
