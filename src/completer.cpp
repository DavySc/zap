// zap — completion implementation: commands (first token) and paths (others)
#include "completer.hpp"

#include <algorithm>
#include <filesystem>
#include <set>

#include "builtins.hpp"
#include "common.hpp"
#include "exec.hpp"

namespace zap {
namespace {

char const* const kBreaks = " \t|<>'\"";

bool ciPrefix(std::string const& prefix, std::string const& s) {
    std::string pl = toLower(prefix);
    return toLower(s).compare(0, pl.size(), pl) == 0;
}

void addMatches(replxx::Replxx::completions_t& out, std::set<std::string>& seen,
                std::string const& prefix, std::vector<std::string> const& candidates,
                size_t limit) {
    for (auto const& c : candidates) {
        if (out.size() >= limit) return;
        if (!ciPrefix(prefix, c)) continue;
        if (seen.insert(toLower(c)).second) out.push_back(replxx::Replxx::Completion(c.c_str()));
    }
}

}  // namespace

replxx::Replxx::completions_t completeLine(std::string const& input, int& contextLen) {
    replxx::Replxx::completions_t result;
    if (input.empty()) return result;

    // start of current word
    size_t start = input.size();
    while (start > 0 && !strchr(kBreaks, input[start - 1])) start--;
    std::string word = input.substr(start);
    contextLen = (int)cpCount(word);
    if (word.empty()) return result;

    // is this the first token of the line?
    bool first = true;
    for (size_t i = 0; i < start; ++i)
        if (!strchr(kBreaks, input[i])) { first = false; break; }

    std::set<std::string> seen;
    size_t const kLimit = 200;

    if (first && word.find('/') == std::string::npos && word.find('\\') == std::string::npos) {
        addMatches(result, seen, word, builtinNames(), kLimit);
        addMatches(result, seen, word, pathCommandNames(), kLimit);
        return result;
    }

    // path completion: split into directory part + prefix
    size_t sep = word.find_last_of("/\\");
    std::string dirPart = sep == std::string::npos ? "" : word.substr(0, sep + 1);
    std::string prefix = sep == std::string::npos ? word : word.substr(sep + 1);
    std::string listDir = dirPart.empty() ? "." : dirPart;

    std::error_code ec;
    std::filesystem::directory_iterator it(wide(listDir), ec), end;
    if (ec) return result;
    std::vector<std::pair<std::string, bool>> matches;  // plain name, isDir
    for (; it != end; it.increment(ec)) {
        if (ec) break;
        std::string name = narrow(it->path().filename());
        if (name == "." || name == "..") continue;
        if (!prefix.empty() && prefix[0] != '.' && !name.empty() && name[0] == '.') continue;
        if (!ciPrefix(prefix, name)) continue;
        std::error_code ec2;
        matches.push_back({name, it->is_directory(ec2)});
    }
    std::sort(matches.begin(), matches.end(), [](auto const& a, auto const& b) {
        return toLower(a.first) < toLower(b.first);
    });
    for (auto const& [name, isDir] : matches) {
        if (result.size() >= kLimit) break;
        std::string text = dirPart + name + (isDir ? "\\" : "");
        if (seen.insert(toLower(text)).second)
            result.push_back(replxx::Replxx::Completion(text.c_str()));
    }
    return result;
}

}  // namespace zap
