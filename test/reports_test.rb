# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/cli"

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

  def test_offline_reports_require_local_integration_without_connecting
    previous = ENV["DRBRIDGE_LICH"]
    Dir.mktmpdir do |empty|
      ENV["DRBRIDGE_LICH"] = empty
      [%w[history], %w[hunts], %w[rates Evasion], %w[sales]].each do |command|
        error = assert_raises(DRBridge::Error) { DRBridge::CLI.run(command, client: Object.new) }
        assert_match(/local training integration/, error.message)
      end
    end
  ensure
    ENV["DRBRIDGE_LICH"] = previous
  end
end
