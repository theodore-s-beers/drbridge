# frozen_string_literal: true

require "optparse"

module DRBridge
  class Watch
    def initialize(client, out, json)
      @client, @out, @json = client, out, json
    end

    def run(args)
      lines = false
      filters = []
      requested = []
      seconds = target = nil
      parser = OptionParser.new do |p|
        p.on("--lines") { lines = true }
        p.on("--match TEXT") { |s| filters << s.strip.downcase }
        p.on("--skills LIST") { |s| requested << s }
        p.on("--seconds N", Integer) { |n| seconds = n }
        p.on("--until SCRIPT") { |s| target = s }
      end

      parser.parse!(args)
      raise Error, "Use --seconds N with a positive duration" if !args.empty? || (seconds && seconds <= 0)
      raise Error, "Specify an exact script name" if target && !Request::NAME.match?(target)
      raise Error, "Expected text after --match" if filters.any?(&:empty?)
      raise Error, "Expected skill names after --skills" if requested.any? { |s| s.strip.empty? }

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds if seconds
      previous = nil
      selected = nil
      @client.watch(lines: lines || !filters.empty?) do |frame|
        if frame["event"] == "line"
          text = frame.fetch("text")
          if filters.empty?
            emit(frame, text)
          else
            text.each_line(chomp: true) do |line|
              lower = line.downcase
              emit(frame.merge("text" => line), line) if filters.any? { |needle| lower.include?(needle) }
            end
          end
        elsif frame["event"] == "snapshot"
          state = frame.fetch("state")
          if requested.any?
            selected ||= Skills.names(state.fetch("skills"), requested)
            rows = state.fetch("skills").slice(*selected)
            if previous
              skill_changes(previous.fetch("skills"), rows, state["captured_at"])
            else
              summary = state.slice("character", "captured_at").merge("skills" => rows)
              emit(frame.merge("state" => summary), CLI.skills(rows))
            end
          elsif filters.empty?
            previous ? changes(previous, state) : emit(frame, CLI.status(state))
          end

          previous = state
          if target && state["scripts"].none? { |s| s["name"].casecmp?(target) }
            emit({ event: "absent", script: target }, "#{target} is no longer running.")
            break
          end
        end

        break if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      end

      nil
    rescue OptionParser::ParseError => e
      raise Error, e.message
    end

    private

    def emit(frame, text)
      @out.puts(@json ? JSON.generate(frame) : text)
      @out.flush
    end

    def changes(before, state)
      %w[location health scripts hands prepared_spell].each do |key|
        next if before[key] == state[key]

        value = state[key]
        text = case key
               when "scripts"
                 "Scripts  #{CLI.scripts(value)}"
               when "location"
                 CLI.location(value)
               when "health"
                 CLI.health(value)
               when "hands"
                 "Left #{value["left"]}  |  Right #{value["right"]}"
               else
                 "Prepared #{value}"
               end

        emit({ event: key, at: state["captured_at"], value: value }, text)
      end

      keys = %w[posture stunned webbed dead hidden roundtime cast_roundtime]
      if before.slice(*keys) != state.slice(*keys)
        emit({ event: "readiness", at: state["captured_at"], value: state.slice(*keys) }, CLI.readiness(state))
      end
      if before["active_spells"] != state["active_spells"]
        emit({ event: "spells", at: state["captured_at"], value: state["active_spells"] },
             "Active spells  #{Array(state["active_spells"]).join(", ")}")
      end

      skill_changes(before["skills"], state["skills"], state["captured_at"])
    end

    def skill_changes(previous, current, at)
      current.each do |name, skill|
        old = previous[name]
        next if skill == old

        emit(
          { event: "skill", at: at, name: name, previous: old, value: skill },
          "#{name}  #{old ? old["mindstate"] : "?"} -> #{skill["mindstate"]}/34  (#{skill["rank"]} + #{skill["percent"]}%)"
        )
      end
    end
  end
end
