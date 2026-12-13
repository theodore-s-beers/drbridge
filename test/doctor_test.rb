# frozen_string_literal: true

require "minitest/autorun"
require_relative "support"
require "tmpdir"
require_relative "../lib/cli"
require_relative "../lib/doctor"

class DoctorTest < Minitest::Test
  include TestInstallation

  def setup
    install_helpers
    @previous = ENV["DRBRIDGE_LICH"]
    ENV["DRBRIDGE_LICH"] = @lich_dir
    @calls = []
    @probe = { "action" => "doctor", "character" => "Example", "revision" => DRBridge::Request::REVISION,
               "lich_version" => "5.25.1", "missing" => [], "feed_seen" => true, "inventory_age" => 51.5 }
  end

  def teardown
    ENV["DRBRIDGE_LICH"] = @previous
    super
  end

  def snapshot
    @calls << :snapshot
    { "character" => "Example", "scripts" => [{ "name" => "active" }] }
  end

  def perform(words)
    @calls << words
    @probe
  end

  def watch(lines: false)
    @calls << [:watch, lines]
    yield({ "event" => "snapshot", "state" => { "character" => "Example" } })
    flunk "doctor should stop after one snapshot"
  end

  def test_cached_probes_only
    result = JSON.parse(DRBridge::CLI.run(%w[doctor --json], client: self))
    assert_equal "ok", result["status"]
    assert_equal [:snapshot, ["doctor"], [:watch, false]], @calls
    assert_equal "ok", result["checks"].find { |row| row["name"] == "Monitoring" }["status"]
  end

  def test_existing_observer_and_absent_feed_do_not_trigger_refresh
    @probe.merge!("watch_busy" => true, "feed_seen" => false)
    output = DRBridge::CLI.run(%w[doctor], client: self)
    assert_match(/SKIP +Monitoring/, output)
    assert_match(/WARN +Inventory/, output)
    assert_equal [:snapshot, ["doctor"]], @calls
  end

  def test_mismatch_and_missing_apis_return_an_actionable_failure
    @probe["revision"] = 0
    failure = assert_raises(DRBridge::CLI::Incomplete) { DRBridge::CLI.run(%w[doctor --json], client: self) }
    assert_equal "fail", JSON.parse(failure.message)["status"]
    assert_match(/revision mismatch/, failure.message)
    @probe.merge!("revision" => DRBridge::Request::REVISION, "missing" => ["DRCI.stored_id"])
    failure = assert_raises(DRBridge::CLI::Incomplete) { DRBridge::CLI.run(%w[doctor], client: self) }
    assert_match(/Missing DRCI.stored_id/, failure.message)
  end

  def test_offline_reports_local_results_without_other_probes
    define_singleton_method(:snapshot) { raise DRBridge::Error, "Offline" }
    failure = assert_raises(DRBridge::CLI::Incomplete) { DRBridge::CLI.run(%w[doctor --json], client: self) }
    rows = JSON.parse(failure.message)["checks"]
    assert_equal "fail", rows.find { |r| r["name"] == "Snapshot" }["status"]
    assert_equal "ok", rows.find { |r| r["name"] == "drbridge" }["status"]
    assert_empty @calls
  end

  def test_adapter_is_local_and_can_warn_about_a_character_mismatch
    install_adapter(<<~RUBY)
      module Adapter
        CHARACTER = "Other"
        DISPATCHER = ::DemoAdapter::DISPATCHER
        ACTIVITIES = ::DemoAdapter::ACTIVITIES
        def self.diagnostics
          yield "Local check", "ok", "Ready"
        end
      end
    RUBY
    output = DRBridge::CLI.run(%w[doctor], client: self)
    assert_match(/OK +Local check/, output)
    assert_match(/WARN +Character +Expected Other, got Example/, output)
  end

  def test_incomplete_adapter_reports_a_local_error
    install_adapter("module Adapter; end")
    failure = assert_raises(DRBridge::CLI::Incomplete) { DRBridge::CLI.run(%w[doctor], client: self) }
    assert_match(/FAIL +Integration .*CHARACTER/, failure.message)
    assert_includes @calls, ["doctor"]
  end

  def test_offline_reports_do_not_depend_on_a_default_character
    [%w[history], %w[hunts], %w[rates Evasion], %w[sales]].each do |command|
      error = assert_raises(DRBridge::Error) { DRBridge::CLI.run(command, client: self) }
      assert_match(/local training integration/, error.message)
    end
    assert_empty @calls
  end

  def test_missing_installation_still_checks_live_channel
    Dir.mktmpdir do |empty|
      result = DRBridge::Doctor.new(self, lich: empty).run
      assert_equal "fail", result[:status]
      assert_equal "fail", result[:checks].first[:status]
      assert_includes @calls, ["doctor"]
    end
  end
end
