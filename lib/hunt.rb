# frozen_string_literal: true

require "time"

module DRBridge
  module Hunt
    module_function

    def summary(state, args)
      scripts = state.fetch("scripts")
      script = scripts.find { |s| s["hunt"].is_a?(Hash) }
      script ||= scripts.find { |s| %w[hunting-buddy combat-trainer].include?(s["name"]) }
      return { active: false } unless script

      baseline = script["hunt"] || {}
      rows = state.fetch("skills")
      targets = baseline.fetch("targets", [])
      names = targets | (args.empty? ? [] : Skills.names(rows, args))
      started = baseline["started_at"]
      seconds = Time.iso8601(state.fetch("captured_at")).to_i - started if started
      {
        active: true, profile: baseline["profile"] || script["mode"] || script["name"],
        paused: script["paused"], seconds: seconds, room: state.dig("location", "id"),
        npcs: state.dig("location", "npcs").size, vitality: state.dig("health", "vitality"),
        bleeding: state.dig("health", "bleeding"), goal: baseline["goal"], targets: targets,
        skills: names.to_h do |name|
          current = rows.dig(name, "mindstate")
          initial = baseline.dig("initial", name)
          [name, { mindstate: current, change: (current - initial if current && initial) }]
        end
      }
    end

    def render(data)
      return "No active hunt." unless data[:active]

      seconds = data[:seconds]
      header = [
        data[:profile], ("paused" if data[:paused]), ("#{seconds / 60}m #{seconds % 60}s" if seconds),
        "room #{data[:room] || "?"}", "NPCs #{data[:npcs]}", "vitality #{data[:vitality] || "?"}%",
        ({ true => "BLEEDING", nil => "bleeding unknown" }[data[:bleeding]])
      ].compact.join(" | ")
      skills = data[:skills].map do |name, skill|
        goal = data[:goal] if data[:targets].include?(name)
        delta = format(" (%+d)", skill[:change]) if skill[:change]
        "#{name} #{skill[:mindstate] || "?"}/34#{delta}#{" goal #{goal}" if goal}"
      end
      skills << "No baseline for this run." unless seconds
      [header, *skills].join("\n")
    end
  end
end
