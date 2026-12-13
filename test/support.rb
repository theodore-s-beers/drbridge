# frozen_string_literal: true

require "tmpdir"

module DemoAdapter
  CHARACTER = "Example"
  DISPATCHER = "demo-train"

  module ACTIVITIES
    ROUTES = { "practice" => "demo-hunt", "study" => "researcher fundamental" }.freeze
    WRAPPERS = %w[demo-hunt researcher].freeze
    BUSY = (WRAPPERS + %w[go2]).freeze

    def self.resolve(route) = ROUTES[route.delete_suffix(" lock")]

    def self.request_stop(script)
      if script.name == "researcher"
        script.kill
      else
        script.stop_requested = true
      end
      true
    end
  end

  def self.hunt(script)
    { mode: "practice", hunt: script.baseline || {} } if script.name == "demo-hunt"
  end
end

module TestInstallation
  def install_helpers
    @lich_dir = Dir.mktmpdir
    @scripts = File.join(@lich_dir, "scripts")
    FileUtils.mkdir_p(File.join(@scripts, "custom/lib"))
    %w[drbridge drbridge-watch].each do |name|
      File.symlink(File.expand_path("../lich/drbridge.lic", __dir__), File.join(@scripts, "custom", "#{name}.lic"))
    end
    File.write(File.join(@scripts, "go2.lic"), "")
  end

  def install_adapter(source = "Adapter = ::DemoAdapter")
    File.write(File.join(@scripts, "custom/lib/drbridge_integration.rb"), source)
  end

  def teardown
    FileUtils.remove_entry(@lich_dir)
    super
  end
end
