# frozen_string_literal: true

require "minitest/autorun"
require "ostruct"
require_relative "../lib/cli"
require_relative "../lich/inventory"

class ReportsTest < Minitest::Test
  module Records
    extend self

    module ACTIVITIES
      def self.history_command(command) = command.delete_suffix(" old")
      def self.display(command) = "Route #{command}"
    end

    attr_accessor :history, :sales

    def rates(rows, skill)
      raise "Expected normalized rows" unless rows.map { |r| r["command"] }.uniq == ["practice"]
      raise "Expected selected skill" unless skill == "First Aid"

      { "practice" => { rate: 2.0, sessions: rows.size, gain: 6, seconds: 180 } }
    end

    def summary(hunt) = "Visits #{hunt.fetch("visits").size}"
    def detail(visit) = visit.fetch("reason")
  end

  def setup
    @source = Records.dup
    @source.history = [[10, 14, 60], [21, 23, 120]].map do |a, b, t|
      { "command" => "practice old", "seconds" => t, "outcome" => "complete", "reason" => "finished",
        "skills" => { "First Aid" => [a, b] } }
    end
  end

  def report(command, args = [], json = true)
    DRBridge::Reports.run(command, args, json, adapter: @source)
  end

  def test_rates_pass_normalized_records_to_the_local_provider
    rates = JSON.parse(report("rates", %w[first aid]))
    assert_equal 1, rates.size
    assert_equal "Route practice", rates.first["route"]
    assert_equal 2, rates.first["sessions"]
    assert_equal 2.0, rates.first["rate"]
  end

  def test_history_limits_results_and_hunts_use_local_summaries
    result = JSON.parse(report("history", %w[--last 1]))
    assert_equal 1, result.size
    assert_equal [21, 23], result.first.dig("skills", "First Aid")
    assert_raises(DRBridge::Error) { report("history", %w[--last -2]) }
    @source.history.first["hunt"] = { "visits" => [{ "reason" => "finished" }] }
    assert_equal 1, JSON.parse(report("hunts")).size
    assert_includes report("hunts", [], false), "Visits 1\n  finished"
  end

  def test_offline_sales_use_the_hunt_before_each_sale_and_keep_unknown_amounts
    @source.history = %w[10 12].map do |hour|
      @source.history.first.merge("started" => "2024-01-01T#{hour}:00:00Z", "hunt" => {})
    end
    payment = { "item" => "bundle", "buyer" => "plinth", "markup" => 20, "copper" => 3800, "result" => "sold" }
    sale = { "town" => "Crossing", "skins" => 12, "currency" => "kronars", "outcome" => "complete",
             "started" => "2024-01-01T11:00:00Z", "copper" => 3800, "transactions" => [payment] }
    @source.sales = [sale.merge("started" => "2024-01-01T09:00:00Z", "copper" => nil, "outcome" => "interrupted"),
                     { "started" => "incomplete" }, sale]
    rows = DRBridge::Reports.read_sales(@source)
    assert_equal 2, rows.size
    refute rows.first.key?("previous_hunt")
    assert_equal "2024-01-01T10:00:00Z", rows.last.dig("previous_hunt", "started")
    text = report("sales", [], false)
    assert_match(/3800 copper kronars.*12 skins.*plinth \+20%.*prior hunt/, text.lines.first)
    assert_match(/\? copper kronars.*interrupted/, text.lines.last)
    assert_equal [rows.last], JSON.parse(report("sales", %w[--last 1]))
    assert_raises(DRBridge::Error) { report("sales", ["bogus"]) }
  end

  def test_gains_and_command_mapping
    skills = { "First Aid" => { "gained" => 0.14 }, "Skinning" => { "gained" => 0.0 } }
    client = OpenStruct.new(snapshot: { "skills" => skills })
    assert_equal ["First Aid"], JSON.parse(DRBridge::CLI.run(%w[gains --json], client: client)).keys
    calls = []
    client.define_singleton_method(:perform) { |words| calls << words; {} }
    [%w[health --fresh], %w[wealth], %w[exp], %w[exp first aid], %w[inventory felt satchel --cached],
     %w[find logbook], %w[items], %w[equipment]].each do |cmd|
      DRBridge::CLI.run(cmd + ["--json"], client: client)
    end
    assert_equal [%w[command health], %w[command wealth], %w[command exp all], %w[command exp first aid],
                  ["items", "container", "cached", "felt satchel"], %w[items find fresh logbook],
                  %w[items all fresh], %w[equipment]], calls
  end

  def inventory(mode = "all", query = nil, cached = true)
    DRBridge::Inventory.query(self, self, mode, query, cached)
  end

  def current
    book = OpenStruct.new(id: "2", name: "a logbook", contents: [])
    bag = OpenStruct.new(id: "1", name: "satchel", contents: [book], container?: true, opaque?: @locked)
    bag.contents = [] if @locked
    book.parent_item = bag
    OpenStruct.new(worn: [bag], right_hand: nil, left_hand: nil, room: [OpenStruct.new(id: "3")],
                   last_updated: Time.now, age: 7, total_weight: 14)
  end

  def refresh(timeout:) = raise("unexpected refresh with timeout #{timeout}")
  def item_named?(item, name) = item.name == name

  def test_cached_inventory_includes_nested_items_only_under_carried_roots
    assert_equal(%w[1 2], inventory[:items].map { |i| i[:id] })
    assert_equal(["2"], inventory("container", "satchel")[:items].map { |i| i[:id] })
    assert_equal "satchel", inventory("find", "LOGBOOK")[:items].first[:parent]
    @locked = true
    assert_raises(DRBridge::Error) { inventory("container", "satchel") }
    assert_empty inventory("find", "logbook")[:items]
  end

  def test_refuses_ambiguous_names_and_stale_refreshes
    old = current
    old.worn << OpenStruct.new(id: "4", name: "satchel", contents: [])
    define_singleton_method(:current) { old }
    define_singleton_method(:refresh) do |timeout:|
      assert_operator timeout, :>, 0
      old
    end
    assert_raises(DRBridge::Error) { inventory("container", "satchel") }
    assert_raises(DRBridge::Error) { inventory("all", nil, false) }
  end
end
