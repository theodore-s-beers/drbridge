# frozen_string_literal: true

require_relative "reply"
require_relative "../lib/steps"

module DRBridge
  class Command
    REVISION = 3

    def initialize(items:, healing:, money:, readiness:, inventory: nil)
      @inventory = inventory
      @items, @healing, @money, @readiness = items, healing, money, readiness
    end

    # The caller supplies Lich's single-send capture. Never repeat a command
    # when the prompt or an expected state change is missing.
    def call(action, args, context: nil)
      line = action == "step" ? args.last : args.join(" ").strip
      before = @readiness.call
      verify = prepare_step(args.first, line, before, context) if action == "step"
      transfer = destination(line, action == "step")
      result = yield line
      after = @readiness.call
      outcome = Reply.classify(line, result, before, after, @items)
      if verify && outcome[:outcome] == "success" && !verify.call
        outcome = { outcome: "unknown", reason: "item_change_unconfirmed" }
      end
      if transfer && outcome[:outcome] == "success"
        outcome = verify_destination(transfer, after)
      end
      if result.status.to_s == "complete" && outcome[:outcome] != "failed"
        enrich(outcome, line, result.lines)
      end
      { action: action, status: result.status.to_s, lines: result.lines, state: after, **outcome }
    end

    private

    def prepare_step(guard, line, before, context)
      Steps.validate(line)
      state = before.transform_keys(&:to_s).merge(context)
      %w[hands hand_ids].each { |key| state[key] = state.fetch(key).transform_keys(&:to_s) }
      Steps.check!(JSON.parse(guard), state, state.fetch("scripts"))

      # Resolve names through Lich. A hand count alone cannot establish
      # which item moved, especially when two items have the same noun.
      if (match = line.match(/\A(?:get|remove) my (.+?)(?: from my .+)?\z/i))
        -> { @items.held_id(match[1], except: before[:hand_ids].values.compact) }
      end
    rescue JSON::ParserError
      raise Error, "Invalid sequence state"
    end

    # Pin IDs before sending. Only consider an explicit personal container
    # for PUT. A room receptacle or default STOW location has no such ID.
    def destination(line, checked)
      match = line.match(/\A(?:put|stow) my (.+?) in my (.+)\z/i) || line.match(/\Awear my (.+)\z/i)
      return unless match

      held = @items.held_id(match[1])
      raise Error, "No unique matching item in hand" if checked && !held

      bag = @items.worn_ref(match[2]).to_s[/\A#(\d+)\z/, 1] if match[2]
      if checked && match[2] && !bag
        raise Error, "No unique worn destination. Check dr items before transferring."
      end
      raise Error, "No inventory feed for verification" if checked && !@inventory

      { item_id: held, container_id: bag, relation: match[2] ? "in" : "worn" }
    end

    def verify_destination(transfer, after)
      unknown = { outcome: "unknown", reason: "destination_unconfirmed", destination: transfer }
      id, bag = transfer.values_at(:item_id, :container_id)
      return unknown if !@inventory || !id || after[:hand_ids].values.include?(id)
      return unknown if transfer[:relation] == "in" && !bag
      return unknown unless after[:roundtime]&.zero?

      previous = @inventory.current
      snapshot = @inventory.refresh(timeout: 2)
      return unknown if !snapshot || snapshot.equal?(previous)

      confirmed = if bag
                    snapshot[bag]&.worn? && @items.stored_id("##{id}", bag, snapshot: snapshot) == id
                  else
                    snapshot[id]&.worn?
                  end
      return unknown unless confirmed

      { outcome: "success", destination: transfer }
    rescue StandardError
      # The game may already have moved the item. Preserve the raw reply.
      unknown
    end

    def enrich(outcome, command, lines)
      case command.downcase
      when "health"
        return unless @healing && outcome[:outcome] == "success"

        report = @healing.parse_health_lines(lines.map(&:strip))
        groups = %i[wounds bleeders parasites lodged].to_h do |key|
          [key, report.public_send(key).values.flatten.map(&:to_h)]
        end
        outcome[:health] = groups.merge(poisoned: report.poisoned, diseased: report.diseased, score: report.score)
      when "wealth"
        header = lines.index { |line| line.strip.start_with?("Wealth:") }
        return unless @money && header

        copper = {}
        lines.drop(header + 1).each do |line|
          match = line.match(@money::WEALTH_COPPER_REGEX)
          copper[match[:currency].downcase] = match[:coppers].to_i if match
        end
        outcome.replace(outcome: "success", copper: copper) unless copper.empty?
      end
    end
  end
end
