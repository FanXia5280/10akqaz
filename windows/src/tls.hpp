#pragma once
#ifndef SECURITY_WIN32
#define SECURITY_WIN32
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <windows.h>
#include <security.h>
#include <schannel.h>
#include <wincrypt.h>
#include <cstdint>
#include <string>
#include <vector>
#include <functional>

namespace glassdrop {
// All credential/certificate material remains in the current user's DPAPI scope.
bool writeProtectedFile(const std::wstring& path, const std::vector<uint8_t>& plain, std::wstring& error);
bool readProtectedFile(const std::wstring& path, std::vector<uint8_t>& plain, std::wstring& error);
std::string sha256Bytes(const uint8_t* bytes, size_t length);
std::wstring windowsError(const wchar_t* operation, DWORD code = GetLastError());

class TlsContext {
public:
    TlsContext();
    ~TlsContext();
    TlsContext(const TlsContext&) = delete;
    TlsContext& operator=(const TlsContext&) = delete;
    bool initialize(const std::wstring& protectedPfxPath, std::wstring& error);
    CredHandle* credentials() { return &credentials_; }
    std::string fingerprint() const { return fingerprint_; }
private:
    CredHandle credentials_{};
    bool hasCredentials_ = false;
    HCERTSTORE store_ = nullptr;
    PCCERT_CONTEXT certificate_ = nullptr;
    std::string fingerprint_;
};

class TlsStream {
public:
    TlsStream(SOCKET socket, TlsContext& context);
    ~TlsStream();
    TlsStream(const TlsStream&) = delete;
    TlsStream& operator=(const TlsStream&) = delete;
    bool handshake();
    // Returns 0 on clean close, -1 on error, or the count of plaintext bytes.
    int read(uint8_t* output, size_t capacity);
    void setWriteGuard(std::function<bool()> guard) { writeGuard_ = std::move(guard); }
    bool write(const uint8_t* input, size_t length);
    bool write(const std::string& value) {
        return write(reinterpret_cast<const uint8_t*>(value.data()), value.size());
    }
private:
    bool receiveEncrypted();
    bool sendAll(const uint8_t* input, size_t length);
    SOCKET socket_;
    TlsContext& context_;
    CtxtHandle securityContext_{};
    bool hasContext_ = false;
    bool established_ = false;
    SecPkgContext_StreamSizes sizes_{};
    std::vector<uint8_t> encrypted_;
    std::vector<uint8_t> plaintext_;
    size_t plaintextOffset_ = 0;
    std::function<bool()> writeGuard_;
};
} // namespace glassdrop
