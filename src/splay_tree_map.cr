require "mutex"
require "./version"

# A splay tree is a self-adjusting binary search tree. A splaying lookup moves
# the accessed key to the root, where it can be accessed more quickly.
#
# This implementation provides a hash-like interface, representing a key-value
# mapping, similar to a dictionary. Like a Hash, the primary operations are
# storing a key-value association (`#[]=`), retrieving a value that is associated
# with a given key (`#[]`), and deleting a value from the tree (`#delete()`).
#
# Keys are unique within the tree, so assigning to the same key twice will cause
# the old value to be overwritten by the new value.
#
# The map supports access-based leaf pruning (`#prune`), bounded caching with
# CLOCK eviction (`#maxsize=`), and lookups without tree rotations (`#obtain`).
#
# ```
# # Create a new SplayTreeMap with both keys and values typed as Strings.
# stm = SplayTreeMap(String, String).new
#
# # Add some values to the tree.
# stm["this"] = "that"
# stm["something"] = "else"
# stm["junk"] = "pile"
#
# Check for the existence of a key, and print the associated value if it exists.
# if stm.has_key?("this")
#   puts stm["this"]
# end
#
# # Use []? to return nil for an absent key.
#
# puts stm["Gone West"]? # => nil
#
# # Remove a key from the tree.
#
# stm.delete("junk")
#
# # Find a value very quickly (particularly if it is near the root of the tree).
#
# entry = stm.obtain("something") # This finds, but doesn't splay.
#
# # Establish a baseline for pruning.
# stm.prune
# # Later, prune leaves that haven't been accessed since that baseline.
# stm.prune
# ```
#
# Lookup, mutation, and block-based iteration synchronize on the map. Keep
# the tree stable while using one of the iterators returned by `each`,
# `each_key`, or `each_value`.
#
# ### Compatibility with `Hash`
#
# The map exposes the core `Hash` API. Constructors accept the
# `initial_capacity` hint. Each tree node is allocated on insertion.
#
# Iteration, `first_key`, `last_key`, and `shift` follow key order. In
# value mode, custom key types provide `<=>`. Primitive numeric keys are
# compared by value across types. Other combinations are grouped by type.
# In identity mode, keys that expose `object_id` are ordered by that ID.
#
# `min` and `max` query keys. `to_h` produces a native `Hash` for callers
# that require that concrete type.
#
# This implementation was originally derived from the incomplete and broken implementation
# in the Crystalline shard found at https://github.com/jtomschroeder/crystalline

class SplayTreeMap(K, V)
  include Enumerable({K, V})
  include Iterable({K, V})
  include Comparable(SplayTreeMap)

  private class Unk; end

  @was_pruned : Bool = false
  @maxsize : UInt64? = nil
  @lock = Mutex.new(protection: Mutex::Protection::Reentrant)
  @root : Node(K, V)? = nil
  @size : Int32 = 0
  @header : Node(K, V) = Node(K, V).new(nil, nil)
  @access_sequence : UInt64 = 0
  @last_prune : UInt64 = 0
  @clock_head : Node(K, V)?
  @clock_tail : Node(K, V)?
  @clock_hand : Node(K, V)?
  @iteration_depth : Int32 = 0
  @compare_by_identity : Bool = false
  @block : (SplayTreeMap(K, V), K -> V)?
  @on_prune : (K, V ->)?

  # Creates an empty `SplayTreeMap`.
  def initialize
    @block = nil
  end

  # Creates an empty map with an optional missing-key proc. Accepts Hash's
  # preallocation hint. Tree nodes are allocated as keys are inserted.
  def initialize(block : (SplayTreeMap(K, V), K -> V)? = nil, *, initial_capacity)
    initial_capacity.try &.to_i32
    @block = block
  end

  # Creates an empty map with a missing-key proc.
  def initialize(block : (SplayTreeMap(K, V), K -> V))
    @block = block
  end

  # Creates a new empty `SplayTreeMap` with a *block* that is called when a key is
  # missing from the tree.
  #
  # ```
  # stm = SplayTreeMap(String, Array(Int32)).new { |t, k| t[k] = [] of Int32 }
  # stm["a"] << 1
  # stm["a"] << 2
  # stm["a"] << 3
  # puts stm.inspect # => [1,2,3]
  # ```
  def initialize(seed : Enumerable({K, V}) | Iterable({K, V}), block : (SplayTreeMap(K, V), K -> V)? = nil)
    @block = block
    if seed.is_a?(Enumerable)
      seed.each { |key, value| self[key] = value }
    else
      seed.each.each { |key, value| self[key] = value }
    end
  end

  # Creates a new empty `SplayTreeMap` with a *block* that is called when a key is
  # missing from the tree.
  #
  # ```
  # stm = SplayTreeMap(String, Array(Int32)).new { |t, k| t[k] = [] of Int32 }
  # stm["a"] << 1
  # stm["a"] << 2
  # stm["a"] << 3
  # puts stm.inspect # => [1,2,3]
  # ```
  def self.new(seed : Enumerable({K, V})? | Iterable({K, V})? = nil, &block : (SplayTreeMap(K, V), K -> V))
    seed ? new(seed, block: block) : new(block)
  end

  # Creates an empty map with a missing-key block and a capacity hint.
  def self.new(initial_capacity, &block : (SplayTreeMap(K, V), K -> V))
    new(block, initial_capacity: initial_capacity)
  end

  # Creates a new empty `SplayTreeMap` with a default return value for any missing key.
  #
  # ```
  # stm = SplayTreeMap(String, String).new("Unknown")
  # stm["xyzzy"] # => "Unknown"
  # ```
  def self.new(default_value : V, initial_capacity = nil)
    new(initial_capacity: initial_capacity) { default_value }
  end

  # Treats a positional `nil` as the missing-key default for nilable values.
  def self.new(default_value : Nil, initial_capacity = nil)
    {% if Nil <= V %}
      if initial_capacity.is_a?(V) && !initial_capacity.responds_to?(:to_i32)
        new { initial_capacity }
      else
        new(initial_capacity: initial_capacity) { default_value }
      end
    {% else %}
      if initial_capacity.is_a?(V)
        new { initial_capacity }
      else
        new(initial_capacity: initial_capacity)
      end
    {% end %}
  end

  # Creates a new `SplayTreeMap`, populating it with values from the *Enumerable*
  # or the *Iterable* seed object, and with a default return value for any missing
  # key.
  #
  # ```
  # stm = SplayTreeMap.new({"this" => "that", "something" => "else"}, "Unknown")
  # stm["something"] # => "else"
  # stm["xyzzy"]     # => "Unknown"
  # ```
  def self.new(seed : Enumerable({K, V}) | Iterable({K, V}), default_value : V)
    new(seed) { default_value }
  end

  # :nodoc:
  def self.new(*, seed _seed : Nil, default_value : V)
    new { default_value }
  end

  # Registers a block to receive the key and value of each evicted entry.
  # The block runs synchronously under the map's lock after the whole batch
  # has been removed. The first callback exception, if any, is raised after
  # the rest of the batch has been reported.
  def on_prune(&block : K, V ->)
    @lock.synchronize { @on_prune = block }
  end

  # Return the current number of key/value pairs in the tree.
  def size : Int32
    @lock.synchronize { @size }
  end

  # Reports whether the last write, capacity change, or prune evicted entries.
  def was_pruned? : Bool
    @lock.synchronize { @was_pruned }
  end

  getter root

  # Returns the maximum size of the tree, or `nil` when unbounded.
  def maxsize
    @lock.synchronize { @maxsize }
  end

  # Sets the maximum size of the tree. CLOCK eviction removes any excess
  # entries immediately. Set it to `nil` for no limit or `0` to retain no entries.
  def maxsize=(value) : Nil
    @lock.synchronize do
      @maxsize = value.try &.to_u64
      @was_pruned = false
      enforce_capacity
    end
  end

  # Orders identity-capable keys by `object_id` and compares them by identity.
  # Other keys retain their value ordering. Returns this map.
  def compare_by_identity : self
    @lock.synchronize do
      unless @compare_by_identity
        @compare_by_identity = true
        rehash
      end
    end
    self
  end

  # Returns whether keys that expose `object_id` are compared by identity.
  def compare_by_identity? : Bool
    @lock.synchronize { @compare_by_identity }
  end

  # Compares two SplayTreeMaps. All contained objects must also be comparable,
  # or this method will trigger an exception.
  def <=>(other : SplayTreeMap(L, W)) forall L, W
    return 0 if same?(other)
    return unless typeof(self) == typeof(other)
    order = size <=> other.size
    return order unless order == 0

    entries = other.to_a
    @lock.synchronize do
      order = @size <=> entries.size
      return order unless order == 0
      index = 0
      each do |key, value|
        other_key, other_value = entries[index]
        order = compare_keys(key, other_key)
        return order unless order == 0
        order = value <=> other_value
        return order unless order == 0
        index += 1
      end
    end
    0
  end

  # Compares key/value pairs for equality, including values without an ordering.
  def ==(other : SplayTreeMap)
    return true if same?(other)
    return false unless size == other.size

    if compare_by_identity? || other.compare_by_identity?
      to_h == other.to_h
    else
      to_a == other.to_a
    end
  end

  # See `Object#hash(hasher)`. Hash code is order-independent: two trees with
  # the same {key, value} entries hash equally, regardless of insertion order.
  def hash(hasher)
    result = hasher.result
    each do |key, value|
      copy = hasher
      copy = key.hash(copy)
      copy = value.hash(copy)
      result &+= copy.result
    end
    result.hash(hasher)
  end

  # Returns `true` if every entry in `self` exists in *other* with an equal value.
  # An equal-sized identical tree is a subset of itself.
  def subset_of?(other : SplayTreeMap | Hash) : Bool
    return true if other.is_a?(SplayTreeMap) && same?(other)
    return false if other.size < size
    to_a.each do |key, value|
      other_value = other.fetch(key) { return false }
      return false unless other_value == value
    end
    true
  end

  # Returns `true` if `self` is a `subset_of?` *other* AND strictly smaller.
  def proper_subset_of?(other : SplayTreeMap | Hash) : Bool
    other.size > size && subset_of?(other)
  end

  # Returns `true` if *other* is a `subset_of?` `self`.
  def superset_of?(other : SplayTreeMap | Hash) : Bool
    return false if size < other.size
    other.to_a.each do |key, value|
      own_value = fetch(key) { return false }
      return false unless own_value == value
    end
    true
  end

  # Returns `true` if *other* is a `proper_subset_of?` `self`.
  def proper_superset_of?(other : SplayTreeMap | Hash) : Bool
    size > other.size && superset_of?(other)
  end

  # Searches for the given *key* in the tree and returns the associated value.
  # If the key is not in the tree, a KeyError will be raised.
  #
  # ```
  # stm = SplayTreeMap(String, String).new
  # stm["foo"] = "bar"
  # stm["foo"] # => "bar"
  #
  # stm = SplayTreeMap(String, String).new("bar")
  # stm["foo"] # => "bar"
  #
  # stm = SplayTreeMap(String, String).new { "bar" }
  # stm["foo"] # => "bar"
  #
  # stm = Hash(String, String).new
  # stm["foo"] # raises KeyError
  # ```
  def [](key) : V
    (get key).as(V)
  end

  # Returns the value for the key given by *key*.
  # If not found, returns `nil`. This ignores the default value set by `Hash.new`.
  #
  # ```
  # stm = SplayTreeMap(String, String).new
  # stm["foo"]? # => "bar"
  # stm["bar"]? # => nil
  #
  # stm = SplayTreeMap(String, String).new("bar")
  # stm["foo"]? # => nil
  # ```
  def []?(key) : V?
    fetch(key, nil)
  end

  # :nodoc:
  def get(key, raise_exception = true) : V?
    v = get_impl(key)
    if v.is_a?(Unk.class)
      if block = @block
        if key.is_a?(K)
          block.call(self, key)
        elsif raise_exception
          raise KeyError.new("Invalid key type: expected #{K}, got #{key.class}")
        end
      else
        raise_exception ? raise KeyError.new("Missing hash key: #{key.inspect}") : nil
      end
    else
      v.as(V)
    end
  end

  private def get_impl(key)
    @lock.synchronize do
      node = lookup_node(key)
      return Unk unless node
      touch(node)
      node.value
    end
  end

  # Create a key/value association.
  #
  # ```
  # stm["this"] = "that"
  # ```
  def []=(key : K, value : V) : V
    store(key, value)
    value
  end

  # :nodoc:
  def push(key, value)
    @lock.synchronize do
      was_empty = @size.zero?
      previous = store(key, value)
      return previous unless previous.is_a?(Unk.class)

      was_empty ? value : nil
    end
  end

  private def store(key : K, value : V)
    @lock.synchronize do
      @was_pruned = false
      node = @iteration_depth.zero? ? splay(key) : find_node(key)
      if node
        previous = node.value
        node.key = key
        node.value = value
        touch(node)
        return previous
      end

      node = Node(K, V).new(key, value)
      splay(key) unless @iteration_depth.zero?
      if root = @root
        if compare_keys(key, root.key) < 0
          node.left = root.left
          node.right = root
          root.left = nil
        else
          node.right = root.right
          node.left = root
          root.right = nil
        end
      elsif compare_keys(key, key) != 0
        raise ArgumentError.new("A SplayTreeMap key must compare equal to itself")
      end

      @root = node
      link_entry(node)
      touch(node)
      enforce_capacity
    end

    Unk
  end

  # Clears all key/value associations and returns this map.
  def clear : self
    @lock.synchronize do
      @was_pruned = false
      @root = nil
      @size = 0
      @clock_head = @clock_tail = @clock_hand = nil
      @access_sequence = @last_prune = 0_u64
    end
    self
  end

  # Returns new `SplayTreeMap` that has all of the `nil` values and their
  # associated keys removed.
  #
  # ```
  # stm = SplayTreeMap.new({"hello" => "world", "foo" => nil})
  # stm.compact # => {"hello" => "world"}
  # ```
  def compact
    @lock.synchronize do
      # ameba:disable Lint/NotNil
      result = SplayTreeMap(K, typeof(first_value.not_nil!)).new
      result.compare_by_identity if @compare_by_identity
      each_with_object(result) do |(key, value), memo|
        memo[key] = value unless value.nil?
      end
    end
  end

  # Removes all `nil` values and returns this map.
  #
  # ```
  # stm = SplayTreeMap.new({"hello" => "world", "foo" => nil})
  # stm.compact! # => {"hello" => "world"}
  # stm.compact! # => {"hello" => "world"}
  # ```
  def compact! : self
    reject! { |_key, value| value.nil? }
  end

  # Deletes the key-value pair and returns the value, else yields *key* with given block.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar"})
  # stm.delete("foo") { |key| "#{key} not found" } # => "bar"
  # stm.fetch("foo", nil)                          # => nil
  # stm.delete("baz") { |key| "#{key} not found" } # => "baz not found"
  # ```
  def delete(key, &)
    value = delete_impl(key)
    value.is_a?(Unk.class) ? yield(key) : value
  end

  # Deletes the key-value pair and returns the value, otherwise returns `nil`.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar"})
  # stm.delete("foo")     # => "bar"
  # stm.fetch("foo", nil) # => nil
  # ```
  def delete(key) : V?
    delete(key) { nil }
  end

  # Removes and returns the smallest key/value pair as a tuple.
  # Raises `IndexError` if the tree is empty.
  #
  # ```
  # stm = SplayTreeMap.new({3 => "c", 1 => "a", 2 => "b"})
  # stm.shift # => {1, "a"}
  # ```
  def shift : {K, V}
    shift { raise IndexError.new }
  end

  # Same as `#shift`, but returns `nil` if the tree is empty.
  def shift? : {K, V}?
    shift { nil }
  end

  # Removes and returns the smallest key/value pair as a tuple.
  # Yields to the block (and returns its value) if the tree is empty.
  def shift(&)
    @lock.synchronize do
      return yield unless node = leftmost_node
      key = node.key
      value = node.value
      delete_impl(key)
      {key, value}
    end
  end

  # :nodoc:
  def delete_impl(key)
    @lock.synchronize do
      if key.is_a?(K)
        node = splay(key)
      elsif foreign_node = find_foreign_key(key)
        node = splay(foreign_node.key)
      end
      return Unk unless node
      delete_root(node)
      node.value
    end
  end

  # DEPRECATED: This is just `reject!` by another name. Use that instead.
  # Deletes each key-value pair for which the given block returns `true`.
  # Returns the `SplayTreeMap`.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar", "fob" => "baz", "bar" => "qux"})
  # stm.delete_if { |key, value| key.starts_with?("fo") }
  # stm # => { "bar" => "qux" }
  # ```
  def delete_if(&) : self
    reject! { |k, v| yield k, v }
    self
  end

  # Traverses the depth of a structure and returns the value, otherwise
  # raises `KeyError`.
  #
  # ```
  # h = {"a" => {"b" => [10, 20, 30]}}
  # stm = SplayTreeMap.new(h)
  # stm.dig "a", "b" # => [10, 20, 30]
  # stm.dig "a", "c" # raises KeyError
  # ```
  def dig(key : K, *subkeys)
    @lock.synchronize do
      if (value = self[key]) && value.responds_to?(:dig)
        return value.dig(*subkeys)
      end
    end
    raise KeyError.new "SplayTreeMap value not diggable for key: #{key.inspect}"
  end

  # :nodoc:
  def dig(key : K)
    self[key]
  end

  # Traverses the depth of a structure and returns the value.
  # Returns `nil` if not found.
  #
  # ```
  # h = {"a" => {"b" => [10, 20, 30]}}
  # stm = SplayTreeMap.new(h)
  # stm.dig "a", "b" # => [10, 20, 30]
  # stm.dig "a", "c" # => nil
  # ```
  def dig?(key : K, *subkeys)
    @lock.synchronize do
      if (value = self[key]?) && value.responds_to?(:dig?)
        return value.dig?(*subkeys)
      end
    end
  end

  # :nodoc:
  def dig?(key : K)
    self[key]?
  end

  # Duplicates a `SplayTreeMap`.
  #
  # ```
  # stm_a = {"foo" => "bar"}
  # stm_b = hash_a.dup
  # stm_b.merge!({"baz" => "qux"})
  # stm_a # => {"foo" => "bar"}
  # ```
  def dup : SplayTreeMap(K, V)
    @lock.synchronize do
      result = SplayTreeMap(K, V).new(@block, initial_capacity: nil)
      result.compare_by_identity if @compare_by_identity
      each { |key, value| result[key] = value }
      result
    end
  end

  # Returns a deep copy of the tree. Each value is cloned via `Object#clone`.
  # Unlike `#dup`, mutating a value inside the result does not affect the original.
  #
  # ```
  # stm_a = SplayTreeMap.new({"x" => [1, 2]})
  # stm_b = stm_a.clone
  # stm_b["x"] << 3
  # stm_a["x"] # => [1, 2]
  # ```
  def clone : SplayTreeMap(K, V)
    exec_recursive_clone do |clones|
      @lock.synchronize do
        result = SplayTreeMap(K, V).new(@block, initial_capacity: nil)
        result.compare_by_identity if @compare_by_identity
        clones[object_id] = result.object_id
        each { |key, value| result[key] = value.clone }
        result
      end
    end
  end

  # Calls the given block for each key/value pair, passing the pair into the block.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar"})
  #
  # stm.each do |key, value|
  #   key   # => "foo"
  #   value # => "bar"
  # end
  #
  # stm.each do |key_and_value|
  #   key_and_value # => {"foo", "bar"}
  # end
  # ```
  #
  # Enumeration follows key order. Finish the traversal before inserting or
  # removing entries from this map.
  def each(& : {K, V} ->) : Nil
    each_node { |node| yield({node.key, node.value}) }
  end

  # Returns an iterator which can be used to access all of the elements in the tree.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar", "fob" => "baz", "qix" => "qux"})
  #
  # set = [] of Tuple(String, String)
  # iterator = stm.each
  # while entry = iterator.next
  #   set << entry
  # end
  #
  # set  # => [{"fob" => "baz"}, {"foo" => "bar", "qix" => "qux"}]
  #
  def each : EntryIterator(K, V)
    EntryIterator(K, V).new(self)
  end

  # Calls the given block for each key-value pair and passes in the key.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar"})
  # stm.each_key do |key|
  #   key # => "foo"
  # end
  # ```
  #
  # The enumeration is in tree order, from smallest to largest.
  def each_key(& : K ->)
    each do |key, _value|
      yield key
    end
  end

  # Returns an iterator over the SplayTreeMap keys.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
  # iterator = stm.each_key
  #
  # key = iterator.next
  # key # => "foo"
  #
  # key = iterator.next
  # key # => "baz"
  # ```
  #
  # The enumeration is in tree order, from smallest to largest.
  def each_key
    KeyIterator(K, V).new(self)
  end

  # Calls the given block for each key-value pair and passes in the value.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar"})
  # stm.each_value do |value|
  #   value # => "bar"
  # end
  # ```
  #
  # The enumeration is in tree order, from smallest to largest.
  def each_value(& : V ->)
    each do |_key, value|
      yield value
    end
  end

  # Returns an iterator over the hash values.
  # Which behaves like an `Iterator` consisting of the value's types.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
  # iterator = stm.each_value
  #
  # value = iterator.next
  # value # => "bar"
  #
  # value = iterator.next
  # value # => "qux"
  # ```
  #
  # The enumeration is in tree order, from smallest to largest.
  def each_value
    ValueIterator(K, V).new(self)
  end

  # Returns true of the tree contains no key/value pairs.
  #
  # ```
  # stm = SplayTreeMap(Int32, Int32).new
  # stm.empty? # => true
  # stm[1] = 1
  # stm.empty? # => false
  # ```
  #
  def empty? : Bool
    size.zero?
  end

  # Returns the value for the key given by *key*, or when not found calls the given block with the key.
  # This ignores the default value set by `SplayTreeMap.new`.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar"})
  # stm.fetch("foo") { "default value" }  # => "bar"
  # stm.fetch("bar") { "default value" }  # => "default value"
  # stm.fetch("bar") { |key| key.upcase } # => "BAR"
  # ```
  def fetch(key, &)
    value = get_impl(key)
    value.is_a?(Unk.class) ? yield(key) : value
  end

  # Returns the value for the key given by *key*, or when not found the value given by *default*.
  # This ignores the default value set by `SplayTreeMap.new`.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar"})
  # stm.fetch("foo", "foo") # => "bar"
  # stm.fetch("bar", "foo") # => "foo"
  # ```
  def fetch(key, default)
    fetch(key) { default }
  end

  # Finds a key without rotating the tree. A successful lookup still records
  # an access for pruning and CLOCK eviction.
  #
  # A KeyError will be raised if the key can not be found in the tree.
  def obtain(key : K) : V
    v = obtain_impl(key)
    v.is_a?(Unk.class) ? raise KeyError.new("Missing hash key: #{key.inspect}") : v
  end

  private def obtain_impl(key : K)
    @lock.synchronize do
      return Unk unless node = find_node(key)
      touch(node)
      node.value
    end
  end

  private def lookup_node(key)
    if key.is_a?(K)
      # Reading from a block traversal must leave its pending branches intact.
      @iteration_depth.zero? ? splay(key) : find_node(key)
    else
      find_foreign_key(key)
    end
  end

  # Hash permits probes of unrelated types. Use their equality semantics
  # without requiring them to order against the tree's keys.
  private def find_foreign_key(key)
    node = @clock_head
    while node
      return node if same_key?(node.key, key)
      node = node.clock_next
    end
    nil
  end

  private def same_key?(left, right) : Bool
    if @compare_by_identity
      if left.responds_to?(:object_id)
        return right.responds_to?(:object_id) && left.object_id == right.object_id
      end
      return false if right.responds_to?(:object_id)
    end
    left == right
  end

  private def find_node(key)
    node = @root
    while node
      comparison = compare_keys(key, node.key)
      return node if comparison == 0
      node = comparison < 0 ? node.left : node.right
    end
    nil
  end

  # Return a boolean value indicating whether the given key can be found in the tree.
  #
  # ```
  # stm = SplayTreeMap.new({"a" => 1, "b" => 2})
  # stm.has_key?("a") # => true
  # stm.has_key?("c") # => false
  # ```
  #
  def has_key?(key) : Bool
    !get_impl(key).is_a?(Unk.class)
  end

  # Return a boolean value indicating whether the given value can be found in the tree.
  # This is potentially slow as it requires scanning the tree until a match is found or
  # the end of the tree is reached.
  # ```
  # stm = SplayTreeMap.new({"a" => 1, "b" => 2})
  # stm.has_value?("2") # => true
  # stm.has_value?("4") # => false
  # ```
  #
  def has_value?(val) : Bool
    each do |_key, value|
      return true if value == val
    end
    false
  end

  # :nodoc:
  def has_value?(*, value) : Bool
    has_value?(value)
  end

  # Return the height of the current tree.
  def height : Int32
    @lock.synchronize do
      return 0 unless root = @root
      maximum = 1
      pending = [{root, 1}]
      while entry = pending.pop?
        node, depth = entry
        maximum = depth if depth > maximum
        if left = node.left
          pending << {left, depth + 1}
        end
        if right = node.right
          pending << {right, depth + 1}
        end
      end
      maximum
    end
  end

  # Return the height at which a given key can be found.
  def height(key) : Int32?
    @lock.synchronize do
      node = @root
      depth = 0
      while node
        comparison = compare_keys(key, node.key)
        return depth if comparison == 0
        node = comparison < 0 ? node.left : node.right
        depth += 1
      end
    end
    nil
  end

  # Returns a key with the given *value*, else yields *value* with the given block.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar"})
  # stm.key_for("bar") { |value| value.upcase } # => "foo"
  # stm.key_for("qux") { |value| value.upcase } # => "QUX"
  # ```
  def key_for(value, &)
    each do |k, v|
      return k if v == value
    end
    yield value
  end

  # Returns a key with the given *value*, else raises `KeyError`.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
  # stm.key_for("bar")    # => "foo"
  # stm.key_for("qux")    # => "baz"
  # stm.key_for("foobar") # raises KeyError
  # ```
  def key_for(value) : K
    key_for(value) { raise KeyError.new "Missing key for value: #{value}" }
  end

  # Returns a key with the given *value*, else `nil`.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
  # stm.key_for?("bar")    # => "foo"
  # stm.key_for?("qux")    # => "baz"
  # stm.key_for?("foobar") # => nil
  # ```
  def key_for?(value) : K?
    key_for(value) { nil }
  end

  # Returns the last key/value pair in the tree.
  def last
    @lock.synchronize do
      if node = rightmost_node
        {node.key, node.value}
      end
    end
  end

  # Returns the largest key in the tree. Raises if the tree is empty.
  def last_key : K
    @lock.synchronize { (rightmost_node || raise "Can't get last key of empty SplayTreeMap").key }
  end

  # Returns the largest key in the tree, or `nil` if the tree is empty.
  def last_key? : K?
    @lock.synchronize { rightmost_node.try &.key }
  end

  # Returns the value at the largest key in the tree. Raises if the tree is empty.
  def last_value : V
    @lock.synchronize { (rightmost_node || raise "Can't get last value of empty SplayTreeMap").value }
  end

  # Returns the value at the largest key in the tree, or `nil` if the tree is empty.
  def last_value? : V?
    @lock.synchronize { rightmost_node.try &.value }
  end

  # Returns an array of all keys in the tree.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
  # stm.keys.should eq ["baz", "foo"]
  # ```
  #
  def keys : Array(K)
    @lock.synchronize do
      a = [] of K
      each { |key, _value| a << key }
      a
    end
  end

  # Returns the largest key in the tree.
  def max
    last_key?
  end

  # Returns the largest key equal to or less than the provided limit argument.
  # Returns nil if the SplayTreeMap is empty.
  def max(limit)
    @lock.synchronize do
      node = @root
      candidate = nil
      while node
        comparison = compare_keys(limit, node.key)
        return node.key if comparison == 0
        if comparison < 0
          node = node.left
        else
          candidate = node.key
          node = node.right
        end
      end
      candidate
    end
  end

  # Adds the contents of *other* to this `SplayTreeMap`.
  #
  # For Array-like structures, which return a single value to the block passed
  # to `#each`, that value will be used for both the key and the value.
  #
  # For Array-like structures, where each array element is a two value Tuple,
  # the first value of the Tuple will be the key, and the second will be the
  # value.
  #
  # For Hash-like structures, which pass a key/value tuple into the `#each`,
  # the key and value will be used for the key and value in the tree entry.
  #
  # If a Tuple is passed into the `#each` that has more or fewer than 2 elements,
  # the key for the tree entry will come from the first element in the Tuple, and
  # the value will come from the last element in the Tuple.
  #
  # ```
  # a = [] of Int32
  # 10.times {|x| a << x}
  # stm = SplayTreeMap(Int32, Int32).new({6 => 0, 11 => 0}).merge!(a)
  # stm[11] # => 0
  # stm[6]  # => 6
  #
  # h = {} of Int32 => Int32
  # 10.times {|x| h[x] = x**2}
  # stm = SplayTreeMap(Int32, Int32).new.merge!(h)
  # stm[6] # => 36
  #
  # stm = SplayTreeMap(Int32, Int32).new.merge!({ {4,16},{5},{7,49,343} })
  # stm[4] # => 16
  # stm[5] # => 5
  # stm[7] # => 343
  #
  def merge!(other : T) forall T
    merge!(other) { |_key, _value1, value2| value2 }
  end

  # :ditto:
  def merge!(other : SplayTreeMap, &)
    merge!(other.to_a) { |key, current, incoming| yield key, current, incoming }
  end

  # Adds the entries of a hash, replacing any existing values.
  def merge!(other : Hash) : self
    other.each { |key, value| self[key] = value }
    self
  end

  # :ditto:
  def merge!(other : SplayTreeMap) : self
    return self if same?(other)
    merge!(other.to_a) { |_key, _current, incoming| incoming }
  end

  # Adds the contents of *other* to this `SplayTreeMap`.
  #
  # If a key already exists in this tree, the block will yielded to, with three
  # arguments, the key, the value in this tree, and the value in *other*. The
  # return value of the block will be used as the merge value for the key.

  def merge!(other : Enumerable({L, W}), &) forall L, W
    other.each do |k, v|
      merge_entry(k, v) { |current| yield k, current, v }
    end

    self
  end

  def merge!(other : Enumerable(L), &) forall L
    other.each do |k|
      merge_entry(k, k) { |current| yield k, current, k }
    end

    self
  end

  def merge!(other : Enumerable(Tuple), &)
    other.each do |*args|
      if args[0].size == 1
        k = v = args[0][0]
      else
        k = args[0][0]
        v = args[0][-1]
      end

      merge_entry(k, v) { |current| yield k, current, v }
    end

    self
  end

  private def merge_entry(key, value, &)
    @lock.synchronize do
      current = get_impl(key)
      store(key, current.is_a?(Unk.class) ? value : yield current)
    end
  end

  # Returns a new `SplayTreeMap` with the keys and values of this tree and *other* combined.
  # A value in *other* takes precedence over the one in this tree. Key types **must** be
  # comparable or this will cause a missing `no overload matches` exception on compilation.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar"})
  # stm.merge({"baz" => "qux"}) # => {"foo" => "bar", "baz" => "qux"}
  # stm                         # => {"foo" => "bar"}
  # ```
  def merge(other : Enumerable({L, W})) forall L, W
    stm = copy_entries(SplayTreeMap(K | L, V | W).new)
    stm.merge! other
    stm
  end

  # Passes the incoming key and both values to the block for each shared key.
  def merge(other : Hash(L, W) | SplayTreeMap(L, W), & : L, V, W -> V | W) forall L, W
    originals = to_h
    stm = SplayTreeMap(K | L, V | W).new
    stm.compare_by_identity if originals.compare_by_identity?
    stm.merge!(originals)
    source = other.is_a?(SplayTreeMap) ? other.to_a : other
    source.each do |key, incoming|
      current = originals.fetch(key) { Unk }
      stm[key] = current.is_a?(Unk.class) ? incoming : yield(key, current, incoming)
    end
    stm
  end

  def merge(other : Enumerable({L, W}), & : L, V | W, W -> V | W) forall L, W
    stm = copy_entries(SplayTreeMap(K | L, V | W).new)
    stm.merge!(other) { |k, v1, v2| yield k, v1, v2 }
    stm
  end

  def merge(other : Enumerable(L)) forall L
    stm = copy_entries(SplayTreeMap(K | L, V | L).new)
    stm.merge! other
    stm
  end

  def merge(other : Enumerable(L), & : L, V | L, L -> V | L) forall L
    stm = copy_entries(SplayTreeMap(K | L, V | L).new)
    stm.merge!(other) { |k, v1, v2| yield k, v1, v2 }
    stm
  end

  def merge(other : Enumerable(A({L, W}))) forall A, L, W
    stm = copy_entries(SplayTreeMap(K | L, V | W).new)
    stm.merge! other
    stm
  end

  def merge(other : Enumerable(A({L, W})), & : L, V | W, W -> V | W) forall A, L, W
    stm = copy_entries(SplayTreeMap(K | L, V | W).new)
    stm.merge!(other) { |k, v1, v2| yield k, v1, v2 }
    stm
  end

  private def copy_entries(result)
    @lock.synchronize do
      result.compare_by_identity if @compare_by_identity
      each { |key, value| result[key] = value }
    end
    result
  end

  # Returns the smallest key in the tree.
  def min
    first_key?
  end

  # Returns the smallest key equal to or greater than the provided limit argument.
  # Returns nil if the SplayTreeMap is empty.

  def min(limit)
    @lock.synchronize do
      node = @root
      candidate = nil
      while node
        comparison = compare_keys(limit, node.key)
        return node.key if comparison == 0
        if comparison > 0
          node = node.right
        else
          candidate = node.key
          node = node.left
        end
      end
      candidate
    end
  end

  # Returns the smallest key in the tree. Raises if the tree is empty.
  def first_key : K
    @lock.synchronize { (leftmost_node || raise "Can't get first key of empty SplayTreeMap").key }
  end

  # Returns the smallest key in the tree, or `nil` if the tree is empty.
  def first_key? : K?
    @lock.synchronize { leftmost_node.try &.key }
  end

  # Returns the value at the smallest key in the tree. Raises if the tree is empty.
  def first_value : V
    @lock.synchronize { (leftmost_node || raise "Can't get first value of empty SplayTreeMap").value }
  end

  # Returns the value at the smallest key in the tree, or `nil` if the tree is empty.
  def first_value? : V?
    @lock.synchronize { leftmost_node.try &.value }
  end

  # Removes the leaves that have had no successful keyed lookup or write since the
  # preceding call to `prune`. The first call on a populated map sets the baseline.
  # Nodes that become leaves during this pass are considered on the next pass.
  def prune : Nil
    @lock.synchronize do
      previous_prune = @last_prune
      @last_prune = @access_sequence
      @was_pruned = false
      return if previous_prune == 0 || !(root = @root)

      callback = @on_prune
      removed = [] of {K, V} if callback
      if root.terminal? && root.last_touch <= previous_prune
        @root = nil
        record_pruned(root, removed)
      else
        prune_children(root, previous_prune, removed)
      end
      notify_pruned(callback, removed)
    end
  end

  # Rebuilds the tree from the current keys. Useful when mutable keys have been
  # modified post-insertion in a way that affects `<=>` ordering. Tree traversal
  # is performed first; if the existing tree is too corrupted for traversal to
  # be sensible, this method cannot help.
  def rehash : Nil
    @lock.synchronize do
      pairs = [] of {K, V}
      each { |k, v| pairs << {k, v} }
      clear
      pairs.each { |(k, v)| store(k, v) }
    end
  end

  # Sets the value of *key* to the given *value*.
  #
  # If a value already exists for `key`, that (old) value is returned.
  # Otherwise the given block is invoked with *key* and its value is returned.
  #
  # ```
  # stm = SplayTreeMap(Int32, String).new
  # stm.put(1, "one") { "didn't exist" } # => "didn't exist"
  # stm.put(1, "uno") { "didn't exist" } # => "one"
  # stm.put(2, "two") { |key| key.to_s } # => "2"
  # ```
  def put(key : K, value : V, &)
    old_value = store(key, value)
    old_value.is_a?(Unk.class) ? yield(key) : old_value
  end

  # Sets the value of *key* to *value* unless an entry for *key* already exists.
  # Returns the current value for *key* (the existing one if present, otherwise *value*).
  #
  # This is a more performant and falsey-safe alternative to `stm[key] ||= value`.
  #
  # ```
  # stm = SplayTreeMap(Int32, String).new
  # stm.put_if_absent(1, "one") # => "one"
  # stm.put_if_absent(1, "uno") # => "one"
  # ```
  def put_if_absent(key : K, value : V) : V
    put_if_absent(key) { value }
  end

  # Sets the value of *key* to the result of yielding *key* to the given block,
  # unless an entry for *key* already exists. Returns the current value.
  #
  # ```
  # stm = SplayTreeMap(Int32, Array(String)).new
  # stm.put_if_absent(1) { |k| [k.to_s] }     # => ["1"]
  # stm.put_if_absent(1) { |k| [] of String } # => ["1"] (block not called)
  # ```
  def put_if_absent(key : K, & : K -> V) : V
    @lock.synchronize do
      existing = get_impl(key)
      if existing.is_a?(Unk.class)
        new_value = yield key
        store(key, new_value)
        new_value
      else
        existing
      end
    end
  end

  # Updates the current value of *key* with the result of yielding the current value
  # to the given block. Returns the value used as input to the block (the old value,
  # or the default if the key was absent).
  #
  # If no entry for *key* is present but a default block was configured at construction,
  # the default block's value is used as input.
  #
  # Raises `KeyError` if no entry exists and no default is configured.
  #
  # ```
  # stm = SplayTreeMap.new({"a" => 0, "b" => 1})
  # stm.update("b") { |v| v + 41 } # => 1
  # stm["b"]                       # => 42
  # ```
  def update(key : K, & : V -> V) : V
    @lock.synchronize do
      existing = get_impl(key)
      if !existing.is_a?(Unk.class)
        store(key, yield existing)
        existing
      elsif block = @block
        default_value = block.call(self, key).as(V)
        store(key, yield default_value)
        default_value
      else
        raise KeyError.new "Missing hash key: #{key.inspect}"
      end
    end
  end

  # Returns a new `SplayTreeMap` consisting of entries for which the block returns `false`.
  # ```
  # stm = SplayTreeMap.new({"a" => 100, "b" => 200, "c" => 300})
  # stm.reject { |k, v| k > "a" } # => {"a" => 100}
  # stm.reject { |k, v| v < 200 } # => {"b" => 200, "c" => 300}
  # ```
  def reject(& : K, V -> _) : SplayTreeMap(K, V)
    @lock.synchronize do
      result = SplayTreeMap(K, V).new
      result.compare_by_identity if @compare_by_identity
      each_with_object(result) do |(k, v), memo|
        memo[k] = v unless yield k, v
      end
    end
  end

  # Removes a list of keys out of the tree, returning a new tree.
  #
  # ```
  # h = {"a" => 1, "b" => 2, "c" => 3, "d" => 4}.reject("a", "c")
  # h # => {"b" => 2, "d" => 4}
  # ```
  def reject(keys : Enumerable) : SplayTreeMap(K, V)
    key_set = keys.to_set
    reject { |key, _value| key_set.includes?(key) }
  end

  # Returns a new `SplayTreeMap` with the given keys removed.
  #
  # ```
  # {"a" => 1, "b" => 2, "c" => 3, "d" => 4}.reject("a", "c") # => {"b" => 2, "d" => 4}
  # ```
  def reject(*keys)
    reject(keys)
  end

  # Equivalent to `SplayTreeMap#reject`, but modifies the current object rather than
  # returning a new one. Returns this map.
  def reject!(& : K, V -> _) : self
    @lock.synchronize do
      keys_to_delete = [] of K
      each do |key, value|
        keys_to_delete << key if yield(key, value)
      end
      keys_to_delete.each do |key|
        delete(key)
      end
    end
    self
  end

  # Removes a list of keys out of the tree.
  #
  # ```
  # h = {"a" => 1, "b" => 2, "c" => 3, "d" => 4}.reject!("a", "c")
  # h # => {"b" => 2, "d" => 4}
  # ```
  def reject!(keys : Enumerable) : self
    key_list = keys.is_a?(Iterator) ? keys.to_a : keys
    @lock.synchronize do
      key_list.each { |k| delete(k) }
    end
    self
  end

  # Removes the given keys from the tree.
  #
  # ```
  # {"a" => 1, "b" => 2, "c" => 3, "d" => 4}.reject!("a", "c") # => {"b" => 2, "d" => 4}
  # ```
  def reject!(*keys)
    reject!(keys)
  end

  # Returns a new hash consisting of entries for which the block returns `true`.
  # ```
  # h = {"a" => 100, "b" => 200, "c" => 300}
  # h.select { |k, v| k > "a" } # => {"b" => 200, "c" => 300}
  # h.select { |k, v| v < 200 } # => {"a" => 100}
  # ```
  def select(& : K, V -> _) : SplayTreeMap(K, V)
    reject { |k, v| !yield(k, v) }
  end

  # Returns a new `SplayTreeMap` with the given keys.
  #
  # ```
  # SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4}).select({"a", "c"}) # => {"a" => 1, "c" => 3}
  # SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4}).select("a", "c")   # => {"a" => 1, "c" => 3}
  # SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4}).select(["a", "c"]) # => {"a" => 1, "c" => 3}
  # ```
  def select(keys : Enumerable) : SplayTreeMap(K, V)
    stm = SplayTreeMap(K, V).new
    key_list = keys.is_a?(Iterator) ? keys.to_a : keys
    @lock.synchronize do
      stm.compare_by_identity if @compare_by_identity
      key_list.each do |key|
        if node = lookup_node(key)
          touch(node)
          stm[node.key] = node.value
        end
      end
    end
    stm
  end

  # :ditto:
  def select(*keys)
    self.select(keys)
  end

  # Keeps entries for which the block is truthy and returns this map.
  def select!(& : K, V -> _) : self
    reject! { |k, v| !yield(k, v) }
  end

  # Removes every element except the given ones.
  #
  # ```
  # h1 = {"a" => 1, "b" => 2, "c" => 3, "d" => 4}.select!({"a", "c"})
  # h2 = {"a" => 1, "b" => 2, "c" => 3, "d" => 4}.select!("a", "c")
  # h3 = {"a" => 1, "b" => 2, "c" => 3, "d" => 4}.select!(["a", "c"])
  # h1 == h2 == h3 # => true
  # h1             # => {"a" => 1, "c" => 3}
  # ```
  def select!(keys : Indexable) : self
    reject! { |key, _value| !keys.includes?(key) }
  end

  # :ditto:
  def select!(keys : Enumerable) : self
    key_set = keys.to_set
    reject! { |key, _value| !key_set.includes?(key) }
  end

  # :ditto:
  def select!(*keys)
    select!(keys)
  end

  # Transform the `SplayTreeMap` into an `Array(Tuple(K, V))`.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
  # ary = stm.to_a # => [{"baz", "qux"}, {"foo", "bar"}]
  # stm2 = SplayTreeMap.new(ary)
  # stm == stm2 # => true
  # ```
  def to_a : Array({K, V})
    a = Array({K, V}).new
    each { |k, v| a << {k, v} }
    a
  end

  # Returns an `Array` of the results of yielding each {K, V} tuple to the block.
  # Order matches in-order traversal of the tree.
  #
  # ```
  # stm = SplayTreeMap.new({"first" => "foo", "last" => "bar"})
  # stm.to_a { |_k, v| v.capitalize } # => ["Bar", "Foo"]
  # ```
  def to_a(& : {K, V} -> U) : Array(U) forall U
    a = Array(U).new
    each { |k, v| a << yield({k, v}) }
    a
  end

  # Transform a `SplayTreeMap(K,V)` into a `Hash(K,V)`.
  #
  # ```
  # stm = SplayTreeMap.new({"foo" => "bar", "baz" => "qux"})
  # h = stm.to_h # => {"baz" => "qux", "foo" => "bar"}
  # ```
  def to_h
    @lock.synchronize do
      h = Hash(K, V).new(initial_capacity: @size)
      h.compare_by_identity if @compare_by_identity
      each { |k, v| h[k] = v }
      h
    end
  end

  # Transform the `SplayTreeMap` into a `String` representation.
  def to_s(io : IO) : Nil
    executed = exec_recursive(:to_s) do
      @lock.synchronize do
        padded = case first_key?
                 when Hash, SplayTreeMap, Tuple, NamedTuple then true
                 else                                            false
                 end
        io << '{'
        io << ' ' if padded
        separator = ""
        each do |key, value|
          io << separator
          key.inspect(io)
          io << " => "
          value.inspect(io)
          separator = ", "
        end
        io << ' ' if padded
        io << '}'
      end
    end
    io << "{...}" unless executed
  end

  # Same output as `#to_s(io)`. Provided explicitly for parity with `Hash`.
  def inspect(io : IO) : Nil
    to_s(io)
  end

  # Renders the tree with `PrettyPrint`, using the map's key order.
  def pretty_print(pp) : Nil
    executed = exec_recursive(:pretty_print) do
      pp.list("{", self, "}") do |key, value|
        pp.group do
          key.pretty_print(pp)
          pp.text " =>"
          pp.nest do
            pp.breakable
            value.pretty_print(pp)
          end
        end
      end
    end
    pp.text "{...}" unless executed
  end

  # Returns a new `SplayTreeMap` with all of the key/value pairs converted using
  # the provided block. The block can change the types of both keys and values.
  #
  # ```
  # stm = SplayTreeMap({1 => 1, 2 => 4, 3 => 9, 4 => 16})
  # stm = stm.transform {|k, v| {k.to_s, v.to_s}}
  # stm  # => {"1" => "1", "2" => "4", "3" => "9", "4" => "16"}
  # ```
  #
  def transform(& : {K, V} -> {K2, V2}) forall K2, V2
    each_with_object(SplayTreeMap(K2, V2).new) do |(key, value), memo|
      key2, value2 = yield({key, value})
      memo[key2] = value2
    end
  end

  # Returns a new `SplayTreeMap` with all keys converted using the block.
  # The block yields the key and value; it may return a key of any type.
  #
  # ```
  # stm = SplayTreeMap.new({:a => 1, :b => 2, :c => 3})
  # stm.transform_keys { |key| key.to_s }                # => {"a" => 1, "b" => 2, "c" => 3}
  # stm.transform_keys { |key, value| key.to_s * value } # => {"a" => 1, "bb" => 2, "ccc" => 3}
  # ```
  def transform_keys(& : K, V -> K2) forall K2
    each_with_object(SplayTreeMap(K2, V).new) do |(key, value), memo|
      memo[yield(key, value)] = value
    end
  end

  # Destructively transforms keys using the block. The block yields key and value
  # and must return a key of the same type `K`. Returns `self`.
  #
  # ```
  # stm = SplayTreeMap.new({"a" => 1, "b" => 2})
  # stm.transform_keys! { |key| key.upcase }
  # stm # => {"A" => 1, "B" => 2}
  # ```
  def transform_keys!(& : K, V -> K) : self
    @lock.synchronize do
      pairs = to_a { |(key, value)| {yield(key, value), value} }
      clear
      pairs.each do |(k, v)|
        store(k, v)
      end
    end
    self
  end

  # Returns a new `SplayTreeMap` with all values converted using the block.
  # The block yields the value and key; it may return a value of any type.
  #
  # ```
  # stm = SplayTreeMap.new({:a => 1, :b => 2, :c => 3})
  # stm.transform_values { |value| value + 1 }             # => {:a => 2, :b => 3, :c => 4}
  # stm.transform_values { |value, key| "#{key}#{value}" } # => {:a => "a1", :b => "b2", :c => "c3"}
  # ```
  def transform_values(& : V, K -> V2) forall V2
    @lock.synchronize do
      result = SplayTreeMap(K, V2).new
      result.compare_by_identity if @compare_by_identity
      each_with_object(result) do |(key, value), memo|
        memo[key] = yield(value, key)
      end
    end
  end

  # Mutates each value in place using the result of the given block.
  # The block yields the current value and key.
  #
  # ```
  # stm = SplayTreeMap.new({:a => 1, :b => 2, :c => 3})
  # stm.transform_values! { |value, key| value + key.to_s.bytesize }
  # stm # => {:a => 2, :b => 3, :c => 4}
  # ```
  def transform_values!(& : V, K -> V) : self
    each_node do |node|
      node.value = yield node.value, node.key
      touch(node)
    end
    self
  end

  # Returns a new `SplayTreeMap` with keys and values swapped. If there are
  # duplicate values, the entry visited last during in-order traversal wins.
  #
  # ```
  # SplayTreeMap.new({"foo" => "bar"}).invert # => {"bar" => "foo"}
  # ```
  def invert : SplayTreeMap(V, K)
    @lock.synchronize do
      result = SplayTreeMap(V, K).new
      each { |k, v| result[v] = k }
      result
    end
  end

  # Returns an array containing all of the values in the tree. The array is in
  # the order of the associated keys.
  #
  # ```
  # stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
  # stm.values # => [1, 2, 3, 4]
  # ```
  #
  def values : Array(V)
    a = [] of V
    each { |_key, value| a << value }
    a
  end

  # Returns a tuple populated with the values associated with the given *keys*.
  # Raises a KeyError if any key is invalid.
  #
  # ```
  # stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
  # stm.values_at("a", "c")      # => {1, 3}
  # stm.values_at("a", "d", "e") # => KeyError
  # ```
  def values_at(*indexes : K)
    indexes.map { |index| self[index] }
  end

  # Returns a tuple populated with the values associated with the given *keys*.
  # Returns `nil` for any key that is invalid.
  #
  # ```
  # stm = SplayTreeMap.new({"a" => 1, "b" => 2, "c" => 3, "d" => 4})
  # stm.values_at?("a", "c")      # => {1, 3}
  # stm.values_at?("a", "d", "e") # => {1, 4, nil}
  # ```
  def values_at?(*indexes : K)
    indexes.map { |index| self[index]? }
  end

  # Zips two arrays into a `SplayTreeMap`, taking keys from *ary1* and values from *ary2*.
  #
  # ```
  # SplayTreeMap.zip(["key1", "key2", "key3"], ["value1", "value2", "value3"])
  # # => {"key1" => "value1", "key2" => "value2", "key3" => "value3"}
  # ```
  def self.zip(ary1 : Array(K), ary2 : Array(V))
    stm = SplayTreeMap(K, V).new
    ary1.each_with_index do |key, i|
      stm[key] = ary2[i]
    end
    stm
  end

  private def leftmost_node
    node = @root
    while node && (child = node.left)
      node = child
    end
    node
  end

  private def rightmost_node
    node = @root
    while node && (child = node.right)
      node = child
    end
    node
  end

  private def each_node(&) : Nil
    @lock.synchronize do
      @iteration_depth += 1
      begin
        iterator = EntryIterator(K, V).new(self)
        while node = iterator.next_node?
          yield node
        end
      ensure
        @iteration_depth -= 1
      end
    end
  end

  private def prune_children(root, cutoff, removed) : Nil
    pending = [root]
    while node = pending.pop?
      if left = node.left
        if !left.terminal?
          pending << left
        elsif left.last_touch <= cutoff
          node.left = nil
          record_pruned(left, removed)
        end
      end
      if right = node.right
        if !right.terminal?
          pending << right
        elsif right.last_touch <= cutoff
          node.right = nil
          record_pruned(right, removed)
        end
      end
    end
  end

  private def touch(node : Node(K, V)) : Nil
    @access_sequence += 1
    node.last_touch = @access_sequence
    node.referenced = true
  end

  # The CLOCK hand wraps from the tail to the head. Rotations leave this list
  # intact, and storing both links lets ordinary deletions unlink in O(1).
  private def link_entry(node : Node(K, V)) : Nil
    if tail = @clock_tail
      tail.clock_next = node
      node.clock_previous = tail
    else
      @clock_head = @clock_hand = node
    end
    @clock_tail = node
    @size += 1
  end

  private def unlink_entry(node : Node(K, V)) : Nil
    previous = node.clock_previous
    following = node.clock_next
    if previous
      previous.clock_next = following
    else
      @clock_head = following
    end
    if following
      following.clock_previous = previous
    else
      @clock_tail = previous
    end
    if (hand = @clock_hand) && hand.same?(node)
      @clock_hand = following || @clock_head
    end
    node.clock_previous = node.clock_next = nil
    @size -= 1
  end

  private def enforce_capacity : Nil
    return unless (limit = @maxsize) && @size > limit

    callback = @on_prune
    removed = [] of {K, V} if callback
    while @size > limit
      victim = clock_victim
      node = splay(victim.key)
      unless node && node.same?(victim)
        raise ArgumentError.new("Cached key order changed; call rehash after modifying keys")
      end

      delete_root(node)
      @was_pruned = true
      removed.try &.<<({node.key, node.value})
    end
    notify_pruned(callback, removed)
  end

  private def clock_victim : Node(K, V)
    while node = @clock_hand
      return node unless node.referenced?

      node.referenced = false
      @clock_hand = node.clock_next || @clock_head
    end
    raise "CLOCK has no entries to evict"
  end

  private def record_pruned(node, removed) : Nil
    unlink_entry(node)
    @was_pruned = true
    removed.try &.<<({node.key, node.value})
  end

  private def notify_pruned(callback, removed) : Nil
    return unless callback && removed

    error = nil
    removed.each do |key, value|
      callback.call(key, value)
    rescue ex
      error ||= ex
    end
    raise error if error
  end

  private def delete_root(node : Node(K, V)) : Nil
    @root = join_subtrees(node.left, node.right)
    node.left = node.right = nil
    unlink_entry(node)
  end

  # Splay the rightmost node of the left subtree and attach the right subtree
  # to it. Following right links avoids a second search and key comparisons.
  private def join_subtrees(left, right)
    return right unless node = left

    tail = @header
    while child = node.right
      node.right = child.left
      child.left = node
      node = child
      break unless following = node.right
      tail.right = node
      tail = node
      node = following
    end
    tail.right = node.left
    node.left = @header.right
    node.right = right
    @header.right = nil
    node
  end

  private def compare_keys(left, right)
    if @compare_by_identity
      if left.responds_to?(:object_id)
        return right.responds_to?(:object_id) ? left.object_id <=> right.object_id : 1
      end
      return -1 if right.responds_to?(:object_id)
    end

    return right.nil? ? 0 : -1 if left.nil?
    return 1 if right.nil?
    compare_key_values(left, right)
  end

  private def compare_key_values(left, right)
    if left.is_a?(Number::Primitive) && right.is_a?(Number::Primitive)
      return left <=> right || raise ArgumentError.new("SplayTreeMap keys must be comparable")
    end

    {% if K.union? %}
      # Resolve members through K to keep file-private key types in scope.
      members = uninitialized K::T
      {% for type, index in K.union_types %}
        if left.is_a?(typeof(members[{{ index }}])) && right.is_a?(typeof(members[{{ index }}]))
          return compare_same_key_type(left, right)
        end
      {% end %}
    {% else %}
      if left.is_a?(K) && right.is_a?(K)
        return compare_same_key_type(left, right)
      end
    {% end %}
    key_type_name(left) <=> key_type_name(right)
  end

  private def key_type_name(key)
    key.is_a?(Number::Primitive) ? "Number::Primitive" : key.class.name
  end

  private def compare_same_key_type(left, right)
    if left.is_a?(Bool) && right.is_a?(Bool)
      return (left ? 1 : 0) <=> (right ? 1 : 0)
    end

    if left.responds_to?(:<=>)
      comparison = left <=> right
      return comparison if comparison
    end
    raise ArgumentError.new("SplayTreeMap keys must be comparable")
  end

  # Move the matching node, or the last node on a missed search, to the root.
  private def splay(key)
    return unless node = @root
    left_tail = right_tail = @header

    begin
      loop do
        comparison = compare_keys(key, node.key)
        if comparison < 0
          break unless left = node.left
          if compare_keys(key, left.key) < 0
            node.left = left.right
            left.right = node
            node = left
            break unless left = node.left
          end
          right_tail.left = node
          right_tail = node
          node = left
        elsif comparison > 0
          break unless right = node.right
          if compare_keys(key, right.key) > 0
            node.right = right.left
            right.left = node
            node = right
            break unless right = node.right
          end
          left_tail.right = node
          left_tail = node
          node = right
        else
          return node
        end
      end
    ensure
      # Reassemble even when a user-defined comparison raises.
      left_tail.right, right_tail.left = node.left, node.right
      node.left, node.right = @header.right, @header.left
      @header.left = @header.right = nil
      @root = node
    end
    nil
  end

  private module BaseIterator
    def initialize(tree)
      pull_lefts_from tree.root
    end

    def next_node?
      if node = @stack.pop?
        pull_lefts_from node.right
      end
      node
    end

    def pull_lefts_from(node)
      return if node.nil?

      node_left = node.left
      while !node_left.nil?
        @stack << node
        node = node_left
        node_left = node.left
      end
      @stack << node
    end
  end

  private class EntryIterator(K, V)
    include BaseIterator
    include Iterator({K, V})

    @stack : Array(Node(K, V)) = [] of Node(K, V)

    def next
      next? || stop
    end

    def next? : {K, V}?
      if node = next_node?
        {node.key, node.value}
      end
    end
  end

  private class KeyIterator(K, V)
    include BaseIterator
    include Iterator(K)

    @stack : Array(Node(K, V)) = [] of Node(K, V)

    def next
      (node = next_node?) ? node.key : stop
    end
  end

  private class ValueIterator(K, V)
    include BaseIterator
    include Iterator(V)

    @stack : Array(Node(K, V)) = [] of Node(K, V)

    def next
      (node = next_node?) ? node.value : stop
    end
  end

  private class Node(K, V)
    include Comparable(Node(K, V))
    property left : Node(K, V)?
    property right : Node(K, V)?
    property clock_previous : Node(K, V)?
    property clock_next : Node(K, V)?
    property last_touch : UInt64 = 0
    property? referenced : Bool = false

    def initialize(@key : K?, @value : V?, @left = nil, @right = nil)
    end

    def terminal?
      left.nil? && right.nil?
    end

    # Enforce type of node properties (key & value)
    macro node_prop(prop, type)
      def {{ prop }}; @{{ prop }}.as({{ type }}); end
      def {{ prop }}=(@{{ prop }} : {{ type }}); end
    end

    node_prop key, K
    node_prop value, V

    def <=>(other : Node(K, V))
      cmp = key <=> other.key
      return cmp unless cmp == 0
      value <=> other.value
    end
  end
end
