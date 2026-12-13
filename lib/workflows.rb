# frozen_string_literal: true

require_relative "steps"

module DRBridge
  # Poll cached Lich state over ordinary short requests. The separate watch
  # endpoint remains available, and a long ferry ride never holds a helper.
  class Workflows
    def initialize(client, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, sleeper: Kernel.method(:sleep))
      @client, @clock, @sleep = client, clock, sleeper
    end

    def run(command, args)
      timeout = command == "go" ? 300 : 60
      if (index = args.index("--timeout"))
        _, value = args.slice!(index, 2)
        raise Error, "Use --timeout SECONDS (positive integer)" unless /\A[1-9]\d{0,5}\z/.match?(value)

        timeout = value.to_i
      end
      @character = nil
      @start = @clock.call
      @deadline = @start + timeout
      case command
      when "go"
        raise Error, "Usage: dr go ROOM_ID [--timeout N]" unless args.one? && /\A[1-9]\d*\z/.match?(args.first)

        travel(args.first.to_i)
      when "wait"
        raise Error, "Usage: dr wait ready [--timeout N]" unless args == ["ready"]

        state = ready
        result("ready", state)
      when "sequence"
        raise Error, "Specify 1 to 25 quoted commands" unless args.size.between?(1, 25)

        args.each { |line| Steps.validate(line) }
        sequence(args)
      end
    end

    private

    def remaining = @deadline - @clock.call

    def snapshot
      state = @client.snapshot
      @character ||= state.fetch("character")
      raise Error, "Character changed during operation" if @character != state["character"]

      state
    end

    def result(status, state)
      { "status" => status, "seconds" => (@clock.call - @start).round(2),
        "character" => state["character"], "location" => state["location"],
        "scripts" => state["scripts"], "hands" => state["hands"] }
    end

    def ready
      loop do
        state = snapshot
        yield state if block_given?
        times = state.values_at("roundtime", "cast_roundtime")
        raise Error, "No timing data from Lich" unless times.all? { |n| n.is_a?(Numeric) }
        raise Error, "Character is incapacitated" if state["dead"] || state["webbed"]
        raise Error, "Timed out waiting for readiness" unless remaining.positive?
        return state if times.max.zero? && !state["stunned"]

        @sleep.call(remaining.clamp(0, times.max.clamp(0.25, 2)))
      end
    end

    def travel(target)
      state = snapshot
      current = state.dig("location", "id")
      raise Error, "Starting room unknown. Wait until Lich locates you." unless current
      raise Error, "go2 already active" if travelling?(state)
      return result("already there", state) if current == target

      raise Error, "Timed out before starting travel" unless remaining.positive?

      @client.perform(["travel", @character, current.to_s, target.to_s])
      launched = true
      # A short trip can end before the first snapshot. Never infer arrival
      # from the disappearance of the script alone.
      loop do
        state = snapshot
        if !travelling?(state)
          return result("arrived", state) if state.dig("location", "id") == target

          # Allow one map update after the last movement.
          @sleep.call(remaining.clamp(0, 0.5))
          state = snapshot
          unless travelling?(state)
            return result(state.dig("location", "id") == target ? "arrived" : "stopped short", state)
          end
        end
        return result("timeout", state) unless remaining.positive?

        @sleep.call(remaining.clamp(0, 0.6))
      end
    rescue Error => e
      raise unless launched

      raise Error, "go2 #{target} started. Arrival unconfirmed. Check dr scripts and dr location. #{e.message}"
    end

    def travelling?(state)
      state.fetch("scripts").any? { |s| s["name"].casecmp?("go2") }
    end

    def sequence(lines)
      steps = []
      expected = nil
      lines.each do |line|
        state = ready do |sample|
          expected ||= Steps.guard(sample)
          raise Error, "Cannot confirm character and room" unless expected[0] && expected[1]
          raise Error, "A script is active. Check dr scripts." unless sample.fetch("scripts").empty?
          raise Error, "State changed before step. Check dr status." unless expected == Steps.guard(sample)
        end
        reply = @client.perform(["step", JSON.generate(expected), line])
        steps << reply.merge("command" => line)
        unless reply["status"] == "complete" && reply["outcome"] == "success" && reply["state"]
          return { "status" => "stopped", "steps" => steps, "total" => lines.size }
        end

        expected = Steps.guard(state.merge(reply.fetch("state")))
      end
      { "status" => "complete", "steps" => steps, "total" => lines.size }
    rescue Error => e
      if e.is_a?(Unconfirmed)
        steps << { "command" => e.action, "status" => "no_reply", "outcome" => "unknown",
                   "reason" => "delivery_uncertain", "lines" => [] }
      end
      { "status" => "stopped", "steps" => steps, "total" => lines.size, "error" => e.message }
    end
  end
end
