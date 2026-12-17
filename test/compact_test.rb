# frozen_string_literal: true

require "minitest/autorun"
require "stringio"
require_relative "../lib/cli"

class CompactTest < Minitest::Test
  def setup
    @state = {
      "character" => "Example", "captured_at" => "2024-01-01T12:02:03Z",
      "scripts" => [{ "name" => "demo-hunt", "mode" => "practice", "hunt" => {} }],
      "health" => { "vitality" => 99, "bleeding" => false },
      "location" => { "id" => 42, "npcs" => %w[snake snake] },
      "skills" => {
        "First Aid" => { "mindstate" => 9, "rank" => 135, "percent" => 50, "gained" => 0.5 },
        "Stealth" => { "mindstate" => 14, "rank" => 99, "percent" => 40, "gained" => 0 },
        "Evasion" => { "mindstate" => 1, "rank" => 133, "percent" => 0, "gained" => 0.2 }
      }
    }
    @client = Struct.new(:snapshot).new(@state)
  end

  def query(*args)
    DRBridge::CLI.run(args, client: @client)
  end

  def test_mixed_skill_names_and_explicit_zero_gains
    expected = ["First Aid", "Stealth"]
    assert_equal expected, JSON.parse(query("skills", "first", "aid", "Stealth", "STEALTH", "--json")).keys
    assert_equal expected, JSON.parse(query("skills", "First Aid,stealth", "--json")).keys
    assert_equal expected, JSON.parse(query("gains", "First Aid", "stealth", "--json")).keys
    assert_equal ["First Aid", "Evasion"], JSON.parse(query("gains", "--json")).keys
    refute_includes query("gains"), "Stealth"
    assert_raises(DRBridge::Error) { query("skills", "") }
    assert_raises(DRBridge::Error) { query("skills", "Stealth", "badskill") }
  end

  def test_hunt_distinguishes_targets_from_optional_skills
    @state["scripts"].first["hunt"] = {
      "profile" => "practice", "started_at" => Time.utc(2024, 1, 1, 12).to_i,
      "goal" => 34, "targets" => ["Stealth", "First Aid"], "initial" => { "Stealth" => 5, "First Aid" => 10 }
    }
    text = query("hunt", "Evasion")
    assert_includes text, "2m 3s"
    assert_includes text, "Stealth 14/34 (+9) goal 34"
    assert_includes text, "First Aid 9/34 (-1) goal 34"
    assert_equal "Evasion 1/34", text.lines.last.chomp
    assert_equal 123, JSON.parse(query("hunt", "--json")).fetch("seconds")
    @state["scripts"].first["name"] = "another-hunt"
    assert_includes query("hunt"), "First Aid"
  end

  def test_no_hunt_or_older_script_never_invents_a_baseline
    assert_includes query("hunt", "Stealth"), "No baseline"
    assert_nil JSON.parse(query("hunt", "Stealth", "--json")).dig("skills", "Stealth", "change")
    @state["scripts"] = [{ "name" => "combat-trainer" }]
    assert_includes query("hunt"), "combat-trainer"
    @state["scripts"] = []
    assert_equal({ "active" => false }, JSON.parse(query("hunt", "--json")))
  end

  def watch(*args)
    state = @state
    updated = state.merge("roundtime" => 3, "scripts" => [], "skills" => state["skills"].transform_values do |row|
      row.merge("mindstate" => row["mindstate"] + 1)
    end)
    client = Object.new
    client.define_singleton_method(:watch) do |lines:, &sink|
      sink.call("event" => "snapshot", "state" => state)
      sink.call("event" => "line", "text" => "unrelated\nYou hide.\nA snake arrives.") if lines
      sink.call("event" => "snapshot", "state" => updated)
      raise "ignored --until"
    end
    out = StringIO.new
    DRBridge::CLI.run(["watch", "--until", "demo-hunt", *args], client: client, out: out)
    out.string
  end

  def test_filtered_watch_excludes_unrequested_fields_including_the_first_json_frame
    events = watch("--skills", "Stealth,First Aid", "--match", "HIDE", "--json").lines.map { |line| JSON.parse(line) }
    assert_equal(%w[snapshot line skill skill absent], events.map { |e| e["event"] })
    assert_equal ["Stealth", "First Aid"], events.first.dig("state", "skills").keys
    assert_equal "You hide.", events[1]["text"]
    refute_includes events.to_s, "Evasion"
    refute_includes events.to_s, "roundtime"
  end

  def test_literal_match_only_and_bad_filters
    assert_equal "A snake arrives.\ndemo-hunt is no longer running.\n", watch("--match", ".*", "--match", "SNAKE")
    assert_raises(DRBridge::Error) { watch("--match", " ") }
    assert_raises(DRBridge::Error) { watch("--skills", "badskill") }
  end
end
