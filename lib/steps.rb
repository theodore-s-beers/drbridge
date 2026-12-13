# frozen_string_literal: true

module DRBridge
  # A sequence is a series of individual requests. Validate the entire plan
  # before the first send and recheck live state inside Lich for every step.
  module Steps
    module_function

    def validate(line)
      Request.validate(["command", line])
      return if line.match?(/\A(?:look|health|inventory(?: (?:combat|containers))?|exp(?: [a-z ]+)?|stand|sit|kneel)\z/i)
      return if line.match?(/\A(?:look in|wear|remove) my [\w' -]+\z/i)
      return if line.match?(/\A(?:get my [\w' -]+ from|put my [\w' -]+ in) my [\w' -]+\z/i)

      raise Error, "Unsupported sequence step. Use individual dr command calls for other verbs."
    end

    def guard(state)
      [state["character"], state.dig("location", "id"), state["posture"],
       *%w[left right].map { |hand| [state.dig("hands", hand), state.dig("hand_ids", hand)] }]
    end

    def check!(expected, current, scripts)
      raise Error, "A script is active. Check dr scripts." unless scripts.empty?
      raise Error, "State changed before step. Check dr status." unless expected == guard(current)
      if current.values_at("dead", "webbed", "stunned").any? ||
         current.values_at("roundtime", "cast_roundtime").any? { |seconds| !seconds&.zero? }
        raise Error, "Character is not ready. Check dr status."
      end
    end
  end
end
