# Repository Guidelines

## Project Structure

This Crystal shard provides `SplayTreeMap(K, V)`, a self-adjusting ordered map with a `Hash`-like API. The implementation, iterators, and public API comments live in `src/splay_tree_map.cr`. `src/version.cr` reads `VERSION` at compile time. Update `VERSION` and `shard.yml` together for a release.

Specs live in `spec/` and share `spec/spec_helper.cr`. Usage examples are in `README.md`, generated API pages are checked into `docs/`, and GitHub Actions workflows live in `.github/workflows/`.

## Build, Test, and Development

Run these commands from the repository root.

- `shards install` installs development dependencies.
- `crystal spec` compiles and runs the full suite. CI uses `crystal spec -s -t --error-trace` for compiler statistics, timing, and detailed errors.
- `crystal tool format --check` verifies formatting. Run `crystal tool format` to apply it.
- `shards build ameba` builds the linter with Crystal 1.19 or later. Run `bin/ameba` to lint the code.
- `crystal docs` regenerates the API reference in `docs/`. Include the relevant generated changes when updating public API or doc comments.

## Coding Style and Conventions

Use two-space indentation and LF line endings for Crystal files. Use `snake_case` for methods and variables, and `PascalCase` for types. Follow the existing `*_impl` convention for internal operation helpers. Document public methods with Crystal doc comments and short examples where helpful.

Preserve key ordering by `<=>` and hold the map's mutex when calling `splay`. Keep `obtain` free of splaying. Update the README and class documentation when changing how the API aligns with `Hash`.

## Testing

Use Crystal's built-in `Spec` framework. Name files `*_spec.cr` and write descriptive `it` blocks. Put map regressions in `spec/splay_tree_spec.cr`. For lookup changes, cover missing keys and stored `nil` values where applicable. Run a focused example with `crystal spec spec/splay_tree_spec.cr:44`, using the line number of the example you want.

## Commits and Pull Requests

Use short, imperative commit subjects such as `Add rehash for parity with Hash`. Omit attribution trailers. Open pull requests against `main` from a feature branch. Summarize behavior changes and the checks you ran, and link related issues when applicable. Push commits or branches only when explicitly requested.
