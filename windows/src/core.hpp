#pragma once
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace glassdrop {
struct Transfer {
    std::string id;
    std::wstring name;
    std::wstring path;
    std::string sha256;
    std::string state; // preparing, ready, transferring, completed, cancelled, error
    std::string error;
    uint64_t size = 0;
    uint64_t bytes = 0;
    bool incoming = false;
};
struct Device {
    std::string id;
    std::wstring name;
    std::string lastAddress;
};
struct PairRequest {
    std::string id;
    std::wstring name;
    std::string address;
};
struct Snapshot {
    bool running = false;
    uint16_t port = 39875;
    std::wstring deviceName;
    std::wstring receiveDirectory;
    std::string deviceId;
    std::string certificateSha256;
    std::string pairingCode;
    int pairingSecondsRemaining = 0;
    std::vector<std::string> addresses;
    std::vector<Device> devices;
    std::vector<PairRequest> pairingRequests;
    std::vector<Transfer> outgoing;
    std::vector<Transfer> incoming;
    std::wstring status;
    std::wstring error;
};
class Engine {
public:
    Engine();
    ~Engine();
    Engine(const Engine&) = delete;
    Engine& operator=(const Engine&) = delete;
    bool start(uint16_t port = 39875, const std::wstring& receiveDirectory = L"",
               const std::wstring& dataDirectory = L"");
    void stop();
    Snapshot snapshot() const;
    void addFiles(const std::vector<std::wstring>& paths);
    void cancelTransfer(const std::string& id);
    void resolvePairing(const std::string& id, bool approved);
    void regeneratePairingCode();
    void forgetAllDevices();
    bool setReceiveDirectory(const std::wstring& path);
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
std::wstring utf8ToWide(const std::string& value);
std::string wideToUtf8(const std::wstring& value);
std::string sha256File(const std::wstring& path);
std::string randomHex(size_t bytes);
} // namespace glassdrop
