# AGENTS.md

If an AGENTS.md or CLAUDE.md exists higher in the tree, follow it too; on conflict, ask the creator.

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

- Every note starts with YAML frontmatter: `title` and `tags` (the repository name plus the note
  type: `moc`, `overview`, `architecture`, `module`, `guide`, `reference`, `spec`, `research` or
  `adr`).
- Link notes with wiki-links (`[[Note]]`, `[[Note#Heading]]`, `[[Note|text]]`) and embed with
  `![[file]]`. Use Markdown links only for URLs and for source files and folders.
- Every new note is linked from `docs/Home.md` or from a note it links to. No orphan notes and no
  broken wiki-links.
- `README.md`, `AGENTS.md`, `CONTRIBUTING.md`, the changelog and the plan files stay plain GitHub
  Markdown.
- A change that alters behavior a note describes updates that note in the same pull request.

## CI workflows

`.github/workflows/*.yml` are generated from the CUE package in `ci/cue`, which takes the shared
rules from [pyrlyn/ci](https://github.com/pyrlyn/ci). Edit the CUE, never the YAML:

```bash
bash ci/cue/gen.sh         # write the workflows
bash ci/cue/gen.sh check   # what CI checks
bash ci/cue/gen.sh update  # take the newest pyrlyn/ci, then write them
```
