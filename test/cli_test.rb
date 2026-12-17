# frozen_string_literal: true

require "minitest/autorun"
require "stringio"

require_relative "../lib/cli"

class CliTest < Minitest::Test
  def test_watch_streams_initial_state_changes_and_completion
    state = {
      "character" => "Example",
      "captured_at" => "2024-01-01T20:00:00Z",
      "location" => { "title" => "Meadow", "id" => 42, "npcs" => %w[rat rat] },
      "health" => { "vitality" => 100 },
      "hands" => {},
      "scripts" => [{ "name" => "demo-hunt", "mode" => "practice" }],
      "skills" => { "Skinning" => { "rank" => 120, "percent" => 60, "mindstate" => 8 } }
    }
    updated = state.merge(
      "scripts" => [],
      "health" => { "vitality" => 96 },
      "skills" => { "Skinning" => { "rank" => 120, "percent" => 62, "mindstate" => 15 } }
    )
    client = Object.new
    client.define_singleton_method(:watch) do |lines:, &sink|
      sink.call("event" => "snapshot", "state" => state)
      sink.call("event" => "snapshot", "state" => state)
      sink.call("event" => "line", "text" => "A rat arrives.") if lines
      sink.call("event" => "snapshot", "state" => updated)
      raise "did not stop on completion"
    end

    out = StringIO.new
    args = %w[watch --lines --until demo-hunt --json]
    DRBridge::CLI.run(args, client: client, out: out)
    records = out.string.lines.map { |line| JSON.parse(line) }
    assert_equal(%w[snapshot line health scripts skill absent], records.map { |row| row["event"] })
    assert_equal(8, records[4].dig("previous", "mindstate"))
    assert_equal(15, records[4].dig("value", "mindstate"))
  end

  def test_inventory_sends_one_command_and_shows_incomplete_capture
    client = Object.new
    commands = []
    client.define_singleton_method(:perform) do |request|
      commands << request
      { "action" => "command", "status" => "no_end", "lines" => ["A satchel"] }
    end

    output = DRBridge::CLI.run(["inventory"], client: client)
    assert_includes(output, "A satchel")
    assert_includes(output, "no_end")
    assert_equal([%w[command inventory]], commands)
  end

  def test_command_warnings_for_unconfirmed_destination_and_reports
    reply = nil
    client = Object.new
    client.define_singleton_method(:perform) { |_| reply }

    reply = { "action" => "command", "status" => "complete", "reason" => "destination_unconfirmed",
              "lines" => ["You put your hood in your pack."] }
    assert_includes DRBridge::CLI.run(["command", "put my hood in my pack"], client: client),
                    "Destination unconfirmed"

    reply = { "action" => "command", "status" => "complete", "reason" => "unconfirmed", "lines" => ["Wealth:"] }
    assert_includes DRBridge::CLI.run(["wealth"], client: client), "Could not verify a complete report"

    reply = { "action" => "command", "status" => "complete", "reason" => "unconfirmed", "lines" => ["Something."] }
    assert_equal "Something.", DRBridge::CLI.run(["command", "look"], client: client)
  end

  def test_command_mapping_to_bridge_requests
    calls = []
    client = Object.new
    client.define_singleton_method(:perform) do |words|
      calls << words
      { "action" => words.first, "script" => words[1], "status" => "stopped" }
    end

    outputs = [%w[health --fresh], %w[wealth], %w[exp], %w[exp first aid], %w[inventory felt satchel --cached],
               %w[find logbook], %w[items], %w[equipment], %w[stop wait]].map do |cmd|
      DRBridge::CLI.run(cmd + ["--json"], client: client)
    end
    assert_equal [%w[command health], %w[command wealth], %w[command exp all], %w[command exp first aid],
                  ["items", "container", "cached", "felt satchel"], %w[items find fresh logbook],
                  %w[items all fresh], %w[equipment], %w[stop wait]], calls
    assert_equal({ "action" => "stop", "script" => "wait", "status" => "stopped" }, JSON.parse(outputs.last))
  end
end
