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
  Copy dist/gem-mirror-default.tar to the target, then:
      tar xf gem-mirror-default.tar
      gem-mirror-default/install-gems.sh
  Gems go to ~/.local/share/ruby-offline/gems/<abi> (RUBY_OFFLINE_GEM_HOME
  overrides); their executables are linked into ~/.local/bin.
  Gems with C extensions arrive precompiled; there is no compiler on the target.
  Bundler projects: install the mirror, then 'bundle install --local'.
  Plain 'gem install --local foo.gem' also works for pure-Ruby gems.

Tests
  ./run-tests.sh               (add --mirror gem-mirror-X.tar to test a mirror)
  Send back the ruby-offline-test-report-*.txt file.

Notes
  - Host RUBYLIB, RUBYOPT, GEM_*, BUNDLE_* are ignored (RUBY_OFFLINE_HOST_ENV=1 keeps them).
  - With no locale (LANG unset or C) Ruby uses UTF-8 as default external encoding
    (RUBY_OFFLINE_NO_UTF8=1 disables this).
  - TLS: SSL_CERT_FILE/SSL_CERT_DIR default to the CA bundle shipped inside.
  - Compiling native gems ON the target is not supported (it would need gcc,
    binutils, glibc/kernel headers and Ruby's headers shipped as well).
