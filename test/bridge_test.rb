# frozen_string_literal: true

require "minitest/autorun"
require_relative "support"
require "ostruct"
require_relative "commons"

require_relative "../lib/cli"

class BridgeTest < Minitest::Test
  include TestInstallation

  def setup
    install_helpers
    @local, @lich = Socket.pair(:UNIX, :STREAM, 0)
    @local.define_singleton_method(:local_address) { Addrinfo.tcp("127.0.0.1", 50123) }
    @client = DRBridge::Client.new(timeout: 1)
  end

  def teardown
    @local.close
    @lich.close
    super
  end

  # Run the installed helper source with a minimal, offline Lich session.
  def serve(lines: ["Healthy."], status: :complete, room: nil, hunting: true, progress: false)
    raise "unexpected declaration" unless @lich.gets == "SET_FRONTEND_CAPS script_list\n"

    match = /\A;drbridge (50123) ([0-9a-f]{32})(?: (\S+))?\n\z/.match(@lich.gets)
    raise "unexpected command" unless match

    requester = @lich
    requester.define_singleton_method(:declared_feeds) { [:script_list] }
    requester.define_singleton_method(:remote_address) { Addrinfo.tcp("127.0.0.1", 50123) }
    requester.define_singleton_method(:alive?) { true }
    # No puts method on this other client. Accidentally replying there fails.
    other = OpenStruct.new(
      alive?: true,
      declared_feeds: [:script_list],
      remote_address: Addrinfo.tcp("127.0.0.1", 50124)
    )
    env = Module.new
    env.define_singleton_method(:variable) { match.to_a }
    env.define_singleton_method(:detachable_clients_snapshot) { [other, requester] }
    env.define_singleton_method(:checkname) { "Example" }
    env.define_singleton_method(:checkrt) { 0.0 }
    env.define_singleton_method(:checkcastrt) { 0.0 }
    env.const_set(:XMLData, OpenStruct.new(indicator: { "IconBLEEDING" => "n", "IconSITTING" => "y" }, prepared_spell: "None"))
    env.const_set(:Room, OpenStruct.new(current: room && OpenStruct.new(id: room)))
    env.const_set(:DRRoom, OpenStruct.new(title: "[[A ferry]]", npcs: %w[rat rat], exits: []))
    env.const_set(:DRStats, OpenStruct.new(health: 100, fatigue: 92, encumbrance: "None\r\n"))
    env.const_set(:GameObj, OpenStruct.new)
    %i[DRCI DRCH DRCM].each { |name| env.const_set(name, TestCommons.const_get(name)) }
    current = OpenStruct.new(name: "drbridge")
    env.const_set(:SCRIPT_DIR, @scripts)
    lich = env.const_set(:Lich, Module.new)
    inventory = lich.const_set(:Common, Module.new).const_set(:Inventory, Module.new)
    inventory.define_singleton_method(:current) { OpenStruct.new(age: 50.0) }
    inventory.define_singleton_method(:feed_available?) { true }
    inventory.define_singleton_method(:refresh) { raise "doctor may only read the cache" }
    util = lich.const_set(:Util, Module.new)
    @sent = sent = []
    util.define_singleton_method(:capture_command) do |line, *_, **options|
      sent << [line, options]
      OpenStruct.new(status: status, lines: lines)
    end

    baseline = { targets: ["First Aid"], goal: 32, initial: { "First Aid" => 13 } } if progress
    hunt = OpenStruct.new(name: "demo-hunt", paused?: false, vars: ["private"], baseline: baseline)
    scripts = env.const_set(:Script, OpenStruct.new(current: current, running: hunting ? [hunt, current] : [current]))
    @launches = launches = []
    scripts.define_singleton_method(:start) do |name, args|
      launches << [name, args]
      OpenStruct.new(name: name)
    end
    skill = OpenStruct.new(name: "First Aid", rank: 118, percent: 89, exp: 21)
    env.const_set(:DRSkill, OpenStruct.new(list: [skill]))

    env.const_get(:DRSkill).define_singleton_method(:gained_exp) { |_name| 0.15 }
    requester.puts("<prompt>game text</prompt>\nDRBRIDGE/1 #{"a" * 32} {}")
    file = File.expand_path("../lich/drbridge.lic", __dir__)
    env.module_eval(File.read(file), file)
  end

  def test_hunt_baseline_follows_only_the_script_that_registered_it
    install_adapter
    server = Thread.new { serve(progress: true) }
    state = @client.send(:request, @local)
    server.value
    report = DRBridge::Hunt.summary(state, [])
    assert_equal 32, report[:goal]
    assert_equal 8, report.dig(:skills, "First Aid", :change)
    assert_empty @sent
  end

  def test_private_round_trip_and_cli_views
    server = Thread.new { serve }
    state = @client.send(:request, @local)
    server.value
    assert_equal(:wait_readable, @lich.read_nonblock(1, exception: false))
    assert_equal("None", state.dig("health", "encumbrance"))
    assert_equal(false, state.dig("health", "bleeding"))
    assert_equal(["demo-hunt"], state["scripts"].map { |s| s["name"] })
    refute state["scripts"].first.key?("hunt")
    fixture = OpenStruct.new(snapshot: state)
    run_cli = ->(*args) { DRBridge::CLI.run(args, client: fixture) }
    assert_includes(run_cli.call, "A ferry (map ID unknown)")
    assert_includes(run_cli.call("location"), "2 × rat")
    assert_includes(run_cli.call("health"), "Stamina 92%")
    assert_equal("demo-hunt", run_cli.call("scripts"))
    refute_includes state.to_json, "private"
    assert_includes(run_cli.call("skills", "first", "aid"), "21/34")
    assert_equal(state, JSON.parse(run_cli.call("status", "--json")))
    assert_equal(state["skills"], JSON.parse(run_cli.call("--json", "skills", "First Aid")))
    assert_raises(DRBridge::Error) { run_cli.call("skills", "Unknown") }
  end

  def test_training_routes_are_optional
    server = Thread.new { serve }
    assert_raises(DRBridge::Refused) { @client.send(:request, @local, ["routes"]) }
    server.value
    install_adapter
    server = Thread.new { serve }
    assert_equal %w[practice study], @client.send(:request, @local, ["routes"])["routes"]
    server.value
  end

  def test_doctor_uses_only_cached_state_during_training
    server = Thread.new { serve }
    data = @client.send(:request, @local, ["doctor"])
    server.value
    assert_equal DRBridge::Request::REVISION, data["revision"]
    assert_equal "Example", data["character"]
    assert_equal 50, data["inventory_age"]
    assert data["feed_seen"]
    assert_empty data["missing"]
    assert_empty @sent
    assert_empty @launches
  end

  def test_game_command_and_response_on_private_channel
    server = Thread.new { serve }
    data = @client.send(:request, @local, %w[command health])
    server.value
    assert_equal({ "action" => "command", "status" => "complete", "lines" => ["Healthy."] }, data.slice("action", "status", "lines"))
    assert_equal "sitting", data.dig("state", "posture")
    assert_equal 0, data.dig("state", "roundtime")
    assert_equal([["health", { usexml: false, use_fput: false, timeout: 4 }]], @sent)
  end

  def test_uses_lich_health_and_money_parsers_and_keeps_raw_lines
    health = ["Your body feels great.", "You have no significant injuries."]
    server = Thread.new { serve(lines: health) }
    data = @client.send(:request, @local, %w[command health])
    server.value
    assert_equal health, data["lines"]
    assert_equal [], data.dig("health", "wounds")
    assert_equal false, data.dig("health", "diseased")

    server = Thread.new { serve(lines: ["Wealth:", "1 gold (1000 copper Kronars)"]) }
    data = @client.send(:request, @local, %w[command wealth])
    server.value
    assert_equal({ "kronars" => 1000 }, data["copper"])

    server = Thread.new { serve(lines: health, status: :no_end) }
    data = @client.send(:request, @local, %w[command health])
    server.value
    refute data.key?("health")
    assert_equal "unknown", data["outcome"]
  end

  def test_active_script_blocks_step_in_lich_before_capture
    server = Thread.new { serve }
    assert_raises(DRBridge::Error) { @client.send(:request, @local, ["step", "[]", "look"]) }
    server.value
    assert_empty @sent
  end

  def test_travel_rechecks_character_room_and_existing_training_in_the_helper
    install_adapter
    server = Thread.new { serve(room: 12, hunting: false) }
    data = @client.send(:request, @local, %w[travel Example 12 99])
    server.value
    assert_equal "started", data["status"]
    assert_equal [%w[go2 99]], @launches
    [["Other", 12, false], ["Example", 13, false], ["Example", 12, true]].each do |name, room, hunting|
      server = Thread.new { serve(room: room, hunting: hunting) }
      assert_raises(DRBridge::Error) { @client.send(:request, @local, ["travel", name, "12", "99"]) }
      server.value
      assert_empty @launches
    end
  end

  def test_multiple_frames_in_one_read
    @lich.puts("unrelated", "DRBRIDGE/1 abc {\"event\":\"first\"}", "DRBRIDGE/1 abc {\"event\":\"second\"}")
    received = []
    @client.send(:each_reply, @local, "abc") do |data|
      received << data.fetch("event")
      break if received.length == 2
    end

    assert_equal(%w[first second], received)
  end

  def test_timeout_on_idle_connection
    client = DRBridge::Client.new(timeout: 0.02)
    error = assert_raises(DRBridge::Error) { client.send(:request, @local) }
    assert_match(/No DRBridge reply/, error.message)
  end

  def test_malformed_reply_and_eof
    @lich.puts("DRBRIDGE/1 test bad-json")
    @lich.close
    assert_raises(DRBridge::Error) { @client.send(:read_reply, @local, "test") }
    error = assert_raises(DRBridge::Error) { @client.send(:read_reply, @local, "test") }
    assert_match(/closed/, error.message)
  end

  def test_reject_invalid_port_and_commands_before_connecting
    %w[0 -1 65536 junk].each do |port|
      assert_raises(DRBridge::Error) { DRBridge::Client.new(port: port) }
    end

    [%w[train], %w[run], %w[status north], %w[stop a b], %w[watch --seconds -1]].each do |args|
      assert_raises(DRBridge::Error) { DRBridge::CLI.run(args, client: Object.new) }
    end
  end
end
