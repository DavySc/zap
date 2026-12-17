// zap — colored prompt: short dir + git branch (no process spawns)
#pragma once

#include <string>

namespace zap {

// returns ANSI-colored "dir branch ❯ " prompt
std::string makePrompt();

}  // namespace zap
