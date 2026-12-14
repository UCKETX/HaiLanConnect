#pragma once

#include <string>
#include <utility>

#include "nlohmann/json.hpp"

namespace hailan {

struct ApiResponse {
    bool           ok{true};
    int            code{200};
    std::string    message{"OK"};
    nlohmann::json data{nullptr};

    static ApiResponse success(nlohmann::json payload) {
        return ApiResponse{true, 200, "OK", std::move(payload)};
    }

    static ApiResponse success(std::string msg, nlohmann::json payload) {
        return ApiResponse{true, 200, std::move(msg), std::move(payload)};
    }

    static ApiResponse error(int statusCode, std::string msg) {
        return ApiResponse{false, statusCode, std::move(msg), nullptr};
    }

    std::string dumpJson() const {
        nlohmann::json envelope = {
            {"ok",      ok     },
            {"code",    code   },
            {"message", message},
            {"data",    data   },
        };
        return envelope.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace);
    }
};

} // namespace hailan
