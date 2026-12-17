// zap — builtin commands
#pragma once

#include <iosfwd>
#include <string>
#include <vector>

namespace zap {

bool isBuiltin(std::string const& name);
std::vector<std::string> const& builtinNames();

// execute a builtin (argv[0] is the name). `exit` is intercepted by main.
int runBuiltin(std::vector<std::string> const& argv, std::ostream& out, bool color);

}  // namespace zap
