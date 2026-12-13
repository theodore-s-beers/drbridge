# frozen_string_literal: true

require "base64"
require "json"

module DRBridge
  class Error < StandardError
  end

  # Shared validation on each side of the Lich connection. Never splice
  # user text (including script arguments) into a frontend command line.
  module Request
    NAME = /\A[a-zA-Z0-9_][a-zA-Z0-9_-]*\z/ unless const_defined?(:NAME, false)
    remove_const(:REVISION) if const_defined?(:REVISION, false)
    REVISION = 3

    def self.encode(words)
      validate(words)
      Base64.strict_encode64(JSON.generate(words))
    end

    def self.decode(encoded)
      raise Error, "Request too long" if encoded.bytesize > 8192

      validate(JSON.parse(Base64.strict_decode64(encoded)))
    rescue ArgumentError, JSON::ParserError
      raise Error, "Malformed request"
    end

    def self.validate(words)
      unless words.is_a?(Array) &&
             words.all? { |s| s.is_a?(String) && !s.match?(/[[:cntrl:]]/) } &&
             JSON.generate(words).bytesize <= 6000
        raise Error, "Expected one short line of text"
      end

      action, *args = words
      case action
      when "travel"
        unless args.size == 3 && !args.first.empty? && args.drop(1).all? { |id| /\A[1-9]\d*\z/.match?(id) }
          raise Error, "Expected character, starting room and destination"
        end
      when "items"
        mode, source, query = args
        unless %w[fresh cached].include?(source) &&
               ((mode == "all" && args.size == 2) ||
                (%w[container find].include?(mode) && args.size == 3 && !query.strip.empty?))
          raise Error, "Use dr items, dr inventory CONTAINER or dr find TEXT"
        end
      when "equipment", "doctor"
        raise Error, "Usage: dr #{action}" unless args.empty?
      when "step"
        raise Error, "Malformed sequence step" unless args.size == 2

        validate(["command", args.last])
      when "command"
        line = args.join(" ").strip
        raise Error, "Expected a single game command" if line.empty? || line.include?(";") || line.start_with?(",", "<")
      when "run", "stop", "pause", "resume"
        return words if action != "run" && args.empty?

        unless NAME.match?(args.first) && (action == "run" || args.size == 1)
          raise Error, "Use an exact script name without the extension"
        end

        raise Error, "Bridge helpers cannot control themselves" if args.first.downcase.start_with?("drbridge")
      when "train"
        raise Error, "Specify a training route" if args.join(" ").strip.empty?
      when "routes"
        raise Error, "Usage: dr routes" unless args.empty?
      when "watch"
        raise Error, "Invalid watch mode" unless args.empty? || args == ["lines"]
      else
        raise Error, "Unknown bridge action"
      end

      words
    end
  end
end
