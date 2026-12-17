// zap — a small custom shell: entry point, REPL loop, syntax highlighting
#include <windows.h>

#include <replxx.hxx>
#include <shellapi.h>

#include <iostream>
#include <numeric>

#include "common.hpp"
#include "completer.hpp"
#include "exec.hpp"
#include "prompt.hpp"
#include "zodb.hpp"

namespace zap {
namespace {

void enableVt() {
    HANDLE h = GetStdHandle(STD_OUTPUT_HANDLE);
    DWORD mode = 0;
    if (GetConsoleMode(h, &mode)) SetConsoleMode(h, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
    SetConsoleOutputCP(CP_UTF8);
}

bool stdoutIsConsole() {
    DWORD mode = 0;
    return GetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE), &mode) != 0;
}

// colorize as you type: builtins green, known commands cyan, unknown bright red,
// operators magenta, quoted strings brown.
void highlight(std::string const& line, replxx::Replxx::colors_t& colors) {
    size_t n = colors.size();
    if (n != cpCount(line)) return;
    using C = replxx::Replxx::Color;
    bool inDq = false, inSq = false;
    bool inWord = false, firstWord = true;
    size_t cp = 0, wordBegin = 0;
    std::string word;
    auto closeWord = [&]() {
        if (!inWord) return;
        inWord = false;
        if (firstWord) {
            firstWord = false;
            C c = C::CYAN;
            if (isBuiltin(word)) c = C::GREEN;
            else if (!word.empty() && resolveCommand(word).empty()) c = C::BRIGHTRED;
            for (size_t i = wordBegin; i < cp && i < n; ++i) colors[i] = c;
        }
        word.clear();
    };
    for (size_t i = 0; i < line.size(); ++i) {
        unsigned char b = (unsigned char)line[i];
        if ((b & 0xC0) == 0x80) continue;  // UTF-8 continuation shares its lead's color slot
        char c = line[i];
        bool quoted = inDq || inSq;
        if (!quoted && (c == '"' || c == '\'')) {
            closeWord();
            (c == '"') ? inDq = true : inSq = true;
            colors[cp] = C::BROWN;
        } else if (quoted) {
            if ((inDq && c == '"') || (inSq && c == '\'')) {
                inDq = inSq = false;
                colors[cp] = C::BROWN;
            } else {
                colors[cp] = C::BROWN;
                if (!inWord) { inWord = true; wordBegin = cp; }  // keep coloring the quote run
            }
        } else if (c == '|' || c == '<' || c == '>') {
            closeWord();
            colors[cp] = C::MAGENTA;
        } else if (c == ' ' || c == '\t') {
            closeWord();
        } else {
            if (!inWord) { inWord = true; wordBegin = cp; word.clear(); }
            word += c;
        }
        cp++;
    }
    closeWord();
}

// returns exit code; sets exitRequested when the user asked to leave
int runCommandLine(std::string const& line, bool& exitRequested) {
    ParseResult pr = parseLine(line);
    if (!pr.ok) {
        std::cerr << "zap: " << pr.error << "\n";
        return 2;
    }
    if (pr.stages.empty()) return 0;
    if (pr.stages.size() == 1 && ciEqual(pr.stages[0].argv[0], "exit")) {
        exitRequested = true;
        if (pr.stages[0].argv.size() > 1) return atoi(pr.stages[0].argv[1].c_str());
        return 0;
    }
    return runStages(pr, std::cout, stdoutIsConsole());
}

std::vector<std::string> utf8Args() {
    int argcW = 0;
    LPWSTR* argvW = CommandLineToArgvW(GetCommandLineW(), &argcW);
    std::vector<std::string> args;
    if (argvW) {
        for (int i = 1; i < argcW; ++i) args.push_back(narrow(argvW[i]));
        LocalFree(argvW);
    }
    return args;
}

int runInteractive() {
    replxx::Replxx rx;
    rx.history_load(historyFile());
    rx.set_max_history_size(5000);
    rx.set_completion_callback(completeLine);
    rx.set_highlighter_callback(highlight);
    rx.set_word_break_characters(" \t|<>'\"");

    zodb::load();
    int consecutiveNulls = 0;
    while (true) {
        char const* line = rx.input(makePrompt());
        if (!line) {
            std::cout << "\n";
            if (++consecutiveNulls >= 2) break;  // Ctrl-C / Ctrl-D twice in a row -> leave
            continue;
        }
        consecutiveNulls = 0;
        std::string s = trimCopy(line);
        if (s.empty()) continue;
        rx.history_add(s);
        bool exitRequested = false;
        int code = runCommandLine(s, exitRequested);
        (void)code;
        if (exitRequested) break;
    }
    rx.history_save(historyFile());
    zodb::save();
    return 0;
}

int run(int argc, std::vector<std::string>& args) {
    bool oneShot = false;
    std::string oneShotCmd;
    for (size_t i = 0; i < args.size(); ++i) {
        std::string const& a = args[i];
        if (a == "-c") {
            oneShot = true;
            std::vector<std::string> rest(args.begin() + i + 1, args.end());
            for (size_t j = 0; j < rest.size(); ++j)
                oneShotCmd += (j ? " " : "") + rest[j];
            break;
        }
        if (a == "-v" || a == "--version") {
            std::cout << "zap 1.0\n";
            return 0;
        }
        if (a == "-h" || a == "--help") {
            std::cout << "usage: zap [-c \"command\"] | [-v] | [-h]\n";
            return 0;
        }
    }
    if (oneShot) {
        zodb::load();
        bool exitRequested = false;
        int code = runCommandLine(oneShotCmd, exitRequested);
        zodb::save();
        return code;
    }
    if (argc > 0 && !args.empty() && args[0].rfind('-', 0) != 0) {
        // unknown positional argument — treat as one-shot command as well
        oneShotCmd.clear();
        for (size_t j = 0; j < args.size(); ++j) oneShotCmd += (j ? " " : "") + args[j];
        zodb::load();
        bool exitRequested = false;
        int code = runCommandLine(oneShotCmd, exitRequested);
        zodb::save();
        return code;
    }
    return runInteractive();
}

}  // namespace
}  // namespace zap

int main() {
    zap::enableVt();
    // Ctrl-C while a child runs should kill the child, not this shell
    SetConsoleCtrlHandler(nullptr, TRUE);
    std::vector<std::string> args = zap::utf8Args();
    return zap::run(1, args);
}
