require "./spec_helper"

private struct DifferenceKey
  getter value : Int32

  def initialize(@value : Int32, @incomparable_to : Int32? = nil)
  end

  def <=>(other : self)
    return if other.value == @incomparable_to
    value - other.value
  end
end

describe SplayTreeMap do
  describe "Hash compatibility" do
    it "accepts capacity hints with plain, proc, block, and default-value constructors" do
      empty = SplayTreeMap(String, Int32).new(initial_capacity: 16)
      empty.should be_empty
      loader = ->(map : SplayTreeMap(String, Int32), key : String) { map[key] = key.size }
      SplayTreeMap(String, Int32).new(loader)["abc"].should eq 3
      SplayTreeMap(String, Int32).new(loader, initial_capacity: 16)["abc"].should eq 3
      SplayTreeMap(String, Int32).new(16) { |_, key| key.size }["abc"].should eq 3
      SplayTreeMap(String, Int32).new(initial_capacity: 16) { |_, key| key.size }["abc"].should eq 3
      SplayTreeMap(String, Int32).new(42, 16)["absent"].should eq 42
      SplayTreeMap(String, Int32).new(default_value: 42, initial_capacity: 16)["absent"].should eq 42
    end

    it "accepts a positional nil default with or without an initial capacity" do
      SplayTreeMap(String, Int32?).new(nil)["absent"].should be_nil
      SplayTreeMap(String, Int32?).new(nil, 16)["absent"].should be_nil
      SplayTreeMap(String, Int32).new(nil, 42)["absent"].should eq 42
    end

    it "keeps the default handler when clearing, duplicating, or cloning" do
      map = SplayTreeMap(String, Int32).new { |copy, key| copy[key] = key.size }
      map["one"] = 1
      duplicate = map.dup
      clone = map.clone
      duplicate["three"].should eq 5
      clone["four"].should eq 4
      map.keys.should eq ["one"]
      map.clear.same?(map).should be_true
      map.should be_empty
      map["five"].should eq 4
    end

    it "handles foreign key types in indexed reads, membership, fetch, and deletion" do
      map = SplayTreeMap(Int32, String?).new({1 => nil, 2 => "two"})
      native = {1 => nil, 2 => "two"}
      map["2"]?.should eq native["2"]?
      map.has_key?("2").should eq native.has_key?("2")
      map.fetch("2", "missing").should eq native.fetch("2", "missing")
      map.fetch(1_i64) { "should not run" }.should be_nil
      map[2_i64].should eq native[2_i64]
      map.delete("2") { |key| "missing #{key}" }.should eq "missing 2"
      map.delete(2_i64).should eq "two"
      expect_raises(KeyError) { map["2"] }
    end

    it "rejects foreign keys before invoking a default block just like a Hash" do
      map = SplayTreeMap(String, Int32).new { |_, _| 10 }
      expect_raises(KeyError, "Invalid key type") { map[1] }
      map[1]?.should be_nil
      map.fetch(1, 11).should eq 11
    end

    it "accepts sets, ranges and one-pass enumerable key filters" do
      source = {1 => "a", 2 => "b", 3 => "c", 4 => "d"}
      map = SplayTreeMap.new(source)
      map.select(Set{1, 4}).to_h.should eq source.select(Set{1, 4})
      map.reject(2..3).to_h.should eq source.reject(2..3)
      map.select!((2..3).each).same?(map).should be_true
      map.to_h.should eq source.select([2, 3])
      map.reject!(Set{2}).same?(map).should be_true
      map.keys.should eq [3]
      map.reject! { false }.same?(map).should be_true
      map.select! { true }.same?(map).should be_true
      map.select(map.each_key).to_h.should eq map.to_h
      map.reject!(map.each_key).should be_empty
    end

    it "narrows compact's value type and returns self from compact! on no changes" do
      map = SplayTreeMap(String, Bool?).new({"a" => false, "b" => nil})
      compacted = map.compact
      compacted.class.should eq SplayTreeMap(String, Bool)
      compacted.to_h.should eq({"a" => false, "b" => nil}.compact)
      map.compact!.same?(map).should be_true
      map.compact!.same?(map).should be_true
    end

    it "passes incoming key and value types to a widening merge block" do
      native = {1 => "one", 2 => "two"}
      other = {1_i64 => 10, 3_i64 => 30}
      map = SplayTreeMap.new(native)
      resolver = ->(key : Int64, current : String, incoming : Int32) { "#{key}:#{current}:#{incoming}" }
      expected = {1_i64 => "1:one:10", 2 => "two", 3_i64 => 30}
      map.merge(other, &resolver).to_h.should eq expected
      map.merge(SplayTreeMap.new(other), &resolver).to_h.should eq expected
      strings = {1_i64 => "eins", 3_i64 => "drei"}
      join = ->(key : Int64, current : String, incoming : String) { "#{key}:#{current}:#{incoming}" }
      map.merge(strings, &join).to_h.should eq native.merge(strings, &join)
      map.to_h.should eq native
    end

    it "merges distinct key types and keeps each type searchable" do
      native = {"one" => 1, "two" => 2}
      map = SplayTreeMap.new(native).merge({3 => "three", 4 => "four"})
      map.to_h.should eq native.merge({3 => "three", 4 => "four"})
      map["three"]?.should be_nil
      map["one"].should eq 1
      map[4].should eq "four"
      map.delete("two").should eq 2
      map.delete(3).should eq "three"
    end

    it "compares file-private types within a key union" do
      map = SplayTreeMap(DifferenceKey | String, Int32).new
      map[DifferenceKey.new(8)] = 8
      map["middle"] = 0
      map[DifferenceKey.new(2)] = 2
      map[DifferenceKey.new(2)].should eq 2
      map["middle"].should eq 0
      map.delete(DifferenceKey.new(8)).should eq 8
    end

    it "compares subsets with hashes and equal maps with compatible value types" do
      map = SplayTreeMap.new({1 => false})
      map.should eq SplayTreeMap.new({1_i64 => false})
      map.proper_subset_of?({1_i64 => false, 2_i64 => true}).should be_true
      map.superset_of?({1 => false}).should be_true
      map.proper_superset_of?({} of Int32 => Bool).should be_true
      map.subset_of?({1 => true}).should be_false
    end

    it "retains distinct keys by identity across rehash, copies, and eviction" do
      first = ["k", "ey"].join
      second = ["ke", "y"].join
      map = SplayTreeMap(String, Int32).new
      map.compare_by_identity?.should be_false
      map[first] = 1
      map.compare_by_identity.same?(map).should be_true
      map.compare_by_identity?.should be_true
      map[second]?.should be_nil
      map[second] = 2
      map.rehash
      map.size.should eq 2
      map.dup[second].should eq 2
      map.clone[first].should eq 1
      map.to_h.compare_by_identity?.should be_true
      map.to_h.size.should eq 2
      map.transform_values { |value| value + 1 }.size.should eq 2
      map.maxsize = 1
      map.size.should eq 1
    end
  end

  it "creates a Splay Tree with the specified typing" do
    st = SplayTreeMap(String, String).new
    st.class.should eq SplayTreeMap(String, String)
  end

  it "can create trees with complex keys" do
    st = SplayTreeMap({String, String}, String).new
    10.times { |num| st[{num.to_s, num.to_s}] = num.to_s }

    st.size.should eq 10
    st[{"5", "5"}].should eq "5"
  end

  it "uses the sign of the key comparison for insertion, lookup, and removal" do
    st = SplayTreeMap(DifferenceKey, Int32).new
    [50, 10, 30, 20, 40].each { |key| st[DifferenceKey.new(key)] = key }
    st.keys.map(&.value).should eq [10, 20, 30, 40, 50]
    st[DifferenceKey.new(10)].should eq 10
    st.obtain(DifferenceKey.new(40)).should eq 40
    st.delete(DifferenceKey.new(30)).should eq 30
    st.keys.map(&.value).should eq [10, 20, 40, 50]
  end

  it "reassembles the tree after a comparison fails partway through a splay" do
    st = SplayTreeMap(DifferenceKey, Int32).new
    (1..6).each { |key| st[DifferenceKey.new(key)] = key }
    expect_raises(ArgumentError, "keys must be comparable") do
      st[DifferenceKey.new(-10, 1)]?
    end
    st.values.should eq [1, 2, 3, 4, 5, 6]
    st.delete(DifferenceKey.new(2)).should eq 2
    st.size.should eq 5
  end

  it "can create a tree with a default return value for a missing key" do
    st = SplayTreeMap(String, String).new("XYZZY")
    st["a"] = "a"

    st["a"].should eq "a"
    st["b"].should eq "XYZZY"
    st.has_key?("a").should be_true
    st.has_key?("b").should be_false
    st.has_key?("c").should be_false
  end

  it "can create a tree with a block to initialize missing values" do
    st = SplayTreeMap(String, Array(Int32)).new { |tmp, key| tmp[key] = [] of Int32 }
    st["a"] << 1
    st["a"] << 2
    st["a"] << 3
    st["a"].should eq [1, 2, 3]
  end

  it "can create a tree using a hash as a seed" do
    h = Hash(Int32, Int32).new
    10.times { |x| h[x] = x**2 }
    stm = SplayTreeMap.new(h)
    stm.size.should eq 10
    stm[5].should eq 25
  end

  it "inserts 1000 randomly generated unique values and can look them up" do
    ins = {} of Int32 => Int32
    st = SplayTreeMap(Int32, Int32).new
    1000.times do
      loop do
        x = rand(10000000)
        if !ins.has_key?(x)
          ins[x] = x
          st[x] = x
          break
        end
      end
    end

    st.size.should eq 1000

    found = 0
    ins.keys.shuffle!.each { |k| found += 1 if st.has_key?(k) }
    found.should eq 1000

    found = 0
    ins.keys.shuffle!.each { |k| found += 1 if st[k] == ins[k] }
    found.should eq 1000
  end

  it "can find things without splaying to them" do
    ins = {} of Int32 => Int32
    st = SplayTreeMap(Int32, Int32).new
    1000.times do
      loop do
        x = rand(10000000)
        if !ins.has_key?(x)
          ins[x] = x
          st[x] = x
          break
        end
      end
    end

    found = 0
    ins.keys.shuffle!.each { |k| found += 1 if st.obtain(k) == ins[k] }
    found.should eq 1000
  end

  it "tends to move the most accessed things to the top of the tree" do
    ins = {} of Int32 => Int32
    st = SplayTreeMap(Int32, Int32).new
    100000.times do
      loop do
        x = rand(10000000)
        if !ins.has_key?(x)
          ins[x] = x
          st[x] = x
          break
        end
      end
    end

    random_300 = ins.keys.shuffle![0..299]
    top_100 = random_300[0..99]
    intermediate_100 = random_300[100..199]
    regular_100 = random_300[200..299]

    1000.times do
      100.times { st[intermediate_100.sample(1).first] }
      1000.times { st[top_100.sample(1).first] }
    end

    top_heights = [] of Int32
    intermediate_heights = [] of Int32
    regular_heights = [] of Int32

    top_100.each { |x| top_heights << (st.height(x) || 0) }
    intermediate_100.each { |x| intermediate_heights << (st.height(x) || 0) }
    regular_100.each { |x| regular_heights << (st.height(x) || 0) }

    sum_top_100 = top_heights.reduce(0) { |acc, val| acc + val }
    sum_intermediate_100 = intermediate_heights.reduce(0) { |acc, val| acc + val }
    sum_regular_100 = regular_heights.reduce(0) { |acc, val| acc + val }

    Log.debug { "average height -- top :: intermediate :: other == #{sum_top_100 / 100} :: #{sum_intermediate_100 / 100} :: #{sum_regular_100 / 100}" }
    sum_top_100.should be < sum_intermediate_100
    sum_intermediate_100.should be < sum_regular_100
  end

  it "<=>; Can compare SplayTreeMaps" do
    stm_1 = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
    stm_2 = SplayTreeMap.new({"foo" => "bar", "baz" => "qux", "bing" => "bang"})
    stm_3 = SplayTreeMap.new({"foo" => "bar", "baz" => "qix"})
    stm_4 = SplayTreeMap.new({"fob" => "bar", "baz" => "qux"})

    (stm_1 == stm_2).should be_false
    (stm_1 < stm_2).should be_true
    (stm_1 < stm_3).should be_false
    (stm_1 < stm_4).should be_false
  end

  it "[]?; can retrive values while returning nil if they are missing" do
    st = SplayTreeMap(Int32, Int32).new
    10.times { |x| st[x] = x }
    st[3]?.should eq 3
    st[11]?.should be_nil
  end

  it "[]?; skips the default block for a missing key" do
    st = SplayTreeMap(String, Int32).new { |map, key| map[key] = 7 }
    st["missing"]?.should be_nil
    st.should be_empty
    st["missing"].should eq 7
  end

  it "put yields only for an absent key, including on the first insertion" do
    st = SplayTreeMap(Int32, Bool?).new
    st.put(1, false) { :inserted }.should eq :inserted
    st.put(1, nil) { :inserted }.should be_false
    st.put(1, true) { :inserted }.should be_nil
    st[1].should be_true
  end

  it "compact; can get a new tree with all nils removed" do
    stm = SplayTreeMap.new({"hello" => "world", "foo" => nil})
    res = stm.compact
    res.size.should eq 1
    res["foo"]?.should be_nil
    res["hello"]?.should eq "world"
  end

  it "compact!; can remove all nils from this tree" do
    stm = SplayTreeMap.new({"hello" => "world", "foo" => nil})
    stm.compact!
    stm["foo"]?.should be_nil
    stm["hello"]?.should eq "world"
    stm.compact!.same?(stm).should be_true
  end

  it "delete; can delete an individual element" do
    stm = SplayTreeMap.new({"foo" => "bar"})
    (stm.delete("foo") { |key| "#{key} not found" }).should eq "bar"
    stm.fetch("foo", nil).should be_nil
    (stm.delete("baz") { |key| "#{key} not found" }).should eq "baz not found"

    stm = SplayTreeMap.new({"foo" => "bar"})
    stm.delete("foo").should eq "bar"
    stm.fetch("foo", nil).should be_nil
  end

  it "delete_if; can delete records if block is true" do
    stm = SplayTreeMap.new({"foo" => "bar", "fob" => "baz", "bar" => "qux"})
    stm.delete_if { |key, _value| key.starts_with?("fo") }
    stm.size.should eq 1
    stm["bar"].should eq "qux"
    stm["foo"]?.should be_nil
  end

  it "dig; can dig for a nested value, raising on missing" do
    h = {"a" => {"b" => [10, 20, 30]}}
    stm = SplayTreeMap.new(h)
    stm.dig("a", "b").should eq [10, 20, 30]
    expect_raises(KeyError) do
      stm.dig("a", "c")
    end
  end

  it "dig; can dig for a nested value, returning nil on missing" do
    h = {"a" => {"b" => [10, 20, 30]}}
    stm = SplayTreeMap.new(h)
    stm.dig?("a", "b").should eq [10, 20, 30]
    stm.dig?("a", "c").should be_nil
  end

  it "dup; can duplicate a SplayTreeMap" do
    stm_a = {"foo" => "bar"}
    stm_b = stm_a.dup
    stm_b.merge!({"baz" => "qux"})
    stm_a # => {"foo" => "bar"}
  end

  it "each; when called with a block, calls the block for each key/value pair" do
    stm = SplayTreeMap.new({"foo" => "bar"})
    stm.each do |key, value|
      key.should eq "foo"
      value.should eq "bar"
    end

    stm.each do |key_and_value|
      key_and_value.should eq({"foo", "bar"})
    end

    stm = SplayTreeMap(Int32, Int32).new
    log = [] of Int32
    10.times { |x| stm[x] = x; log << x }

    log.size.should eq 10

    n = 0
    stm.each do |key, _val|
      n += 1
      log.delete(key)
    end

    n.should eq 10
    log.size.should eq 0
  end

  it "each; when called with no arguments, returns an iterator which can be used to walk the tree" do
    stm = SplayTreeMap.new({"foo" => "bar", "fob" => "baz", "qix" => "qux"})

    set = [] of Tuple(String, String)
    iterator = stm.each
    while entry = iterator.next
      break if entry.class == Iterator::Stop
      set << entry.as(Tuple(String, String))
    end

    set.should eq [{"fob", "baz"}, {"foo", "bar"}, {"qix", "qux"}]
  end

  it "each_key; calls the given block for each key-value pair and passes the key" do
    stm = SplayTreeMap.new({"foo" => "bar", "biz" => "baz"})
    set = [] of String
    stm.each_key do |key|
      set << key
    end
    set.should eq ["biz", "foo"]
  end

  it "each_key; returns an iterator over the tree keys" do
    stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
    iterator = stm.each_key

    key = iterator.next
    key.should eq "baz"

    key = iterator.next
    key.should eq "foo"
  end

  it "each_value; calls the given block for each key-value pair and passes the value" do
    stm = SplayTreeMap.new({"foo" => "bar", "biz" => "baz"})
    set = [] of String
    stm.each_value do |value|
      set << value
    end
    set.should eq ["baz", "bar"]
  end

  it "each_value; returns an iterator over the tree values" do
    stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
    iterator = stm.each_value

    value = iterator.next
    value.should eq "qux"

    value = iterator.next
    value.should eq "bar"
  end

  it "empty?; returns true if the tree is empty" do
    stm = SplayTreeMap(Int32, Int32).new
    stm.empty?.should be_true
    stm[1] = 1
    stm.empty?.should be_false
  end

  it "fetch; can retrieve a value, ignoring any default from #new" do
    stm = SplayTreeMap.new({"foo" => "bar"}, "xyzzy")
    stm["kleine"].should eq "xyzzy"
    stm.fetch("foo") { "default value" }.should eq "bar"
    stm.fetch("bar") { "default value" }.should eq "default value"
    stm.fetch("bar", &.upcase).should eq "BAR"
    stm.fetch("foo", "foo").should eq "bar"
    stm.fetch("bar", "foo").should eq "foo"
  end

  it "first; can find the first (smallest) key" do
    st = SplayTreeMap(Int32, Int32).new
    10.times { |x| st[x] = x }

    st.first.should eq({0, 0})
  end

  it "preserves iteration order when the block looks up values in the same map" do
    st = SplayTreeMap.new({4 => "d", 1 => "a", 3 => "c", 2 => "b"})
    st.to_a { |(key, _)| st[key] }.should eq ["a", "b", "c", "d"]
    st.each_key.to_a.should eq [1, 2, 3, 4]
    st.each_value.to_a.should eq ["a", "b", "c", "d"]
  end

  it "compares equal maps whose values support equality without ordering" do
    left = SplayTreeMap.new({1 => false, 2 => true})
    right = SplayTreeMap.new({2 => true, 1 => false})
    left.should eq right
    left.hash.should eq right.hash
  end

  it "merge!; can merge key/value pairs from another structure that responds to #each" do
    a = [] of Int32
    h = {} of Int32 => Int32
    10.times do |x|
      a << x
      h[x] = x * x
    end

    st_a = SplayTreeMap(Int32, Int32).new({6 => 0, 11 => 0}).merge!(a)
    st_h = SplayTreeMap(Int32, Int32).new.merge!(h)
    st_c = SplayTreeMap(Int32, Int32).new.merge!([{0, 0}, {1, 1}, {2, 4}, {3, 9}, {4, 16}, {5}, {6, 36}, {7, 49, 343}])
    _st_d = SplayTreeMap(Int32, Int32).new.merge!({ {0, 0}, {1, 1}, {2, 4}, {3, 9}, {4, 16}, {5}, {6, 36}, {7, 49, 343} })
    st_a.size.should eq 11
    st_h.size.should eq 10
    st_c.size.should eq 8
    st_a[5].should eq 5
    st_a[6].should eq 6
    st_a[11].should eq 0
    st_h[5].should eq 25
    st_c[5].should eq 5
    st_c[6].should eq 36
    st_c[7].should eq 343
  end

  it "merge!; can merge key/value pairs from another structure, with a block to solve ties" do
    stm1 = SplayTreeMap.new({"a" => 100, "b" => 200})
    other1 = SplayTreeMap.new({"b" => 254, "c" => 300})
    stm2 = SplayTreeMap.new({1 => 1, 2 => 2})
    other2 = SplayTreeMap.new({2 => 4, 3 => 9})
    stm2.merge!(other2) { |_key, val1, val2| val1 + val2 }
    stm1.merge!(other1) { |_key, val1, val2| val1 + val2 }
    stm1["a"].should eq 100
    stm1["b"].should eq 454
    stm1["c"].should eq 300
  end

  it "merge; can merge a SplayTreeMap with another structure, expanding type signatures as necessary" do
    stm = SplayTreeMap.new({"foo" => "bar"})
    new_stm = stm.merge({"baz" => "qux"})
    new_stm["foo"].should eq "bar"
    new_stm["baz"].should eq "qux"
    stm["foo"].should eq "bar"
    stm["baz"]?.should be_nil

    new_stm = stm.merge({"1" => 1, "2" => 4, "3" => 9})
    new_stm["foo"].should eq "bar"
    new_stm["3"].should eq 9

    new_stm = stm.merge(["1", "2", "3"])
    new_stm["foo"].should eq "bar"
    new_stm["3"].should eq "3"

    new_stm = stm.merge([{"baz", "qux"}])
    new_stm["foo"].should eq "bar"
    new_stm["baz"].should eq "qux"
  end

  it "has_key?; can check a tree for a key, returning true or false" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 2})
    stm.has_key?("a").should be_true
    stm.has_key?("c").should be_false
  end

  it "has_value?; can check a tree for a value, returning true or false" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 2})
    stm.has_value?(2).should be_true
    stm.has_value?(4).should be_false
  end

  it "height; can return the max height of the current tree" do
    st = SplayTreeMap(Int32, Int32).new
    10.times { |x| st[x] = x }
    st.height.should eq 10
  end

  it "height(key); can return the height of a single element in the tree" do
    st = SplayTreeMap(Int32, Int32).new
    10.times { |x| st[x] = x }
    st.height(5).should eq 4
  end

  it "key_for; returns a key for a given value, and handles missing keys appropriately" do
    stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
    (stm.key_for("bar", &.upcase)).should eq "foo"
    (stm.key_for("qix", &.upcase)).should eq "QIX"
    stm.key_for("bar").should eq "foo"
    stm.key_for("qux").should eq "baz"
    expect_raises(KeyError) do
      stm.key_for("foobar") # raises KeyError
    end
    stm.key_for?("bar").should eq "foo"
    stm.key_for?("qux").should eq "baz"
    stm.key_for?("foobar").should be_nil
  end

  it "keys; returns all of the keys in the tree" do
    st = SplayTreeMap(Int32, Int32).new
    log = [] of Int32
    10.times { |x| st[x] = x; log << x }

    st.keys.size.should eq 10
    st.keys.sort!.should eq log.sort

    stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
    stm.keys.should eq ["baz", "foo"]
  end

  it "last; can find the last (largest) key" do
    st = SplayTreeMap(Int32, Int32).new
    10.times { |x| st[x] = x }

    st.last.should eq({9, 9})
  end

  it "max; can find the max key" do
    st = SplayTreeMap(Int32, Int32).new
    10.times { |x| st[x] = x }

    st.max.should eq 9
  end

  it "max(limit); can find the largest key less than or equal to the limit" do
    st = SplayTreeMap(Int32, Int32).new
    10.times { |x| st[x * 2] = x * 2 }

    st.max(6).should eq 6
    st.max(7).should eq 6
    st.max(8).should eq 8
  end

  it "min; can find the min key" do
    st = SplayTreeMap(Int32, Int32).new
    10.times { |x| st[x] = x }

    st.min.should eq 0
  end

  it "min(limit); can find the smallest key greater than or equal to the limit" do
    st = SplayTreeMap(Int32, Int32).new
    10.times { |x| st[x * 2] = x * 2 }

    st.min(6).should eq 6
    st.min(7).should eq 8
    st.min(8).should eq 8
  end

  it "finds bounds inside the nearer subtree of an adjacent child" do
    floor_map = SplayTreeMap(Int32, Int32).new
    [0, 2, 4, 6].each { |key| floor_map[key] = key }
    floor_map[0]
    floor_map.max(3).should eq 2
    floor_map.max(-1).should be_nil

    ceiling_map = SplayTreeMap(Int32, Int32).new
    [6, 4, 2, 0].each { |key| ceiling_map[key] = key }
    ceiling_map[6]
    ceiling_map.min(3).should eq 4
    ceiling_map.min(7).should be_nil
  end

  it "reject; can create a new tree with select keys removed" do
    stm = SplayTreeMap.new({"a" => 100, "b" => 200, "c" => 300})
    res = stm.reject { |key, _val| key > "a" }
    res.size.should eq 1
    res["a"].should eq 100
    res.has_key?("b").should be_false
    res = stm.reject { |_key, val| val < 200 }
    res.size.should eq 2
    res.has_key?("a").should be_false
    res["c"].should eq 300
    res = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4}).reject("a", "c")
    res.size.should eq 2
    res["a"]?.should be_nil
    res["d"].should eq 4
    res = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4}).reject(["a", "c"])
    res.size.should eq 2
    res["a"]?.should be_nil
    res["d"].should eq 4
    res = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4}).reject({"a", "c"})
    res.size.should eq 2
    res["a"]?.should be_nil
    res["d"].should eq 4
  end

  it "reject!; can remove a set of keys from the current tree" do
    stm = SplayTreeMap.new({"a" => 100, "b" => 200, "c" => 300})
    stm.reject! { |key, _val| key > "a" }
    stm.size.should eq 1
    stm["a"].should eq 100
    stm.has_key?("b").should be_false
    stm = SplayTreeMap.new({"a" => 100, "b" => 200, "c" => 300})
    stm.reject! { |_key, val| val < 200 }
    stm.size.should eq 2
    stm.has_key?("a").should be_false
    stm["c"].should eq 300
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
    stm.reject!("a", "c")
    stm.size.should eq 2
    stm["a"]?.should be_nil
    stm["d"].should eq 4
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
    stm.reject!(["a", "c"])
    stm.size.should eq 2
    stm["a"]?.should be_nil
    stm["d"].should eq 4
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
    stm.reject!({"a", "c"})
    stm.size.should eq 2
    stm["a"]?.should be_nil
    stm["d"].should eq 4
  end

  it "select; can create a new tree that includes only specific keys" do
    stm = SplayTreeMap.new({"a" => 100, "b" => 200, "c" => 300}).select { |key, _val| key > "a" }
    stm.size.should eq 2
    stm["b"].should eq 200
    stm["c"].should eq 300
    stm = SplayTreeMap.new({"a" => 100, "b" => 200, "c" => 300}).select { |_key, val| val < 200 }
    stm.size.should eq 1
    stm["a"].should eq 100
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4}).select({"a", "c"})
    stm.size.should eq 2
    stm["a"].should eq 1
    stm["c"].should eq 3
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4}).select("a", "c")
    stm.size.should eq 2
    stm["a"].should eq 1
    stm["c"].should eq 3
    SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4}).select(["a", "c"])
    stm.size.should eq 2
    stm["a"].should eq 1
    stm["c"].should eq 3
  end

  it "select!; can remove all keys from the current tree except for a small set" do
    stm = SplayTreeMap.new({"a" => 100, "b" => 200, "c" => 300})
    stm.select! { |key, _val| key > "a" }
    stm.size.should eq 2
    stm["b"].should eq 200
    stm["c"].should eq 300
    stm = SplayTreeMap.new({"a" => 100, "b" => 200, "c" => 300})
    stm.select! { |_key, val| val < 200 }
    stm.size.should eq 1
    stm["a"].should eq 100
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
    stm.select!({"a", "c"})
    stm.size.should eq 2
    stm["a"].should eq 1
    stm["c"].should eq 3
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
    stm.select!("a", "c")
    stm.size.should eq 2
    stm["a"].should eq 1
    stm["c"].should eq 3
    SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
    stm.select!(["a", "c"])
    stm.size.should eq 2
    stm["a"].should eq 1
    stm["c"].should eq 3
  end

  it "to_a; can transform a SplayTreeMap into an array representation" do
    stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
    ary = stm.to_a
    ary.should eq [{"baz", "qux"}, {"foo", "bar"}]
    stm2 = SplayTreeMap.new(ary)
    stm.should eq stm2
    (stm == stm2).should be_true
  end

  it "to_a(&); maps each tuple through the block" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3})
    result = stm.to_a { |k, v| "#{k}=#{v}" }
    result.should eq ["a=1", "b=2", "c=3"]
  end

  it "to_h; can transform a SplayTreeMap into a Hash representation" do
    stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
    h = stm.to_h
    h["baz"].should eq "qux"
    h["foo"].should eq "bar"
  end

  it "to_s; can transform a SplayTreeMap into a String representation" do
    stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
    stm.to_s.should eq %({"baz" => "qux", "foo" => "bar"})
  end

  it "transform; can transform both the keys and the values of a tree to new types" do
    stm = SplayTreeMap.new({1 => 1, 2 => 4, 3 => 9, 4 => 16})
    stm = stm.transform { |k, v| {k.to_s, v.to_s} }
    stm["1"]?.should eq "1"
    stm["2"]?.should eq "4"
    stm["3"]?.should eq "9"
    stm["4"]?.should eq "16"
  end

  it "transform_keys; can transform the keys of a tree using a block" do
    stm = SplayTreeMap.new({:a => 1, :b => 2, :c => 3})
    stm = stm.transform_keys(&.to_s)
    stm["a"]?.should eq 1
    stm["b"]?.should eq 2
    stm["c"]?.should eq 3
  end

  it "transform_values; can transform the values of a tree using a block" do
    stm = SplayTreeMap.new({:a => 1, :b => 2, :c => 3})
    stm = stm.transform_values { |value| value + 1 }
    stm[:a].should eq 2
    stm[:b].should eq 3
    stm[:c].should eq 4
  end

  it "transform_values; block can use both value and key" do
    stm = SplayTreeMap.new({:a => 1, :b => 2, :c => 3})
    result = stm.transform_values { |value, key| "#{key}#{value}" }
    result[:a].should eq "a1"
    result[:b].should eq "b2"
    result[:c].should eq "c3"
  end

  it "transform_values; one-arg block still works" do
    stm = SplayTreeMap.new({:a => 1, :b => 2})
    result = stm.transform_values { |value| value + 10 }
    result[:a].should eq 11
    result[:b].should eq 12
  end

  it "values; returns all of the values in the tree" do
    st = SplayTreeMap(Int32, Int32).new
    log = [] of Int32
    10.times { |x| st[x] = x; log << x }

    st.values.size.should eq 10
    st.values.sort!.should eq log.sort
  end

  it "values_at; returns a tuple with the associated values, and raises on invalid" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
    stm.values_at("a", "c").should eq({1, 3})
    expect_raises(KeyError) do
      stm.values_at("a", "d", "e")
    end
  end

  it "values_at; returns a tuple with the associated values, and nil on invalid" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
    stm.values_at?("a", "c").should eq({1, 3})
    stm.values_at?("a", "d", "e").should eq({1, 4, nil})
  end

  it "zip; can combine two arrays into a single tree" do
    stm = SplayTreeMap.zip(["key1", "key2", "key3"], ["value1", "value2", "value3"])
    stm.size.should eq 3
    stm["key1"].should eq "value1"
    stm["key2"].should eq "value2"
    stm["key3"].should eq "value3"
  end

  it "can return an array of tuples of key and value" do
    st = SplayTreeMap(Int32, Int32).new
    log = [] of {Int32, Int32}
    10.times { |x| st[x] = x; log << {x, x} }

    a = st.to_a
    a.size.should eq 10

    a.sort.should eq log.sort
  end

  it "prunes cold leaves on both sides without removing newly formed leaves" do
    st = SplayTreeMap(Int32, Int32).new
    [1, 3, 5, 4, 2, 6].each { |key| st[key] = key }
    st.prune
    st.was_pruned?.should be_false
    st.size.should eq 6
    st.prune
    st.was_pruned?.should be_true
    st.keys.should eq [2, 3, 5, 6]
    st.prune
    st.keys.should eq [3, 5, 6]
  end

  it "preserves a recently obtained leaf even though the lookup does not splay" do
    st = SplayTreeMap.new({1 => 1, 2 => 2, 3 => 3})
    st[1]
    st.prune
    st.obtain(3).should eq 3
    st.height(3).should eq 2
    st.prune
    st.was_pruned?.should be_false
    st.prune
    st.keys.should eq [1, 2]
  end

  it "uses CLOCK to give a touched entry a second chance after a full sweep" do
    st = SplayTreeMap(Int32, Int32).new
    evicted = [] of Int32
    st.on_prune { |key, _| evicted << key }
    st.maxsize = 3
    (1..4).each { |key| st[key] = key }
    evicted.should eq [1]

    st.obtain(2).should eq 2
    st[5] = 5
    evicted.should eq [1, 3]
    st.keys.should eq [2, 4, 5]

    st.delete(4).should eq 4
    st[6] = 6
    st[7] = 7
    evicted.should eq [1, 3, 2]
    st.keys.should eq [5, 6, 7]
  end

  it "enforces small capacities, including zero, and accepts nil to remove the limit" do
    st = SplayTreeMap(Int32, Int32).new
    st.maxsize = 2
    [1, 3, 2].each { |key| st[key] = key }
    st.keys.should eq [2, 3]
    st.maxsize = 1
    st.size.should eq 1
    st.maxsize = 0
    st.should be_empty
    st[5] = 5
    st.should be_empty
    st.was_pruned?.should be_true
    st.maxsize = nil
    st[6] = 6
    st.keys.should eq [6]
  end

  it "completes an eviction batch before calling callbacks that reenter the map" do
    st = SplayTreeMap.new({1 => 1, 2 => 2, 3 => 3, 4 => 4})
    removed = [] of Int32
    st.on_prune do |key, value|
      st.size.should eq 1
      key.should eq value
      st.delete(key).should be_nil
      removed << key
    end
    st.maxsize = 1
    removed.should eq [1, 2, 3]
    st.keys.should eq [4]
  end

  it "keeps the map and CLOCK consistent if an eviction callback raises" do
    st = SplayTreeMap.new({1 => 1, 2 => 2, 3 => 3})
    notified = [] of Int32
    st.on_prune do |key, _|
      notified << key
      raise "callback failed"
    end
    expect_raises(Exception, "callback failed") { st.maxsize = 1 }
    notified.should eq [1, 2]
    st.keys.should eq [3]
    st.size.should eq 1
    st.on_prune { }
    st[4] = 4
    st.keys.should eq [4]
  end

  it "keeps CLOCK links valid after clearing, rebuilding, or pruning the tree" do
    st = SplayTreeMap.new({1 => 1, 2 => 2, 3 => 3})
    st.prune
    st.prune
    st.maxsize = 1
    st.keys.should eq [3]
    st.clear
    st[8] = 8
    st.rehash
    st[9] = 9
    st.keys.should eq [9]
  end

  it "can automatically enforce a maximum size" do
    ins = {} of Int32 => Int32
    st = SplayTreeMap(Int32, Int32).new
    100000.times do
      loop do
        x = Math.sqrt(rand(1000000000000)).to_i
        if !ins.has_key?(x)
          ins[x] = x
          st[x] = x
          break
        end
      end
    end
    st.size.should eq 100000

    st = SplayTreeMap(Int32, Int32).new
    st.maxsize = 10000
    100000.times do
      loop do
        x = Math.sqrt(rand(1000000000000)).to_i
        if !ins.has_key?(x)
          ins[x] = x
          st[x] = x
          break
        end
      end
    end
    st.size.should be <= 10000
  end

  it "should prune if a maxsize is set to a value less than the current size" do
    ins = {} of Int32 => Int32
    st = SplayTreeMap(Int32, Int32).new
    100000.times do
      loop do
        x = Math.sqrt(rand(1000000000000)).to_i
        if !ins.has_key?(x)
          ins[x] = x
          st[x] = x
          break
        end
      end
    end
    st.size.should eq 100000
    st.maxsize = 10000
    st.size.should be <= 10000
  end

  it "can report whether pruning occurred" do
    ins = {} of Int32 => Int32
    st = SplayTreeMap(Int32, Int32).new
    1000.times do
      loop do
        x = Math.sqrt(rand(100000000)).to_i
        if !ins.has_key?(x)
          ins[x] = x
          st[x] = x
          break
        end
      end
    end
    st.size.should eq 1000
    st.was_pruned?.should be_false

    st = SplayTreeMap(Int32, Int32).new
    st.maxsize = 10000
    10000.times do
      loop do
        x = Math.sqrt(rand(1000000000000)).to_i
        if !ins.has_key?(x)
          ins[x] = x
          st[x] = x
          break
        end
      end
    end
    st.size.should eq 10000
    full_set = st.values
    st.values.should eq full_set

    loop do
      x = Math.sqrt(rand(1000000000000)).to_i
      if !ins.has_key?(x)
        ins[x] = x
        st[x] = x
        break
      end
    end
    st.size.should be <= 10000
    st.was_pruned?.should be_true
  end

  it "can use a callback to collect pruned key/value pairs" do
    ins = {} of Int32 => Int32
    st = SplayTreeMap(Int32, Int32).new
    st.maxsize = 1000
    pruned_pairs = [] of {Int32, Int32}
    st.on_prune do |key, value| # collect the key/value pairs that were pruned
      pruned_pairs << {key, value}
    end
    1000.times do
      loop do
        x = Math.sqrt(rand(100000000)).to_i
        if !ins.has_key?(x)
          ins[x] = x
          st[x] = x
          break
        end
      end
    end
    st.size.should eq 1000
    st.was_pruned?.should be_false
    full_values = st.values

    loop do
      x = Math.sqrt(rand(1000000000000)).to_i
      if !ins.has_key?(x)
        ins[x] = x
        st[x] = x
        full_values << x
        break
      end
    end
    st.size.should be <= 1000
    st.was_pruned?.should be_true
    st.size.should eq(1001 - pruned_pairs.size)
    st.values.should eq(full_values - pruned_pairs.map { |x| x[1] })
  end

  it "transform_values!; mutates values in place, yielding value and key" do
    stm = SplayTreeMap(String, Int32).new
    stm["a"] = 1
    stm["b"] = 2
    stm["c"] = 3

    result = stm.transform_values! { |value, key| value + key.bytesize }
    result.should be(stm)
    stm["a"].should eq 2
    stm["b"].should eq 3
    stm["c"].should eq 4
  end

  it "transform_values!; one-arg block still works (extra yielded arg discarded)" do
    stm = SplayTreeMap(String, Int32).new
    stm["a"] = 1
    stm["b"] = 2
    stm.transform_values! { |value| value * 10 }
    stm["a"].should eq 10
    stm["b"].should eq 20
  end

  it "transform_values!; empty tree returns self" do
    stm = SplayTreeMap(String, Int32).new
    result = stm.transform_values! { |v, _k| v + 1 }
    result.should be(stm)
    stm.size.should eq 0
  end

  it "first_key; returns the smallest key" do
    stm = SplayTreeMap(Int32, String).new
    [5, 1, 3, 7, 2].each { |k| stm[k] = k.to_s }
    stm.first_key.should eq 1
  end

  it "first_key; raises on empty tree" do
    stm = SplayTreeMap(Int32, String).new
    expect_raises(Exception, /empty/i) { stm.first_key }
  end

  it "first_key?; returns nil on empty tree" do
    stm = SplayTreeMap(Int32, String).new
    stm.first_key?.should be_nil
    stm[42] = "x"
    stm.first_key?.should eq 42
  end

  it "first_value; returns the value at the smallest key" do
    stm = SplayTreeMap(Int32, String).new
    [5, 1, 3].each { |k| stm[k] = "v#{k}" }
    stm.first_value.should eq "v1"
  end

  it "first_value; raises on empty tree" do
    stm = SplayTreeMap(Int32, String).new
    expect_raises(Exception, /empty/i) { stm.first_value }
  end

  it "first_value?; returns nil on empty tree" do
    stm = SplayTreeMap(Int32, String).new
    stm.first_value?.should be_nil
    stm[1] = "one"
    stm.first_value?.should eq "one"
  end

  it "last_key; returns the largest key" do
    stm = SplayTreeMap(Int32, String).new
    [5, 1, 3, 7, 2].each { |k| stm[k] = k.to_s }
    stm.last_key.should eq 7
  end

  it "last_key; raises on empty tree" do
    stm = SplayTreeMap(Int32, String).new
    expect_raises(Exception, /empty/i) { stm.last_key }
  end

  it "last_key?; returns nil on empty tree" do
    stm = SplayTreeMap(Int32, String).new
    stm.last_key?.should be_nil
    stm[42] = "x"
    stm.last_key?.should eq 42
  end

  it "last_value; returns the value at the largest key" do
    stm = SplayTreeMap(Int32, String).new
    [5, 1, 3].each { |k| stm[k] = "v#{k}" }
    stm.last_value.should eq "v5"
  end

  it "last_value; raises on empty tree" do
    stm = SplayTreeMap(Int32, String).new
    expect_raises(Exception, /empty/i) { stm.last_value }
  end

  it "last_value?; returns nil on empty tree" do
    stm = SplayTreeMap(Int32, String).new
    stm.last_value?.should be_nil
    stm[9] = "nine"
    stm.last_value?.should eq "nine"
  end

  it "put_if_absent(key, value); inserts only when key absent, returns current value" do
    stm = SplayTreeMap(Int32, String).new
    stm.put_if_absent(1, "one").should eq "one"
    stm.put_if_absent(1, "uno").should eq "one"
    stm.put_if_absent(2, "two").should eq "two"
    stm[1].should eq "one"
    stm[2].should eq "two"
    stm.size.should eq 2
  end

  it "put_if_absent(key, value); works correctly when stored value is falsey" do
    stm = SplayTreeMap(String, Bool).new
    stm["x"] = false
    stm.put_if_absent("x", true).should be_false
    stm["x"].should be_false
  end

  it "put_if_absent(key, &); evaluates block lazily and only on absence" do
    stm = SplayTreeMap(Int32, Array(String)).new
    call_count = 0
    stm.put_if_absent(1) { |k| call_count += 1; [k.to_s] }.should eq ["1"]
    stm.put_if_absent(1) { |k| call_count += 1; [k.to_s, "extra"] }.should eq ["1"]
    call_count.should eq 1
  end

  it "update; updates an existing value, returning the old value" do
    stm = SplayTreeMap(String, Int32).new
    stm["a"] = 0
    stm["b"] = 1
    stm.update("b") { |v| v + 41 }.should eq 1
    stm["b"].should eq 42
  end

  it "update; uses default block when key absent and returns the default" do
    stm = SplayTreeMap(String, Int32).new { |_t, _k| 40 }
    stm.update("foo") { |v| v + 2 }.should eq 40
    stm["foo"].should eq 42
  end

  it "update; raises KeyError when key absent and no default" do
    stm = SplayTreeMap(String, Int32).new
    expect_raises(KeyError) { stm.update("a") { 42 } }
  end

  it "shift; removes and returns the smallest key/value tuple" do
    stm = SplayTreeMap(Int32, String).new
    [5, 1, 3].each { |k| stm[k] = "v#{k}" }
    stm.shift.should eq({1, "v1"})
    stm.size.should eq 2
    stm.has_key?(1).should be_false
  end

  it "shift; raises IndexError on empty tree" do
    stm = SplayTreeMap(Int32, String).new
    expect_raises(IndexError) { stm.shift }
  end

  it "shift?; returns nil on empty tree" do
    stm = SplayTreeMap(Int32, String).new
    stm.shift?.should be_nil
    stm[7] = "seven"
    stm.shift?.should eq({7, "seven"})
  end

  it "shift(&); yields when empty" do
    stm = SplayTreeMap(Int32, String).new
    stm.shift { :empty }.should eq :empty
    stm[1] = "one"
    stm.shift { :empty }.should eq({1, "one"})
  end

  it "invert; swaps keys and values" do
    stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
    inverted = stm.invert
    inverted["bar"].should eq "foo"
    inverted["qux"].should eq "baz"
    inverted.size.should eq 2
  end

  it "invert; on duplicate values, later traversal order wins" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 1})
    # In-order traversal visits "a" before "b"; "b" inserts last and wins.
    stm.invert[1].should eq "b"
  end

  it "subset_of?; true when self's entries are all in other with same values" do
    a = SplayTreeMap.new({1 => "a", 2 => "b"})
    b = SplayTreeMap.new({1 => "a", 2 => "b", 3 => "c"})
    a.subset_of?(b).should be_true
    a.subset_of?(a).should be_true
    b.subset_of?(a).should be_false
  end

  it "subset_of?; false when values differ for a shared key" do
    a = SplayTreeMap.new({1 => "a"})
    b = SplayTreeMap.new({1 => "z", 2 => "b"})
    a.subset_of?(b).should be_false
  end

  it "proper_subset_of?; true only when strictly smaller and subset" do
    a = SplayTreeMap.new({1 => "a"})
    b = SplayTreeMap.new({1 => "a", 2 => "b"})
    a.proper_subset_of?(b).should be_true
    a.proper_subset_of?(a).should be_false
  end

  it "superset_of?; mirror of subset_of?" do
    a = SplayTreeMap.new({1 => "a", 2 => "b", 3 => "c"})
    b = SplayTreeMap.new({1 => "a", 2 => "b"})
    a.superset_of?(b).should be_true
    a.superset_of?(a).should be_true
    b.superset_of?(a).should be_false
  end

  it "proper_superset_of?; mirror of proper_subset_of?" do
    a = SplayTreeMap.new({1 => "a", 2 => "b"})
    b = SplayTreeMap.new({1 => "a"})
    a.proper_superset_of?(b).should be_true
    a.proper_superset_of?(a).should be_false
  end

  it "inspect; produces same output as to_s" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 2})
    io = IO::Memory.new
    stm.inspect(io)
    io.to_s.should eq stm.to_s
  end

  it "pretty_print; renders via PrettyPrint" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 2})
    io = IO::Memory.new
    PrettyPrint.format(stm, io, width: 80, indent: 0)
    output = io.to_s
    output.should contain "\"a\""
    output.should contain "=>"
    output.should contain "1"
  end

  it "hash; produces equal hash codes for trees with the same entries regardless of insertion order" do
    a = SplayTreeMap(Int32, String).new
    [3, 1, 2].each { |k| a[k] = k.to_s }

    b = SplayTreeMap(Int32, String).new
    [1, 2, 3].each { |k| b[k] = k.to_s }

    a.hash.should eq b.hash
  end

  it "hash; usable as a Hash key" do
    stm1 = SplayTreeMap.new({1 => "a"})
    stm2 = SplayTreeMap.new({1 => "a"})
    outer = {} of SplayTreeMap(Int32, String) => Int32
    outer[stm1] = 1
    outer[stm2].should eq 1
  end

  it "clone; produces a deep copy (mutating cloned value doesn't affect original)" do
    stm = SplayTreeMap(String, Array(Int32)).new
    stm["a"] = [1, 2, 3]
    cloned = stm.clone
    cloned["a"] << 4
    stm["a"].should eq [1, 2, 3]
    cloned["a"].should eq [1, 2, 3, 4]
  end

  it "clone; works on primitive value types" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 2})
    cloned = stm.clone
    cloned["a"] = 99
    stm["a"].should eq 1
  end

  it "transform_keys; block can use both key and value" do
    stm = SplayTreeMap.new({:a => 1, :b => 2, :c => 3})
    result = stm.transform_keys { |key, value| key.to_s * value }
    result["a"].should eq 1
    result["bb"].should eq 2
    result["ccc"].should eq 3
  end

  it "transform_keys; one-arg block still works" do
    stm = SplayTreeMap.new({:a => 1, :b => 2})
    result = stm.transform_keys(&.to_s)
    result["a"].should eq 1
    result["b"].should eq 2
  end

  it "transform_keys!; mutates keys in place, returns self" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3})
    result = stm.transform_keys!(&.upcase)
    result.should be(stm)
    stm["A"].should eq 1
    stm["B"].should eq 2
    stm["C"].should eq 3
    stm.has_key?("a").should be_false
  end

  it "transform_keys!; block can use both key and value" do
    stm = SplayTreeMap.new({"a" => 1, "b" => 2})
    stm.transform_keys! { |key, value| key * value }
    stm["a"].should eq 1
    stm["bb"].should eq 2
  end

  it "keeps the tree intact if transforming a key raises" do
    st = SplayTreeMap.new({"a" => 1, "b" => 2})
    expect_raises(Exception, "bad key") do
      st.transform_keys! { |key| key == "b" ? raise("bad key") : key.upcase }
    end
    st.to_a.should eq [{"a", 1}, {"b", 2}]
  end

  it "rehash; rebuilds tree, preserving content on a healthy tree" do
    stm = SplayTreeMap(String, Int32).new
    10.times { |i| stm["k#{i}"] = i }
    before = stm.to_a
    stm.rehash
    stm.to_a.should eq before
    stm.size.should eq 10
  end

  it "rehash; works on an empty tree" do
    stm = SplayTreeMap(String, Int32).new
    stm.rehash
    stm.size.should eq 0
  end
end
