// SPDX-License-Identifier: MIT
#pragma once

#include "NeiroCore.h"
#include <cerrno>
#include <cstdio>
#include <new>
#include <system_error>

namespace neiro {

// Literal messages keep the failure path independent of heap allocation.
struct Failure {
    NeiroErrorCode code;
    const char *message;
    size_t rule = SIZE_MAX;
};

inline void report(NeiroErrorInfo *info, Failure error) noexcept {
    if (!info) return;
    info->code = error.code;
    info->rule_index = error.rule;
    std::snprintf(info->message, sizeof(info->message), "%s", error.message);
}

// No C++ exception crosses the C ABI. Callers can use a null report to keep
// the original entry points' behavior.
template<typename Result, typename Operation>
Result attempt(NeiroErrorInfo *info, Result fallback, Operation operation) noexcept {
    try {
        auto result = operation();
        report(info, {NEIRO_OK, ""});
        return result;
    } catch (Failure failure) {
        report(info, failure);
    } catch (const std::bad_alloc &) {
        report(info, {NEIRO_ERROR_OUT_OF_MEMORY, "Insufficient memory"});
    } catch (const std::system_error &e) {
        report(info, {e.code().value() == ENOMEM ? NEIRO_ERROR_OUT_OF_MEMORY : NEIRO_ERROR_IO, e.what()});
    } catch (...) {
        report(info, {NEIRO_ERROR_INTERNAL, "Unexpected error"});
    }
    return fallback;
}

} // namespace neiro
