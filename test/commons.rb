# frozen_string_literal: true

# Exercise the installed Lich parsers on request. Standalone tests use only
# the responses and item patterns needed for these synthetic examples.
if ENV["DRBRIDGE_LICH"]
  $ORDINALS ||= [] # Normally initialized by the running Lich session.
  %w[common-healing-data common-healing common-money-data common-items].each do |file|
    require File.expand_path("lib/dragonrealms/commons/#{file}", ENV.fetch("DRBRIDGE_LICH"))
  end
  TestCommons = Lich::DragonRealms
else
  module TestCommons
    module DRCM
      WEALTH_COPPER_REGEX = /\((?<coppers>\d+) copper (?<currency>Kronars)\)/
    end

    module DRCH
      def self.parse_health_lines(_lines)
        OpenStruct.new(wounds: {}, bleeders: {}, parasites: {}, lodged: {}, poisoned: false, diseased: false, score: 0)
      end
    end

    module DRCI
      PUT_AWAY_ITEM_SUCCESS_PATTERNS = [/^You put/].freeze
      WEAR_ITEM_SUCCESS_PATTERNS = [/^You pull/].freeze

      def self.stored_id(ref, bag, snapshot:)
        snapshot.fetch(bag).contents(:in).find { |item| "##{item.id}" == ref }&.id
      end

      %i[item_named? held_id worn_ref get_inventory_by_type].each do |method|
        define_singleton_method(method) { raise "unexpected #{method}" }
      end
    end
  end
end
