ruby-offline - relocatable, offline Ruby for Linux x86_64
=========================================================

Contents
  ruby-<ver>-x86_64.AppImage   the bundle (also works extracted, without FUSE)
  install.sh                   per-user install (no root, no network)
  run-tests.sh                 acceptance tests -> report file
  selftest-gem-mirror.tar      tiny native gem used by run-tests.sh
  build-info.txt               versions, minimum glibc, build paths

Install
  ./install.sh                 -> ~/.local/opt/ruby-<ver>-offline + links in ~/.local/bin
  ./install.sh --extract       no FUSE on this machine (chosen automatically if needed)
  ./install.sh --dir D --bin B
  ./install.sh --uninstall [--purge-gems]

Use
  ruby, irb, gem, bundle, bundler, rake, erb, rdoc, racc, rbs, typeprof, rdbg ...
  ruby-offline --rb-help       launcher options (--rb-info, --rb-link, --rb-run ...)

Gems after installation (no rebuild of the AppImage)
  On the online machine:  ./make-gem-mirror.sh asciidoctor      (adds to mirror "default")
  This writes dist/gem-mirror-default-ruby-<version>-<UTC time>.tar, e.g.
  gem-mirror-default-ruby-4.0.7-20261003T121500Z.tar. Copy it to the target, then:
      tar xf gem-mirror-default-ruby-4.0.7-20261003T121500Z.tar
      gem-mirror-default-ruby-4.0.7-20261003T121500Z/install-gems.sh
  (use a mirror built for the same Ruby x.y as this bundle).
  Gems go to ~/.local/share/ruby-offline/gems/<abi> (RUBY_OFFLINE_GEM_HOME
  overrides); their executables are linked into ~/.local/bin.
  Gems with C extensions arrive precompiled; there is no compiler on the target.
  Bundler projects: install the mirror, then 'bundle install --local'.
  Plain 'gem install --local foo.gem' also works for pure-Ruby gems.

Tests
  ./run-tests.sh               (add --mirror gem-mirror-X.tar to test a mirror)
  Send back the ruby-offline-test-report-*.txt file.

Notes
  - Running the AppImage with APPIMAGE_EXTRACT_AND_RUN=1 (no FUSE) unpacks it to
    $TMPDIR/appimage_extracted_<hash> (default /tmp) and leaves it there; another
    user cannot reuse that directory. Prefer ./install.sh (it extracts once into
    the install dir), or set TMPDIR to a directory of your own.
  - Host RUBYLIB, RUBYOPT, GEM_*, BUNDLE_* are ignored (RUBY_OFFLINE_HOST_ENV=1 keeps them).
  - With no locale (LANG unset or C) Ruby uses UTF-8 as default external encoding
    (RUBY_OFFLINE_NO_UTF8=1 disables this).
  - TLS: SSL_CERT_FILE/SSL_CERT_DIR default to the CA bundle shipped inside.
  - Compiling native gems ON the target is not supported (it would need gcc,
    binutils, glibc/kernel headers and Ruby's headers shipped as well).
