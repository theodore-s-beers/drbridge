# frozen_string_literal: true

require_relative "integration"

module DRBridge
  # All live probes are private bridge requests. Never refresh inventory,
  # run a training route, send a game command or take over a busy watcher.
  class Doctor
    def initialize(client, lich: Integration.lich_dir)
      @client = client
      @lich = lich
      @checks = []
    end

    def run
      @checks.clear
      local_checks
      live_checks
      status = %w[fail warn].find { |level| @checks.any? { |check| check[:status] == level } }
      { status: status || "ok", checks: @checks.dup }
    end

    def self.format(report)
      report[:checks].map { |row| "%-4s  %-18s  %s" % [row[:status].upcase, row[:name], row[:detail]] }.join("\n")
    end

    private

    def record(name, status, detail)
      @checks << { name: name, status: status, detail: detail }
    end

    def check(name)
      detail = yield
      record(name, "ok", detail)
      detail
    rescue StandardError, LoadError, SyntaxError => e
      record(name, "fail", e.message.lines.first.to_s.strip)
      nil
    end

    def local_checks
      %w[drbridge drbridge-watch].each do |name|
        link = File.join(@lich, "scripts/custom", "#{name}.lic")
        target = File.expand_path("../lich/drbridge.lic", __dir__)
        if File.readable?(link) && File.identical?(target, link)
          record(name, "ok", "Installed helper matches this CLI")
        else
          record(name, "fail", "Check #{link} against the README installation instructions")
        end
      end

      @adapter = Integration.load_from(File.join(@lich, "scripts"))
      return unless @adapter

      @adapter.diagnostics { |name, status, detail| record(name, status, detail) } if @adapter.respond_to?(:diagnostics)
    rescue StandardError, LoadError, SyntaxError => e
      record("Integration", "fail", e.message.lines.first.to_s.strip)
    end

    def live_checks
      state = nil
      check("Snapshot") do
        @client ||= Client.new
        state = @client.snapshot
        "Connected to Lich, #{state.fetch("scripts").size} active scripts"
      end
      unless state
        record("Live checks", "skip", "Check Lich, DRBRIDGE_PORT and the installed helpers")
        return
      end

      character = state["character"]
      if character.to_s.empty?
        record("Character", "fail", "No character in the current snapshot")
      elsif @adapter && character != @adapter::CHARACTER
        record("Character", "warn", "Expected #{@adapter::CHARACTER}, got #{character}")
      else
        record("Character", "ok", character)
      end
      info = nil
      check("Command channel") do
        info = @client.perform(["doctor"])
        raise Error, "Character changed during check" unless info["character"] == character
        raise Error, "Helper revision mismatch. Check installation and restart Lich when idle." unless info["revision"] == Request::REVISION

        "Lich #{info["lich_version"] || "unknown"}, revision #{info["revision"]}"
      end
      return unless info && info["revision"] == Request::REVISION && info["character"] == character

      missing = info.fetch("missing", ["integration report"])
      record("Lich APIs", missing.empty? ? "ok" : "fail",
             missing.empty? ? "Required methods available" : "Missing #{missing.join(", ")}")
      if info["feed_seen"]
        age = info["inventory_age"]
        record("Inventory", "ok", age ? "Cached snapshot #{age.round}s old" : "Feed previously observed")
      else
        record("Inventory", "warn", "Feed unconfirmed. Try dr items when idle.")
      end

      if info["watch_busy"]
        record("Monitoring", "skip", "Existing watch left running")
      else
        check("Monitoring") do
          matched = false
          @client.watch do |event|
            matched = event["event"] == "snapshot" && event.dig("state", "character") == character
            break
          end
          raise Error, "No matching watch snapshot" unless matched

          "Received matching snapshot"
        end
      end
    end
  end
end
