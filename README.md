# zap

A tiny custom Windows shell written in **Zig**. **Starts in ~14 ms** (Windows PowerShell 5.1 takes ~380 ms) — with only the features I actually use.

## Features

- **Instant startup** — single `.exe`, ~1.4 MB
- **Colored prompt** — shortened dir + git branch, read directly from `.git/HEAD` (no `git.exe` ever spawns)
- **Suggestions as you type**, as in fish — the newest history line that starts with what you typed is shown in grey, but only if it still makes sense here (the command exists, a `cd` target is a folder). With no history to go by, the one completion that fits is offered. **→**, **End**, **Ctrl-F** or **Ctrl-E** take it all; **Alt-→**, **Ctrl-→** or **Alt-F** take one word
- **Abbreviations**, as in fish — `abbr -a gco git checkout`, then typing `gco` and Space (or Enter, `|`, `<`, `>`) turns it into `git checkout` on the line, so the history holds the real command. Put the word in quotes to keep it as typed. `abbr -a -p anywhere` for ones that also expand as arguments; `abbr -e`, `-r`, `-s`, `-l`, `-q` to erase, rename, show, list and query
- **Tab completion** — command names for the first word, file paths for the rest (folders only after `cd` and `z`), `%NAME%` for variables. A match at the start of the name comes before one that only differs in case, and that before one in the middle
- **It knows your tools** — `npm run` completes the scripts in `package.json`, `git switch` and friends your branches, `dotnet run --project` the project files, and npm, pnpm, yarn, bun, npx, git, dotnet, vite and claude their subcommands and options. All of it is read from files; no program is started
- **Persistent history**, saved as each line is entered, with **Ctrl-R** incremental search (`%LOCALAPPDATA%\zap\history.txt`)
- **Pipes and redirection** — `|`, `<`, `>`, `>>`, `2>`, `2>>`, `2>&1`
- **Lists** — `a && b` runs b if a succeeded, `a || b` if it failed, `a ; b` either way. A `;` inside a word is text, so `-p:Defines=A;B` needs no quotes
- **`z <query>`** — frecency directory jumping (frequency × recency decay), learns as you `cd`
- **Syntax highlighting as you type** — commands blue, what cannot be run red, arguments cyan, quotes yellow, pipes green, redirections bright cyan, `%VARIABLES%` magenta, and a path that exists is underlined
- **`%VAR%` expansion** — cmd.exe-style environment variables
- **OSC 7 folder reports** — after every `cd`/`z`, so terminals like [Berth](https://github.com/DavySc/Berth) can track your cwd for tab titles and "open new tab in current folder" (suppressed when output is piped or redirected)

### Builtins

`cd [-]` · `z [query]` · `ls [-a]` (dirs first, colored) · `echo` · `pwd` · `clear` · `abbr` · `exit [code]` · `help`

## Build

Requires [Zig](https://ziglang.org) (0.17.x):

```sh
winget install zig.zig
git clone https://github.com/DavySc/zap
cd zap
zig build -Doptimize=ReleaseFast   # -> zig-out/bin/zap.exe
```

The [replxx](https://github.com/AmokHuginnsson/replxx) line-editing library is vendored in `vendor/replxx` (BSD license) — no other dependencies.

## Testing

```sh
zig build test    # unit tests: seconds, any OS
zig build e2e     # end-to-end tests against the built zap.exe: Windows only
zig build check -Dtarget=x86_64-windows   # compile everything, run nothing (from Linux or macOS)
```

CI runs the first two on Windows for every push (`.github/workflows/ci.yml`).

| Layer | Where | What it checks |
|---|---|---|
| Unit | `test` blocks at the end of each file in `src/` | One function at a time: the tokenizer, quoting for `CreateProcessW` and for cmd.exe, frecency scoring, prompt and completion logic, the highlighter. Tests that need real files or processes skip themselves off Windows. |
| End-to-end | `test/e2e/run.zig` | The real `zap.exe`, as a user sees it: output, exit codes, files, pipes that must not hang, arguments arriving intact in a `.cmd`, two shells sharing the `z` database. |

Off Windows the unit tests link against `src/testing/fake_win32.zig`, a stand-in for the few kernel32 calls they reach, so the logic can be checked anywhere.

When you fix a bug, add the case that would have caught it. An end-to-end case is a few lines:

```zig
s.begin("a quoted path may end in a backslash");
s.prints(&z, "probe args \"C:\\Program Files\\\" next", "[C:\\Program Files\\]\n[next]\n");
```

`probe` is a small helper program (`test/e2e/probe.zig`) that the tests run through zap: it prints the arguments it received, writes or reads a given amount of data, or exits with a given code.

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
| `%LOCALAPPDATA%\zap\history.txt` | command history (the newest 5000 lines are used) |
| `%LOCALAPPDATA%\zap\abbr.txt` | abbreviations, shared by every zap (`name`, `command` or `anywhere`, expansion — tab-separated) |
| `%LOCALAPPDATA%\zap\dirs.db` | `z` frecency database (`count  last-visit  path`) |

## Design notes

- Zig across seven small modules in `src/` — replxx handles line editing (via hand-written C bindings), everything else is hand-rolled: quote-aware tokenizer, `CreateProcessW` pipe chaining, PATH resolution cache, frecency scorer, UTF-8↔UTF-16 conversion.
- The prompt never spawns a process: the git branch comes from a file read of `.git/HEAD`, cached per directory.
- Whether a word is a command is answered from a list of PATH's folders kept in memory, made on a thread at the start and again when a folder changes. What runs is still looked up on disk.
- Out of scope by design: running in the background (`&`), scripting constructs, aliases. Everything unknown is an external command.
- Numbers vs the original C++ implementation (measured Dec 2026): startup 14 ms vs 31 ms, binary 1.4 MB vs 3.7 MB.

## Legacy

The original C++ implementation (mingw-w64 build, `legacy-cpp/build.sh`) is kept in [`legacy-cpp/`](legacy-cpp/) for reference; it reads and writes the same config files.

## License

MIT for the code in this repository (see [LICENSE](LICENSE)). The vendored [replxx](https://github.com/AmokHuginnsson/replxx) keeps its own BSD license in `vendor/replxx/LICENSE.md`.
