#include "tls.hpp"
#include "core.hpp"
#include <bcrypt.h>
#include <algorithm>
#include <cstring>
#include <limits>

#ifndef PKCS12_NO_PERSIST_KEY
#define PKCS12_NO_PERSIST_KEY 0x00008000
#endif
#ifndef SP_PROT_TLS1_3_SERVER
#define SP_PROT_TLS1_3_SERVER 0x00001000
#endif

namespace glassdrop {
std::wstring windowsError(const wchar_t* operation, DWORD code) {
    wchar_t* message = nullptr;
    FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS,
                   nullptr, code, 0, reinterpret_cast<wchar_t*>(&message), 0, nullptr);
    std::wstring result(operation);
    result += L" (" + std::to_wstring(code) + L")";
    if (message) { result += L": "; result += message; LocalFree(message); }
    return result;
}

std::string sha256Bytes(const uint8_t* bytes, size_t length) {
    BCRYPT_ALG_HANDLE algorithm = nullptr;
    BCRYPT_HASH_HANDLE hash = nullptr;
    DWORD objectSize = 0, returned = 0;
    std::vector<uint8_t> object;
    uint8_t digest[32]{};
    bool ok = BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0;
    if (ok) ok = BCryptGetProperty(algorithm, BCRYPT_OBJECT_LENGTH, reinterpret_cast<PUCHAR>(&objectSize),
                                   sizeof(objectSize), &returned, 0) == 0;
    if (ok) { object.resize(objectSize); ok = BCryptCreateHash(algorithm, &hash, object.data(), objectSize, nullptr, 0, 0) == 0; }
    size_t offset = 0;
    while (ok && offset < length) {
        ULONG chunk = static_cast<ULONG>(std::min<size_t>(length - offset, 1024 * 1024));
        ok = BCryptHashData(hash, const_cast<PUCHAR>(bytes + offset), chunk, 0) == 0;
        offset += chunk;
    }
    if (ok) ok = BCryptFinishHash(hash, digest, sizeof(digest), 0) == 0;
    if (hash) BCryptDestroyHash(hash);
    if (algorithm) BCryptCloseAlgorithmProvider(algorithm, 0);
    if (!ok) return {};
    static const char* hex = "0123456789abcdef";
    std::string output(64, '0');
    for (size_t i = 0; i < 32; ++i) { output[2 * i] = hex[digest[i] >> 4]; output[2 * i + 1] = hex[digest[i] & 15]; }
    return output;
}

static bool writeAtomic(const std::wstring& path, const uint8_t* bytes, DWORD count, std::wstring& error) {
    // path is the caller's normalized private application-data filename, not remote input.
    const std::wstring temporary = path + L".tmp";
    HANDLE file = CreateFileW(temporary.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                              FILE_ATTRIBUTE_NORMAL | FILE_FLAG_WRITE_THROUGH, nullptr);
    if (file == INVALID_HANDLE_VALUE) { error = windowsError(L"无法写入应用凭据"); return false; }
    DWORD written = 0;
    bool ok = WriteFile(file, bytes, count, &written, nullptr) && written == count && FlushFileBuffers(file);
    DWORD code = GetLastError();
    CloseHandle(file);
    if (ok) { ok = MoveFileExW(temporary.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != FALSE; code = GetLastError(); }
    if (!ok) { DeleteFileW(temporary.c_str()); error = windowsError(L"无法保存应用凭据", code); }
    return ok;
}

bool writeProtectedFile(const std::wstring& path, const std::vector<uint8_t>& plain, std::wstring& error) {
    if (plain.size() > std::numeric_limits<DWORD>::max()) { error = L"凭据文件过大"; return false; }
    DATA_BLOB input{ static_cast<DWORD>(plain.size()), const_cast<BYTE*>(plain.data()) }, output{};
    if (!CryptProtectData(&input, L"GlassDrop local credentials", nullptr, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &output)) {
        error = windowsError(L"DPAPI 加密失败"); return false;
    }
    bool ok = writeAtomic(path, output.pbData, output.cbData, error);
    SecureZeroMemory(output.pbData, output.cbData);
    LocalFree(output.pbData);
    return ok;
}

bool readProtectedFile(const std::wstring& path, std::vector<uint8_t>& plain, std::wstring& error) {
    HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                              FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) { error = windowsError(L"无法读取应用凭据"); return false; }
    LARGE_INTEGER size{};
    bool ok = GetFileSizeEx(file, &size) && size.QuadPart > 0 && size.QuadPart <= 16 * 1024 * 1024;
    std::vector<uint8_t> protectedBytes;
    if (ok) { protectedBytes.resize(static_cast<size_t>(size.QuadPart)); DWORD read = 0;
        ok = ReadFile(file, protectedBytes.data(), static_cast<DWORD>(protectedBytes.size()), &read, nullptr) && read == protectedBytes.size(); }
    DWORD code = GetLastError();
    CloseHandle(file);
    if (!ok) { error = windowsError(L"应用凭据文件损坏", code); return false; }
    DATA_BLOB input{ static_cast<DWORD>(protectedBytes.size()), protectedBytes.data() }, output{};
    if (!CryptUnprotectData(&input, nullptr, nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &output)) {
        error = windowsError(L"DPAPI 解密失败（请使用创建此文件的 Windows 用户）"); return false;
    }
    plain.assign(output.pbData, output.pbData + output.cbData);
    SecureZeroMemory(output.pbData, output.cbData);
    LocalFree(output.pbData);
    return true;
}

static bool createPfx(std::vector<uint8_t>& pfx, std::wstring& error) {
    HCRYPTPROV provider = 0;
    HCRYPTKEY key = 0;
    PCCERT_CONTEXT certificate = nullptr;
    HCERTSTORE memoryStore = nullptr;
    std::wstring container = L"GlassDrop temporary TLS " + utf8ToWide(randomHex(16));
    if (container.size() < 30) { error = L"系统安全随机数生成失败"; return false; }
    auto cleanup = [&] {
        if (memoryStore) CertCloseStore(memoryStore, 0);
        if (certificate) CertFreeCertificateContext(certificate);
        if (key) CryptDestroyKey(key);
        if (provider) CryptReleaseContext(provider, 0);
        HCRYPTPROV unused = 0;
        CryptAcquireContextW(&unused, container.c_str(), MS_ENH_RSA_AES_PROV_W, PROV_RSA_AES, CRYPT_DELETEKEYSET);
    };
    if (!CryptAcquireContextW(&provider, container.c_str(), MS_ENH_RSA_AES_PROV_W, PROV_RSA_AES, CRYPT_NEWKEYSET)) {
        error = windowsError(L"无法创建 TLS 私钥容器"); cleanup(); return false;
    }
    if (!CryptGenKey(provider, AT_KEYEXCHANGE, (2048u << 16) | CRYPT_EXPORTABLE, &key)) {
        error = windowsError(L"无法创建 RSA-2048 TLS 私钥"); cleanup(); return false;
    }
    DWORD encodedSize = 0;
    if (!CertStrToNameW(X509_ASN_ENCODING, L"CN=GlassDrop Local", CERT_X500_NAME_STR, nullptr, nullptr, &encodedSize, nullptr)) {
        error = windowsError(L"无法编码 TLS 证书名称"); cleanup(); return false;
    }
    std::vector<uint8_t> encoded(encodedSize);
    if (!CertStrToNameW(X509_ASN_ENCODING, L"CN=GlassDrop Local", CERT_X500_NAME_STR, nullptr, encoded.data(), &encodedSize, nullptr)) {
        error = windowsError(L"无法编码 TLS 证书名称"); cleanup(); return false;
    }
    CERT_NAME_BLOB subject{ encodedSize, encoded.data() };
    CRYPT_KEY_PROV_INFO providerInfo{};
    providerInfo.pwszContainerName = const_cast<wchar_t*>(container.c_str());
    providerInfo.pwszProvName = const_cast<wchar_t*>(MS_ENH_RSA_AES_PROV_W);
    providerInfo.dwProvType = PROV_RSA_AES;
    providerInfo.dwKeySpec = AT_KEYEXCHANGE;
    CRYPT_ALGORITHM_IDENTIFIER signature{};
    signature.pszObjId = const_cast<char*>(szOID_RSA_SHA256RSA);
    SYSTEMTIME begins{}, ends{};
    GetSystemTime(&begins); ends = begins; ends.wYear += 10;
    if (begins.wMonth == 2 && begins.wDay == 29) ends.wDay = 28;
    certificate = CertCreateSelfSignCertificate(provider, &subject, 0, &providerInfo, &signature, &begins, &ends, nullptr);
    if (!certificate) { error = windowsError(L"无法创建 SHA-256 TLS 证书"); cleanup(); return false; }
    memoryStore = CertOpenStore(CERT_STORE_PROV_MEMORY, 0, 0, 0, nullptr);
    if (!memoryStore || !CertAddCertificateContextToStore(memoryStore, certificate, CERT_STORE_ADD_ALWAYS, nullptr)) {
        error = windowsError(L"无法准备 TLS 证书"); cleanup(); return false;
    }
    CRYPT_DATA_BLOB exported{};
    DWORD flags = EXPORT_PRIVATE_KEYS | REPORT_NO_PRIVATE_KEY | REPORT_NOT_ABLE_TO_EXPORT_PRIVATE_KEY;
    if (!PFXExportCertStoreEx(memoryStore, &exported, L"", nullptr, flags)) {
        error = windowsError(L"无法导出 TLS 凭据"); cleanup(); return false;
    }
    pfx.resize(exported.cbData); exported.pbData = pfx.data();
    bool ok = PFXExportCertStoreEx(memoryStore, &exported, L"", nullptr, flags) != FALSE;
    if (!ok) error = windowsError(L"无法导出 TLS 凭据");
    cleanup();
    return ok;
}

TlsContext::TlsContext() = default;
TlsContext::~TlsContext() {
    if (hasCredentials_) FreeCredentialsHandle(&credentials_);
    if (certificate_) CertFreeCertificateContext(certificate_);
    if (store_) CertCloseStore(store_, 0);
}

bool TlsContext::initialize(const std::wstring& protectedPfxPath, std::wstring& error) {
    if (hasCredentials_) { FreeCredentialsHandle(&credentials_); hasCredentials_ = false; }
    if (certificate_) { CertFreeCertificateContext(certificate_); certificate_ = nullptr; }
    if (store_) { CertCloseStore(store_, 0); store_ = nullptr; }
    fingerprint_.clear();
    std::vector<uint8_t> pfx;
    DWORD attributes = GetFileAttributesW(protectedPfxPath.c_str());
    if (attributes != INVALID_FILE_ATTRIBUTES) {
        if (!readProtectedFile(protectedPfxPath, pfx, error)) return false;
    } else {
        if (!createPfx(pfx, error) || !writeProtectedFile(protectedPfxPath, pfx, error)) {
            if (!pfx.empty()) SecureZeroMemory(pfx.data(), pfx.size());
            return false;
        }
    }
    CRYPT_DATA_BLOB blob{ static_cast<DWORD>(pfx.size()), pfx.data() };
    // Schannel cannot acquire this imported RSA key with PKCS12_NO_PERSIST_KEY
    // (SEC_E_NO_CREDENTIALS). The CNG key lives in the current user's protected
    // key store; the portable PFX remains encrypted with that user's DPAPI.
    store_ = PFXImportCertStore(&blob, L"", PKCS12_PREFER_CNG_KSP | CRYPT_USER_KEYSET);
    SecureZeroMemory(pfx.data(), pfx.size());
    if (!store_) { error = windowsError(L"无法加载 TLS 凭据"); return false; }
    certificate_ = CertEnumCertificatesInStore(store_, nullptr);
    if (!certificate_) { error = windowsError(L"TLS 凭据缺少证书"); return false; }
    fingerprint_ = sha256Bytes(certificate_->pbCertEncoded, certificate_->cbCertEncoded);
    if (fingerprint_.size() != 64) { error = L"无法计算 TLS 证书 SHA-256 指纹"; return false; }
    SCHANNEL_CRED settings{};
    settings.dwVersion = SCHANNEL_CRED_VERSION;
    settings.cCreds = 1;
    settings.paCred = &certificate_;
    settings.grbitEnabledProtocols = SP_PROT_TLS1_2_SERVER | SP_PROT_TLS1_3_SERVER;
    settings.dwMinimumCipherStrength = 128;
    settings.dwFlags = SCH_CRED_NO_SYSTEM_MAPPER;
    TimeStamp expiry{};
    SECURITY_STATUS status = AcquireCredentialsHandleW(nullptr, const_cast<wchar_t*>(UNISP_NAME_W), SECPKG_CRED_INBOUND,
                    nullptr, &settings, nullptr, nullptr, &credentials_, &expiry);
    if (status != SEC_E_OK) {
        settings.grbitEnabledProtocols = SP_PROT_TLS1_2_SERVER;
        status = AcquireCredentialsHandleW(nullptr, const_cast<wchar_t*>(UNISP_NAME_W), SECPKG_CRED_INBOUND,
                    nullptr, &settings, nullptr, nullptr, &credentials_, &expiry);
    }
    if (status != SEC_E_OK) { error = windowsError(L"Schannel 无法加载 TLS 私钥", static_cast<DWORD>(status)); return false; }
    hasCredentials_ = true;
    return true;
}

TlsStream::TlsStream(SOCKET socket, TlsContext& context) : socket_(socket), context_(context) { encrypted_.reserve(65536); }
TlsStream::~TlsStream() { if (hasContext_) DeleteSecurityContext(&securityContext_); }

bool TlsStream::sendAll(const uint8_t* input, size_t length) {
    size_t offset = 0;
    while (offset < length) {
        if (writeGuard_ && !writeGuard_()) return false;
        int count = send(socket_, reinterpret_cast<const char*>(input + offset),
                         static_cast<int>(std::min<size_t>(length - offset, 64 * 1024)), 0);
        if (count <= 0) return false;
        offset += static_cast<size_t>(count);
    }
    return true;
}
bool TlsStream::receiveEncrypted() {
    if (encrypted_.size() >= 256 * 1024) return false;
    uint8_t buffer[16384];
    int count = recv(socket_, reinterpret_cast<char*>(buffer), sizeof(buffer), 0);
    if (count <= 0) return false;
    encrypted_.insert(encrypted_.end(), buffer, buffer + count);
    return true;
}

bool TlsStream::handshake() {
    constexpr ULONG flags = ASC_REQ_ALLOCATE_MEMORY | ASC_REQ_CONFIDENTIALITY | ASC_REQ_REPLAY_DETECT |
                             ASC_REQ_SEQUENCE_DETECT | ASC_REQ_STREAM;
    for (unsigned iteration = 0; iteration < 128; ++iteration) {
        if (encrypted_.empty() && !receiveEncrypted()) return false;
        SecBuffer inputBuffers[2]{};
        inputBuffers[0].BufferType = SECBUFFER_TOKEN;
        inputBuffers[0].cbBuffer = static_cast<ULONG>(encrypted_.size());
        inputBuffers[0].pvBuffer = encrypted_.data();
        inputBuffers[1].BufferType = SECBUFFER_EMPTY;
        SecBufferDesc input{ SECBUFFER_VERSION, 2, inputBuffers };
        SecBuffer outputBuffer{}; outputBuffer.BufferType = SECBUFFER_TOKEN;
        SecBufferDesc output{ SECBUFFER_VERSION, 1, &outputBuffer };
        ULONG attributes = 0; TimeStamp expiry{};
        SECURITY_STATUS status = AcceptSecurityContext(context_.credentials(), hasContext_ ? &securityContext_ : nullptr,
                            &input, flags, SECURITY_NATIVE_DREP, &securityContext_, &output, &attributes, &expiry);
        if (status == SEC_E_OK || status == SEC_I_CONTINUE_NEEDED || status == SEC_I_COMPLETE_NEEDED || status == SEC_I_COMPLETE_AND_CONTINUE)
            hasContext_ = true;
        if (status == SEC_I_COMPLETE_NEEDED || status == SEC_I_COMPLETE_AND_CONTINUE) {
            SECURITY_STATUS completed = CompleteAuthToken(&securityContext_, &output);
            if (completed != SEC_E_OK) status = completed;
            else status = status == SEC_I_COMPLETE_NEEDED ? SEC_E_OK : SEC_I_CONTINUE_NEEDED;
        }
        bool sent = true;
        if (outputBuffer.cbBuffer && outputBuffer.pvBuffer) sent = sendAll(reinterpret_cast<uint8_t*>(outputBuffer.pvBuffer), outputBuffer.cbBuffer);
        if (outputBuffer.pvBuffer) FreeContextBuffer(outputBuffer.pvBuffer);
        if (!sent) return false;
        if (status == SEC_E_INCOMPLETE_MESSAGE) { if (!receiveEncrypted()) return false; continue; }
        if (status != SEC_E_OK && status != SEC_I_CONTINUE_NEEDED) return false;
        if (inputBuffers[1].BufferType == SECBUFFER_EXTRA && inputBuffers[1].cbBuffer <= encrypted_.size()) {
            size_t extra = inputBuffers[1].cbBuffer;
            std::memmove(encrypted_.data(), encrypted_.data() + encrypted_.size() - extra, extra);
            encrypted_.resize(extra);
        } else encrypted_.clear();
        if (status == SEC_E_OK) {
            if (QueryContextAttributesW(&securityContext_, SECPKG_ATTR_STREAM_SIZES, &sizes_) != SEC_E_OK) return false;
            established_ = true;
            return true;
        }
    }
    return false;
}

int TlsStream::read(uint8_t* output, size_t capacity) {
    if (!established_ || capacity == 0) return -1;
    for (;;) {
        if (plaintextOffset_ < plaintext_.size()) {
            size_t count = std::min(capacity, plaintext_.size() - plaintextOffset_);
            std::memcpy(output, plaintext_.data() + plaintextOffset_, count);
            plaintextOffset_ += count;
            return static_cast<int>(count);
        }
        plaintext_.clear(); plaintextOffset_ = 0;
        if (encrypted_.empty() && !receiveEncrypted()) return 0;
        SecBuffer buffers[4]{};
        buffers[0].BufferType = SECBUFFER_DATA; buffers[0].pvBuffer = encrypted_.data();
        buffers[0].cbBuffer = static_cast<ULONG>(encrypted_.size());
        for (int i = 1; i < 4; ++i) buffers[i].BufferType = SECBUFFER_EMPTY;
        SecBufferDesc descriptor{ SECBUFFER_VERSION, 4, buffers };
        SECURITY_STATUS status = DecryptMessage(&securityContext_, &descriptor, 0, nullptr);
        if (status == SEC_E_INCOMPLETE_MESSAGE) { if (!receiveEncrypted()) return -1; continue; }
        if (status == SEC_I_CONTEXT_EXPIRED) return 0;
        if (status != SEC_E_OK) return -1; // Never accept renegotiation or unauthenticated plaintext.
        size_t extra = 0;
        for (const auto& buffer : buffers) {
            if (buffer.BufferType == SECBUFFER_DATA && buffer.cbBuffer) {
                auto data = reinterpret_cast<const uint8_t*>(buffer.pvBuffer);
                plaintext_.insert(plaintext_.end(), data, data + buffer.cbBuffer);
            } else if (buffer.BufferType == SECBUFFER_EXTRA) extra = buffer.cbBuffer;
        }
        if (extra > encrypted_.size()) return -1;
        if (extra) { std::memmove(encrypted_.data(), encrypted_.data() + encrypted_.size() - extra, extra); encrypted_.resize(extra); }
        else encrypted_.clear();
    }
}

bool TlsStream::write(const uint8_t* input, size_t length) {
    if (!established_) return false;
    size_t offset = 0;
    while (offset < length) {
        if (writeGuard_ && !writeGuard_()) return false;
        size_t count = std::min<size_t>(sizes_.cbMaximumMessage, length - offset);
        std::vector<uint8_t> record(sizes_.cbHeader + count + sizes_.cbTrailer);
        std::memcpy(record.data() + sizes_.cbHeader, input + offset, count);
        SecBuffer buffers[4]{};
        buffers[0].BufferType = SECBUFFER_STREAM_HEADER; buffers[0].pvBuffer = record.data(); buffers[0].cbBuffer = sizes_.cbHeader;
        buffers[1].BufferType = SECBUFFER_DATA; buffers[1].pvBuffer = record.data() + sizes_.cbHeader; buffers[1].cbBuffer = static_cast<ULONG>(count);
        buffers[2].BufferType = SECBUFFER_STREAM_TRAILER; buffers[2].pvBuffer = record.data() + sizes_.cbHeader + count; buffers[2].cbBuffer = sizes_.cbTrailer;
        buffers[3].BufferType = SECBUFFER_EMPTY;
        SecBufferDesc descriptor{ SECBUFFER_VERSION, 4, buffers };
        if (EncryptMessage(&securityContext_, 0, &descriptor, 0) != SEC_E_OK) return false;
        size_t encryptedCount = buffers[0].cbBuffer + buffers[1].cbBuffer + buffers[2].cbBuffer;
        if (!sendAll(record.data(), encryptedCount)) return false;
        offset += count;
    }
    return true;
}
} // namespace glassdrop
