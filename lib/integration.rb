# frozen_string_literal: true

require_relative "request"

module DRBridge
  # The CLI and Lich share one trusted, optional file outside this checkout.
  module Integration
    module_function

    def lich_dir
      File.expand_path(ENV.fetch("DRBRIDGE_LICH") { File.join(__dir__, "../../Lich5") })
    end

    def load_from(scripts = File.join(lich_dir, "scripts"))
      path = File.join(scripts, "custom", "lib", "drbridge_integration.rb")
      return unless File.file?(path)

      scope = Module.new
      Kernel.load(path, scope)
      adapter = scope.const_get(:Adapter, false)
      %i[CHARACTER DISPATCHER ACTIVITIES].each { |key| adapter.const_get(key, false) }
      adapter
    rescue NameError => e
      raise Error, "Check drbridge_integration.rb for missing #{e.name}"
    rescue LoadError, SyntaxError, StandardError => e
      raise Error, "Check drbridge_integration.rb (#{e.class})"
    end
  end
end
