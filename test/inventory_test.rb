# frozen_string_literal: true

require "minitest/autorun"
require "ostruct"
require_relative "../lib/request"
require_relative "../lich/inventory"

class InventoryTest < Minitest::Test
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
