// zap — frecency directory database implementation
// db format: one entry per line:  count <TAB> lastEpochSeconds <TAB> path
#include "zodb.hpp"

#include <cmath>
#include <cstdio>
#include <fstream>

#include "common.hpp"

namespace zap {
namespace zodb {

static std::vector<Entry> g_entries;
static bool g_loaded = false;

static long long nowSec() {
    return (long long)time(nullptr);
}

void load() {
    if (g_loaded) return;
    g_loaded = true;
    std::ifstream in(std::filesystem::path(wide(zdbFile())));
    if (!in) return;
    std::string line;
    while (std::getline(in, line)) {
        line = trimCopy(line);
        if (line.empty()) continue;
        size_t t1 = line.find('\t');
        if (t1 == std::string::npos) continue;
        size_t t2 = line.find('\t', t1 + 1);
        if (t2 == std::string::npos) continue;
        Entry e;
        e.count = atoll(line.substr(0, t1).c_str());
        e.last = atoll(line.substr(t1 + 1, t2 - t1 - 1).c_str());
        e.path = trimCopy(line.substr(t2 + 1));
        if (!e.path.empty()) g_entries.push_back(std::move(e));
    }
}

void save() {
    std::ofstream out(std::filesystem::path(wide(zdbFile())), std::ios::trunc);
    if (!out) return;
    for (auto const& e : g_entries)
        out << e.count << '\t' << e.last << '\t' << e.path << '\n';
}

void record(std::string const& path) {
    load();
    std::string lower = toLower(path);
    long long now = nowSec();
    for (auto& e : g_entries) {
        if (toLower(e.path) == lower) {
            e.count++;
            e.last = now;
            save();
            return;
        }
    }
    g_entries.push_back({path, 1, now});
    save();
}

static double score(Entry const& e, long long now) {
    double ageDays = (double)(now - e.last) / 86400.0;
    return (double)e.count * std::exp(-ageDays / 14.0);  // ~half-weight every ~10 days
}

static std::string bestInternal(std::string const& queryLower) {
    long long now = nowSec();
    std::string bestPath;
    double bestScore = 0;
    for (auto const& e : g_entries) {
        if (queryLower.empty() || toLower(e.path).find(queryLower) != std::string::npos) {
            double s = score(e, now);
            if (s > bestScore) {
                bestScore = s;
                bestPath = e.path;
            }
        }
    }
    return bestPath;
}

std::string best(std::string const& query) {
    load();
    return bestInternal(toLower(query));
}

std::vector<Entry> top(size_t n) {
    load();
    std::vector<Entry> v = g_entries;
    long long now = nowSec();
    std::sort(v.begin(), v.end(), [now](Entry const& a, Entry const& b) {
        return score(a, now) > score(b, now);
    });
    if (v.size() > n) v.resize(n);
    return v;
}

}  // namespace zodb
}  // namespace zap
