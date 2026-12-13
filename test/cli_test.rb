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

  def test_control_commands_have_a_machine_readable_result
    client = Object.new
    client.define_singleton_method(:perform) do |request|
      { "action" => request.first, "script" => "wait", "status" => "stopped" }
    end

    output = DRBridge::CLI.run(%w[stop wait --json], client: client)
    assert_equal("stopped", JSON.parse(output).fetch("status"))
  end
end
