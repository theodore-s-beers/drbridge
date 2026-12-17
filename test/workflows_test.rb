# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/cli"

class WorkflowsTest < Minitest::Test
  def setup
    @time = 0.0
    @calls = []
    @states = []
    @replies = []
    @flow = DRBridge::Workflows.new(self, clock: -> { @time }, sleeper: ->(s) { @time += s })
  end

  def state(room = 12, running: false, **extra)
    {
      "character" => "Example", "location" => { "id" => room, "title" => "Room", "npcs" => [] },
      "hands" => { "left" => "Empty", "right" => "Empty" }, "hand_ids" => {}, "posture" => "standing",
      "roundtime" => 0, "cast_roundtime" => 0, "scripts" => running ? [{ "name" => "go2" }] : []
    }.merge(extra.transform_keys(&:to_s))
  end

  def snapshot
    @states.size > 1 ? @states.shift : @states.fetch(0)
  end

  def perform(words)
    @calls << DRBridge::Request.validate(words)
    @replies.shift || { "status" => "complete", "outcome" => "success", "lines" => [], "state" => {} }
  end

  def test_go_uses_one_launch_and_checks_arrival_after_transit
    @states = [state, state(nil, running: true), state(99, running: true), state(99)]
    assert_equal "arrived", @flow.run("go", ["99"])["status"]
    assert_equal [%w[travel Example 12 99]], @calls
    assert_equal "already there", @flow.run("go", ["99"])["status"]
    assert_equal 1, @calls.length
  end

  def test_short_go_and_late_location_update
    @states = [state, state(99)]
    assert_equal "arrived", @flow.run("go", ["99"])["status"]
    @states = [state, state(nil), state(99)]
    assert_equal "arrived", @flow.run("go", ["99"])["status"]
  end

  def test_stopped_short_and_timeout_never_restart_or_kill
    @states = [state, state(23)]
    assert_equal "stopped short", @flow.run("go", ["99"])["status"]
    @states = [state, state(23, running: true)]
    result = @flow.run("go", %w[99 --timeout 1])
    assert_equal "timeout", result["status"]
    assert_equal "go2", result["scripts"].first["name"]
    assert_equal %w[travel travel], @calls.map(&:first)
  end

  def test_unresolved_busy_and_invalid_destinations
    @states = [state(nil)]
    assert_raises(DRBridge::Error) { @flow.run("go", ["99"]) }
    @states = [state(running: true)]
    assert_raises(DRBridge::Error) { @flow.run("go", ["99"]) }
    %w[0 -5 3x].each { |arg| assert_raises(DRBridge::Error) { @flow.run("go", [arg]) } }
    assert_empty @calls
  end

  def test_wait_honors_cast_time_stun_and_timeout
    @states = [state(roundtime: 1, cast_roundtime: 2), state(stunned: true), state]
    assert_equal 2.25, @flow.run("wait", ["ready"])["seconds"]
    @states = [state(cast_roundtime: 100)]
    assert_raises(DRBridge::Error) { @flow.run("wait", %w[ready --timeout 1]) }
    assert_empty @calls
  end

  def test_checks_every_step_before_sending_any
    @states = [state]
    ["get my hood", "look;quit", "drop my bag", "look\nlook"].each do |line|
      assert_raises(DRBridge::Error) { @flow.run("sequence", ["look", line]) }
    end
    assert_empty @calls
  end

  def test_sequence_rechecks_state_waits_and_preserves_step_order
    held = { "hands" => { "left" => "Empty", "right" => "hood" }, "hand_ids" => { "right" => "7" } }
    @states = [state, state(roundtime: 1).merge(held), state.merge(held)]
    @replies = [{ "status" => "complete", "outcome" => "success", "state" => held }]
    lines = ["get my hood from my pack", "wear my hood"]
    result = @flow.run("sequence", lines)
    assert_equal "complete", result["status"]
    assert_equal 1, @time
    assert_equal lines, @calls.map(&:last)
    assert_equal ["hood", "7"], JSON.parse(@calls.last[1]).last
  end

  def test_sequence_stops_before_send_on_busy_or_changed_state
    @states = [state(running: true, roundtime: 60)]
    result = @flow.run("sequence", ["look"])
    assert_match(/script is active/, result["error"])
    assert_equal 0, @time
    @states = [state(roundtime: 1), state(34)]
    assert_match(/State changed/, @flow.run("sequence", ["look"])["error"])
    @states = [state, state(character: "Other")]
    assert_match(/Character changed/, @flow.run("sequence", %w[look look])["error"])
    assert_equal 1, @calls.size
  end

  def test_partial_failed_or_uncertain_replies_stop_without_retry
    @states = [state]
    [%w[complete failed], %w[complete unknown], %w[no_end success]].each do |status, outcome|
      @replies = [{ "status" => status, "outcome" => outcome, "state" => {}, "lines" => ["reply"] }]
      error = assert_raises(DRBridge::CLI::Incomplete) do
        DRBridge::CLI.run(%w[sequence look health --json], client: self)
      end
      assert_equal 1, JSON.parse(error.message)["steps"].size
    end
    assert_equal %w[look look look], @calls.map(&:last)
  end
end
