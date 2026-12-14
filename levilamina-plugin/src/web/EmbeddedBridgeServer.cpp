#include "web/EmbeddedBridgeServer.h"

#include <algorithm>
#include <chrono>
#include <deque>
#include <thread>
#include <utility>

#include <boost/asio/dispatch.hpp>
#include <boost/asio/executor_work_guard.hpp>
#include <boost/asio/io_context.hpp>
#include <boost/asio/ip/address.hpp>
#include <boost/asio/ip/tcp.hpp>
#include <boost/asio/post.hpp>
#include <boost/asio/strand.hpp>
#include <boost/asio/thread_pool.hpp>
#include <boost/beast/core.hpp>
#include <boost/beast/http.hpp>
#include <boost/beast/ssl.hpp>
#include <boost/beast/websocket.hpp>
#include <boost/beast/websocket/ssl.hpp>

#include "Common.h"
#include "service/ConsoleService.h"
#include "service/EconomyService.h"
#include "service/SystemMetricsService.h"
#include "web/ApiResponse.h"

namespace hailan {

namespace beast     = boost::beast;
namespace http      = beast::http;
namespace websocket = beast::websocket;
namespace net       = boost::asio;
namespace ssl       = boost::asio::ssl;
using tcp           = boost::asio::ip::tcp;

namespace {

constexpr size_t kMaxHttpBodyBytes   = 2 * 1024 * 1024;
constexpr size_t kMaxWsWriteQueueLen = 256;

std::string urlDecode(std::string_view input) {
    std::string out;
    out.reserve(input.size());
    for (size_t i = 0; i < input.size(); ++i) {
        if (input[i] == '+') {
            out.push_back(' ');
        } else if (input[i] == '%' && i + 2 < input.size()) {
            auto hexVal = [](char c) -> int {
                if (c >= '0' && c <= '9') return c - '0';
                if (c >= 'a' && c <= 'f') return c - 'a' + 10;
                if (c >= 'A' && c <= 'F') return c - 'A' + 10;
                return -1;
            };
            int hi = hexVal(input[i + 1]);
            int lo = hexVal(input[i + 2]);
            if (hi >= 0 && lo >= 0) {
                out.push_back(static_cast<char>((hi << 4) | lo));
                i += 2;
                continue;
            }
            out.push_back(input[i]);
        } else {
            out.push_back(input[i]);
        }
    }
    return out;
}

void splitTarget(
    std::string_view                              target,
    std::string&                                  outPath,
    std::unordered_map<std::string, std::string>& outQuery
) {
    outQuery.clear();
    size_t qpos = target.find('?');
    if (qpos == std::string_view::npos) {
        outPath = std::string(target);
        return;
    }
    outPath = std::string(target.substr(0, qpos));
    std::string_view qs = target.substr(qpos + 1);
    size_t           pos = 0;
    while (pos < qs.size()) {
        size_t           amp  = qs.find('&', pos);
        std::string_view pair = (amp == std::string_view::npos) ? qs.substr(pos) : qs.substr(pos, amp - pos);
        if (!pair.empty()) {
            size_t eq = pair.find('=');
            if (eq == std::string_view::npos) {
                outQuery.emplace(urlDecode(pair), "");
            } else {
                outQuery.emplace(urlDecode(pair.substr(0, eq)), urlDecode(pair.substr(eq + 1)));
            }
        }
        if (amp == std::string_view::npos) break;
        pos = amp + 1;
    }
}

// 仅接受请求头鉴权（Authorization: Bearer 或 X-Api-Key），拒绝 URL ?token=
std::string extractHeaderToken(http::request<http::string_body> const& req) {
    auto authIt = req.find(http::field::authorization);
    if (authIt != req.end()) {
        std::string_view val(authIt->value().data(), authIt->value().size());
        if (val.size() >= 7 && iequals(val.substr(0, 7), "Bearer ")) {
            std::string tok = trimCopy(val.substr(7));
            if (!tok.empty()) return tok;
        }
    }
    auto apiKeyIt = req.find("X-Api-Key");
    if (apiKeyIt != req.end()) {
        std::string tok = trimCopy(std::string_view(apiKeyIt->value().data(), apiKeyIt->value().size()));
        if (!tok.empty()) return tok;
    }
    return "";
}

void addCorsHeaders(http::response<http::string_body>& resp) {
    resp.set(http::field::access_control_allow_origin, "*");
    resp.set(http::field::access_control_allow_methods, "GET, POST, OPTIONS");
    resp.set(http::field::access_control_allow_headers, "Authorization, Content-Type, X-Api-Key");
}

http::response<http::string_body> makeJsonHttpResponse(
    ApiResponse const& apiResp,
    unsigned           httpVersion,
    bool               keepAlive
) {
    http::response<http::string_body> res{
        http::int_to_status(apiResp.code),
        httpVersion,
    };
    res.set(http::field::content_type, "application/json; charset=UTF-8");
    res.keep_alive(keepAlive);
    addCorsHeaders(res);
    res.body() = apiResp.dumpJson();
    res.prepare_payload();
    return res;
}

std::string normalizeIpAddress(tcp::endpoint const& ep) {
    auto addr = ep.address();
    if (addr.is_v6() && addr.to_v6().is_v4_mapped()) {
        return net::ip::make_address_v4(net::ip::v4_mapped, addr.to_v6()).to_string();
    }
    return addr.to_string();
}

} // namespace

class EmbeddedBridgeServer::IWsSession {
public:
    virtual ~IWsSession()                                                 = default;
    virtual void              sendText(std::shared_ptr<std::string const> text) = 0;
    virtual void              close()                                     = 0;
    virtual TokenEntry const& authEntry() const noexcept                  = 0;
};

namespace {

template <typename StreamT>
class WsSession final : public EmbeddedBridgeServer::IWsSession,
                        public std::enable_shared_from_this<WsSession<StreamT>> {
public:
    WsSession(
        StreamT               stream,
        EmbeddedBridgeServer& server,
        TokenEntry            authEntry
    )
    : mWs(std::move(stream)),
      mServer(server),
      mAuthEntry(std::move(authEntry)) {}

    void accept(http::request<http::string_body> req) {
        mWs.set_option(websocket::stream_base::timeout::suggested(beast::role_type::server));
        mWs.read_message_max(1024 * 1024);
        mWs.set_option(websocket::stream_base::decorator([](websocket::response_type& res) {
            res.set(http::field::server, "HaiLanConnect-LeviLamina");
        }));

        auto reqHolder = std::make_shared<http::request<http::string_body>>(std::move(req));
        auto self      = this->shared_from_this();
        mWs.async_accept(*reqHolder, [self, reqHolder](beast::error_code ec) { self->onAccept(ec); });
    }

    void sendText(std::shared_ptr<std::string const> text) override {
        auto self = this->shared_from_this();
        net::post(mWs.get_executor(), [self, msg = std::move(text)]() mutable {
            if (self->mClosed) return;
            if (self->mWriteQueue.size() >= kMaxWsWriteQueueLen) {
                self->mWriteQueue.pop_front();
            }
            self->mWriteQueue.push_back(std::move(msg));
            if (self->mWriteQueue.size() == 1) {
                self->doWrite();
            }
        });
    }

    void close() override {
        auto self = this->shared_from_this();
        net::post(mWs.get_executor(), [self]() {
            if (self->mClosed) return;
            self->mClosed = true;
            beast::error_code ec;
            self->mWs.async_close(websocket::close_code::going_away, [self](beast::error_code) {});
        });
    }

    TokenEntry const& authEntry() const noexcept override { return mAuthEntry; }

private:
    void onAccept(beast::error_code ec) {
        if (ec) return;
        auto self = this->shared_from_this();
        mServer.registerWsSession(self);
        mServer.sendHelloAsync(self);
        doRead();
    }

    void doRead() {
        auto self = this->shared_from_this();
        mWs.async_read(mReadBuf, [self](beast::error_code ec, std::size_t) {
            if (ec) {
                self->mClosed = true;
                self->mServer.unregisterWsSession(self);
                return;
            }
            if (self->mWs.got_text()) {
                std::string payload = beast::buffers_to_string(self->mReadBuf.data());
                self->mServer.handleIncomingWsText(self, std::move(payload));
            }
            self->mReadBuf.consume(self->mReadBuf.size());
            if (!self->mClosed) {
                self->doRead();
            }
        });
    }

    void doWrite() {
        if (mClosed || mWriteQueue.empty()) return;
        auto self = this->shared_from_this();
        mWs.text(true);
        mWs.async_write(net::buffer(*mWriteQueue.front()), [self](beast::error_code ec, std::size_t) {
            if (ec) {
                self->mClosed = true;
                self->mServer.unregisterWsSession(self);
                return;
            }
            if (!self->mWriteQueue.empty()) {
                self->mWriteQueue.pop_front();
            }
            if (!self->mWriteQueue.empty() && !self->mClosed) {
                self->doWrite();
            }
        });
    }

    websocket::stream<StreamT>                     mWs;
    EmbeddedBridgeServer&                          mServer;
    TokenEntry                                     mAuthEntry;
    beast::flat_buffer                             mReadBuf;
    std::deque<std::shared_ptr<std::string const>> mWriteQueue;
    bool                                           mClosed{false};
};

template <typename Derived, typename StreamT>
class HttpSessionBase : public std::enable_shared_from_this<Derived> {
public:
    HttpSessionBase(EmbeddedBridgeServer& server, net::thread_pool& workerPool, std::string remoteIp)
    : mServer(server),
      mWorkerPool(workerPool),
      mRemoteIp(std::move(remoteIp)) {}

    void doRead() {
        mParser.emplace();
        mParser->body_limit(kMaxHttpBodyBytes);
        beast::get_lowest_layer(derived().stream()).expires_after(std::chrono::seconds(30));

        auto self = this->shared_from_this();
        http::async_read(derived().stream(), mBuffer, *mParser, [self](beast::error_code ec, std::size_t) {
            self->onRead(ec);
        });
    }

protected:
    Derived&       derived() { return static_cast<Derived&>(*this); }
    Derived const& derived() const { return static_cast<Derived const&>(*this); }

    void sendResponse(http::response<http::string_body> res) {
        auto sp   = std::make_shared<http::response<http::string_body>>(std::move(res));
        auto self = this->shared_from_this();
        bool keep = sp->keep_alive();
        http::async_write(derived().stream(), *sp, [self, sp, keep](beast::error_code ec, std::size_t) {
            if (ec || !keep) {
                self->derived().doClose();
                return;
            }
            self->doRead();
        });
    }

    void onRead(beast::error_code ec) {
        if (ec == http::error::end_of_stream) {
            derived().doClose();
            return;
        }
        if (ec) return;

        auto req = mParser->release();

        // CORS 预检请求
        if (req.method() == http::verb::options) {
            http::response<http::string_body> resp{http::status::no_content, req.version()};
            resp.keep_alive(false);
            addCorsHeaders(resp);
            resp.prepare_payload();
            sendResponse(std::move(resp));
            return;
        }

        // IP 白名单校验
        if (!mServer.config().isIpAllowed(mRemoteIp)) {
            sendResponse(makeJsonHttpResponse(
                ApiResponse::error(403, "IP 不在白名单中: " + mRemoteIp), req.version(), false
            ));
            return;
        }

        std::string                                  path;
        std::unordered_map<std::string, std::string> query;
        splitTarget(std::string_view(req.target().data(), req.target().size()), path, query);

        // WebSocket 升级路由 (/ws)
        if (path == "/ws" && websocket::is_upgrade(req)) {
            if (mServer.isRateLimited(mRemoteIp)) {
                sendResponse(makeJsonHttpResponse(
                    ApiResponse::error(429, "认证失败次数过多，请稍后再试"), req.version(), false
                ));
                return;
            }
            std::string tok  = extractHeaderToken(req);
            auto        auth = mServer.config().authenticate(tok);
            if (!auth.has_value()) {
                mServer.recordAuthFailure(mRemoteIp);
                sendResponse(makeJsonHttpResponse(
                    ApiResponse::error(401, "WebSocket 鉴权失败：认证密钥无效（仅支持请求头鉴权）"),
                    req.version(),
                    false
                ));
                return;
            }
            mServer.clearAuthFailure(mRemoteIp);
            beast::get_lowest_layer(derived().stream()).expires_never();
            auto wsSession = std::make_shared<WsSession<StreamT>>(
                std::move(derived().stream()), mServer, std::move(*auth)
            );
            wsSession->accept(std::move(req));
            return;
        }

        bool                      keepAlive = req.keep_alive();
        unsigned                  httpVer   = req.version();
        std::optional<TokenEntry> authEntry;

        if (path != "/api/ping") {
            if (mServer.isRateLimited(mRemoteIp)) {
                sendResponse(makeJsonHttpResponse(
                    ApiResponse::error(429, "认证失败次数过多，请稍后再试"), httpVer, false
                ));
                return;
            }
            std::string tok = extractHeaderToken(req);
            authEntry       = mServer.config().authenticate(tok);
            if (!authEntry.has_value()) {
                mServer.recordAuthFailure(mRemoteIp);
                sendResponse(makeJsonHttpResponse(
                    ApiResponse::error(401, "未授权访问：请检查认证密钥是否正确（仅支持请求头鉴权）"),
                    httpVer,
                    false
                ));
                return;
            }
            mServer.clearAuthFailure(mRemoteIp);
        }

        std::string method(req.method_string().data(), req.method_string().size());
        std::string body = std::move(req.body());
        auto        self = this->shared_from_this();
        auto        exec = derived().stream().get_executor();

        // 将业务处理卸载到工作线程池，避免网络 I/O 线程阻塞在主线程调用上
        net::post(
            mWorkerPool,
            [self,
             exec,
             method = std::move(method),
             path   = std::move(path),
             query  = std::move(query),
             body   = std::move(body),
             authEntry,
             httpVer,
             keepAlive]() mutable {
                ApiResponse apiResp = self->mServer.httpHandler().handle(method, path, query, body, authEntry);
                auto        resp    = makeJsonHttpResponse(apiResp, httpVer, keepAlive);
                net::post(exec, [self, resp = std::move(resp)]() mutable { self->sendResponse(std::move(resp)); });
            }
        );
    }

    EmbeddedBridgeServer&                                        mServer;
    net::thread_pool&                                            mWorkerPool;
    std::string                                                  mRemoteIp;
    beast::flat_buffer                                           mBuffer;
    std::optional<http::request_parser<http::string_body>>       mParser;
};

class PlainHttpSession final : public HttpSessionBase<PlainHttpSession, beast::tcp_stream> {
public:
    PlainHttpSession(
        tcp::socket           socket,
        EmbeddedBridgeServer& server,
        net::thread_pool&     workerPool,
        std::string           remoteIp
    )
    : HttpSessionBase(server, workerPool, std::move(remoteIp)),
      mStream(std::move(socket)) {}

    beast::tcp_stream& stream() { return mStream; }

    void run() { doRead(); }

    void doClose() {
        beast::error_code ec;
        mStream.socket().shutdown(tcp::socket::shutdown_send, ec);
    }

private:
    beast::tcp_stream mStream;
};

class SslHttpSession final : public HttpSessionBase<SslHttpSession, beast::ssl_stream<beast::tcp_stream>> {
public:
    SslHttpSession(
        tcp::socket           socket,
        ssl::context&         sslCtx,
        EmbeddedBridgeServer& server,
        net::thread_pool&     workerPool,
        std::string           remoteIp
    )
    : HttpSessionBase(server, workerPool, std::move(remoteIp)),
      mStream(std::move(socket), sslCtx) {}

    beast::ssl_stream<beast::tcp_stream>& stream() { return mStream; }

    void run() {
        beast::get_lowest_layer(mStream).expires_after(std::chrono::seconds(15));
        auto self = shared_from_this();
        mStream.async_handshake(ssl::stream_base::server, [self](beast::error_code ec) {
            if (!ec) {
                self->doRead();
            }
        });
    }

    void doClose() {
        beast::get_lowest_layer(mStream).expires_after(std::chrono::seconds(5));
        auto self = shared_from_this();
        mStream.async_shutdown([self](beast::error_code) {});
    }

private:
    beast::ssl_stream<beast::tcp_stream> mStream;
};

class Listener final : public std::enable_shared_from_this<Listener> {
public:
    Listener(
        net::io_context&                  ioc,
        net::thread_pool&                 workerPool,
        tcp::endpoint                     endpoint,
        std::shared_ptr<ssl::context>     sslCtx,
        EmbeddedBridgeServer&             server
    )
    : mIoc(ioc),
      mWorkerPool(workerPool),
      mAcceptor(net::make_strand(ioc)),
      mSslCtx(std::move(sslCtx)),
      mServer(server) {
        mAcceptor.open(endpoint.protocol());
        mAcceptor.set_option(net::socket_base::reuse_address(true));
        mAcceptor.bind(endpoint);
        mAcceptor.listen(net::socket_base::max_listen_connections);
    }

    void run() { doAccept(); }

    void close() {
        beast::error_code ec;
        mAcceptor.close(ec);
    }

private:
    void doAccept() {
        auto self = shared_from_this();
        mAcceptor.async_accept(net::make_strand(mIoc), [self](beast::error_code ec, tcp::socket socket) {
            if (ec) {
                if (ec == net::error::operation_aborted) return;
                self->doAccept();
                return;
            }
            beast::error_code epEc;
            auto              remoteEp = socket.remote_endpoint(epEc);
            std::string       remoteIp = epEc ? "" : normalizeIpAddress(remoteEp);

            beast::error_code optEc;
            socket.set_option(tcp::no_delay(true), optEc);

            if (self->mSslCtx) {
                std::make_shared<SslHttpSession>(
                    std::move(socket), *self->mSslCtx, self->mServer, self->mWorkerPool, std::move(remoteIp)
                )
                    ->run();
            } else {
                std::make_shared<PlainHttpSession>(
                    std::move(socket), self->mServer, self->mWorkerPool, std::move(remoteIp)
                )
                    ->run();
            }
            self->doAccept();
        });
    }

    net::io_context&              mIoc;
    net::thread_pool&             mWorkerPool;
    tcp::acceptor                 mAcceptor;
    std::shared_ptr<ssl::context> mSslCtx;
    EmbeddedBridgeServer&         mServer;
};

} // namespace

struct EmbeddedBridgeServer::Impl {
    net::io_context             ioc{2};
    net::thread_pool            workerPool{4};
    std::shared_ptr<Listener>   listener;
    std::vector<std::thread>    ioThreads;
};

EmbeddedBridgeServer::EmbeddedBridgeServer(
    std::string              pluginVersion,
    BridgeConfig             config,
    std::optional<TlsBundle> tlsBundle,
    BridgeHttpHandler&       httpHandler,
    SystemMetricsService&    metricsService,
    ConsoleService&          consoleService,
    EconomyService&          economyService
)
: mPluginVersion(std::move(pluginVersion)),
  mConfig(std::move(config)),
  mTlsBundle(std::move(tlsBundle)),
  mHttpHandler(httpHandler),
  mMetricsService(metricsService),
  mConsoleService(consoleService),
  mEconomyService(economyService) {}

EmbeddedBridgeServer::~EmbeddedBridgeServer() { stop(); }

void EmbeddedBridgeServer::start() {
    if (mRunning.exchange(true)) return;

    mImpl = std::make_unique<Impl>();

    net::ip::address addr;
    beast::error_code ec;
    addr = net::ip::make_address(mConfig.bindHost, ec);
    if (ec) {
        if (iequals(mConfig.bindHost, "localhost")) {
            addr = net::ip::make_address("127.0.0.1");
        } else {
            mRunning.store(false);
            mImpl.reset();
            throw std::runtime_error("无效的监听地址 bind-host: " + mConfig.bindHost);
        }
    }

    tcp::endpoint                 endpoint(addr, static_cast<unsigned short>(mConfig.port));
    std::shared_ptr<ssl::context> sslCtx = mTlsBundle.has_value() ? mTlsBundle->sslContext : nullptr;

    try {
        mImpl->listener = std::make_shared<Listener>(mImpl->ioc, mImpl->workerPool, endpoint, sslCtx, *this);
        mImpl->listener->run();
    } catch (...) {
        mRunning.store(false);
        mImpl.reset();
        throw;
    }

    for (int i = 0; i < 2; ++i) {
        mImpl->ioThreads.emplace_back([iocPtr = &mImpl->ioc]() {
            try {
                iocPtr->run();
            } catch (...) {}
        });
    }
}

void EmbeddedBridgeServer::stop() {
    if (!mRunning.exchange(false)) return;

    {
        std::vector<std::shared_ptr<IWsSession>> sessions;
        {
            std::lock_guard lock(mWsMutex);
            sessions.assign(mWsSessions.begin(), mWsSessions.end());
            mWsSessions.clear();
        }
        for (auto& s : sessions) {
            if (s) s->close();
        }
    }

    if (mImpl) {
        if (mImpl->listener) {
            mImpl->listener->close();
            mImpl->listener.reset();
        }
        mImpl->ioc.stop();
        mImpl->workerPool.stop();
        for (auto& t : mImpl->ioThreads) {
            if (t.joinable()) t.join();
        }
        mImpl->workerPool.join();
        mImpl.reset();
    }
}

int EmbeddedBridgeServer::getConnectedClientCount() const {
    std::lock_guard lock(mWsMutex);
    return static_cast<int>(mWsSessions.size());
}

std::string EmbeddedBridgeServer::encodeWsEnvelope(std::string const& type, nlohmann::json const& data) {
    nlohmann::json envelope = {
        {"type", type},
        {"data", data},
    };
    return envelope.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace);
}

void EmbeddedBridgeServer::broadcastEvent(std::string const& type, nlohmann::json const& data) {
    std::vector<std::shared_ptr<IWsSession>> targets;
    {
        std::lock_guard lock(mWsMutex);
        if (mWsSessions.empty()) return;
        targets.assign(mWsSessions.begin(), mWsSessions.end());
    }

    bool const requiresConsolePerm = (type == "console_log");
    auto       payload             = std::make_shared<std::string>(encodeWsEnvelope(type, data));

    for (auto const& session : targets) {
        if (!session) continue;
        if (requiresConsolePerm && !RoleHelper::canReadConsole(session->authEntry().role)) {
            continue;
        }
        session->sendText(payload);
    }
}

void EmbeddedBridgeServer::registerWsSession(std::shared_ptr<IWsSession> const& session) {
    std::lock_guard lock(mWsMutex);
    mWsSessions.insert(session);
}

void EmbeddedBridgeServer::unregisterWsSession(std::shared_ptr<IWsSession> const& session) {
    std::lock_guard lock(mWsMutex);
    mWsSessions.erase(session);
}

void EmbeddedBridgeServer::sendHelloAsync(std::shared_ptr<IWsSession> const& session) {
    if (!mImpl || !mRunning.load()) return;
    net::post(mImpl->workerPool, [this, session]() {
        try {
            nlohmann::json overview = mMetricsService.buildOverview(mConfig, mEconomyService);
            overview["auth"]        = session->authEntry().toPublicAuthJson();

            nlohmann::json history = RoleHelper::canReadConsole(session->authEntry().role)
                                       ? mConsoleService.getHistory(120)
                                       : nlohmann::json::array();

            nlohmann::json hello = {
                {"pluginVersion", mPluginVersion                      },
                {"auth",          session->authEntry().toPublicAuthJson()},
                {"overview",      std::move(overview)                 },
                {"history",       std::move(history)                  },
            };
            auto payload = std::make_shared<std::string>(encodeWsEnvelope("hello", hello));
            session->sendText(std::move(payload));
        } catch (...) {}
    });
}

void EmbeddedBridgeServer::handleIncomingWsText(std::shared_ptr<IWsSession> const& session, std::string payload) {
    if (!mImpl || !mRunning.load()) return;
    net::post(mImpl->workerPool, [this, session, payload = std::move(payload)]() {
        try {
            auto obj = nlohmann::json::parse(payload);
            if (!obj.is_object()) return;
            std::string type = toLowerCopy(obj.value("type", ""));

            if (type == "ping") {
                auto pong = std::make_shared<std::string>(
                    encodeWsEnvelope("pong", {{"ts", nowEpochMs()}})
                );
                session->sendText(std::move(pong));
            } else if (type == "command" && obj.contains("command") && obj["command"].is_string()) {
                std::string cmd = obj["command"].get<std::string>();
                if (!RoleHelper::canExecuteConsole(session->authEntry().role)) {
                    auto ack = std::make_shared<std::string>(encodeWsEnvelope(
                        "command_ack",
                        {
                            {"command",  cmd                                   },
                            {"executed", false                                 },
                            {"error",    "权限不足：仅管理员密钥允许执行控制台指令"},
                        }
                    ));
                    session->sendText(std::move(ack));
                    return;
                }
                bool ok  = mConsoleService.dispatchCommand(cmd, mConfig.auditLog);
                auto ack = std::make_shared<std::string>(encodeWsEnvelope(
                    "command_ack",
                    {
                        {"command",  cmd},
                        {"executed", ok },
                    }
                ));
                session->sendText(std::move(ack));
            }
        } catch (...) {
            // 忽略畸形客户端 WS 消息
        }
    });
}

bool EmbeddedBridgeServer::isRateLimited(std::string const& remoteIp) {
    if (remoteIp.empty()) return false;
    std::lock_guard lock(mAuthMutex);
    auto            it = mAuthFailures.find(remoteIp);
    if (it == mAuthFailures.end()) return false;

    int64_t now = nowEpochMs();
    if (it->second.blockedUntilMs > now) return true;
    if ((now - it->second.windowStartMs) > kAuthWindowMs && it->second.blockedUntilMs <= now) {
        mAuthFailures.erase(it);
    }
    return false;
}

void EmbeddedBridgeServer::recordAuthFailure(std::string const& remoteIp) {
    if (remoteIp.empty()) return;
    std::lock_guard lock(mAuthMutex);
    int64_t         now = nowEpochMs();

    if (mAuthFailures.size() > kAuthTrackerPruneThreshold && (now - mLastAuthPruneMs) >= kAuthPruneIntervalMs) {
        mLastAuthPruneMs = now;
        for (auto it = mAuthFailures.begin(); it != mAuthFailures.end();) {
            if (it->second.blockedUntilMs <= now && (now - it->second.windowStartMs) > kAuthWindowMs) {
                it = mAuthFailures.erase(it);
            } else {
                ++it;
            }
        }
    }
    if (mAuthFailures.size() >= kAuthTrackerHardCap && !mAuthFailures.contains(remoteIp)) {
        return;
    }

    auto& tracker = mAuthFailures[remoteIp];
    if (tracker.windowStartMs == 0 || (now - tracker.windowStartMs) > kAuthWindowMs) {
        tracker.windowStartMs = now;
        tracker.failures      = 0;
    }
    ++tracker.failures;
    if (tracker.failures >= kMaxAuthFailures) {
        tracker.blockedUntilMs = now + kAuthBlockMs;
        tracker.failures       = 0;
    }
}

void EmbeddedBridgeServer::clearAuthFailure(std::string const& remoteIp) {
    if (remoteIp.empty()) return;
    std::lock_guard lock(mAuthMutex);
    mAuthFailures.erase(remoteIp);
}

} // namespace hailan
