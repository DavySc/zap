// zap — prompt implementation
// dir is shortened (home -> ~, deep paths -> last 2 components);
// git branch is read straight from .git/HEAD — the git executable never runs.
#include "prompt.hpp"

#include <fstream>

#include "common.hpp"

namespace zap {
namespace {

std::string shortenPath(std::string const& cwd) {
    std::string home = homeDir();
    std::string rest = cwd;
    std::string prefix;
    if (!home.empty()) {
        std::string homeLower = toLower(home);
        std::string cwdLower = toLower(cwd);
        if (cwdLower == homeLower) return "~";
        if (cwdLower.size() > homeLower.size() &&
            cwdLower.compare(0, homeLower.size(), homeLower) == 0 &&
            (cwd[home.size()] == '\\' || cwd[home.size()] == '/')) {
            rest = cwd.substr(home.size() + 1);
            prefix = "~\\";
        }
    }
    // normalize separators
    for (char& c : rest)
        if (c == '/') c = '\\';
    // count depth; if deeper than 2 components keep only the last 2
    size_t depth = 1;
    for (char c : rest)
        if (c == '\\') depth++;
    if (depth > 2) {
        size_t cut = std::string::npos;
        for (int i = 0; i < 2; ++i) cut = rest.find_last_of('\\', cut == std::string::npos ? rest.size() - 1 : cut - 1);
        if (cut != std::string::npos) rest = "..." + rest.substr(cut);
    }
    return prefix + rest;
}

// locate the repo root for cwd; returns "" when not in a repo.
// .git may be a directory (normal repo) or a file (worktree/submodule pointer).
std::string findRepoHeadFile(std::string const& cwd) {
    std::string dir = cwd;
    while (true) {
        std::string dotgit = dir + "\\.git";
        std::error_code ec;
        if (std::filesystem::is_directory(wide(dotgit), ec))
            return dotgit + "\\HEAD";
        if (std::filesystem::is_regular_file(wide(dotgit), ec)) {
            // "gitdir: <path>"
            std::ifstream in(std::filesystem::path(wide(dotgit)));
            std::string line;
            if (std::getline(in, line) && line.rfind("gitdir:", 0) == 0) {
                std::string gd = trimCopy(line.substr(7));
                if (!gd.empty() && gd[0] != '\\' && gd[1] != ':') gd = dir + "\\" + gd;  // relative gitdir
                return gd + "\\HEAD";
            }
            return "";
        }
        size_t slash = dir.find_last_of("\\/");
        if (slash == std::string::npos || slash == 0) return "";
        dir = dir.substr(0, slash);
    }
}

std::string const& cachedHeadFile(std::string const& cwd) {
    static std::string s_cwd, s_head;
    if (cwd != s_cwd) {
        s_cwd = cwd;
        s_head = findRepoHeadFile(cwd);
    }
    return s_head;
}

std::string gitBranch(std::string const& cwd) {
    std::string const& headFile = cachedHeadFile(cwd);
    if (headFile.empty()) return "";
    std::ifstream in(std::filesystem::path(wide(headFile)));
    if (!in) return "";
    std::string content;
    std::getline(in, content);
    content = trimCopy(content);
    if (content.rfind("ref: refs/heads/", 0) == 0) return content.substr(16);
    if (content.rfind("ref: ", 0) == 0) return content.substr(5);  // detached-ish refs (detached HEAD, tags...)
    if (content.size() >= 7) return content.substr(0, 7);          // detached: short sha
    return "";
}

}  // namespace

std::string makePrompt() {
    std::string cwd = currentDir();
    std::string p = "\x1b[36m" + shortenPath(cwd) + "\x1b[0m";
    std::string branch = gitBranch(cwd);
    if (!branch.empty()) p += " \x1b[32m" + branch + "\x1b[0m";
    return p + " \x1b[35m\xe2\x9d\xaf\x1b[0m ";  // ❯
}

}  // namespace zap
