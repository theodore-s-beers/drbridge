# frozen_string_literal: true

module DRBridge
  # Prompt capture and game acceptance are independent. Use Lich's own
  # item patterns, then require the expected hand change for item actions.
  module Reply
    module_function

    # Lich can already have revision 2 loaded when this helper is upgraded.
    %i[FAILURES ITEMS POSES].each { |key| remove_const(key) if const_defined?(key, false) }
    FAILURES = {
      "roundtime" => /\A(?:\.\.\.\s*wait|Sorry, you may only type|You must wait \d+)/i,
      "object_not_found" => /\A(?:I could not find|I don't know what you are referring|What were you referring)/i,
      "hands_occupied" => /\A(?:You need a free hand|You(?:'ll)? need both hands free|Your hands are full)/i,
      "posture" => /\AYou (?:must|need to|should) (?:be standing|stand|sit|kneel)\b/i,
      "already_equipped" => /\AYou are already wearing/i,
      "already_held" => /\AYou are already holding/i,
      "funds" => /\AYou (?:don't have enough (?:money|coin)|can't afford)/i,
      "closed" => /\A(?:It|The .+?) is closed\b/i
    }.freeze
    ITEMS = { "get" => "GET_ITEM", "wear" => "WEAR_ITEM", "remove" => "REMOVE_ITEM",
              "put" => "PUT_AWAY_ITEM", "stow" => "STOW_ITEM" }.freeze
    POSES = { "sit" => "sitting", "stand" => "standing", "kneel" => "kneeling" }.freeze

    # EXP has two columns for EXP ALL and fractional percentages for a
    # single skill. Require data before the footer, including the requested
    # skill when given. The help text alone also appears on bad requests.
    def experience?(command, lines)
      footer = lines.index { |line| line.match?(/\ATime Development Points:\s*\d+/i) }
      return false unless footer

      rows = lines.take(footer)
      target = command.split.drop(1).join(" ")
      return false if target == "all" && !rows.any? { |line| line.match?(/\ATotal Ranks Displayed:\s*\d+/i) }

      rows.any? do |line|
        match = line.match(/\A([a-z ]+):\s*\d+\s+\d+(?:\.\d+)?%\s+[a-z ]*[\[(]\s*(?:[0-9]|[12]\d|3[0-4])\/34[\])]/i)
        match && (target.empty? || target == "all" || match[1].strip.casecmp?(target))
      end
    end

    def classify(command, result, before, after, items)
      return { outcome: "unknown", reason: "incomplete_capture" } unless result.status.to_s == "complete"

      lines = result.lines.map(&:strip)
      verb = command.split.first.downcase
      failure = FAILURES.find { |_, pattern| lines.grep(pattern).any? }
      return { outcome: "failed", reason: failure.first } if failure

      if (prefix = ITEMS[verb]) && items
        match = lambda do |kind|
          key = "#{prefix}_#{kind}_PATTERNS"
          items.const_defined?(key, false) && items.const_get(key).any? { |p| lines.grep(p).any? }
        end
        return { outcome: "failed", reason: "item_refused" } if match.call("FAILURE")

        if match.call("SUCCESS")
          old = before[:hand_ids].values.compact
          now = after[:hand_ids].values.compact
          old, now = now, old unless %w[get remove].include?(verb)
          return { outcome: "success" } if (now - old).one? && (old - now).empty?
        end
      elsif POSES.key?(verb)
        return { outcome: "success" } if after[:posture] == POSES[verb]
      else
        case command.downcase
        when /\Aexp(?: |$)/
          return { outcome: "success" } if experience?(command.downcase, lines)
        when "health"
          return { outcome: "success" } if lines.grep(/\AYour body feels\b/).any? &&
                                           lines.grep(/\AYou have\b/).any?
        when /\Ainv(?:entory)?(?: |$)/
          return { outcome: "success" } if lines.grep(/\AAll of your /).any? &&
                                           lines.grep(/\A\[Use INVENTORY HELP/).any?
        end
        expected = case command.downcase
                   when "look" then /\AObvious (?:exits|paths):/
                   when /\Alook in / then /\A(?:In the .+ you see |There is nothing in there\.)/
                   end
        return { outcome: "success" } if expected && lines.grep(expected).any?
      end
      { outcome: "unknown", reason: "unconfirmed" }
    end
  end
end
