// zap — tab completion
#pragma once

#include <replxx.hxx>

namespace zap {

replxx::Replxx::completions_t completeLine(std::string const& input, int& contextLen);

}  // namespace zap
