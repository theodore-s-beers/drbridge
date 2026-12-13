# frozen_string_literal: true

module DRBridge
  module Skills
    # Resolve against this character's actual skill names. Prefer the longest
    # match so unquoted multiword names still work alongside other skills.
    def self.names(rows, args)
      lookup = rows.keys.to_h { |name| [name.downcase, name] }
      max_words = lookup.keys.map { |name| name.split.size }.max || 1
      names = []
      args.join(" ").split(",", -1).each do |group|
        words = group.downcase.split
        raise Error, "Expected a skill name" if words.empty?

        until words.empty?
          size = [max_words, words.size].min.downto(1).find { |n| lookup.key?(words.first(n).join(" ")) }
          raise Error, "Unknown skill near '#{words.first}'. Try dr skills." unless size

          names << lookup.fetch(words.shift(size).join(" "))
        end
      end
      raise Error, "Expected a skill name" if names.empty?

      names.uniq
    end
  end
end
