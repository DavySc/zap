# zap

A tiny custom Windows shell written in **Zig**. **Starts in ~14 ms** (Windows PowerShell 5.1 takes ~380 ms) — with only the features I actually use.

## Features

- **Instant startup** — single `.exe`, ~1.4 MB
- **Colored prompt** — shortened dir + git branch, read directly from `.git/HEAD` (no `git.exe` ever spawns)
- **Tab completion** — command names for the first word, file paths for the rest
- **Persistent history** with **Ctrl-R** incremental search (`%LOCALAPPDATA%\zap\history.txt`)
- **Pipes and redirection** — `|`, `<`, `>`, `>>`
- **`z <query>`** — frecency directory jumping (frequency × recency decay), learns as you `cd`
- **Syntax highlighting as you type** — builtins green, known commands cyan, unknown commands red, strings brown, operators magenta
- **`%VAR%` expansion** — cmd.exe-style environment variables
- **OSC 7 folder reports** — after every `cd`/`z`, so terminals like [Berth](https://github.com/DavySc/Berth) can track your cwd for tab titles and "open new tab in current folder" (suppressed when output is piped or redirected)

### Builtins

`cd [-]` · `z [query]` · `ls [-a]` (dirs first, colored) · `echo` · `pwd` · `clear` · `exit [code]` · `help`

## Build

Requires [Zig](https://ziglang.org) (0.17.x):

```sh
winget install zig.zig
git clone https://github.com/DavySc/zap
cd zap
zig build -Doptimize=ReleaseFast   # -> zig-out/bin/zap.exe
```

The [replxx](https://github.com/AmokHuginnsson/replxx) line-editing library is vendored in `vendor/replxx` (BSD license) — no other dependencies.

## Use as your Windows Terminal default

Add a profile to `settings.json`:

```json
{
    "commandline": "%LOCALAPPDATA%\\Programs\\zap\\zap.exe",
    "guid": "{d4a17e29-3b1f-4c6a-9e2d-77c0f5a18b3e}",
    "hidden": false,
    "name": "zap",
    "startingDirectory": "%USERPROFILE%"
}
```

…and point `"defaultProfile"` at that guid.

## Config files

| File | Purpose |
|---|---|
| `%LOCALAPPDATA%\zap\history.txt` | command history (max 5000) |
| `%LOCALAPPDATA%\zap\dirs.db` | `z` frecency database (`count  last-visit  path`) |

## Design notes

- Zig across seven small modules in `src/` — replxx handles line editing (via hand-written C bindings), everything else is hand-rolled: quote-aware tokenizer, `CreateProcessW` pipe chaining, PATH resolution cache, frecency scorer, UTF-8↔UTF-16 conversion.
- The prompt never spawns a process: the git branch comes from a file read of `.git/HEAD`, cached per directory.
- Out of scope by design: `&&` chaining, scripting constructs, aliases. Everything unknown is an external command.
- Numbers vs the original C++ implementation (measured Dec 2026): startup 14 ms vs 31 ms, binary 1.4 MB vs 3.7 MB.

## Legacy

The original C++ implementation (mingw-w64 build, `legacy-cpp/build.sh`) is kept in [`legacy-cpp/`](legacy-cpp/) for reference; it reads and writes the same config files.

## License

MIT for the code in this repository (see [LICENSE](LICENSE)). The vendored [replxx](https://github.com/AmokHuginnsson/replxx) keeps its own BSD license in `vendor/replxx/LICENSE.md`.
