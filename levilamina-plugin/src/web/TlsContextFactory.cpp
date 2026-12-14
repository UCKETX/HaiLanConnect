#include "web/TlsContextFactory.h"

#include <cstdio>
#include <fstream>
#include <iomanip>
#include <memory>
#include <sstream>
#include <stdexcept>

#include <openssl/bn.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/rand.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>

namespace hailan {

namespace {

std::string getOpenSslErrorString() {
    unsigned long err = ERR_get_error();
    if (err == 0) return "unknown OpenSSL error";
    char buf[256]{};
    ERR_error_string_n(err, buf, sizeof(buf));
    return std::string(buf);
}

struct BioDeleter {
    void operator()(BIO* p) const {
        if (p) BIO_free_all(p);
    }
};
struct EvpPkeyDeleter {
    void operator()(EVP_PKEY* p) const {
        if (p) EVP_PKEY_free(p);
    }
};
struct EvpPkeyCtxDeleter {
    void operator()(EVP_PKEY_CTX* p) const {
        if (p) EVP_PKEY_CTX_free(p);
    }
};
struct X509Deleter {
    void operator()(X509* p) const {
        if (p) X509_free(p);
    }
};
struct X509ExtDeleter {
    void operator()(X509_EXTENSION* p) const {
        if (p) X509_EXTENSION_free(p);
    }
};

void addX509Ext(X509* cert, int nid, char const* value) {
    X509V3_CTX ctx{};
    X509V3_set_ctx_nodb(&ctx);
    X509V3_set_ctx(&ctx, cert, cert, nullptr, nullptr, 0);
    std::unique_ptr<X509_EXTENSION, X509ExtDeleter> ext(
        X509V3_EXT_conf_nid(nullptr, &ctx, nid, const_cast<char*>(value))
    );
    if (!ext || X509_add_ext(cert, ext.get(), -1) != 1) {
        throw std::runtime_error("添加 X.509 扩展失败: " + getOpenSslErrorString());
    }
}

std::string readFileBytes(std::filesystem::path const& path) {
    std::ifstream ifs(path, std::ios::binary);
    if (!ifs.is_open()) {
        throw std::runtime_error("无法打开文件: " + path.string());
    }
    std::ostringstream oss;
    oss << ifs.rdbuf();
    return oss.str();
}

} // namespace

std::filesystem::path TlsContextFactory::resolvePath(
    std::filesystem::path const& baseDir,
    std::string const&           configured
) {
    std::filesystem::path p(configured);
    return p.is_absolute() ? p : (baseDir / p);
}

// 生成 10 年期 ECDSA P-256 自签名 PEM 证书与私钥
void TlsContextFactory::generateSelfSignedEcdsaCert(
    std::filesystem::path const& certOutPath,
    std::filesystem::path const& keyOutPath
) {
    if (certOutPath.has_parent_path()) {
        std::filesystem::create_directories(certOutPath.parent_path());
    }
    if (keyOutPath.has_parent_path()) {
        std::filesystem::create_directories(keyOutPath.parent_path());
    }

    std::unique_ptr<EVP_PKEY_CTX, EvpPkeyCtxDeleter> pctx(EVP_PKEY_CTX_new_id(EVP_PKEY_EC, nullptr));
    if (!pctx || EVP_PKEY_keygen_init(pctx.get()) <= 0
        || EVP_PKEY_CTX_set_ec_paramgen_curve_nid(pctx.get(), NID_X9_62_prime256v1) <= 0) {
        throw std::runtime_error("初始化 ECDSA P-256 密钥上下文失败: " + getOpenSslErrorString());
    }

    EVP_PKEY* rawKey = nullptr;
    if (EVP_PKEY_keygen(pctx.get(), &rawKey) <= 0 || !rawKey) {
        throw std::runtime_error("生成 ECDSA P-256 私钥失败: " + getOpenSslErrorString());
    }
    std::unique_ptr<EVP_PKEY, EvpPkeyDeleter> pkey(rawKey);

    std::unique_ptr<X509, X509Deleter> x509(X509_new());
    if (!x509) {
        throw std::runtime_error("创建 X509 结构失败");
    }

    X509_set_version(x509.get(), 2); // X.509 v3

    unsigned char serialBytes[16]{};
    if (RAND_bytes(serialBytes, sizeof(serialBytes)) != 1) {
        throw std::runtime_error("生成随机证书序列号失败");
    }
    serialBytes[0] &= 0x7F; // 保证正数序列号
    BIGNUM* bn = BN_bin2bn(serialBytes, sizeof(serialBytes), nullptr);
    if (!bn) {
        throw std::runtime_error("转换证书序列号失败");
    }
    BN_to_ASN1_INTEGER(bn, X509_get_serialNumber(x509.get()));
    BN_free(bn);

    // 有效期提前 1 小时生效，持续 10 年（3650 天）
    X509_gmtime_adj(X509_getm_notBefore(x509.get()), -3600L);
    X509_gmtime_adj(X509_getm_notAfter(x509.get()), 3650L * 24L * 3600L);

    X509_set_pubkey(x509.get(), pkey.get());

    X509_NAME* name = X509_get_subject_name(x509.get());
    X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC, reinterpret_cast<unsigned char const*>("HaiLanConnect"), -1, -1, 0);
    X509_NAME_add_entry_by_txt(name, "O", MBSTRING_ASC, reinterpret_cast<unsigned char const*>("HaiLanConnect"), -1, -1, 0);
    X509_NAME_add_entry_by_txt(name, "OU", MBSTRING_ASC, reinterpret_cast<unsigned char const*>("LeviLamina Bridge"), -1, -1, 0);
    X509_set_issuer_name(x509.get(), name);

    addX509Ext(x509.get(), NID_basic_constraints, "critical,CA:FALSE");
    addX509Ext(x509.get(), NID_key_usage, "critical,digitalSignature,keyEncipherment");
    addX509Ext(x509.get(), NID_ext_key_usage, "serverAuth");
    addX509Ext(x509.get(), NID_subject_alt_name, "DNS:localhost,IP:127.0.0.1");

    if (X509_sign(x509.get(), pkey.get(), EVP_sha256()) <= 0) {
        throw std::runtime_error("签名自签证书失败: " + getOpenSslErrorString());
    }

    // 序列化 PEM 并写入磁盘
    std::unique_ptr<BIO, BioDeleter> certBio(BIO_new(BIO_s_mem()));
    std::unique_ptr<BIO, BioDeleter> keyBio(BIO_new(BIO_s_mem()));
    if (!certBio || !keyBio) {
        throw std::runtime_error("创建内存 BIO 失败");
    }
    if (PEM_write_bio_X509(certBio.get(), x509.get()) != 1) {
        throw std::runtime_error("编码证书 PEM 失败: " + getOpenSslErrorString());
    }
    if (PEM_write_bio_PrivateKey(keyBio.get(), pkey.get(), nullptr, nullptr, 0, nullptr, nullptr) != 1) {
        throw std::runtime_error("编码私钥 PEM 失败: " + getOpenSslErrorString());
    }

    char* certPtr = nullptr;
    long  certLen = BIO_get_mem_data(certBio.get(), &certPtr);
    char* keyPtr  = nullptr;
    long  keyLen  = BIO_get_mem_data(keyBio.get(), &keyPtr);

    {
        std::ofstream certFs(certOutPath, std::ios::binary | std::ios::trunc);
        if (!certFs.is_open()) throw std::runtime_error("无法写入证书文件: " + certOutPath.string());
        certFs.write(certPtr, certLen);
    }
    {
        std::ofstream keyFs(keyOutPath, std::ios::binary | std::ios::trunc);
        if (!keyFs.is_open()) throw std::runtime_error("无法写入私钥文件: " + keyOutPath.string());
        keyFs.write(keyPtr, keyLen);
    }
}

std::string TlsContextFactory::computeCertificateSha256(std::filesystem::path const& certPemPath) {
    std::string pem = readFileBytes(certPemPath);
    std::unique_ptr<BIO, BioDeleter> bio(BIO_new_mem_buf(pem.data(), static_cast<int>(pem.size())));
    if (!bio) {
        throw std::runtime_error("创建证书 BIO 失败");
    }
    std::unique_ptr<X509, X509Deleter> cert(PEM_read_bio_X509(bio.get(), nullptr, nullptr, nullptr));
    if (!cert) {
        throw std::runtime_error("解析 X.509 证书失败: " + getOpenSslErrorString());
    }

    unsigned char digest[EVP_MAX_MD_SIZE]{};
    unsigned int  digestLen = 0;
    if (X509_digest(cert.get(), EVP_sha256(), digest, &digestLen) != 1) {
        throw std::runtime_error("计算证书 SHA-256 指纹失败: " + getOpenSslErrorString());
    }

    std::ostringstream oss;
    oss << std::uppercase << std::hex << std::setfill('0');
    for (unsigned int i = 0; i < digestLen; ++i) {
        if (i > 0) oss << ':';
        oss << std::setw(2) << static_cast<unsigned int>(digest[i]);
    }
    return oss.str();
}

TlsBundle TlsContextFactory::loadOrCreate(
    std::filesystem::path const& dataDir,
    BridgeConfig const&          config
) {
    std::filesystem::path certPath;
    std::filesystem::path keyPath;
    std::string           mode = config.tlsMode;

    if (mode == "custom") {
        certPath = resolvePath(dataDir, config.tlsCertPath);
        keyPath  = resolvePath(dataDir, config.tlsKeyPath);
        if (!std::filesystem::is_regular_file(certPath)) {
            throw std::runtime_error("未找到自定义证书链文件: " + certPath.string());
        }
        if (!std::filesystem::is_regular_file(keyPath)) {
            throw std::runtime_error("未找到自定义私钥文件: " + keyPath.string());
        }
    } else {
        mode     = "auto";
        certPath = resolvePath(dataDir, config.tlsAutoCertPath);
        keyPath  = resolvePath(dataDir, config.tlsAutoKeyPath);
        if (!std::filesystem::is_regular_file(certPath) || !std::filesystem::is_regular_file(keyPath)) {
            generateSelfSignedEcdsaCert(certPath, keyPath);
        }
    }

    auto ctx = std::make_shared<boost::asio::ssl::context>(boost::asio::ssl::context::tls_server);
    ctx->set_options(
        boost::asio::ssl::context::default_workarounds
        | boost::asio::ssl::context::no_sslv2
        | boost::asio::ssl::context::no_sslv3
        | boost::asio::ssl::context::no_tlsv1
        | boost::asio::ssl::context::no_tlsv1_1
        | boost::asio::ssl::context::single_dh_use
    );

    // 限制最低 TLS 1.2，支持 TLS 1.3
    SSL_CTX_set_min_proto_version(ctx->native_handle(), TLS1_2_VERSION);

    std::string certPem = readFileBytes(certPath);
    std::string keyPem  = readFileBytes(keyPath);

    ctx->use_certificate_chain(boost::asio::buffer(certPem.data(), certPem.size()));
    ctx->use_private_key(boost::asio::buffer(keyPem.data(), keyPem.size()), boost::asio::ssl::context::pem);

    std::string fingerprint = computeCertificateSha256(certPath);
    return TlsBundle{std::move(ctx), std::move(fingerprint), std::move(mode), std::move(certPath)};
}

} // namespace hailan
