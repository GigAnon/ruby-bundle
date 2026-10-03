Gem::Specification.new do |s|
  s.name = "rbo_selftest_ext"
  s.version = "1.0.0"
  s.summary = "ruby-offline self-test fixture (C extension linked to zlib)"
  s.authors = ["ruby-offline"]
  s.license = "MIT"
  s.files = %w[lib/rbo_selftest_ext.rb exe/rbo-selftest ext/rbo_selftest_ext/extconf.rb
               ext/rbo_selftest_ext/rbo_selftest_ext.c]
  s.bindir = "exe"
  s.executables = ["rbo-selftest"]
  s.extensions = ["ext/rbo_selftest_ext/extconf.rb"]
  s.add_dependency "rbo_selftest_pure", "~> 1.0"
end
