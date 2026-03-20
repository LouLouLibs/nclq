---
name: nclq
description: Query, filter, inspect, and extract data from Nickel (.ncl) files using nclq. Use when the user asks to look at, count, filter, search, or analyze data inside .ncl files, or when you encounter a .ncl file and need to understand its contents.
---

# nclq — Nickel Query Tool

Query nickel files using nickel expressions. Top-level fields are automatically in scope — no import boilerplate needed.

## Quick Reference

```bash
# Single file — fields in scope
nclq '<expr>' file.ncl

# Multi-file — named bindings
nclq '<expr>' -f name1=file1.ncl -f name2=file2.ncl

# Stdin
... | nclq '<expr>'

# Count rows
nclq 'rows |> std.array.length' data.ncl

# Filter
nclq 'rows |> std.array.filter (fun r => r.score > 10)' data.ncl

# First element
nclq 'std.array.first rows' data.ncl

# Project fields
nclq 'rows' data.ncl --fields id,name

# Limit output
nclq 'rows' data.ncl --limit 5

# JSON output
nclq 'rows' data.ncl --format json

# Raw string (no quotes)
nclq 'metadata' data.ncl --raw

# Compact single-line output
nclq 'std.array.first rows' data.ncl --compact

# Cross-reference two files
nclq 'a.rows |> std.array.filter (fun r =>
       std.array.elem r.id (b.codes |> std.array.map (fun c => c.id)))' \
  -f a=data.ncl -f b=codes.ncl
```

## Flags

| Flag                                    | Purpose                                    |
|-----------------------------------------|--------------------------------------------|
| `--format <nickel\|json\|yaml\|toml>`   | Output format (default: nickel)            |
| `--fields <f1,f2,...>`                  | Project only named fields from results     |
| `--limit <N>`                           | Truncate arrays to first N elements        |
| `--raw`                                 | Strip quotes from string output            |
| `--compact`                             | Single-line output                         |
| `-f <NAME>=<FILE>`                      | Bind a file to a name (multi-file mode)    |

## Exit Codes

| Code | Meaning                                         |
|------|--------------------------------------------------|
| 0    | Success                                          |
| 1    | Nickel evaluation error (stderr passed through)  |
| 2    | Invalid arguments / usage error                  |
| 127  | `nickel` not found on `$PATH`                    |

## Workflow

1. Start with a simple query to understand the file structure:
   `nclq 'std.record.fields _file' file.ncl` or count rows
2. Filter and project to narrow down results
3. Use `--fields` and `--limit` to control output size
4. Use `--format json` when piping to `jq` or other tools
5. Use `--raw` when you need the string value for piping

## Key Notes

- The expression is **standard nickel** — use `std.array.filter`, `std.array.map`, `|>`, etc.
- Use `nclq` instead of `nickel export | jq` — it's shorter and stays in the nickel world
- In single-file mode, top-level fields are bound directly (e.g., `rows`, `metadata`)
- In multi-file mode, access fields through the binding name (e.g., `data.rows`)
- `_file` is always available as the raw imported record in single-file mode
- Check for optional fields with `std.record.has_field "field_name" record`
