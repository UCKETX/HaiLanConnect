#pragma once

#include <filesystem>
#include <memory>
#include <string>

#include <boost/asio/ssl/context.hpp>

#include "config/BridgeConfig.h"

namespace hailan {

struct TlsBundle {
    std::shared_ptr<boost::asio::ssl::context> sslContext;
    std::string                                sha256Fingerprint;
    std::string                                mode;
    std::filesystem::path                      certPath;
};

class TlsContextFactory {
public:
    static TlsBundle loadOrCreate(
        std::filesystem::path const& dataDir,
        BridgeConfig const&          config
    );

    static std::string computeCertificateSha256(std::filesystem::path const& certPemPath);

private:
    static std::filesystem::path resolvePath(std::filesystem::path const& baseDir, std::string const& configured);
    static void                  generateSelfSignedEcdsaCert(
                         std::filesystem::path const& certOutPath,
                         std::filesystem::path const& keyOutPath
                     );
};

} // namespace hailan
