package com.hailan.connect.web;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.hailan.connect.config.BridgeConfig;
import com.hailan.connect.service.BanService;
import com.hailan.connect.service.ConsoleService;
import com.hailan.connect.service.EconomyService;
import com.hailan.connect.service.LuckPermsService;
import com.hailan.connect.service.SystemMetricsService;
import io.netty.bootstrap.ServerBootstrap;
import io.netty.buffer.ByteBuf;
import io.netty.buffer.Unpooled;
import io.netty.channel.Channel;
import io.netty.channel.ChannelFuture;
import io.netty.channel.ChannelFutureListener;
import io.netty.channel.ChannelHandlerContext;
import io.netty.channel.ChannelInitializer;
import io.netty.channel.ChannelOption;
import io.netty.channel.EventLoopGroup;
import io.netty.channel.SimpleChannelInboundHandler;
import io.netty.channel.nio.NioEventLoopGroup;
import io.netty.channel.socket.SocketChannel;
import io.netty.channel.socket.nio.NioServerSocketChannel;
import io.netty.handler.codec.http.DefaultFullHttpResponse;
import io.netty.handler.codec.http.FullHttpRequest;
import io.netty.handler.codec.http.FullHttpResponse;
import io.netty.handler.codec.http.HttpHeaderNames;
import io.netty.handler.codec.http.HttpHeaderValues;
import io.netty.handler.codec.http.HttpMethod;
import io.netty.handler.codec.http.HttpObjectAggregator;
import io.netty.handler.codec.http.HttpResponseStatus;
import io.netty.handler.codec.http.HttpServerCodec;
import io.netty.handler.codec.http.HttpUtil;
import io.netty.handler.codec.http.HttpVersion;
import io.netty.handler.codec.http.QueryStringDecoder;
import io.netty.handler.codec.http.websocketx.CloseWebSocketFrame;
import io.netty.handler.codec.http.websocketx.PingWebSocketFrame;
import io.netty.handler.codec.http.websocketx.PongWebSocketFrame;
import io.netty.handler.codec.http.websocketx.TextWebSocketFrame;
import io.netty.handler.codec.http.websocketx.WebSocketFrame;
import io.netty.handler.codec.http.websocketx.WebSocketServerHandshaker;
import io.netty.handler.codec.http.websocketx.WebSocketServerHandshakerFactory;
import io.netty.util.AttributeKey;
import io.netty.util.CharsetUtil;

import java.net.InetSocketAddress;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class EmbeddedBridgeServer {

    private static final AttributeKey<BridgeConfig.TokenEntry> ATTR_AUTH_ENTRY =
            AttributeKey.valueOf("hailan_auth_entry");

    private final String pluginVersion;
    private final BridgeConfig config;
    private final TlsContextFactory.TlsBundle tlsBundle;
    private final BridgeHttpHandler httpHandler;
    private final SystemMetricsService metricsService;
    private final ConsoleService consoleService;
    private final EconomyService economyService;
    private final LuckPermsService luckPermsService;
    private final BanService banService;

    private static final int MAX_AUTH_FAILURES = 10;
    private static final long AUTH_WINDOW_MS = 60_000L;
    private static final long AUTH_BLOCK_MS = 60_000L;
    private static final int AUTH_TRACKER_PRUNE_THRESHOLD = 2048;
    private static final int AUTH_TRACKER_HARD_CAP = 4096;
    private static final long AUTH_PRUNE_INTERVAL_MS = 5_000L;

    private final Set<Channel> wsChannels = ConcurrentHashMap.newKeySet();
    private final Map<String, AuthFailureTracker> authFailures = new ConcurrentHashMap<>();
    private volatile long lastAuthPruneMs = 0L;
    private final ExecutorService workerExecutor = Executors.newVirtualThreadPerTaskExecutor();

    private EventLoopGroup bossGroup;
    private EventLoopGroup workerGroup;
    private Channel serverChannel;

    public EmbeddedBridgeServer(
            String pluginVersion,
            BridgeConfig config,
            TlsContextFactory.TlsBundle tlsBundle,
            BridgeHttpHandler httpHandler,
            SystemMetricsService metricsService,
            ConsoleService consoleService,
            EconomyService economyService,
            LuckPermsService luckPermsService
    ) {
        this(pluginVersion, config, tlsBundle, httpHandler, metricsService, consoleService, economyService, luckPermsService, null);
    }

    public EmbeddedBridgeServer(
            String pluginVersion,
            BridgeConfig config,
            TlsContextFactory.TlsBundle tlsBundle,
            BridgeHttpHandler httpHandler,
            SystemMetricsService metricsService,
            ConsoleService consoleService,
            EconomyService economyService,
            LuckPermsService luckPermsService,
            BanService banService
    ) {
        this.pluginVersion = pluginVersion;
        this.config = config;
        this.tlsBundle = tlsBundle;
        this.httpHandler = httpHandler;
        this.metricsService = metricsService;
        this.consoleService = consoleService;
        this.economyService = economyService;
        this.luckPermsService = luckPermsService;
        this.banService = banService;
    }

    public void start() throws InterruptedException {
        start(config.getPort());
    }

    public void start(int portOverride) throws InterruptedException {
        bossGroup = new NioEventLoopGroup(1);
        workerGroup = new NioEventLoopGroup(2);

        ServerBootstrap bootstrap = new ServerBootstrap();
        bootstrap.group(bossGroup, workerGroup)
                .channel(NioServerSocketChannel.class)
                .childOption(ChannelOption.SO_KEEPALIVE, true)
                .childOption(ChannelOption.TCP_NODELAY, true)
                .childHandler(new ChannelInitializer<SocketChannel>() {
                    @Override
                    protected void initChannel(SocketChannel ch) {
                        if (tlsBundle != null) {
                            ch.pipeline().addLast("ssl", tlsBundle.sslContext().newHandler(ch.alloc()));
                        }
                        ch.pipeline()
                                .addLast("httpCodec", new HttpServerCodec())
                                .addLast("httpAggregator", new HttpObjectAggregator(2 * 1024 * 1024))
                                .addLast("bridgeRouter", new BridgeChannelHandler());
                    }
                });

        ChannelFuture bindFuture = bootstrap.bind(config.getBindHost(), portOverride).sync();
        this.serverChannel = bindFuture.channel();
    }

    public int getBoundPort() {
        if (serverChannel != null && serverChannel.localAddress() instanceof InetSocketAddress isa) {
            return isa.getPort();
        }
        return config.getPort();
    }

    public boolean isTlsActive() {
        return tlsBundle != null;
    }

    public void stop() {
        for (Channel ch : wsChannels) {
            if (ch.isActive()) {
                ch.writeAndFlush(new CloseWebSocketFrame()).addListener(ChannelFutureListener.CLOSE);
            }
        }
        wsChannels.clear();

        if (serverChannel != null) {
            try {
                serverChannel.close().syncUninterruptibly();
            } catch (Throwable ignored) {
            }
            serverChannel = null;
        }
        if (workerGroup != null) {
            workerGroup.shutdownGracefully();
            workerGroup = null;
        }
        if (bossGroup != null) {
            bossGroup.shutdownGracefully();
            bossGroup = null;
        }
        workerExecutor.shutdownNow();
    }

    public int getConnectedClientCount() {
        wsChannels.removeIf(ch -> !ch.isActive());
        return wsChannels.size();
    }

    public void broadcastEvent(String type, Object data) {
        if (wsChannels.isEmpty()) {
            return;
        }
        boolean requiresConsolePerm = "console_log".equals(type);
        String json = encodeWsEnvelope(type, data);
        for (Channel ch : wsChannels) {
            if (!ch.isActive()) {
                wsChannels.remove(ch);
                continue;
            }
            if (requiresConsolePerm) {
                BridgeConfig.TokenEntry entry = ch.attr(ATTR_AUTH_ENTRY).get();
                if (entry == null || !entry.role().canReadConsole()) {
                    continue;
                }
            }
            if (ch.isWritable()) {
                ch.writeAndFlush(new TextWebSocketFrame(json));
            }
        }
    }

    private String encodeWsEnvelope(String type, Object data) {
        Map<String, Object> envelope = new LinkedHashMap<>();
        envelope.put("type", type);
        envelope.put("data", data);
        return httpHandler.getGson().toJson(envelope);
    }

    private boolean isRateLimited(String remoteIp) {
        if (remoteIp == null || remoteIp.isEmpty()) {
            return false;
        }
        AuthFailureTracker tracker = authFailures.get(remoteIp);
        if (tracker == null) {
            return false;
        }
        long now = System.currentTimeMillis();
        synchronized (tracker) {
            if (tracker.blockedUntilMs > now) {
                return true;
            }
            if (now - tracker.windowStartMs > AUTH_WINDOW_MS && tracker.blockedUntilMs <= now) {
                authFailures.remove(remoteIp, tracker);
            }
            return false;
        }
    }

    private void recordAuthFailure(String remoteIp) {
        if (remoteIp == null || remoteIp.isEmpty()) {
            return;
        }
        long now = System.currentTimeMillis();
        if (authFailures.size() > AUTH_TRACKER_PRUNE_THRESHOLD
                && (now - lastAuthPruneMs) >= AUTH_PRUNE_INTERVAL_MS) {
            lastAuthPruneMs = now;
            authFailures.entrySet().removeIf(e -> {
                AuthFailureTracker t = e.getValue();
                synchronized (t) {
                    return t.blockedUntilMs <= now && (now - t.windowStartMs) > AUTH_WINDOW_MS;
                }
            });
        }
        if (authFailures.size() >= AUTH_TRACKER_HARD_CAP && !authFailures.containsKey(remoteIp)) {
            return;
        }
        AuthFailureTracker tracker = authFailures.computeIfAbsent(remoteIp, k -> new AuthFailureTracker(now));
        synchronized (tracker) {
            if (now - tracker.windowStartMs > AUTH_WINDOW_MS) {
                tracker.windowStartMs = now;
                tracker.failures = 0;
            }
            tracker.failures++;
            if (tracker.failures >= MAX_AUTH_FAILURES) {
                tracker.blockedUntilMs = now + AUTH_BLOCK_MS;
                tracker.failures = 0;
            }
        }
    }

    private void clearAuthFailure(String remoteIp) {
        if (remoteIp != null && !remoteIp.isEmpty()) {
            authFailures.remove(remoteIp);
        }
    }

    private static final class AuthFailureTracker {
        long windowStartMs;
        int failures;
        long blockedUntilMs;

        AuthFailureTracker(long windowStartMs) {
            this.windowStartMs = windowStartMs;
        }
    }

    private BridgeConfig.TokenEntry authenticate(FullHttpRequest req) {
        String provided = extractToken(req);
        return config.authenticate(provided);
    }

    /**
     * Strictly accepts credentials via HTTP headers only (`Authorization: Bearer` or `X-Api-Key`).
     * Query-string `?token=` is deliberately rejected so tokens never leak into proxy/access logs.
     */
    static String extractToken(FullHttpRequest req) {
        String authHeader = req.headers().get(HttpHeaderNames.AUTHORIZATION);
        if (authHeader != null && authHeader.regionMatches(true, 0, "Bearer ", 0, 7)) {
            String tok = authHeader.substring(7).trim();
            return tok.isEmpty() ? null : tok;
        }
        String apiKeyHeader = req.headers().get("X-Api-Key");
        if (apiKeyHeader != null && !apiKeyHeader.isBlank()) {
            return apiKeyHeader.trim();
        }
        return null;
    }

    private static String extractRemoteIp(ChannelHandlerContext ctx) {
        if (ctx.channel().remoteAddress() instanceof InetSocketAddress isa && isa.getAddress() != null) {
            return isa.getAddress().getHostAddress();
        }
        return "";
    }

    private void sendJsonResponse(ChannelHandlerContext ctx, ApiResponse apiResponse, boolean keepAlive) {
        String json = httpHandler.getGson().toJson(apiResponse);
        ByteBuf buf = Unpooled.copiedBuffer(json, CharsetUtil.UTF_8);
        HttpResponseStatus status = HttpResponseStatus.valueOf(apiResponse.getCode());
        FullHttpResponse response = new DefaultFullHttpResponse(HttpVersion.HTTP_1_1, status, buf);
        response.headers().set(HttpHeaderNames.CONTENT_TYPE, "application/json; charset=UTF-8");
        response.headers().setInt(HttpHeaderNames.CONTENT_LENGTH, buf.readableBytes());
        addCorsHeaders(response);

        if (keepAlive) {
            response.headers().set(HttpHeaderNames.CONNECTION, HttpHeaderValues.KEEP_ALIVE);
            ctx.writeAndFlush(response);
        } else {
            ctx.writeAndFlush(response).addListener(ChannelFutureListener.CLOSE);
        }
    }

    private static void addCorsHeaders(FullHttpResponse response) {
        response.headers().set(HttpHeaderNames.ACCESS_CONTROL_ALLOW_ORIGIN, "*");
        response.headers().set(HttpHeaderNames.ACCESS_CONTROL_ALLOW_METHODS, "GET, POST, OPTIONS");
        response.headers().set(HttpHeaderNames.ACCESS_CONTROL_ALLOW_HEADERS, "Authorization, Content-Type, X-Api-Key");
    }

    private final class BridgeChannelHandler extends SimpleChannelInboundHandler<Object> {

        private WebSocketServerHandshaker handshaker;

        @Override
        protected void channelRead0(ChannelHandlerContext ctx, Object msg) {
            if (msg instanceof FullHttpRequest req) {
                handleHttpRequest(ctx, req);
            } else if (msg instanceof WebSocketFrame frame) {
                handleWebSocketFrame(ctx, frame);
            }
        }

        private void handleHttpRequest(ChannelHandlerContext ctx, FullHttpRequest req) {
            if (!req.decoderResult().isSuccess()) {
                sendJsonResponse(ctx, ApiResponse.error(400, "无效的 HTTP 请求"), false);
                return;
            }

            // CORS preflight
            if (HttpMethod.OPTIONS.equals(req.method())) {
                FullHttpResponse resp = new DefaultFullHttpResponse(HttpVersion.HTTP_1_1, HttpResponseStatus.NO_CONTENT);
                resp.headers().setInt(HttpHeaderNames.CONTENT_LENGTH, 0);
                addCorsHeaders(resp);
                ctx.writeAndFlush(resp).addListener(ChannelFutureListener.CLOSE);
                return;
            }

            // IP whitelist check
            String remoteIp = extractRemoteIp(ctx);
            if (!config.isIpAllowed(remoteIp)) {
                sendJsonResponse(ctx, ApiResponse.error(403, "IP 不在白名单中: " + remoteIp), false);
                return;
            }

            QueryStringDecoder decoder = new QueryStringDecoder(req.uri());
            String path = decoder.path();
            Map<String, List<String>> query = decoder.parameters();

            // WebSocket upgrade on /ws
            String upgrade = req.headers().get(HttpHeaderNames.UPGRADE);
            if ("/ws".equals(path) && upgrade != null && "websocket".equalsIgnoreCase(upgrade.trim())) {
                if (isRateLimited(remoteIp)) {
                    sendJsonResponse(ctx, ApiResponse.error(429, "认证失败次数过多，请稍后再试"), false);
                    return;
                }
                BridgeConfig.TokenEntry authEntry = authenticate(req);
                if (authEntry == null) {
                    recordAuthFailure(remoteIp);
                    sendJsonResponse(ctx, ApiResponse.error(401, "WebSocket 鉴权失败：认证密钥无效（仅支持请求头鉴权）"), false);
                    return;
                }
                clearAuthFailure(remoteIp);
                String host = req.headers().get(HttpHeaderNames.HOST);
                String wsScheme = tlsBundle != null ? "wss://" : "ws://";
                String wsUrl = wsScheme + (host != null ? host : "localhost") + req.uri();
                WebSocketServerHandshakerFactory wsFactory = new WebSocketServerHandshakerFactory(wsUrl, null, true, 1024 * 1024);
                handshaker = wsFactory.newHandshaker(req);
                if (handshaker == null) {
                    WebSocketServerHandshakerFactory.sendUnsupportedVersionResponse(ctx.channel());
                    return;
                }
                handshaker.handshake(ctx.channel(), req).addListener((ChannelFutureListener) future -> {
                    if (future.isSuccess()) {
                        ctx.channel().attr(ATTR_AUTH_ENTRY).set(authEntry);
                        wsChannels.add(ctx.channel());
                        workerExecutor.execute(() -> {
                            try {
                                Map<String, Object> overview = new LinkedHashMap<>(
                                        metricsService.buildOverview(config, economyService, luckPermsService, banService)
                                );
                                overview.put("auth", authEntry.toPublicAuthMap());

                                Map<String, Object> hello = new LinkedHashMap<>();
                                hello.put("pluginVersion", pluginVersion);
                                hello.put("auth", authEntry.toPublicAuthMap());
                                hello.put("overview", overview);
                                hello.put("history", authEntry.role().canReadConsole()
                                        ? consoleService.getHistory(120)
                                        : List.of());
                                if (ctx.channel().isActive()) {
                                    ctx.channel().writeAndFlush(new TextWebSocketFrame(encodeWsEnvelope("hello", hello)));
                                }
                            } catch (Throwable ignored) {
                            }
                        });
                    }
                });
                return;
            }

            boolean keepAlive = HttpUtil.isKeepAlive(req);
            BridgeConfig.TokenEntry authEntry = null;

            // Public /api/ping does not require token; all other endpoints require header token
            if (!"/api/ping".equals(path)) {
                if (isRateLimited(remoteIp)) {
                    sendJsonResponse(ctx, ApiResponse.error(429, "认证失败次数过多，请稍后再试"), false);
                    return;
                }
                authEntry = authenticate(req);
                if (authEntry == null) {
                    recordAuthFailure(remoteIp);
                    sendJsonResponse(ctx, ApiResponse.error(401, "未授权访问：请检查认证密钥是否正确（仅支持请求头鉴权）"), false);
                    return;
                }
                clearAuthFailure(remoteIp);
            }

            String method = req.method().name();
            String body = req.content().toString(CharsetUtil.UTF_8);
            final BridgeConfig.TokenEntry finalAuth = authEntry;

            // Offload business logic so Netty EventLoop never blocks on Paper main-thread sync calls
            workerExecutor.execute(() -> {
                ApiResponse apiResponse = httpHandler.handle(method, path, query, body, finalAuth);
                ctx.executor().execute(() -> {
                    if (ctx.channel().isActive()) {
                        sendJsonResponse(ctx, apiResponse, keepAlive);
                    }
                });
            });
        }

        private void handleWebSocketFrame(ChannelHandlerContext ctx, WebSocketFrame frame) {
            if (frame instanceof CloseWebSocketFrame closeFrame) {
                wsChannels.remove(ctx.channel());
                if (handshaker != null) {
                    handshaker.close(ctx.channel(), closeFrame.retain());
                } else {
                    ctx.close();
                }
                return;
            }
            if (frame instanceof PingWebSocketFrame pingFrame) {
                ctx.writeAndFlush(new PongWebSocketFrame(pingFrame.content().retain()));
                return;
            }
            if (frame instanceof TextWebSocketFrame textFrame) {
                String payload = textFrame.text();
                workerExecutor.execute(() -> handleIncomingWsMessage(ctx.channel(), payload));
            }
        }

        private void handleIncomingWsMessage(Channel channel, String payload) {
            try {
                JsonElement el = JsonParser.parseString(payload);
                if (el == null || !el.isJsonObject()) {
                    return;
                }
                JsonObject obj = el.getAsJsonObject();
                String type = obj.has("type") ? obj.get("type").getAsString() : "";
                if ("ping".equalsIgnoreCase(type)) {
                    if (channel.isActive()) {
                        channel.writeAndFlush(new TextWebSocketFrame(
                                encodeWsEnvelope("pong", Map.of("ts", System.currentTimeMillis()))
                        ));
                    }
                } else if ("command".equalsIgnoreCase(type) && obj.has("command")) {
                    String cmd = obj.get("command").getAsString();
                    BridgeConfig.TokenEntry auth = channel.attr(ATTR_AUTH_ENTRY).get();
                    if (auth == null || !auth.role().canExecuteConsole()) {
                        if (channel.isActive()) {
                            Map<String, Object> ack = new LinkedHashMap<>();
                            ack.put("command", cmd);
                            ack.put("executed", false);
                            ack.put("error", "权限不足：仅管理员密钥允许执行控制台指令");
                            channel.writeAndFlush(new TextWebSocketFrame(encodeWsEnvelope("command_ack", ack)));
                        }
                        return;
                    }
                    boolean ok = consoleService.dispatchCommand(cmd, config.isAuditLog());
                    if (channel.isActive()) {
                        channel.writeAndFlush(new TextWebSocketFrame(
                                encodeWsEnvelope("command_ack", Map.of("command", cmd, "executed", ok))
                        ));
                    }
                }
            } catch (Throwable ignored) {
                // Ignore malformed client WS messages
            }
        }

        @Override
        public void channelInactive(ChannelHandlerContext ctx) throws Exception {
            wsChannels.remove(ctx.channel());
            super.channelInactive(ctx);
        }

        @Override
        public void exceptionCaught(ChannelHandlerContext ctx, Throwable cause) {
            wsChannels.remove(ctx.channel());
            ctx.close();
        }
    }
}
