// zap — builtin command implementations
#include "builtins.hpp"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <iostream>

#include "common.hpp"
#include "zodb.hpp"

namespace zap {
namespace {

// OSC 7: tell the terminal (Berth) which folder we are in, like nu does
void reportFolder(std::ostream& out, bool color) {
    if (!color) return;  // only into a real terminal, never into pipes or files
    char host[256] = "";
    DWORD n = sizeof host;
    GetComputerNameExA(ComputerNameDnsHostname, host, &n);
    std::string url = "file://" + std::string(host) + "/";
    for (char c : currentDir()) {
        unsigned char u = (unsigned char)c;
        if (c == '\\') url += '/';
        else if (isalnum(u) || strchr("/-._~!$&'()*+,;=:@", c)) url += c;
        else {
            char b[8];
            snprintf(b, sizeof b, "%%%02X", u);
            url += b;
        }
    }
    out << "\x1b]7;" << url << "\x1b\\";
}

int doCd(std::vector<std::string> const& argv, std::ostream& out, bool color) {
    static std::string prev;
    std::string target;
    if (argv.size() <= 1) target = homeDir();
    else if (argv[1] == "-") {
        if (prev.empty()) { out << "cd: no previous directory\n"; return 1; }
        target = prev;
    } else target = argv[1];

    std::string old = currentDir();
    if (!SetCurrentDirectoryW(wide(target).c_str())) {
        out << "cd: no such directory: " << target << "\n";
        return 1;
    }
    prev = old;
    zodb::record(currentDir());
    reportFolder(out, color);
    return 0;
}

int doZ(std::vector<std::string> const& argv, std::ostream& out, bool color) {
    if (argv.size() <= 1) {
        auto entries = zodb::top(10);
        if (entries.empty()) out << "z: no directory history yet\n";
        for (auto const& e : entries) out << e.count << "\t" << e.path << "\n";
        return 0;
    }
    std::string query;
    for (size_t i = 1; i < argv.size(); ++i) {
        if (i > 1) query += " ";
        query += argv[i];
    }
    std::string dest = zodb::best(query);
    if (dest.empty()) {
        out << "z: no match: " << query << "\n";
        return 1;
    }
    if (!SetCurrentDirectoryW(wide(dest).c_str())) {
        out << "z: cannot enter: " << dest << "\n";
        zodb::record(dest);  // decayed entry will lose to fresh ones
        return 1;
    }
    zodb::record(dest);
    reportFolder(out, color);
    return 0;
}

bool exeLike(std::string const& extLower) {
    return extLower == ".exe" || extLower == ".com" || extLower == ".bat" || extLower == ".cmd" ||
           extLower == ".msi" || extLower == ".ps1";
}

std::string entryName(std::filesystem::directory_entry const& e, bool isDir, bool color) {
    std::string name = narrow(e.path().filename());
    if (!color) return isDir ? name + "/" : name;
    if (isDir) return "\x1b[1;36m" + name + "/\x1b[0m";
    std::string ext = toLower(narrow(e.path().extension()));
    if (exeLike(ext)) return "\x1b[1;32m" + name + "\x1b[0m";
    return name;
}

int doLs(std::vector<std::string> const& argv, std::ostream& out, bool color) {
    bool all = false;
    std::vector<std::string> paths;
    for (size_t i = 1; i < argv.size(); ++i) {
        if (argv[i] == "-a" || argv[i] == "--all") all = true;
        else paths.push_back(argv[i]);
    }
    if (paths.empty()) paths.push_back(".");

    for (size_t pi = 0; pi < paths.size(); ++pi) {
        std::string const& p = paths[pi];
        if (paths.size() > 1) out << (pi ? "\n" : "") << p << ":\n";
        std::error_code ec;
        if (!std::filesystem::is_directory(wide(p), ec)) {
            out << entryName(std::filesystem::directory_entry(wide(p), ec), false, color) << "\n";
            continue;
        }
        struct Row {
            std::string sortKey;
            bool isDir;
            std::string rendered;
        };
        std::vector<Row> rows;
        std::filesystem::directory_iterator it(wide(p), ec), end;
        if (ec) { out << "ls: cannot list " << p << "\n"; return 1; }
        for (; it != end; it.increment(ec)) {
            if (ec) break;
            std::string name = narrow(it->path().filename());
            if (!all && !name.empty() && name[0] == '.') continue;
            std::error_code ec2;
            bool isDir = it->is_directory(ec2);
            rows.push_back({toLower(name), isDir, entryName(*it, isDir, color)});
        }
        std::sort(rows.begin(), rows.end(), [](Row const& a, Row const& b) {
            if (a.isDir != b.isDir) return a.isDir;
            return a.sortKey < b.sortKey;
        });
        for (auto const& r : rows) out << r.rendered << "\n";
    }
    return 0;
}

int doHelp(std::ostream& out) {
    out << "zap — a small fast shell\n"
           "\n"
           "builtins: cd [-]  z [query]  ls [-a]  echo  pwd  clear  exit [code]  help\n"
           "operators: |  <  >  >>\n"
           "keys: Tab complete  Ctrl-R history search  Ctrl-C cancel line\n"
           "vars: %NAME% expands from the environment\n";
    return 0;
}

struct BuiltinDef {
    char const* name;
    int (*fn)(std::vector<std::string> const&, std::ostream&, bool);
};

BuiltinDef const kBuiltins[] = {
    {"cd", [](auto const& a, std::ostream& o, bool c) { return doCd(a, o, c); }},
    {"z", [](auto const& a, std::ostream& o, bool c) { return doZ(a, o, c); }},
    {"ls", [](auto const& a, std::ostream& o, bool c) { return doLs(a, o, c); }},
    {"echo", [](auto const& a, std::ostream& o, bool) {
         for (size_t i = 1; i < a.size(); ++i) o << (i > 1 ? " " : "") << a[i];
         o << "\n";
         return 0;
     }},
    {"pwd", [](auto const&, std::ostream& o, bool) { o << currentDir() << "\n"; return 0; }},
    {"clear", [](auto const&, std::ostream& o, bool) { o << "\x1b[2J\x1b[1;1H"; return 0; }},
    {"help", [](auto const&, std::ostream& o, bool) { return doHelp(o); }},
};

}  // namespace

bool isBuiltin(std::string const& name) {
    for (auto const& b : kBuiltins)
        if (ciEqual(name, b.name)) return true;
    return false;
}

std::vector<std::string> const& builtinNames() {
    static std::vector<std::string> names = [] {
        std::vector<std::string> v;
        for (auto const& b : kBuiltins) v.push_back(b.name);
        v.push_back("exit");
        return v;
    }();
    return names;
}

int runBuiltin(std::vector<std::string> const& argv, std::ostream& out, bool color) {
    for (auto const& b : kBuiltins)
        if (ciEqual(argv[0], b.name)) return b.fn(argv, out, color);
    return 0;
}

}  // namespace zap
