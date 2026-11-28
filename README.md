[![SplayTreeMap CI](https://github.com/wyhaines/splay_tree_map.cr/actions/workflows/ci.yml/badge.svg)](https://github.com/wyhaines/splay_tree_map.cr/actions/workflows/ci.yml)
[![SplayTreeMap Build Docs](https://github.com/wyhaines/splay_tree_map.cr/actions/workflows/build_docs.yml/badge.svg)](https://github.com/wyhaines/splay_tree_map.cr/actions/workflows/build_docs.yml)

[![GitHub release](https://img.shields.io/github/release/wyhaines/splay_tree_map.cr.svg?style=for-the-badge)](https://github.com/wyhaines/splay_tree_map.cr/releases)
![GitHub commits since latest release (by SemVer)](https://img.shields.io/github/commits-since/wyhaines/splay_tree_map.cr/latest?style=for-the-badge)

# [Splay Tree Map](https://wyhaines.github.io/splay_tree_map.cr/)

A splay tree is a self-adjusting [binary search tree](https://en.wikipedia.org/wiki/Binary_search_tree).
A splaying lookup moves the accessed key to the root.

This implementation provides a [hash-like](https://crystal-lang.org/api/latest/Hash.html)
interface, access-based leaf pruning, and a capacity limit for caches.

### Leaf Pruning

`prune` removes leaves that have had no successful keyed lookup or write since the
previous call. The first call on a populated map establishes the baseline.
Entries that become leaves as a result of pruning are eligible on the next call.

### Search without Splaying

`obtain` looks up a key without rotating the tree. A successful lookup still
counts as an access for pruning and cache eviction.

### Maximum Size

Set `maxsize` to bound the number of entries. When an insertion or a lower
limit puts the map over capacity, CLOCK eviction gives recently accessed entries
a second chance. Any entry is eligible, including internal nodes. Set the
limit to `nil` for an unbounded map or to `0` to retain no entries. A block
registered with `on_prune` receives each key and value after its eviction.

### Hash API Parity

The map supports the core Crystal `Hash` API, including missing-key defaults,
enumerable key filters, mixed-type merges, and identity comparison. Constructors
accept `initial_capacity` for compatibility. Each node is allocated when its
key is inserted.

Iteration, `first_key`, `last_key`, and `shift` follow key order. In value
mode, custom key types provide `<=>`. The map compares primitive numeric keys
by value across types and groups other key types by type name. Identity mode
orders keys that expose `object_id` by that ID. `min` and `max` query keys,
and `to_h` returns a native `Hash`.

## Installation

1. Add the dependency to your `shard.yml`:

   ```yaml
   dependencies:
     splay_tree_map:
       github: wyhaines/splay_tree_map.cr
   ```

2. Run `shards install`

## Usage

Full documentation can be found at: [https://wyhaines.github.io/splay_tree_map.cr/index.html](https://wyhaines.github.io/splay_tree_map.cr/index.html)

```crystal
require "splay_tree_map"
```

Generally, the data structure is used like a hash.

```crystal
stm = SplayTreeMap(String, String).new
stm.maxsize = 10

stm["this"] = "that"
stm["something"] = "else"
stm["junk"] = "pile"

if stm.has_key?("this")
  puts stm["this"]
end

stm.delete("junk")

puts stm.obtain("something") # This finds, but doesn't splay.

stm.prune # establish a pruning baseline
# On a later pass, stm.prune removes untouched leaves.
```

## Testing

To run the specs run `crystal spec`.  To run specs with more debugging output use `LOG_LEVEL=DEBUG crystal spec`.

## TODO

Experiment with other variations of splay operations, such as lazy semi-splay.

## Credits

This implementation is derived from the incomplete and broken implementation
in the Crystalline shard found at https://github.com/jtomschroeder/crystalline

## Contributing

1. Fork it (<https://github.com/wyhaines/splay_tree_map/fork>)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## Contributors

- [Kirk Haines](https://github.com/wyhaines) - creator and maintainer

![GitHub code size in bytes](https://img.shields.io/github/languages/code-size/wyhaines/splay_tree_map.cr?style=for-the-badge)
![GitHub issues](https://img.shields.io/github/issues/wyhaines/splay_tree_map.cr?style=for-the-badge)
