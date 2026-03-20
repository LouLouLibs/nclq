# nclq

Query [Nickel](https://nickel-lang.org) files with nickel expressions. Top-level fields are automatically in scope — no import boilerplate needed.

```bash
# Count rows
nclq 'rows |> std.array.length' cog_tabulation.ncl
# => 357

# Filter + project + limit
nclq 'rows' cog_tabulation.ncl --where agg_level=1 --fields cogcs,description --limit 5

# Unique values
nclq 'rows' cog_tabulation.ncl --unique agg_level
# => [1, 2, 3, 4, 5, 6, 7]

# Inspect file structure
nclq rules_user.ncl --list-fields --depth 2
```

## Install

Requires [nickel](https://nickel-lang.org) on `$PATH` and an OCaml toolchain (opam, dune).

```bash
git clone <repo-url> && cd nickel-query
dune build
scripts/install.sh    # copies binary to ~/.local/bin/nclq
```

## Usage

```
nclq [OPTIONS] <EXPR> [FILE]
nclq [OPTIONS] <EXPR> -f <NAME>=<FILE> [-f ...]
nclq [OPTIONS] <FILE>              # defaults expression to _file
... | nclq [OPTIONS] <EXPR>        # reads nickel from stdin
```

The expression is standard nickel — `std.array.filter`, `std.array.map`, `|>`, pattern matching, everything the stdlib provides. `nclq` removes the ceremony of `let data = import "..." in` wrappers.

### Single file

Top-level record fields are bound directly into scope:

```bash
nclq 'rows |> std.array.filter (fun r => r.score > 10)' data.ncl
nclq 'metadata' data.ncl --raw
```

### Multiple files

Each file is bound to a name with `-f`:

```bash
nclq 'tab.rows |> std.array.length' \
  -f tab=cog_tabulation.ncl -f cb=cog_codebook.ncl
```

### Stdin

```bash
echo '{ x = 1, y = 2 }' | nclq 'x + y'
```

## Built-in flags

Flags compose with the expression result. When combined, they apply in this fixed order:

**where → sort-by → unique → fields → limit → count**

### --where

Filter array elements. Operators: `=` `!=` `>` `<` `>=` `<=` `~` (contains). Repeatable — multiple clauses are ANDed. Value types are auto-detected from data.

```bash
nclq 'rows' data.ncl --where 'score>10'
nclq 'rows' data.ncl --where agg_level=1 --where 'description~Revenue'
```

### --sort-by / --desc

Sort by a field. Comparator (numeric vs string) is auto-detected from data.

```bash
nclq 'rows' data.ncl --sort-by score --desc --limit 3
```

### --unique

Extract deduplicated values of a field.

```bash
nclq 'rows' data.ncl --unique category
```

### --count

Return array length instead of data.

```bash
nclq 'rows' data.ncl --where 'score>10' --count
```

### --list-fields / --depth

List field names. For arrays, inspects the first element. `--depth N` recurses into nested records.

```bash
nclq data.ncl --list-fields
nclq config.ncl --list-fields --depth 3
```

### --fields / --limit

Project named fields and truncate arrays.

```bash
nclq 'rows' data.ncl --fields id,name --limit 10
```

### --format / --raw / --compact

```bash
nclq 'rows' data.ncl --format json       # JSON output
nclq 'metadata' data.ncl --raw           # strip quotes
nclq 'std.array.first rows' data.ncl --compact  # single line
```

## Architecture

`nclq` generates nickel code and delegates evaluation to the `nickel` binary:

1. Parse CLI args
2. Discover top-level field names (preliminary `std.record.fields` eval)
3. Discover field types when needed (preliminary `std.record.map` eval)
4. Generate nickel program with imports, bindings, and flag wrappers
5. Pipe to `nickel eval` or `nickel export`
6. Post-process output (--raw, --compact)

The tool is written in OCaml with `cmdliner` for CLI parsing. No nickel embedding — it shells out to the `nickel` binary on `$PATH`.

## Exit codes

| Code | Meaning |
|------|---------|
| 0 | Success |
| 1 | Nickel evaluation error |
| 2 | Invalid arguments |
| 127 | `nickel` not found on `$PATH` |
