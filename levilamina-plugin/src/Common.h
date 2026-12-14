#pragma once

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <future>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <type_traits>
#include <utility>

#include "ll/api/thread/ServerThreadExecutor.h"

namespace hailan {

inline std::atomic<bool>& serverStoppingFlag() {
    static std::atomic<bool> stopping{false};
    return stopping;
}

inline int64_t nowEpochMs() noexcept {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::system_clock::now().time_since_epoch()
    )
        .count();
}

inline int64_t nowSteadyNs() noexcept {
    return std::chrono::duration_cast<std::chrono::nanoseconds>(
               std::chrono::steady_clock::now().time_since_epoch()
    )
        .count();
}

inline double round2(double value) noexcept {
    if (!std::isfinite(value)) return 0.0;
    return std::round(value * 100.0) / 100.0;
}

inline double clampPercent(double value) noexcept {
    if (!std::isfinite(value)) return 0.0;
    if (value < 0.0) return 0.0;
    if (value > 100.0) return 100.0;
    return value;
}

inline std::string trimCopy(std::string_view sv) {
    size_t start = 0;
    while (start < sv.size() && (sv[start] == ' ' || sv[start] == '\t' || sv[start] == '\r' || sv[start] == '\n')) {
        ++start;
    }
    size_t end = sv.size();
    while (end > start && (sv[end - 1] == ' ' || sv[end - 1] == '\t' || sv[end - 1] == '\r' || sv[end - 1] == '\n')) {
        --end;
    }
    return std::string(sv.substr(start, end - start));
}

inline std::string toLowerCopy(std::string_view sv) {
    std::string out(sv);
    for (char& c : out) {
        if (c >= 'A' && c <= 'Z') {
            c = static_cast<char>(c - 'A' + 'a');
        }
    }
    return out;
}

inline bool iequals(std::string_view a, std::string_view b) {
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); ++i) {
        char ca = (a[i] >= 'A' && a[i] <= 'Z') ? static_cast<char>(a[i] - 'A' + 'a') : a[i];
        char cb = (b[i] >= 'A' && b[i] <= 'Z') ? static_cast<char>(b[i] - 'A' + 'a') : b[i];
        if (ca != cb) return false;
    }
    return true;
}

inline std::string escapeCommandQuotes(std::string_view input) {
    std::string out;
    out.reserve(input.size() + 4);
    for (char c : input) {
        if (c == '"' || c == '\\') {
            out.push_back('\\');
        }
        out.push_back(c);
    }
    return out;
}

// 业务参数错误（对应 HTTP 400）
class BadRequestError : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

// 依赖服务不可用错误（对应 HTTP 503）
class ServiceUnavailableError : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

// 将任务派发到 BDS 服务器主线程同步执行并等待结果
template <typename Fn>
auto callOnMainThread(Fn&& fn, std::chrono::seconds timeout = std::chrono::seconds(10))
    -> std::invoke_result_t<Fn> {
    using ResultT = std::invoke_result_t<Fn>;
    if (serverStoppingFlag().load(std::memory_order_acquire)) {
        throw ServiceUnavailableError("服务器正在关闭，暂无法执行该操作");
    }

    auto promise = std::make_shared<std::promise<ResultT>>();
    auto future  = promise->get_future();

    ll::thread::ServerThreadExecutor::getDefault().execute(
        [p = std::move(promise), f = std::forward<Fn>(fn)]() mutable {
            try {
                if constexpr (std::is_void_v<ResultT>) {
                    f();
                    p->set_value();
                } else {
                    p->set_value(f());
                }
            } catch (...) {
                try {
                    p->set_exception(std::current_exception());
                } catch (...) {}
            }
        }
    );

    if (future.wait_for(timeout) != std::future_status::ready) {
        throw ServiceUnavailableError("主线程执行超时，服务器可能处于高负载状态");
    }
    return future.get();
}

} // namespace hailan
