# frozen_string_literal: true

require "time"

module DRBridge
  # Lich assembles paginated inventory feeds. Only walk the carried tree,
  # because the same response may include other players' dropped belongings.
  module Inventory
    module_function

    def query(feed, matcher, mode, query, cached)
      previous = feed.current
      snapshot = cached ? previous : feed.refresh(timeout: 4)
      raise Error, "No cached inventory. Run dr items first." if cached && !snapshot
      if !cached && (!snapshot || snapshot.equal?(previous))
        raise Error, "No fresh Lich inventory feed. Try dr command inventory."
      end

      roots = snapshot.worn + [snapshot.left_hand, snapshot.right_hand].compact
      rows = []
      queue = roots.dup
      seen = {}
      until queue.empty?
        item = queue.shift
        next if seen[item.id]

        seen[item.id] = true
        rows << item
        queue.concat(item.contents)
      end

      result = { action: "items", mode: mode, cached: cached, age: snapshot.age.round(2),
                 captured_at: snapshot.last_updated.utc.iso8601, total_weight: snapshot.total_weight }
      case mode
      when "container"
        matches = rows.select { |item| matcher.item_named?(item, query) }
        raise Error, "No carried item matches #{query}. Try dr find." if matches.empty?
        raise Error, "Multiple matches. Use dr find and specify '#ID'." unless matches.one?

        bag = matches.first
        raise Error, "Locked container. Contents unknown." if bag.opaque?
        raise Error, "Lich could not confirm this is a container." unless bag.container?

        result[:container] = describe(bag)
        rows = bag.contents
      when "find"
        rows = rows.select do |item|
          item.id == query.delete_prefix("#") || [item.name, item.long].any? { |s| s.to_s.downcase.include?(query.downcase) }
        end
      end
      result.merge(items: rows.map { |item| describe(item) })
    end

    def describe(item)
      row = { id: item.id, name: item.name, description: item.long, relation: item.relation,
              parent_id: item.parent_id, parent: item.parent_item&.name, weight: item.weight }
      if item.container? || item.opaque?
        row.merge!(closed: item.closed?, locked: item.locked?, capacity: item.capacity_lbs,
                   space_left: item.opaque? ? nil : item.space_left)
      end
      row
    end
  end
end
