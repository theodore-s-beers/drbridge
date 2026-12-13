# frozen_string_literal: true

require "minitest/autorun"
require_relative "support"
require "tmpdir"

require_relative "../lich/controller"

class ControllerTest < Minitest::Test
  class Worker
    attr_accessor :stop_requested
    attr_reader :name, :child_scripts, :killed

    def initialize(name)
      @name = name
      @child_scripts = []
    end

    def stopping? = false
    def pause = @paused = true
    def unpause = @paused = false
    def paused? = @paused
    def kill = @killed = true
    def join(_) = @killed || name == "demo-train"
  end

  def setup
    @launched = []
    @running = []
    @controller = DRBridge::Controller.new(self, DemoAdapter, "", "Example")
  end

  attr_reader :running

  def start(name, args)
    @launched << [name, args]
    worker = Worker.new(name)
    if name == "demo-train"
      running << Worker.new(DemoAdapter::ACTIVITIES.resolve(args).split.first)
    else
      running << worker
    end

    worker
  end

  def test_training_requires_a_matching_local_configuration
    assert_equal %w[practice study], @controller.routes
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "demo-train.lic"), "")
      [nil, DemoAdapter].each do |adapter|
        controller = DRBridge::Controller.new(self, adapter, dir, "Other")
        assert_raises(DRBridge::Error) { controller.routes }
        assert_raises(DRBridge::Error) { controller.call(%w[train practice]) }
      end
      other = DRBridge::Controller.new(self, DemoAdapter, dir, "Other")
      assert_raises(DRBridge::Error) { other.call(%w[run demo-train practice]) }
      running << Worker.new("researcher")
      assert_raises(DRBridge::Error) { other.call(%w[stop]) }
      refute running.first.killed
    end
    assert_empty @launched
  end

  def test_training_uses_dispatcher_preserves_lock_and_refuses_overlap
    result = @controller.call(%w[train practice lock])
    assert_equal("running", result[:status])
    assert_equal("demo-hunt", result[:script])
    assert_raises(DRBridge::Error) { @controller.call(%w[train study]) }
    assert_equal([["demo-train", "practice lock"]], @launched)
  end

  def test_busy_travel_and_bad_route_do_not_start_anything
    assert_raises(DRBridge::Error) { @controller.call(%w[train nothing]) }
    running << Worker.new("go2")
    assert_raises(DRBridge::Error) { @controller.call(%w[train practice]) }
    assert_empty(@launched)
  end

  def test_dispatcher_resolves_worker_with_arguments_and_delegates_stop
    result = @controller.call(%w[train study])
    assert_equal "researcher", result[:script]
    assert_raises(DRBridge::Error) { @controller.call(%w[train practice]) }
    assert_equal "stopped", @controller.call(["stop"])[:status]
    assert running.first.killed
  end

  def test_training_stop_is_cooperative_even_when_paused
    root = Worker.new("demo-hunt")
    child = Worker.new("combat-trainer")
    root.child_scripts << child
    running.push(root, child)
    @controller.call(["pause"])
    assert(root.paused?)
    assert(child.paused?)
    assert_raises(DRBridge::Error) { @controller.call(%w[stop combat-trainer]) }
    refute(root.stop_requested)
    assert_equal("stop requested", @controller.call(["stop"])[:status])
    assert(root.stop_requested)
    refute(child.paused?)
    refute(root.paused?)
    refute(root.killed)
    refute(child.killed)
  end

  def test_only_exact_installed_names_and_no_implicit_arbitrary_stop
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "wait.lic"), "")
      controller = DRBridge::Controller.new(self, nil, dir, "Example")
      assert_raises(DRBridge::Error) { controller.call(%w[run wai]) }
      controller.call(%w[run wait 30])
      assert_equal([["wait", "30"]], @launched)
      assert_raises(DRBridge::Error) { controller.call(%w[run wait 5]) }
      assert_raises(DRBridge::Error) { controller.call(%w[stop]) }
      assert_raises(DRBridge::Error) { controller.call(%w[stop wai]) }
      assert_equal("paused", controller.call(%w[pause wait])[:status])
      assert_equal("resumed", controller.call(%w[resume wait])[:status])
      assert_equal("stopped", controller.call(%w[stop wait])[:status])
      assert(running.first.killed)
    end
  end

  def test_wire_format_preserves_quotes_and_rejects_multiple_commands
    words = ["command", "look at \"a thing\""]
    wire = DRBridge::Request.encode(words)
    assert_match(/\A\S+\z/, wire)
    assert_equal(words, DRBridge::Request.decode(wire))
    [";go2", "look;quit", "look\nquit", "look\rquit", "<c>look"].each do |line|
      assert_raises(DRBridge::Error) { DRBridge::Request.encode(["command", line]) }
    end

    [%w[run ../go2], %w[run drbridge], %w[pause .*], %w[run drbridge-watch]].each do |args|
      assert_raises(DRBridge::Error) { DRBridge::Request.encode(args) }
    end
  end
end
