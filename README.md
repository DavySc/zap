# zap

A tiny custom Windows shell written in C++. **Starts in ~30 ms** (Windows PowerShell 5.1 takes ~380 ms) — with only the features I actually use.

![demo placeholder](https://img.shields.io/badge/startup-~30ms-brightgreen)

## Features

- **Instant startup** — single static `.exe`, ~3.6 MB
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

Requires a mingw-w64 `g++`:

```sh
winget install BrechtSanders.WinLibs.POSIX.UCRT   # or any other mingw-w64
git clone https://github.com/DavySc/zap
cd zap
bash build.sh        # -> zap.exe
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

- ~1,100 lines of C++20 across seven small files in `src/` — replxx handles line editing, everything else is hand-rolled: quote-aware tokenizer, `CreateProcessW` pipe chaining, PATH resolution cache, frecency scorer.
- The prompt never spawns a process: the git branch comes from a file read of `.git/HEAD`, cached per directory.
- Out of scope by design: `&&` chaining, scripting constructs, aliases. Everything unknown is an external command.

## License

MIT for the code in `src/` (see [LICENSE](LICENSE)). The vendored [replxx](https://github.com/AmokHuginnsson/replxx) keeps its own BSD license in `vendor/replxx/LICENSE.md`.
