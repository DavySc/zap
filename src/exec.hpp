// zap — tokenizing, parsing, pipes/redirection, external process spawning
#pragma once

#include <iosfwd>
#include <string>
#include <unordered_map>
#include <vector>

namespace zap {

struct Stage {
    std::vector<std::string> argv;
    std::string inFile;    // path from "<" ("" = none)
    std::string outFile;   // path from ">" / ">>" ("" = none)
    bool append = false;   // true for ">>"
};

struct ParseResult {
    std::vector<Stage> stages;
    bool ok = true;
    std::string error;
};

// quote-aware tokenizer; splits on whitespace and operators; expands %VAR%.
ParseResult parseLine(std::string const& line);

bool isBuiltin(std::string const& name);
std::vector<std::string> const& builtinNames();

// resolve a command name to a full path via cwd/PATH (+ .exe/.com/.bat/.cmd);
// "" when not found; results cached per process.
std::string resolveCommand(std::string const& name);

// all command names found on PATH (stems, deduped, sorted) — for completion;
// lazily built on first call.
std::vector<std::string> const& pathCommandNames();

// run parsed stages (pipes chained, redirections honored, builtins dispatched).
// returns exit code of the last stage. `out` is where builtin output goes.
int runStages(ParseResult& pr, std::ostream& out, bool colorOut);

}  // namespace zap
