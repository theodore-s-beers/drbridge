# frozen_string_literal: true

require "minitest/autorun"
require "ostruct"
require_relative "commons"
require_relative "../lib/cli"
require_relative "../lich/command"

class DeliveryTest < Minitest::Test
  def setup
    @socket, @peer = Socket.pair(:UNIX, :STREAM, 0)
    @socket.define_singleton_method(:local_address) { Addrinfo.tcp("127.0.0.1", 50123) }
    @client = DRBridge::Client.new(timeout: 0.1)
  end

  def teardown
    @socket.close
    @peer.close
  end

  def test_connection_closed_after_send_carries_the_command
    server = Thread.new do
      @peer.gets
      sent = @peer.gets
      @peer.close_write
      DRBridge::Request.decode(sent.split.last)
    end
    error = assert_raises(DRBridge::Unconfirmed) { @client.send(:request, @socket, %w[command look]) }
    assert_equal %w[command look], server.value
    assert_equal "look", error.action
    assert_match(/may have run/, error.message)
    assert_equal :wait_readable, @peer.read_nonblock(1, exception: false)
  end

  def test_timeout_after_send_masks_script_arguments
    error = assert_raises(DRBridge::Unconfirmed) { @client.send(:request, @socket, %w[run demo private]) }
    assert_equal "run demo", error.action
    refute_includes error.message, "private"
  end

  def test_preflight_denial_differs_from_failure_after_send
    [false, true].each do |attempted|
      server = Thread.new do
        @peer.gets
        token = @peer.gets.split[2]
        @peer.puts("DRBRIDGE/1 #{token} #{JSON.generate(error: 'error', attempted: attempted)}")
      end
      expected = attempted ? DRBridge::Unconfirmed : DRBridge::Refused
      assert_raises(expected) { @client.send(:request, @socket, %w[command look]) }
      server.value
    end
  end

  def test_lost_second_reply_preserves_first_and_never_attempts_third
    calls = []
    client = Object.new
    client.define_singleton_method(:snapshot) do
      { "character" => "Example", "location" => { "id" => 12 }, "roundtime" => 0, "cast_roundtime" => 0, "scripts" => [] }
    end
    client.define_singleton_method(:perform) do |words|
      calls << words.last
      raise DRBridge::Unconfirmed.new(words, "Lost reply") if calls.size == 2

      { "outcome" => "success", "status" => "complete", "state" => {}, "lines" => ["first reply"] }
    end
    error = assert_raises(DRBridge::CLI::Incomplete) do
      DRBridge::CLI.run(%w[sequence look stand health --json], client: client)
    end
    report = JSON.parse(error.message)
    assert_equal %w[look stand], calls
    assert_equal ["first reply"], report.dig("steps", 0, "lines")
    assert_equal "stand", report.dig("steps", 1, "command")
    assert_equal "delivery_uncertain", report.dig("steps", 1, "reason")
    assert_equal "unknown", report.dig("steps", 1, "outcome")
  end
end

class ReplyTest < Minitest::Test
  def run_command(line, lines)
    cmd = DRBridge::Command.new(items: nil, healing: nil, money: TestCommons::DRCM, readiness: -> { {} })
    cmd.call("command", [line]) { OpenStruct.new(status: :complete, lines: lines) }
  end

  def test_wealth_header_does_not_mean_zero
    [["Wealth:"], ["Wealth:", "A visitor arrives."], ["1 gold (1000 copper Kronars)"]].each do |lines|
      reply = run_command("wealth", lines)
      assert_equal "unknown", reply[:outcome]
      refute reply.key?(:copper)
      assert_equal lines, reply[:lines]
    end
    reply = run_command("wealth", ["Wealth:", "1 gold (1000 copper Kronars)"])
    assert_equal "success", reply[:outcome]
    assert_equal({ "kronars" => 1000 }, reply[:copper])
  end

  def test_exp_needs_the_requested_data_and_a_footer
    skill = "    First Aid:    10 50.00% engaged       (22/34)"
    footer = "Time Development Points: 20  Favors: 3  Deaths: 0  Departs: 0"
    help = "EXP HELP for more information"
    [[help], [footer, help], [skill], [footer, skill], ["Other: 10 1% clear (0/34)", footer]].each do |lines|
      assert_equal "unknown", run_command("exp first aid", lines)[:outcome]
    end
    assert_equal "success", run_command("exp First Aid", [skill, footer, help])[:outcome]
    row = "Shield Usage: 20 10% very engaged (23/34)     Light Armor: 30 25% perusing (2/34)"
    assert_equal "unknown", run_command("exp all", [row, footer])[:outcome]
    assert_equal "success", run_command("exp all", [row, "Total Ranks Displayed: 50", footer])[:outcome]
  end

  def test_other_partial_replies
    assert_equal "unknown", run_command("health", ["Your body feels good."])[:outcome]
    assert_equal "unknown", run_command("inventory", ["[Use INVENTORY HELP for more options.]"])[:outcome]
  end

  def test_capture_does_not_imply_success
    reply = Struct.new(:status, :lines).new(:complete, ["I could not find what you were referring to."])
    classify = -> { DRBridge::Reply.classify("look in my bag", reply, {}, {}, nil) }
    assert_equal "object_not_found", classify.call[:reason]
    reply.lines = ["...wait 3 seconds."]
    assert_equal "roundtime", classify.call[:reason]
    reply.lines = ["A visitor arrives."]
    assert_equal "unknown", classify.call[:outcome]
    reply.lines = ["In the grey bag you see an apple."]
    assert_equal "success", classify.call[:outcome]
    reply.status = :no_end
    assert_equal "unknown", classify.call[:outcome]
  end

  def test_item_patterns_must_agree_with_hand_ids
    items = Module.new
    items.const_set(:GET_ITEM_SUCCESS_PATTERNS, [/^You get/])
    items.const_set(:GET_ITEM_FAILURE_PATTERNS, [/^Get what/])
    reply = Struct.new(:status, :lines).new(:complete, ["You get a hood."])
    before = { hand_ids: { right: nil } }
    after = { hand_ids: { right: "123" } }
    classify = ->(state) { DRBridge::Reply.classify("get my hood", reply, before, state, items) }
    assert_equal "success", classify.call(after)[:outcome]
    assert_equal "unknown", classify.call(before)[:outcome]
    reply.lines << "Get what?"
    assert_equal "failed", classify.call(after)[:outcome]
  end
end

class DestinationTest < Minitest::Test
  def setup
    @items = Module.new
    @items.const_set(:PUT_AWAY_ITEM_SUCCESS_PATTERNS, TestCommons::DRCI::PUT_AWAY_ITEM_SUCCESS_PATTERNS)
    @items.const_set(:WEAR_ITEM_SUCCESS_PATTERNS, TestCommons::DRCI::WEAR_ITEM_SUCCESS_PATTERNS)
    @items.define_singleton_method(:held_id) { |name| "7" if name == "hood" }
    @items.define_singleton_method(:worn_ref) { |name| name == "pack" ? "#42" : "my #{name}" }
    @items.define_singleton_method(:stored_id) do |name, bag, snapshot:|
      TestCommons::DRCI.stored_id(name, bag, snapshot: snapshot)
    end
    @after = false
    @old = {}
    @fresh = {}
    @refreshes = 0
    @calls = []
    @guard = JSON.generate(["Example", 12, nil, [nil, nil], ["hood", "7"]])
    @context = { "character" => "Example", "location" => { "id" => 12 }, "scripts" => [] }
  end

  def current = @old

  def refresh(timeout:)
    assert_operator timeout, :>, 0
    @refreshes += 1
    @fresh
  end

  def put(line = "put my hood in my pack")
    readiness = lambda do
      { hands: { right: @after ? "Empty" : "hood" }, hand_ids: { right: @after ? nil : "7" },
        roundtime: 0, cast_roundtime: 0 }
    end
    command = DRBridge::Command.new(items: @items, healing: nil, money: nil, readiness: readiness, inventory: self)
    command.call("step", [@guard, line], context: @context) do |sent|
      @calls << sent
      @after = true
      response = line.start_with?("wear") ? "You pull your hood over your head." : "You put your hood in your pack."
      OpenStruct.new(status: :complete, lines: [response])
    end
  end

  def pack(id)
    bag = OpenStruct.new(worn?: true)
    bag.define_singleton_method(:contents) { |relation| relation == :in ? [OpenStruct.new(id: id, name: "hood")] : [] }
    { "42" => bag }
  end

  def test_same_id_in_expected_container
    @fresh = pack("7")
    result = put
    assert_equal "success", result[:outcome]
    assert_equal({ container_id: "42", item_id: "7", relation: "in" }, result[:destination])
    assert_equal 1, @refreshes
    assert_equal 1, @calls.size
  end

  def test_same_name_different_id_never_confirms
    @fresh = pack("8")
    result = put
    assert_equal "unknown", result[:outcome]
    assert_equal "destination_unconfirmed", result[:reason]
    assert_equal 1, @calls.size
  end

  def test_stale_inventory_never_confirms
    @old = @fresh = pack("7")
    assert_equal "unknown", put[:outcome]
  end

  def test_unresolved_destination_stops_before_sending
    assert_raises(DRBridge::Error) { put("put my hood in my bag") }
    assert_empty @calls
  end

  def test_wear_requires_worn_id
    @fresh = { "7" => OpenStruct.new(worn?: false) }
    assert_equal "unknown", put("wear my hood")[:outcome]
    @after = false
    @fresh = { "7" => OpenStruct.new(worn?: true) }
    assert_equal "success", put("wear my hood")[:outcome]
  end
end

class CheckedCommandTest < Minitest::Test
  def setup
    @state = { hand_ids: { right: nil }, hands: { right: "Empty" }, roundtime: 0, cast_roundtime: 0 }
    @context = { "character" => "Example", "location" => { "id" => 12 }, "scripts" => [] }
    @guard = JSON.generate(["Example", 12, nil, [nil, nil], ["Empty", nil]])
    @items = Module.new
    @items.const_set(:GET_ITEM_SUCCESS_PATTERNS, [/^You get/])
    @command = DRBridge::Command.new(items: @items, healing: nil, money: nil, readiness: -> { @state })
  end

  def test_receiving_a_different_item_stops_the_sequence
    @items.define_singleton_method(:held_id) { |name, except:| name == "book" && except.empty? ? "7" : nil }
    response = @command.call("step", [@guard, "get my hood from my backpack"], context: @context) do
      @state = { hand_ids: { right: "7" } }
      Struct.new(:status, :lines).new(:complete, ["You get a book."])
    end
    assert_equal "unknown", response[:outcome]
    assert_equal "item_change_unconfirmed", response[:reason]
  end

  def test_changed_room_or_ambiguous_held_item_prevents_send
    @items.define_singleton_method(:held_id) { |_| nil }
    assert_raises(DRBridge::Error) do
      @command.call("step", [@guard, "wear my hood"], context: @context) { flunk }
    end
    @context["location"]["id"] = 13
    assert_raises(DRBridge::Error) do
      @command.call("step", [@guard, "look"], context: @context) { flunk }
    end
  end
end
