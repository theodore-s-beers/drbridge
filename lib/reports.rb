# frozen_string_literal: true

require_relative "integration"

module DRBridge
  module Reports
    module_function

    def read_sales(adapter)
      hunts = adapter.history.select { |r| r["hunt"].is_a?(Hash) && r["started"].is_a?(String) }
      adapter.sales.filter_map do |row|
        next unless row["started"].is_a?(String) && row["transactions"].is_a?(Array) &&
                    row["transactions"].all? { |t| t.is_a?(Hash) }

        # Mixed loot is common. Give context without assigning a sale to a route.
        previous = hunts.reverse_each.find { |hunt| hunt["started"] <= row["started"] }
        if previous
          route = adapter::ACTIVITIES.history_command(previous["command"])
          row["previous_hunt"] = { "started" => previous["started"], "route" => adapter::ACTIVITIES.display(route) }
        end
        row
      end
    end

    def sales(rows, json)
      return JSON.generate(rows) if json
      return "No recorded loot sales." if rows.empty?

      rows.map do |row|
        summary = [row["started"], row["town"], "#{row["copper"] || "?"} copper #{row["currency"]}"]
        summary << "#{row["skins"]} skins" if row["skins"].to_i.positive?
        summary << row["outcome"] unless row["outcome"] == "complete"
        row["transactions"].each do |sale|
          buyer = sale["buyer"] || sale["buyer_type"]
          buyer = format("%s %+d%%", buyer, sale["markup"]) if sale["markup"].is_a?(Integer)
          summary << "#{sale["item"]} at #{buyer} (#{sale["copper"] || "?"}, #{sale["result"]})"
        end
        if (hunt = row["previous_hunt"])
          summary << "prior hunt #{hunt["route"]} at #{hunt["started"]}"
        end
        summary.join("  |  ")
      end.join("\n")
    end

    def run(command, args, json, adapter: nil)
      limit = command == "rates" ? nil : 5
      if (index = args.index("--last"))
        _, value = args.slice!(index, 2)
        raise Error, "Use --last N with a positive count" unless /\A[1-9]\d*\z/.match?(value)

        limit = value.to_i
      end
      raise Error, "Usage: dr hunts [--last N]" if command == "hunts" && !args.empty?
      raise Error, "Usage: dr rates SKILL [--last N]" if command == "rates" && args.empty?
      raise Error, "Usage: dr sales [--last N]" if command == "sales" && !args.empty?

      adapter ||= Integration.load_from
      raise Error, "Offline reports require a local training integration" unless adapter&.respond_to?(:history)

      methods = { "sales" => [:sales], "rates" => [:rates], "hunts" => %i[summary detail] }
      unless methods.fetch(command, []).all? { |method| adapter.respond_to?(method) }
        raise Error, "Local training integration does not provide #{command}"
      end
      return sales(read_sales(adapter).last(limit).reverse, json) if command == "sales"

      rows = adapter.history
      rows = rows.select { |r| r.dig("hunt", "visits").is_a?(Array) } if command == "hunts"
      if args.any?
        skill = rows.flat_map { |row| row["skills"].keys }.find { |name| name.casecmp?(args.join(" ")) }
        raise Error, "No records for that skill" unless skill

        rows = rows.select { |row| row["skills"].key?(skill) }
      end
      rows = rows.last(limit) if limit
      rows = rows.map { |r| r.merge("command" => adapter::ACTIVITIES.history_command(r["command"])) }
      if command == "rates"
        data = adapter.rates(rows, skill).sort_by { |_, stats| -stats[:rate] }.map do |route, stats|
          stats.merge(skill: skill, route: adapter::ACTIVITIES.display(route))
        end
        return JSON.generate(data) if json

        text = data.map do |row|
          format("%+.2f/min  %+d net in %.1f min (%d runs)  %s",
                 row[:rate], row[:gain], row[:seconds] / 60.0, row[:sessions], row[:route])
        end
      else
        data = rows.reverse.map do |row|
          row = row.merge("route" => adapter::ACTIVITIES.display(row["command"]))
          row["skills"] = row["skills"].slice(skill) if skill
          row["summary"] = adapter.summary(row["hunt"]) if command == "hunts"
          row
        end
        return JSON.generate(data) if json

        text = data.map do |row|
          lines = ["#{row["started"]}  #{row["route"]}  #{row["seconds"].round}s  #{row["outcome"]} | #{row["reason"]}"]
          if command == "hunts"
            lines << "  #{row["summary"]}"
            row["hunt"]["visits"].each { |visit| lines << "  #{adapter.detail(visit)}" }
          else
            gains = row["skills"].filter_map do |name, (a, b)|
              "#{name} #{a}→#{b}" if skill || b > a
            end
            lines << "  #{gains.join(", ")}" unless gains.empty?
          end
          lines.join("\n")
        end
      end
      text.empty? ? "No matching training records." : text.join("\n")
    rescue LoadError, SystemCallError => e
      raise Error, "Training records unavailable (#{e.class})"
    end
  end
end
