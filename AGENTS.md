# AGENTS.md

If an AGENTS.md or CLAUDE.md exists higher in the tree, follow it too; on conflict, ask the creator.

## Organization rules

Follow the [pyrlyn organization rules](https://github.com/pyrlyn/.github/blob/main/docs/Home.md),
including the [Zig engineering profile](https://github.com/pyrlyn/.github/blob/main/docs/profiles/zig.md)
and [CUE-generated CI profile](https://github.com/pyrlyn/.github/blob/main/docs/profiles/ci-cue.md).
Keep the repository-specific rules below; ask the creator about conflicts rather than overriding
mandatory organization rules.

## What this repo is

ZDaslang is an experimental compiler backend for Daslang, written in Zig. A small C++ adapter
built against a pinned upstream Daslang checkout exports analyzed functions as versioned typed
records over a C ABI; Zig validates and copies them, then generates native code through LLVM ORC
or the optional ZJIT provider and checks the results against the upstream interpreter. Only
narrow pure scalar, branch and range-loop shapes are supported; it is not a complete Daslang
compiler. Upstream Daslang is not vendored: builds use a disposable checkout at the pinned commit.

| Path | Role |
| --- | --- |
| `src/` | Zig bridge validation, LLVM lowering, providers, probes and the `zdaslang` runner; C ABI headers |
| `frontend/` | C++ adapter over the pinned upstream compiler and its CMake projects |
| `fixtures/` | Daslang sources used by the probes |
| `scripts/` | Probe and CI shell scripts, Python checkers |
| `benchmarks/` | Stock and own benchmark harnesses and their unit tests |
| `docs/` | Documentation vault |
| `plan/` | Task files |

## Documentation

Docs and specs are kept in Obsidian format. The repository root is the vault (`.obsidian/`);
notes live in `docs/` and start from `docs/Home.md`.

- Follow the [organization Markdown and Obsidian rules](https://github.com/pyrlyn/.github/blob/main/docs/markdown-vault.md).
- Link notes with wiki-links (`[[Note]]`, `[[Note#Heading]]`, `[[Note|text]]`) and embed with
  `![[file]]`. Use Markdown links only for URLs and for source files and folders.

## CI workflows

Use the repository's CUE package in `ci/cue` with shared rules from [pyrlyn/ci](https://github.com/pyrlyn/ci).
The generated outputs are `.github/workflows/*.yml`. The local commands are:

```bash
bash ci/cue/gen.sh         # write the workflows
bash ci/cue/gen.sh check   # what CI checks
bash ci/cue/gen.sh update  # take the newest pyrlyn/ci, then write them
```
