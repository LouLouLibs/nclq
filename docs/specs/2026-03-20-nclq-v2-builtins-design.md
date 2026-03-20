# nclq v2: Built-in Convenience Flags

## Context

nclq v1 works well for users who write nickel expressions, but common operations like filtering, counting, and inspecting field structure require verbose expressions. Real usage on files like cog_tabulation.ncl (357 rows) and rules_user.ncl (4 levels deep) shows that 80% of queries are: filter rows → project fields → count. Built-in flags make these one-liners.

All flags compose with the expression result (post-process model, matching existing `--fields` and `--limit`). Fixed pipeline order: **where → sort-by → unique → fields → limit → count**. `--list-fields` is a separate inspection mode.

## New Flags

| Flag | Purpose | Generates |
|------|---------|-----------|
| `--where COND` | Filter array. Repeatable, ANDed. Ops: `= != > < >= <= ~` | `std.array.filter` |
| `--sort-by FIELD` | Sort array by field. Comparator auto-detected from type | `std.array.sort` |
| `--desc` | Descending sort (with `--sort-by`) | Swap comparator args |
| `--unique FIELD` | Unique values of a field | `std.array.map` + `fold_right` dedup |
| `--count` | Return count instead of data | `std.array.length` |
| `--list-fields` | List field names | `std.record.fields` or recursive |
| `--depth N` | Depth for `--list-fields` (default: 1) | Recursive `deep_fields` |

## Examples

```bash
nclq 'rows' cog_tabulation.ncl --where agg_level=1 --fields cogcs,description --limit 5
nclq 'rows' data.ncl --where 'score>10' --sort-by score --desc --count
nclq 'rows' data.ncl --where name=Alice         # auto-detected as string
nclq 'rows' data.ncl --where zip=10001           # zip is string → "10001"
nclq 'functions' employment.ncl --unique kind
nclq rules_user.ncl --list-fields --depth 2
nclq 'rows' data.ncl --where 'description~Education' --count
```

## Files to Modify

| File | Changes |
|------|---------|
| `lib/types.ml` + `.mli` | Add `where_op`, `where_clause`, `sort_order`, `field_type` types; new config fields |
| `lib/codegen.ml` + `.mli` | Add `type_discovery_expr`, `wrap_where`, `wrap_sort_by`, `wrap_unique`, `wrap_count`, `wrap_list_fields`; update `generate` with full pipeline |
| `bin/main.ml` | Add 7 cmdliner args; `parse_where_clause`; type discovery step in `run_nclq`; wire into config |
| `test/test_codegen.ml` | Update existing tests for new config fields; add unit + integration tests for all new wrappers |
| `test/fixtures/nested.ncl` | New fixture for `--list-fields --depth` testing |
| `skill/SKILL.md` | Add flags to table, add examples |

## Design Details

### Type discovery (key design decision)

Instead of guessing value types in OCaml (`float_of_string`), we use nickel's own type system. When `--where`, `--sort-by`, or `--unique` are used, nclq runs a preliminary eval to discover field types from the first record element:

```nickel
(import "/path/file.ncl").rows |> std.array.first
  |> std.record.map (fun _name value =>
    if std.is_number value then "number"
    else if std.is_string value then "string"
    else if std.is_bool value then "bool"
    else if std.is_enum value then "enum"
    else "other")
```

Returns something like `{ score = "number", name = "string", zip = "string", active = "bool" }`.

This is analogous to the existing field discovery step (`std.record.fields`). We can combine both into a single eval or keep them separate. The type map is used by:

- **`--where`**: Quote string values, leave numbers bare, format bools
- **`--sort-by`**: Choose `std.number.compare` vs `std.string.compare`
- **`--unique`**: No type needed (dedup works on any equality-comparable value)

**Implementation**: Add `type_discovery_expr` to `codegen.ml`. In `bin/main.ml`, call it during `run_nclq` (alongside existing `discover_fields`) when any type-dependent flag is used. Parse the output into a `(string * field_type) list`.

**When to skip**: Only run type discovery when `--where` or `--sort-by` are present. `--unique`, `--count`, `--list-fields` don't need it.

### Where clause parsing

Parse `--where "score>10"` by scanning for operators (two-char first: `>=`, `<=`, `!=`, then one-char: `=`, `>`, `<`, `~`). Split into field, op, value.

**Value emission** uses the type map:
- Field is `number` → emit value bare: `r.score > 10`
- Field is `string` → emit value quoted: `r.name == "Alice"`
- Field is `bool` → emit `true`/`false`
- Field is `enum` → emit with quote: `r.kind == 'Aggregate`
- `~` (contains) → always string: `std.string.contains "Revenue" r.description`
- Field not in type map → fall back to OCaml heuristic (`float_of_string_opt`)

**Generated nickel** for `--where score>10 --where description~Revenue`:
```nickel
let _r = <inner> in
if std.is_array _r then
  _r |> std.array.filter (fun r => r.score > 10)
     |> std.array.filter (fun r => std.string.contains "Revenue" r.description)
else _r
```

### Sort-by

`--sort-by field` auto-detects comparator from type map. `--desc` swaps `a`/`b` in comparator.

- Number field → `std.number.compare`
- String field → `std.string.compare`
- Unknown → default to `std.number.compare`

```nickel
_r |> std.array.sort (fun a b => std.number.compare a.score b.score)
```

### Unique

Extracts field values and deduplicates via fold. Result is a flat array of values (not records). `--fields` is skipped when `--unique` is active. No type discovery needed.

```nickel
_r |> std.array.map (fun r => r.field)
   |> std.array.fold_right (fun x acc => if std.array.elem x acc then acc else [x] @ acc) []
```

### Count

```nickel
if std.is_array _r then _r |> std.array.length
else if std.is_record _r then std.record.fields _r |> std.array.length
else 1
```

### List-fields

Special mode — bypasses normal pipeline (except `--where` is applied first). For depth=1: `std.record.fields`. For depth>1: recursive `deep_fields` function embedded in generated nickel. For arrays: inspects first element.

### Pipeline in `generate`

```
if list_fields:
  base_expr → wrap_where → wrap_list_fields
else:
  base_expr → wrap_where → wrap_sort_by → wrap_unique → wrap_fields (skip if unique) → wrap_limit → wrap_count
```

### Type discovery in `run_nclq` (bin/main.ml)

```
run_nclq config:
  1. Convert stdin to temp file if needed
  2. Discover field names (existing, for single-file mode)
  3. If --where or --sort-by present:
     a. Build the base expression (same as step 4)
     b. Run type_discovery_expr on it to get field types
     c. Store type map in config (or pass to codegen)
  4. Generate nickel program (codegen.generate)
  5. Run it (runner.run)
  6. Post-process output
```

The type discovery needs the expression result to inspect, not the raw file. So we run type discovery on the same base expression (e.g., `rows` evaluates to an array, we inspect its first element). This means the type discovery expression wraps around the user's expression + file bindings.

### Edge cases

- `--unique` + `--fields`: fields skipped (unique returns scalar array)
- `--unique` + `--count`: works (count of unique values)
- `--list-fields` + `--where`: where applied first, then list fields
- `--desc` without `--sort-by`: silently ignored
- `--depth` without `--list-fields`: silently ignored
- Nested field access in `--where`/`--sort-by`/`--unique`: `r.metadata.author` works naturally in generated nickel
- String escaping: `\"` and `\\` escaped in generated nickel string literals
- Type discovery on empty array: if `std.array.first` fails, skip type inference and fall back to OCaml heuristic
- Type discovery field not found: if `--where` references a field not in the type map (e.g., optional field), fall back to OCaml heuristic

## Verification

After implementation, test on real data:

```bash
# Filter + count on cog_tabulation (agg_level is a number)
nclq 'rows' /path/to/cog_tabulation.ncl --where agg_level=1 --count

# String filter (description is a string — auto-detected)
nclq 'rows' /path/to/cog_tabulation.ncl --where 'description=Total Revenue'

# Contains search
nclq 'rows' /path/to/cog_tabulation.ncl --where 'description~Education' --fields cogcs,description

# Unique aggregation levels
nclq 'rows' /path/to/cog_tabulation.ncl --unique agg_level

# Sort by field (auto-detects string comparison for cogcs)
nclq 'rows' /path/to/cog_tabulation.ncl --sort-by cogcs --limit 5 --fields cogcs,description

# Inspect nested config
nclq /path/to/rules_user.ncl --list-fields --depth 2

# Full test suite
dune runtest

# Install and verify
scripts/install.sh
```
