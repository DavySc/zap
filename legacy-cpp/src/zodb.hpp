// zap — frecency directory database ("z" jumping)
#pragma once

#include <string>
#include <vector>

namespace zap {
namespace zodb {

struct Entry {
    std::string path;
    long long count = 0;
    long long last = 0;  // unix seconds of last visit
};

void load();
void save();
void record(std::string const& path);       // add/update a visit, saves db
std::string best(std::string const& query); // best-scoring path matching query, "" if none
std::vector<Entry> top(size_t n);           // highest-scored entries

}  // namespace zodb
}  // namespace zap
