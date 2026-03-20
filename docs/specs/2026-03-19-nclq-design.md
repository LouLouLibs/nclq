# nclq — Nickel Query Tool

**Date:** 2026-03-19
**Status:** Approved
**Language:** OCaml (v1 shells out to `nickel`; goal is Rust FFI)

## Problem

The nickel CLI evaluates, exports, typechecks, and formats `.ncl` files.
It cannot filter, project, or inspect data inside those files without
serializing the entire structure to JSON and piping through `jq`. In a
research monorepo with nickel files exceeding 4,000 lines and 500+
records, every ad-hoc inspection requires a verbose pipeline:

```bash
nickel export --format json input/hand/cog_tabulation.ncl \
  | jq '[.rows[] | select(.item_code == null) | .cogcs]'
```

This costs developer time, clutters AI session context with boilerplate,
and forces a detour through JSON when the data is already nickel.

## Solution

`nclq` evaluates a **nickel expression** against one or more `.ncl` files
with the file's top-level fields automatically in scope. It prints the
result as nickel (the native format), with optional serialization to
JSON, YAML, or TOML.

No new query language. The expression is standard nickel — `std.array.filter`,
`std.array.map`, `|>`, pattern matching — everything the nickel stdlib
provides. `nclq` removes the ceremony of `let data = import "..." in`
wrappers and `| nickel export` plumbing.

## Interface

### Argument order

The expression is always the first positional argument, matching `jq`
convention. This works cleanly with Unix piping — when stdin is used,
the expression is the only argument:

```bash
nclq '<expr>' file.ncl
... | nclq '<expr>'
```

### Single file (fields in scope)

When one file is given positionally, its top-level record fields are
bound directly in the expression scope:

```bash
# Count rows
nclq 'rows |> std.array.length' cog_tabulation.ncl
# => 357

# Filter by absent field (nickel optional fields are absent, not null)
nclq 'rows
  |> std.array.filter (fun r =>
       !(std.record.has_field "item_code" r) && std.record.has_field "indfin_formula" r)
  |> std.array.map (fun r => r.cogcs)' cog_tabulation.ncl
# => ["E0.OP.EE.04.0", "E0.OP.EE.12.0", ...]

# First record
nclq 'std.array.first rows' cog_tabulation.ncl
# => { cogcs = "R9.TO.AL.01.1", description = "Total Revenue", ... }
```

### Multiple files (named bindings)

Each file is bound to a name with `-f name=path`. The expression
references fields through the binding name:

```bash
nclq 'let tab_codes = cog_tabulation.rows
        |> std.array.flat_map (fun r =>
             if std.record.has_field "item_code" r then
               std.string.split "," r.item_code |> std.array.map std.string.trim
             else [])
      in
      let cb_codes = cog_codebook.codes |> std.array.map (fun c => c.item_code) in
      std.array.filter (fun c => !std.array.elem c cb_codes) tab_codes' \
  -f cog_tabulation=input/hand/cog_tabulation.ncl \
  -f cog_codebook=input/hand/cog_codebook.ncl
```

### Stdin

When no file is given and stdin is piped, `nclq` reads nickel from
stdin and treats it as a single file (top-level fields in scope):

```bash
nickel export --format nickel some_transform.ncl | nclq 'rows |> std.array.length'
```

Stdin input is written to a temporary `.ncl` file, canonicalized, and
processed as a single-file input. The temp file is cleaned up on exit.

**Future:** JSON stdin support could be added via nickel's format
conversion capabilities.

Multiple positional files without `-f` are an error. Stdin combined
with positional file or `-f` is an error.

### Output control

```
Usage:
  nclq [OPTIONS] <EXPR> [FILE]
  nclq [OPTIONS] <EXPR> -f <NAME>=<FILE> [-f <NAME>=<FILE> ...]
  ... | nclq [OPTIONS] <EXPR>

Arguments:
  <EXPR>                             Nickel expression to evaluate
  [FILE]                             Input .ncl file (optional if stdin)

Options:
  --format <nickel|json|yaml|toml>   Output format (default: nickel)
  --fields <f1,f2,...>               Project only named fields from records
  --limit <N>                        Truncate arrays to first N elements
  --raw                              Strip quotes from string output
  --compact                          Single-line output (no pretty-printing)
  -f <NAME>=<FILE>                   Bind a file to a name (multi-file mode)
  --help                             Print help
  --version                          Print version
```

**`--fields`** is sugar for wrapping the result in
`std.array.map (fun r => { f1 = r.f1, f2 = r.f2, ... })`.
It applies when the result is an array of records or a single record.
If the result is neither, the flag is ignored.

**`--limit`** truncates the output array to the first N elements:

```bash
nclq 'rows |> std.array.filter (fun r => !(std.record.has_field "item_code" r))' \
  cog_tabulation.ncl --fields cogcs,indfin_formula --limit 3
# => [
#   { cogcs = "E0.OP.EE.04.0", indfin_formula = "correct_direct_exp-correct_cap_outlay" },
#   { cogcs = "E0.OP.EE.12.0", indfin_formula = "elem_educ_direct_exp-elem_educ_cap_outlay" },
#   { cogcs = "E0.OP.EE.21.0", indfin_formula = "educ_nec_direct_expend-educ_nec_cap_outlay" },
# ]
```

**`--raw`** strips surrounding quotes from string results, similar to
`jq -r`. Useful for piping string output to other tools.

**`--compact`** produces single-line output instead of pretty-printed.
Useful for piping structured output.

### Default output: nickel

The default output format is nickel source, matching what `nickel eval`
produces. This keeps the user in the nickel world.

**Limitation:** nickel eval output for contracted data may include type
annotations (e.g., `| _enums.ItemCode`) that reference bindings not
available outside the original file. Such output cannot round-trip
through `nclq`. Use `--format json` for contracted data when
round-tripping is needed.

Serialized formats (`--format json`, etc.) are available for interop
with `jq`, `duckdb`, or other tools.

### Exit codes

| Code | Meaning |
|------|---------|
| 0    | Success |
| 1    | Nickel evaluation error (stderr passed through verbatim) |
| 2    | Invalid arguments / usage error |
| 127  | `nickel` not found on `$PATH` |

## Architecture (v1)

```
 ┌─────────────────────────────────────────────────┐
 │  nclq (OCaml binary)                            │
 │                                                 │
 │  1. Parse CLI args (expression, files, flags)   │
 │  2. Validate inputs (files exist, nickel on     │
 │     $PATH, no conflicting modes)                │
 │  3. Canonicalize file paths to absolute          │
 │  4. Discover top-level fields (single-file)      │
 │  5. Generate nickel program string               │
 │  6. Shell out to: nickel eval (or export)        │
 │  7. Post-process output (--limit annotation,     │
 │     --raw quote stripping)                       │
 │  8. Print result                                 │
 └─────────────────────────────────────────────────┘
```

### Project structure

```
nickel-query/
├── dune-project
├── nclq.opam
├── bin/
│   ├── dune
│   └── main.ml          # CLI entry point (cmdliner)
├── lib/
│   ├── dune
│   ├── nclq.ml           # public module re-exporting library
│   ├── nclq.mli          # library interface
│   ├── codegen.ml         # generates nickel program strings
│   ├── codegen.mli        # codegen signature
│   ├── runner.ml          # shells out to nickel, captures output
│   ├── runner.mli         # runner signature
│   └── types.ml           # shared types (config, output format, etc.)
├── test/
│   ├── dune
│   ├── test_codegen.ml    # verify generated nickel is correct
│   └── test_runner.ml     # verify subprocess invocation
├── scripts/
│   └── install.sh         # dune build && cp to ~/.local/bin/nclq
└── docs/
    └── specs/
        └── 2026-03-19-nclq-design.md
```

**Dependencies:** `cmdliner` (CLI parsing). No other external deps.

**Build:** `opam` + `dune` (standard OCaml toolchain).

**Binary:** `dune build` produces a standalone binary. `scripts/install.sh`
copies it to `~/.local/bin/nclq`.

**Runtime dependency:** `nickel` on `$PATH`.

### Code generation

`codegen.ml` constructs a nickel program as a string and returns it.
`runner.ml` pipes it to `nickel eval` or `nickel export --format <fmt>`.

**Single file — field discovery:**

To bind top-level fields into scope, `nclq` first runs a fast
preliminary evaluation to discover field names:

```bash
echo '(import "/absolute/path") |> std.record.fields' | nickel eval
```

This returns the field names without serializing the full file contents.
`codegen.ml` then generates one `let` binding per field:

```nickel
let _file = import "/absolute/path/to/file.ncl" in
let rows = _file.rows in
let codes = _file.codes in
let metadata = _file.metadata in
<user_expr>
```

**Multi-file:**

```nickel
let cog_tabulation = import "/abs/path/cog_tabulation.ncl" in
let cog_codebook = import "/abs/path/cog_codebook.ncl" in
<user_expr>
```

**Stdin:**

Read stdin to a temp `.ncl` file, canonicalize its path, proceed as
single-file mode. Clean up the temp file on exit.

**Path resolution:** All file paths are canonicalized to absolute paths
before embedding in the generated nickel program. This is necessary
because the generated program is piped via stdin, which has no file
location for relative import resolution.

**`--fields` wrapping:**

```nickel
let _r = <expr> in
if std.is_array _r then
  _r |> std.array.map (fun r => { f1 = r.f1, f2 = r.f2 })
else if std.is_record _r then
  { f1 = _r.f1, f2 = _r.f2 }
else
  _r
```

**`--limit` wrapping:**

```nickel
let _r = <expr> in
if std.is_array _r then
  _r |> std.array.slice 0 N
else
  _r
```

Simple truncation — no count annotation, no output parsing.

**Evaluation dispatch:**
- Default (`--format nickel`): pipe to `nickel eval`
- Serialized formats: pipe to `nickel export --format <fmt>`
- `--compact`: collapse whitespace from output
- `--raw`: strip surrounding quotes from string results

### Error handling

- **`nickel` not on `$PATH`:** Check before doing anything. Print
  `nclq: error: 'nickel' not found on $PATH` and exit 127.
- **File not found:** Check file exists before generating nickel. Print
  `nclq: error: file not found: <path>` and exit 2.
- **Invalid `-f` syntax:** If value doesn't match `name=path`, print
  usage and exit 2. Binding names must be valid nickel identifiers
  (alphanumeric + underscores, starting with a letter).
- **Multiple positional files:** Error — ambiguous, force `-f`. Exit 2.
- **Stdin with file args:** Error — can't combine. Exit 2.
- **Field discovery fails:** Pass through nickel's error verbatim. Exit 1.
- **Expression evaluation fails:** Pass through nickel's stderr
  verbatim. Nickel already has good error messages with source
  locations. Exit 1.
- **No arguments:** Print usage and exit 0.

## Architecture (future: Rust FFI)

The long-term goal is to eliminate the subprocess overhead by calling
nickel's Rust evaluation engine directly via OCaml-to-C-to-Rust FFI,
following the same pattern as
[NickelEval.jl](https://github.com/LouLouLibs/NickelEval.jl):

```
 OCaml binary
   │
   └─ ctypes FFI ──► C shim (libnickel_ffi.so) ──► nickel Rust core
```

This removes the startup cost of spawning `nickel` as a subprocess
(~100ms per invocation) and avoids serialization round-trips. The v1
subprocess approach is intentionally designed so this swap is localized
to `runner.ml`.

## Claude Code Skill

A Claude Code skill wrapping `nclq` is built alongside the tool. It
teaches Claude when and how to use `nclq` for querying nickel files.

### Skill location

`~/.claude/skills/nclq/SKILL.md`

### Frontmatter

```yaml
---
name: nclq
description: Query, filter, inspect, and extract data from Nickel (.ncl) files using nclq. Use when the user asks to look at, count, filter, search, or analyze data inside .ncl files, or when you encounter a .ncl file and need to understand its contents.
---
```

### Skill content

The skill follows the xlcat/xlfilter pattern:

1. **Quick reference** — the three input modes (single file, multi-file,
   stdin) with syntax examples
2. **Flags table** — all options with descriptions
3. **Exit codes** — table of codes and meanings
4. **Workflow guidance** — start by querying fields/length, then filter
   and project. Use `nclq` instead of `nickel export | jq`.
5. **Common patterns** — count, filter, project fields, cross-reference
   two files (3-4 examples)
6. **Notes** — expression is standard nickel (std.array.filter,
   std.array.map, |>, etc.); no special query language

### Trigger scenarios

- User asks to inspect, query, filter, or count data in `.ncl` files
- User asks what's in a nickel file (structure, fields, record counts)
- User wants to extract or cross-reference data across nickel files
- User asks to convert nickel data to JSON/YAML/TOML

## Scope boundaries

**In scope:**
- Evaluate nickel expressions with file bindings
- Output as nickel, JSON, YAML, TOML
- `--fields` projection, `--limit` truncation, `--raw`, `--compact`
- Single-file field splatting and multi-file named bindings
- Stdin input (nickel format)
- Claude Code skill wrapping `nclq`

**Out of scope (nickel CLI already handles):**
- Typechecking (`nickel typecheck`)
- Formatting (`nickel format`)
- Documentation generation (`nickel doc`)
- Contract validation (`nickel export --apply-contract`)
- Converting other formats to nickel (`nickel convert`)

**Out of scope (future work):**
- Editing ncl source files programmatically
- JSON stdin support (via nickel's format conversion)
- Interactive REPL mode (nickel already has `nickel repl`)
- Rust FFI integration (localized to `runner.ml` when ready)

## Success criteria

1. `nclq 'rows |> std.array.length' cog_tabulation.ncl` returns `357`
   without the user writing any import boilerplate.
2. Filtering + projecting a 3000-line ncl file completes in under 2
   seconds (subprocess overhead acceptable for v1).
3. Multi-file cross-referencing works with `-f` bindings.
4. Stdin piping works: `nickel export file.ncl | nclq '<expr>'`.
5. Output defaults to valid nickel source.
6. `--raw` and `--compact` work for pipeline integration.
7. Claude Code skill triggers correctly when working with `.ncl` files.
