# frozen_string_literal: true
# ruby-offline: RubyGems defaults for a relocatable bundle
# (lib/ruby/<abi>/rubygems/defaults/operating_system.rb is the documented
# hook for distributors; RubyGems loads it on startup).
require "etc"

module Gem
  # --env-shebang: executables installed by 'gem install' get
  # '#!/usr/bin/env ruby' instead of the absolute path of the ruby that
  # installed them (an AppImage mount point that disappears on exit).
  # The launcher runs gem executables through the bundled ruby anyway.
  def self.operating_system_defaults
    {
      "install" => "--env-shebang --no-document",
      "update" => "--env-shebang --no-document",
    }
  end
end

# Etc.sysconfdir is compiled into etc.so as an absolute build-time path
# (<prefix>/etc) even with --enable-load-relative. RubyGems reads
# "#{Etc.sysconfdir}/gemrc" on every run, so point it inside the bundle
# (never the host's /etc/gemrc, which some distros use for --user-install).
module Etc
  class << self
    def sysconfdir
      File.join(RbConfig::CONFIG["prefix"], "etc")
    end
  end
end
