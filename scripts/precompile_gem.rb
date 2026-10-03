# frozen_string_literal: true
# precompile_gem.rb ORIG.gem OUTDIR BUNDLE_LIBS_PY BUNDLE_LIBDIR
#
# Run with the bundled ruby, GEM_HOME pointing at the directory where
# ORIG.gem was just installed (and its extension compiled). Produces
# OUTDIR/<name>-<version>.gem: the same gem with the compiled extension files
# added under its first require path, every non-glibc shared library they
# need vendored next to them (RUNPATH=$ORIGIN/...), and 'extensions' emptied,
# so 'gem install' on the target needs no compiler.
#
# The platform stays 'ruby' on purpose: Gemfile.lock files that list the
# gem for platform 'ruby' keep resolving offline. The gem is only valid for
# this Ruby ABI; required_ruby_version is narrowed accordingly and the
# metadata key 'ruby_offline_precompiled' records the build.
require "rubygems/package"
require "fileutils"
require "tmpdir"
require "rbconfig"

orig, outdir, bundle_libs, bundle_libdir = ARGV
abort "usage: precompile_gem.rb ORIG.gem OUTDIR BUNDLE_LIBS_PY BUNDLE_LIBDIR" unless bundle_libdir

pkg = Gem::Package.new(orig)
spec0 = pkg.spec
installed = Gem::Specification.find_all_by_name(spec0.name, spec0.version.to_s)
                               .find { |s| s.platform.to_s == spec0.platform.to_s }
abort "#{spec0.full_name}: not installed in #{Gem.dir}" unless installed
extdir = installed.extension_dir
unless File.exist?(File.join(extdir, "gem.build_complete"))
  abort "#{spec0.full_name}: extension not built (#{extdir})"
end

abi = RbConfig::CONFIG["ruby_version"]
minor = RUBY_VERSION[/\A\d+\.\d+/]
Dir.mktmpdir("rbo-precompile") do |stage|
  pkg.extract_files(stage)
  # raw_require_paths: require_paths would prepend extension_dir for native gems
  req = (spec0.raw_require_paths.first || "lib")
  added = []
  Dir.glob("**/*", File::FNM_DOTMATCH, base: extdir).sort.each do |rel|
    src = File.join(extdir, rel)
    next if File.directory?(src)
    next if %w[gem.build_complete mkmf.log gem_make.out].include?(File.basename(rel))
    dst_rel = File.join(req, rel)
    FileUtils.mkdir_p(File.dirname(File.join(stage, dst_rel)))
    FileUtils.cp(src, File.join(stage, dst_rel), preserve: true)
    added << dst_rel
  end
  abort "#{spec0.full_name}: no compiled files found in #{extdir}" if added.empty?

  libdir_rel = File.join(req, ".rbo-libs")
  ok = system("python3", bundle_libs, "vendor", stage, File.join(stage, libdir_rel),
              "--search", bundle_libdir, "--strip")
  abort "#{spec0.full_name}: vendoring shared libraries failed" unless ok
  vendored = Dir.exist?(File.join(stage, libdir_rel)) ?
    Dir.children(File.join(stage, libdir_rel)).sort.map { |f| File.join(libdir_rel, f) } : []
  Dir.rmdir(File.join(stage, libdir_rel)) if vendored.empty? && Dir.exist?(File.join(stage, libdir_rel))

  spec = spec0.dup
  spec.extensions = []
  spec.files = (spec0.files + added + vendored).uniq
  spec.required_ruby_version = spec0.required_ruby_version.requirements.map { |op, v| "#{op} #{v}" } +
                               ["~> #{minor}.0"]
  spec.metadata = spec0.metadata.merge(
    "ruby_offline_precompiled" => "#{RUBY_VERSION} #{RUBY_PLATFORM} abi=#{abi}"
  )
  spec.signing_key = nil
  spec.cert_chain = []
  file = nil
  Dir.chdir(stage) { file = Gem::Package.build(spec, true) }
  FileUtils.mkdir_p(outdir)
  dest = File.join(outdir, File.basename(file))
  FileUtils.mv(File.join(stage, file), dest)
  puts "precompiled #{spec.full_name}: #{added.size} built file(s), vendored: #{vendored.map { |v| File.basename(v) }.join(' ').then { |s| s.empty? ? '-' : s }}"
  puts "  -> #{dest}"
end
