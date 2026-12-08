#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include "core.hpp"
#include "tls.hpp"
#include "../third_party/minijson.hpp"
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <windows.h>
#include <bcrypt.h>
#include <shlobj.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <sstream>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "bcrypt.lib")

namespace glassdrop {
namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;
using SysClock = std::chrono::system_clock;

static std::string lower(std::string s) { for (char& c : s) if (c >= 'A' && c <= 'Z') c = static_cast<char>(c + 32); return s; }
static std::string trim(std::string s) {
    size_t a = 0, b = s.size();
    while (a < b && (s[a] == ' ' || s[a] == '\t')) ++a;
    while (b > a && (s[b - 1] == ' ' || s[b - 1] == '\t')) --b;
    return s.substr(a, b - a);
}
static bool hex64(const std::string& s) {
    if (s.size() != 64) return false;
    for (char c : s) if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) return false;
    return true;
}
static bool hexNumber(const std::string& s, uint64_t& out) {
    if (s.empty()) return false; uint64_t n = 0;
    for (char c : s) { if (c < '0' || c > '9') return false; unsigned d = static_cast<unsigned>(c - '0'); if (n > (UINT64_MAX - d) / 10) return false; n = n * 10 + d; }
    out = n; return true;
}

std::wstring utf8ToWide(const std::string& value) {
    if (value.empty()) return {};
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()), nullptr, 0);
    if (n <= 0) return {};
    std::wstring out(static_cast<size_t>(n), L'\0');
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()), out.data(), n) != n) return {};
    return out;
}
std::string wideToUtf8(const std::wstring& value) {
    if (value.empty()) return {};
    int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()), nullptr, 0, nullptr, nullptr);
    if (n <= 0) return {};
    std::string out(static_cast<size_t>(n), '\0');
    if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()), out.data(), n, nullptr, nullptr) != n) return {};
    return out;
}

std::string randomHex(size_t bytes) {
    if (!bytes) return {};
    std::vector<uint8_t> data(bytes);
    if (BCryptGenRandom(nullptr, data.data(), static_cast<ULONG>(data.size()), BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) return {};
    static const char* h = "0123456789abcdef"; std::string out(bytes * 2, '0');
    for (size_t i = 0; i < bytes; ++i) { out[i * 2] = h[data[i] >> 4]; out[i * 2 + 1] = h[data[i] & 15]; }
    return out;
}

static std::string sha256Handle(HANDLE file, uint64_t limit = UINT64_MAX) {
    BCRYPT_ALG_HANDLE alg = nullptr; BCRYPT_HASH_HANDLE hash = nullptr; DWORD objectSize = 0, returned = 0;
    std::vector<uint8_t> object, buf(1024 * 1024); uint8_t digest[32]{}; bool ok = BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0;
    if (ok) ok = BCryptGetProperty(alg, BCRYPT_OBJECT_LENGTH, reinterpret_cast<PUCHAR>(&objectSize), sizeof(objectSize), &returned, 0) == 0;
    if (ok) { object.resize(objectSize); ok = BCryptCreateHash(alg, &hash, object.data(), objectSize, nullptr, 0, 0) == 0; }
    uint64_t total = 0;
    while (ok && total < limit) {
        DWORD want = static_cast<DWORD>(std::min<uint64_t>(buf.size(), limit - total)), got = 0;
        if (!ReadFile(file, buf.data(), want, &got, nullptr)) { ok = false; break; }
        if (!got) break; if (BCryptHashData(hash, buf.data(), got, 0) != 0) { ok = false; break; } total += got;
    }
    if (ok) ok = BCryptFinishHash(hash, digest, sizeof(digest), 0) == 0;
    if (hash) BCryptDestroyHash(hash); if (alg) BCryptCloseAlgorithmProvider(alg, 0);
    if (!ok) return {}; static const char* h = "0123456789abcdef"; std::string out(64, '0');
    for (int i = 0; i < 32; ++i) { out[2 * i] = h[digest[i] >> 4]; out[2 * i + 1] = h[digest[i] & 15]; } return out;
}
std::string sha256File(const std::wstring& path) {
    HANDLE f = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
    if (f == INVALID_HANDLE_VALUE) return {}; std::string h = sha256Handle(f); CloseHandle(f); return h;
}

struct HttpRequest {
    std::string method, path, version, body, peer;
    std::map<std::string, std::string> headers;
};
struct PairWait { PairRequest info; std::string clientId; int decision = -1; Clock::time_point expires; std::condition_variable cv; };
struct Outgoing { Transfer value; std::string owner; };
struct Upload { std::string id, owner, name, sha256; std::wstring temp; uint64_t size = 0, offset = 0; std::string state = "uploading"; std::shared_ptr<std::mutex> io = std::make_shared<std::mutex>(); bool cancelled = false; };
struct Session { std::mutex socketMu; SOCKET socket = INVALID_SOCKET; std::atomic<bool> finished{false}; std::thread worker; std::string token, transfer; };

struct Engine::Impl {
    mutable std::mutex mu;
    std::mutex lifecycleMu, tokenIo;
    std::condition_variable stopCv;
    std::atomic<bool> stopping{false}; bool running = false; uint16_t port = 39875;
    std::wstring name = L"GlassDrop", receiveDir, dataDir, deviceId; std::string deviceIdUtf8, fingerprint;
    SOCKET listener = INVALID_SOCKET, discovery = INVALID_SOCKET;
    std::thread acceptThread, discoveryThread;
    std::vector<std::shared_ptr<Session>> sessions;
    TlsContext tls;
    std::unordered_map<std::string, std::shared_ptr<PairWait>> pairs;
    std::unordered_map<std::string, std::string> tokens; // token -> device id
    std::unordered_map<std::string, std::wstring> tokenNames;
    std::unordered_map<std::string, Outgoing> outgoing;
    std::unordered_map<std::string, Upload> uploads;
    std::unordered_map<std::string, Clock::time_point> pairRate;
    std::string pairingCode; Clock::time_point pairingExpiry{};
    uint64_t trustGeneration = 0;
    std::wstring statusText = L"已停止", error;
    bool wsa = false;

    void setError(const std::wstring& e) { std::lock_guard<std::mutex> lock(mu); error = e; statusText = L"错误"; }
    std::wstring tokenFile() const { return dataDir + L"\\tokens.dpapi"; }
    std::wstring pfxFile() const { return dataDir + L"\\certificate.pfx.dpapi"; }
    std::vector<std::string> localAddresses() const {
        std::vector<std::string> out; ULONG bytes = 16 * 1024; std::vector<uint8_t> buffer(bytes);
        IP_ADAPTER_ADDRESSES* list = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data());
        ULONG rc = GetAdaptersAddresses(AF_INET, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER, nullptr, list, &bytes);
        if (rc == ERROR_BUFFER_OVERFLOW) { buffer.resize(bytes); list = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()); rc = GetAdaptersAddresses(AF_INET, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER, nullptr, list, &bytes); }
        if (rc != NO_ERROR) return out;
        for (auto* a = list; a; a = a->Next) for (auto* u = a->FirstUnicastAddress; u; u = u->Next) {
            if (a->OperStatus != IfOperStatusUp || a->IfType == IF_TYPE_SOFTWARE_LOOPBACK || !u->Address.lpSockaddr || u->Address.lpSockaddr->sa_family != AF_INET) continue;
            char text[INET_ADDRSTRLEN]{}; auto* sin = reinterpret_cast<sockaddr_in*>(u->Address.lpSockaddr); if (!inet_ntop(AF_INET, &sin->sin_addr, text, sizeof(text))) continue;
            std::string ip(text); if (ip.rfind("127.", 0) != 0 && privateIp(ip) && std::find(out.begin(), out.end(), ip) == out.end()) out.push_back(ip);
        }
        return out;
    }
    void rotatePairingIfNeeded(bool force = false) {
        std::lock_guard<std::mutex> lock(mu);
        if (!force && pairingExpiry > Clock::now()) return;
        uint32_t value = 0; std::string next;
        do {
            do { if (BCryptGenRandom(nullptr, reinterpret_cast<PUCHAR>(&value), sizeof(value), BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) { pairingCode.clear(); pairingExpiry = {}; return; } } while (value >= 4294000000u);
            next = std::to_string(value % 1000000); next.insert(next.begin(), 6 - next.size(), '0');
        } while (next == pairingCode);
        pairingCode = next; pairingExpiry = Clock::now() + std::chrono::seconds(60);
    }
    void persistTokens() {
        std::lock_guard<std::mutex> diskLock(tokenIo);
        std::unordered_map<std::string, std::string> tokenCopy; std::unordered_map<std::string, std::wstring> namesCopy;
        { std::lock_guard<std::mutex> lock(mu); tokenCopy = tokens; namesCopy = tokenNames; }
        Json root = Json::obj(); root["tokens"] = Json::list();
        for (const auto& item : tokenCopy) { Json row = Json::obj(); row["token"] = item.first; row["deviceId"] = item.second; auto name = namesCopy.find(item.first); row["name"] = name == namesCopy.end() ? "" : wideToUtf8(name->second); root["tokens"].array.push_back(std::move(row)); }
        const std::string text = root.dump(); std::vector<uint8_t> bytes(text.begin(), text.end()); std::wstring e; if (!writeProtectedFile(tokenFile(), bytes, e)) setError(e);
    }
    void loadTokens() {
        std::lock_guard<std::mutex> diskLock(tokenIo);
        { std::lock_guard<std::mutex> lock(mu); tokens.clear(); tokenNames.clear(); }
        std::vector<uint8_t> bytes; std::wstring e; if (!readProtectedFile(tokenFile(), bytes, e)) return;
        std::string text(bytes.begin(), bytes.end()); Json root;
        if (Json::parse(text, root) && root["tokens"].type == Json::Type::Array) {
            std::lock_guard<std::mutex> lock(mu);
            for (const auto& row : root["tokens"].array) { std::string token, deviceId, name; if (!row["token"].string(token) || !row["deviceId"].string(deviceId)) continue; row["name"].string(name); tokens[token] = deviceId; tokenNames[token] = utf8ToWide(name); }
            return;
        }
        // One-time compatibility with the original tab-separated format.
        std::string line; std::istringstream in(text); std::lock_guard<std::mutex> lock(mu);
        while (std::getline(in, line)) { size_t p = line.find('\t'); if (p != std::string::npos && p > 0 && p + 1 < line.size()) tokens[line.substr(0, p)] = line.substr(p + 1); }
    }
    bool authorized(const HttpRequest& r, std::string& token) {
        auto it = r.headers.find("authorization"); if (it == r.headers.end()) return false; const std::string prefix = "Bearer ";
        if (it->second.size() <= prefix.size() || it->second.compare(0, prefix.size(), prefix) != 0) return false; token = it->second.substr(prefix.size());
        std::lock_guard<std::mutex> lock(mu); return tokens.find(token) != tokens.end();
    }
    static bool privateIp(const std::string& ip) {
        IN_ADDR a{}; if (InetPtonA(AF_INET, ip.c_str(), &a) != 1) return false; uint32_t x = ntohl(a.S_un.S_addr);
        return (x >> 24) == 10 || (x >= 0xAC100000u && x <= 0xAC1FFFFFu) || (x >= 0xC0A80000u && x <= 0xC0A8FFFFu) || (x >= 0xA9FE0000u && x <= 0xA9FEFFFFu) || (x >> 24) == 127;
    }
    static bool safeBasename(const std::string& n) {
        std::wstring w = utf8ToWide(n);
        if (w.empty() || w.size() > 240 || w == L"." || w == L".." || w.back() == L'.' || w.back() == L' ') return false;
        for (wchar_t c : w) if (c < 0x20 || (c >= 0x7f && c <= 0x9f) || std::wstring(L"<>:\"/\\|?*").find(c) != std::wstring::npos) return false;
        std::wstring stem = w.substr(0, w.find('.'));
        while (!stem.empty() && (stem.back() == L' ' || stem.back() == L'.')) stem.pop_back();
        static const wchar_t* reserved[] = {L"CON", L"PRN", L"AUX", L"NUL", L"CLOCK$", L"CONIN$", L"CONOUT$"};
        for (auto p : reserved) if (_wcsicmp(stem.c_str(), p) == 0) return false;
        if (stem.size() == 4 && (_wcsnicmp(stem.c_str(), L"COM", 3) == 0 || _wcsnicmp(stem.c_str(), L"LPT", 3) == 0)) {
            wchar_t c = stem[3]; if ((c >= L'1' && c <= L'9') || c == 0x00b9 || c == 0x00b2 || c == 0x00b3) return false;
        }
        return true;
    }
    static bool usablePath(const fs::path& p) { return !p.empty() && p.wstring().size() < MAX_PATH; }
    void interruptSessions(const std::string& token, const std::string& transfer = "") {
        std::vector<std::shared_ptr<Session>> active;
        { std::lock_guard<std::mutex> lock(mu); for (auto& session : sessions) if ((token.empty() || session->token == token) && (transfer.empty() || session->transfer == transfer)) active.push_back(session); }
        for (auto& session : active) { std::lock_guard<std::mutex> lock(session->socketMu); if (session->socket != INVALID_SOCKET) shutdown(session->socket, SD_BOTH); }
    }
    bool discardUpload(const std::string& id, const std::string& token = "") {
        std::shared_ptr<std::mutex> io;
        { std::lock_guard<std::mutex> lock(mu); auto it = uploads.find(id); if (it != uploads.end() && (token.empty() || it->second.owner == token)) io = it->second.io; }
        if (!io) return false;
        std::unique_lock<std::mutex> uploadLock(*io); std::wstring path;
        { std::lock_guard<std::mutex> lock(mu); auto it = uploads.find(id); if (it == uploads.end() || (!token.empty() && it->second.owner != token)) return false;
          if (it->second.state == "completed") return true;
          path = it->second.temp; uploads.erase(it); }
        if (!path.empty()) DeleteFileW(path.c_str());
        return true;
    }
    void discardOwnedUploads(const std::string& token = "") {
        std::vector<std::string> ids;
        { std::lock_guard<std::mutex> lock(mu); for (const auto& item : uploads) if ((token.empty() || item.second.owner == token) && item.second.state != "completed") ids.push_back(item.first); }
        for (const auto& id : ids) discardUpload(id, token);
    }
    std::string jsonError(const char* code, const char* message) { Json j = Json::obj(); j["error"] = code; j["message"] = message; return j.dump(); }
    void response(TlsStream& tls, int status, const std::string& type, const std::string& body, const std::string& extra = "") {
        std::string reason = status == 200 ? "OK" : status == 201 ? "Created" : status == 206 ? "Partial Content" : status == 400 ? "Bad Request" : status == 401 ? "Unauthorized" : status == 403 ? "Forbidden" : status == 404 ? "Not Found" : status == 409 ? "Conflict" : status == 413 ? "Payload Too Large" : status == 429 ? "Too Many Requests" : "Internal Server Error";
        std::ostringstream h; h << "HTTP/1.1 " << status << " " << reason << "\r\nContent-Type: " << type << "\r\nContent-Length: " << body.size() << "\r\nConnection: close\r\n" << extra << "\r\n";
        tls.write(h.str()); if (!body.empty()) tls.write(body);
    }
    bool readRequest(TlsStream& tls, HttpRequest& out) {
        std::string raw; char buf[8192]; size_t headerEnd = std::string::npos;
        while (raw.size() < 64 * 1024) { int n = tls.read(reinterpret_cast<uint8_t*>(buf), sizeof(buf)); if (n <= 0) return false; raw.append(buf, n); headerEnd = raw.find("\r\n\r\n"); if (headerEnd != std::string::npos) break; }
        if (headerEnd == std::string::npos) return false; std::string headers = raw.substr(0, headerEnd); size_t line = headers.find("\r\n"); if (line == std::string::npos) return false;
        std::istringstream first(headers.substr(0, line)); if (!(first >> out.method >> out.path >> out.version) || out.version != "HTTP/1.1") return false;
        size_t p = line + 2; while (p < headers.size()) { size_t e = headers.find("\r\n", p); if (e == std::string::npos) e = headers.size(); size_t c = headers.find(':', p); if (c == std::string::npos || c > e) return false; std::string k = lower(trim(headers.substr(p, c - p))); std::string v = trim(headers.substr(c + 1, e - c - 1)); if (out.headers.count(k)) return false; out.headers[k] = v; p = e + 2; }
        uint64_t len = 0;
        if (out.headers.count("transfer-encoding")) return false;
        if (out.headers.count("content-length") && !hexNumber(out.headers["content-length"], len)) return false;
        if (len > 4 * 1024 * 1024 || (out.method != "PUT" && len > 64 * 1024)) return false;
        out.body = raw.substr(headerEnd + 4); while (out.body.size() < len) { int n = tls.read(reinterpret_cast<uint8_t*>(buf), sizeof(buf)); if (n <= 0) return false; out.body.append(buf, n); }
        if (out.body.size() > len) out.body.resize(static_cast<size_t>(len)); return true;
    }
    std::string pathPart(const std::string& path, const std::string& prefix, std::string& id) { if (path.rfind(prefix, 0) != 0) return {}; id = path.substr(prefix.size()); return id; }
    void handle(TlsStream& tls, const std::string& peer, Session& session) {
        HttpRequest r; if (!readRequest(tls, r)) return; r.peer = peer; std::string token;
        if (r.method == "GET" && r.path == "/v1/info") { Json j = Json::obj(); j["protocol"] = Json::num(1); j["version"] = "0.1.0"; j["deviceId"] = deviceIdUtf8; j["name"] = wideToUtf8(name); j["port"] = Json::num(port); j["platform"] = "windows"; response(tls, 200, "application/json", j.dump()); return; }
        if (r.method == "POST" && r.path == "/v1/pair") { pair(tls, r); return; }
        if (!authorized(r, token)) { response(tls, 401, "application/json", jsonError("UNAUTHORIZED", "authorization required")); return; }
        { std::lock_guard<std::mutex> lock(mu); session.token = token; }
        if (r.method == "GET" && r.path == "/v1/status") { status(tls); return; }
        if (r.method == "GET" && r.path == "/v1/files") { files(tls); return; }
        std::string id;
        if (r.method == "GET" && pathPart(r.path, "/v1/files/", id).size() && id.size() > 8 && id.compare(id.size()-8, 8, "/content") == 0) { id.resize(id.size()-8); if (id.find('/') == std::string::npos) download(tls, id, r, token, session); else response(tls,404,"application/json",jsonError("NOT_FOUND","route not found")); return; }
        if (r.method == "POST" && pathPart(r.path, "/v1/files/", id).size() && id.size() > 9 && id.compare(id.size()-9, 9, "/received") == 0) { id.resize(id.size()-9); if (id.find('/') == std::string::npos) received(tls, id, r, token); else response(tls,404,"application/json",jsonError("NOT_FOUND","route not found")); return; }
        if (r.method == "POST" && r.path == "/v1/uploads") { createUpload(tls, r, token); return; }
        if (r.method == "GET" && pathPart(r.path, "/v1/uploads/", id).size() && id.find('/') == std::string::npos) { uploadStatus(tls, id, token); return; }
        if (r.method == "PUT" && pathPart(r.path, "/v1/uploads/", id).size() && id.find('/') == std::string::npos) { putUpload(tls, id, r, token); return; }
        if (r.method == "POST" && pathPart(r.path, "/v1/uploads/", id).size() && id.size() > 9 && id.compare(id.size()-9, 9, "/complete") == 0) { id.resize(id.size()-9); if (id.find('/') == std::string::npos) completeUpload(tls, id, token); else response(tls,404,"application/json",jsonError("NOT_FOUND","route not found")); return; }
        if (r.method == "DELETE" && pathPart(r.path, "/v1/uploads/", id).size() && id.find('/') == std::string::npos) { cancelUpload(tls, id, token); return; }
        if (r.method == "DELETE" && r.path == "/v1/pairing") { revoke(tls, token); return; }
        response(tls, 404, "application/json", jsonError("NOT_FOUND", "route not found"));
    }
    void pair(TlsStream& tls, const HttpRequest& r) {
        rotatePairingIfNeeded();
        if (!privateIp(r.peer)) { response(tls, 403, "application/json", jsonError("LAN_ONLY", "local network required")); return; }
        Json j; std::string code, dn, cid; if (!Json::parse(r.body, j) || !j["code"].string(code) || !j["deviceName"].string(dn) || !j["clientId"].string(cid) || code.size() != 6 || cid.empty() || dn.empty()) { response(tls, 400, "application/json", jsonError("INVALID_REQUEST", "invalid pairing request")); return; }
        std::shared_ptr<PairWait> wait = std::make_shared<PairWait>(); wait->info.id = randomHex(12); wait->info.name = utf8ToWide(dn); wait->info.address = r.peer; wait->clientId = cid; wait->expires = Clock::now() + std::chrono::seconds(60);
        int rejection = 0; uint64_t generation = 0;
        { std::unique_lock<std::mutex> lock(mu); generation = trustGeneration; auto now = Clock::now(); auto rate = pairRate.find(r.peer); if (rate != pairRate.end() && now - rate->second < std::chrono::seconds(5)) rejection = 429; else { pairRate[r.peer] = now; if (now > pairingExpiry || code != pairingCode) rejection = 403; else pairs[wait->info.id] = wait; } }
        if (rejection == 429) { response(tls, 429, "application/json", jsonError("RATE_LIMIT", "too many attempts")); return; }
        if (rejection == 403) { response(tls, 403, "application/json", jsonError("PAIRING_CODE", "invalid or expired code")); return; }
        Snapshot unused; (void)unused; std::unique_lock<std::mutex> lock(mu); wait->cv.wait_until(lock, wait->expires, [&] { return wait->decision != -1 || stopping; }); int decision = wait->decision; pairs.erase(wait->info.id); lock.unlock();
        if (decision != 1) { response(tls, 403, "application/json", jsonError("PAIRING_DENIED", "pairing not approved")); return; }
        std::string tok = randomHex(32);
        if (tok.size() != 64) { response(tls, 500, "application/json", jsonError("RNG", "secure random failed")); return; }
        bool issued = false;
        { std::lock_guard<std::mutex> l(mu); if (!stopping && generation == trustGeneration) { tokens[tok] = cid; tokenNames[tok] = wait->info.name; issued = true; } }
        if (!issued) { response(tls, 403, "application/json", jsonError("PAIRING_DENIED", "pairing trust was reset")); return; }
        persistTokens(); Json out = Json::obj(); out["token"] = tok; out["deviceId"] = deviceIdUtf8; out["deviceName"] = wideToUtf8(name); response(tls, 200, "application/json", out.dump());
    }
    void status(TlsStream& tls) {
        Json j = Json::obj(); j["deviceName"] = wideToUtf8(name); j["version"] = "0.1.0"; j["files"] = Json::list(); j["received"] = Json::list();
        { std::lock_guard<std::mutex> lock(mu); for (const auto& x : outgoing) { Json q = Json::obj(); q["id"] = x.second.value.id; q["name"] = wideToUtf8(x.second.value.name); q["size"] = Json::num(x.second.value.size); q["state"] = x.second.value.state; j["files"].array.push_back(std::move(q)); } }
        response(tls, 200, "application/json", j.dump());
    }
    void files(TlsStream& tls) {
        Json j = Json::obj(); j["files"] = Json::list();
        { std::lock_guard<std::mutex> lock(mu); for (const auto& x : outgoing) { const Transfer& t = x.second.value; Json q = Json::obj(); q["id"] = t.id; q["name"] = wideToUtf8(t.name); q["size"] = Json::num(t.size); q["sha256"] = t.sha256; q["state"] = t.state; q["bytesTransferred"] = Json::num(t.bytes); j["files"].array.push_back(std::move(q)); } }
        response(tls, 200, "application/json", j.dump());
    }
    void createUpload(TlsStream& tls, const HttpRequest& r, const std::string& token) {
        Json j; std::string nameIn, sha; uint64_t size = 0;
        constexpr uint64_t maxUploadBytes = 4ULL * 1024 * 1024 * 1024;
        if (!Json::parse(r.body, j) || !j["name"].string(nameIn) || !j["sha256"].string(sha) || !j["size"].unsignedInteger(size) || !safeBasename(nameIn) || !hex64(sha) || size > maxUploadBytes) { response(tls, 400, "application/json", jsonError("INVALID_REQUEST", "invalid upload (maximum 4 GiB)")); return; }
        Upload u; u.id = randomHex(16); u.owner = token; u.name = nameIn; u.sha256 = lower(sha); u.size = size; u.state = "preparing";
        if (u.id.empty()) { response(tls, 500, "application/json", jsonError("RNG", "secure random failed")); return; }
        std::unique_lock<std::mutex> uploadLock(*u.io); int failure = 0;
        { std::lock_guard<std::mutex> lock(mu); size_t active = 0; for (const auto& x : uploads) if (x.second.state != "completed") ++active;
          fs::path dest = fs::path(receiveDir) / utf8ToWide(nameIn); u.temp = (fs::path(receiveDir) / L".glassdrop-staging" / utf8ToWide(u.id + ".part")).wstring();
          if (tokens.find(token) == tokens.end()) failure = 401;
          else if (!usablePath(dest) || !usablePath(fs::path(u.temp))) failure = 400;
          else if (active >= 4) failure = 429;
          else uploads.emplace(u.id, u); }
        if (failure) { uploadLock.unlock(); response(tls, failure, "application/json", jsonError("UPLOAD_LIMIT", "upload unavailable or path too long")); return; }
        HANDLE f = CreateFileW(u.temp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_HIDDEN, nullptr);
        if (f != INVALID_HANDLE_VALUE) CloseHandle(f);
        { std::lock_guard<std::mutex> lock(mu); auto it = uploads.find(u.id); if (f == INVALID_HANDLE_VALUE) uploads.erase(u.id); else if (it != uploads.end()) it->second.state = "uploading"; }
        uploadLock.unlock();
        if (f == INVALID_HANDLE_VALUE) { response(tls, 500, "application/json", jsonError("STORAGE", "cannot create staging file")); return; }
        Json out = Json::obj(); out["id"] = u.id; out["offset"] = Json::num(0); response(tls, 200, "application/json", out.dump());
    }
    void uploadStatus(TlsStream& tls, const std::string& id, const std::string& token) {
        Json j = Json::obj(); bool found = false;
        { std::lock_guard<std::mutex> lock(mu); auto it = uploads.find(id); if (it != uploads.end() && it->second.owner == token) { found = true; j["id"] = id; j["offset"] = Json::num(it->second.offset); j["size"] = Json::num(it->second.size); j["state"] = it->second.state; } }
        if (!found) { response(tls, 404, "application/json", jsonError("NOT_FOUND", "upload not found")); return; }
        response(tls, 200, "application/json", j.dump());
    }
    void putUpload(TlsStream& tls, const std::string& id, const HttpRequest& r, const std::string& token) {
        uint64_t off = 0; auto h = r.headers.find("x-offset");
        if (h == r.headers.end() || !hexNumber(h->second, off)) { response(tls, 400, "application/json", jsonError("INVALID_OFFSET", "x-offset required")); return; }
        std::shared_ptr<std::mutex> io;
        { std::lock_guard<std::mutex> lock(mu); auto it = uploads.find(id); if (it != uploads.end() && it->second.owner == token) io = it->second.io; }
        if (!io) { response(tls, 404, "application/json", jsonError("NOT_FOUND", "upload not found")); return; }
        std::unique_lock<std::mutex> uploadLock(*io); Upload u; int failure = 0;
        { std::lock_guard<std::mutex> lock(mu); auto it = uploads.find(id);
          if (tokens.find(token) == tokens.end()) failure = 401;
          else if (it == uploads.end() || it->second.owner != token) failure = 404;
          else { u = it->second; if (u.state != "uploading" || off != u.offset) failure = 409;
                 else if (r.body.size() > 4 * 1024 * 1024 || off > u.size || r.body.size() > u.size - off) failure = 413; } }
        if (failure) { uploadLock.unlock(); Json out = Json::obj(); out["error"] = failure == 409 ? "OFFSET_MISMATCH" : "UPLOAD_UNAVAILABLE"; out["offset"] = Json::num(u.offset); response(tls, failure, "application/json", out.dump()); return; }
        HANDLE f = CreateFileW(u.temp.c_str(), GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
        bool ok = f != INVALID_HANDLE_VALUE; DWORD wrote = 0; LARGE_INTEGER pos{}; pos.QuadPart = off;
        if (ok) ok = SetFilePointerEx(f, pos, nullptr, FILE_BEGIN) && (r.body.empty() || (WriteFile(f, r.body.data(), static_cast<DWORD>(r.body.size()), &wrote, nullptr) && wrote == r.body.size())) && FlushFileBuffers(f);
        if (f != INVALID_HANDLE_VALUE) CloseHandle(f);
        uint64_t newOffset = off + r.body.size();
        if (ok) { std::lock_guard<std::mutex> lock(mu); uploads.at(id).offset = newOffset; }
        uploadLock.unlock();
        if (!ok) { response(tls, 500, "application/json", jsonError("STORAGE", "write failed")); return; }
        Json out = Json::obj(); out["id"] = id; out["offset"] = Json::num(newOffset); response(tls, 200, "application/json", out.dump());
    }
    void completeUpload(TlsStream& tls, const std::string& id, const std::string& token) {
        std::shared_ptr<std::mutex> io;
        { std::lock_guard<std::mutex> lock(mu); auto it = uploads.find(id); if (it != uploads.end() && it->second.owner == token) io = it->second.io; }
        if (!io) { response(tls, 404, "application/json", jsonError("NOT_FOUND", "upload not found")); return; }
        std::unique_lock<std::mutex> uploadLock(*io); Upload u; int failure = 0;
        { std::lock_guard<std::mutex> lock(mu); auto it = uploads.find(id);
          if (tokens.find(token) == tokens.end()) failure = 401;
          else if (it == uploads.end() || it->second.owner != token) failure = 404;
          else { u = it->second; if (u.offset != u.size || (u.state != "uploading" && u.state != "completed")) failure = 409; } }
        std::string errorCode = "INCOMPLETE", message = "upload unavailable or incomplete";
        if (!failure && u.state != "completed") {
            HANDLE f = CreateFileW(u.temp.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
            LARGE_INTEGER size{}; std::string hash;
            bool ok = f != INVALID_HANDLE_VALUE;
            if (ok) { ok = GetFileSizeEx(f, &size) && FlushFileBuffers(f); if (ok) hash = sha256Handle(f); CloseHandle(f); }
            if (!ok || hash.empty()) { failure = 500; errorCode = "STORAGE"; message = "cannot verify staging file"; }
            else if (size.QuadPart != static_cast<LONGLONG>(u.size) || hash != lower(u.sha256)) {
                DeleteFileW(u.temp.c_str()); { std::lock_guard<std::mutex> lock(mu); uploads.erase(id); }
                failure = 400; errorCode = "HASH_MISMATCH"; message = "sha256 or size mismatch";
            } else {
                fs::path base = fs::path(u.temp).parent_path().parent_path() / utf8ToWide(u.name), dest;
                bool moved = false;
                if (!stopping) for (int n = 0; n < 10000; ++n) {
                    dest = n == 0 ? base : base.parent_path() / (base.stem().wstring() + L" (" + std::to_wstring(n) + L")" + base.extension().wstring());
                    if (!usablePath(dest)) break;
                    if (MoveFileExW(u.temp.c_str(), dest.c_str(), MOVEFILE_WRITE_THROUGH)) { moved = true; break; }
                    DWORD e = GetLastError(); if (e != ERROR_ALREADY_EXISTS && e != ERROR_FILE_EXISTS) break;
                }
                if (!moved) { failure = 500; errorCode = "STORAGE"; message = "cannot finalize file"; }
                else {
                    SetFileAttributesW(dest.c_str(), FILE_ATTRIBUTE_NORMAL);
                    std::lock_guard<std::mutex> lock(mu); auto& completed = uploads.at(id); completed.state = "completed"; completed.temp = dest.wstring(); completed.name = wideToUtf8(dest.filename().wstring()); u = completed;
                }
            }
        }
        uploadLock.unlock();
        if (failure) { response(tls, failure, "application/json", jsonError(errorCode.c_str(), message.c_str())); return; }
        Json out = Json::obj(); out["id"] = id; out["name"] = u.name; out["size"] = Json::num(u.size); out["state"] = "completed"; response(tls, 200, "application/json", out.dump());
    }
    void cancelUpload(TlsStream& tls, const std::string& id, const std::string& token) {
        bool found = discardUpload(id, token);
        response(tls, found ? 200 : 404, "application/json", found ? "{}" : jsonError("NOT_FOUND", "upload not found"));
    }
    void download(TlsStream& tls, const std::string& id, const HttpRequest& r, const std::string& token, Session& session) {
        Outgoing o; bool found = false;
        { std::lock_guard<std::mutex> lock(mu); auto it = outgoing.find(id);
          if (it != outgoing.end() && it->second.value.state != "cancelled" && tokens.count(token)) { o = it->second; found = true; session.transfer = id; } }
        if (!found) { response(tls, 404, "application/json", jsonError("NOT_FOUND", "file not found")); return; }
        uint64_t start = 0; auto rh = r.headers.find("range"); bool partial = rh != r.headers.end();
        if (partial) {
            const std::string& x = rh->second;
            if (x.size() < 8 || x.rfind("bytes=", 0) != 0 || x.find(',') != std::string::npos || x.back() != '-') { response(tls, 400, "application/json", jsonError("RANGE", "only bytes=N- supported")); return; }
            if (!hexNumber(x.substr(6, x.size() - 7), start) || start >= o.value.size) { response(tls, 416, "application/json", jsonError("RANGE", "invalid range")); return; }
        }
        HANDLE f = CreateFileW(o.value.path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
        if (f == INVALID_HANDLE_VALUE) { response(tls, 404, "application/json", jsonError("NOT_FOUND", "file missing")); return; }
        LARGE_INTEGER pos{}; pos.QuadPart = start;
        if (!SetFilePointerEx(f, pos, nullptr, FILE_BEGIN)) { CloseHandle(f); response(tls, 500, "application/json", jsonError("STORAGE", "cannot seek file")); return; }
        auto allowed = [this, &id, &token] {
            std::lock_guard<std::mutex> lock(mu); auto it = outgoing.find(id);
            return !stopping && tokens.count(token) && it != outgoing.end() && it->second.value.state != "cancelled";
        };
        tls.setWriteGuard(allowed);
        { std::lock_guard<std::mutex> lock(mu); auto it = outgoing.find(id); if (it != outgoing.end() && it->second.value.state != "cancelled" && it->second.value.state != "completed") { it->second.value.state = "transferring"; it->second.value.error.clear(); } }
        uint64_t left = o.value.size - start;
        std::ostringstream h; h << "HTTP/1.1 " << (partial ? "206 Partial Content" : "200 OK") << "\r\nContent-Type: application/octet-stream\r\nContent-Length: " << left << "\r\nAccept-Ranges: bytes\r\n";
        if (partial) h << "Content-Range: bytes " << start << "-" << (o.value.size - 1) << "/" << o.value.size << "\r\n";
        h << "Connection: close\r\n\r\n";
        bool ok = tls.write(h.str()); std::vector<uint8_t> buf(64 * 1024); uint64_t sent = 0;
        while (ok && left && allowed()) {
            DWORD want = static_cast<DWORD>(std::min<uint64_t>(buf.size(), left)), got = 0;
            if (!ReadFile(f, buf.data(), want, &got, nullptr) || !got || !tls.write(buf.data(), got)) { ok = false; break; }
            left -= got; sent += got;
            { std::lock_guard<std::mutex> lock(mu); auto it = outgoing.find(id); if (it != outgoing.end() && it->second.value.state != "cancelled") it->second.value.bytes = std::max(it->second.value.bytes, start + sent); }
        }
        CloseHandle(f); tls.setWriteGuard({});
        { std::lock_guard<std::mutex> lock(mu); auto it = outgoing.find(id); if (it != outgoing.end() && it->second.value.state == "transferring") {
            it->second.value.state = "ready";
            if (!ok || left) it->second.value.error = "Download interrupted; resume is available";
        } }
    }
    void received(TlsStream& tls, const std::string& id, const HttpRequest& r, const std::string& token) {
        Json j; std::string h; if (!Json::parse(r.body, j) || !j["sha256"].string(h)) { response(tls, 400, "application/json", jsonError("INVALID_REQUEST", "sha256 required")); return; }
        int result = 404;
        { std::lock_guard<std::mutex> lock(mu); auto it = outgoing.find(id);
          if (!tokens.count(token)) result = 401;
          else if (it != outgoing.end() && it->second.value.state != "cancelled") {
              result = lower(h) == lower(it->second.value.sha256) ? 200 : 400;
              if (result == 200) { it->second.value.state = "completed"; it->second.value.bytes = it->second.value.size; }
          } }
        if (result != 200) { response(tls, result, "application/json", result == 400 ? jsonError("HASH_MISMATCH", "sha256 mismatch") : jsonError("NOT_FOUND", "file unavailable")); return; }
        response(tls, 200, "application/json", "{}");
    }
    void revoke(TlsStream& tls, const std::string& token) {
        { std::lock_guard<std::mutex> lock(mu); tokens.erase(token); tokenNames.erase(token); }
        persistTokens(); response(tls, 200, "application/json", "{}"); interruptSessions(token); discardOwnedUploads(token);
    }
    void connection(Session& session, const std::string& peer) {
        SOCKET socket;
        { std::lock_guard<std::mutex> lock(session.socketMu); socket = session.socket; }
        try { TlsStream stream(socket, tls); if (!stopping && stream.handshake()) handle(stream, peer, session); } catch (...) { /* Always release the socket and publish completion. */ }
        { std::lock_guard<std::mutex> lock(session.socketMu);
          if (session.socket != INVALID_SOCKET) { shutdown(session.socket, SD_BOTH); closesocket(session.socket); session.socket = INVALID_SOCKET; } }
        session.finished.store(true);
    }
    void reapSessions() {
        std::vector<std::shared_ptr<Session>> done;
        { std::lock_guard<std::mutex> lock(mu); for (auto it = sessions.begin(); it != sessions.end();) {
            if ((*it)->finished.load()) { done.push_back(*it); it = sessions.erase(it); } else ++it;
        } }
        for (auto& session : done) if (session->worker.joinable()) session->worker.join();
    }
    void acceptLoop() {
        while (!stopping) {
            rotatePairingIfNeeded(); reapSessions();
            fd_set readable; FD_ZERO(&readable); FD_SET(listener, &readable); timeval timeout{0, 250000};
            int ready = select(0, &readable, nullptr, nullptr, &timeout);
            if (ready <= 0 || stopping) continue;
            sockaddr_storage addr{}; int n = sizeof(addr); SOCKET socket = accept(listener, reinterpret_cast<sockaddr*>(&addr), &n);
            if (socket == INVALID_SOCKET) continue;
            bool reject;
            { std::lock_guard<std::mutex> lock(mu); reject = stopping || sessions.size() >= 16; }
            if (reject) { closesocket(socket); continue; }
            char ip[INET6_ADDRSTRLEN]{};
            if (addr.ss_family == AF_INET) inet_ntop(AF_INET, &reinterpret_cast<sockaddr_in*>(&addr)->sin_addr, ip, sizeof(ip));
            DWORD receiveTimeout = 70000, sendTimeout = 3000;
            setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&receiveTimeout), sizeof(receiveTimeout));
            setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&sendTimeout), sizeof(sendTimeout));
            auto session = std::make_shared<Session>(); session->socket = socket;
            { std::lock_guard<std::mutex> lock(mu); sessions.push_back(session); }
            try { session->worker = std::thread([this, session, peer = std::string(ip)] { connection(*session, peer); }); }
            catch (...) { std::lock_guard<std::mutex> lock(session->socketMu); closesocket(session->socket); session->socket = INVALID_SOCKET; session->finished.store(true); }
        }
        reapSessions();
    }
    void discoveryLoop() { char buf[1024]; while (!stopping) { sockaddr_in from{}; int n = sizeof(from); int got = recvfrom(discovery, buf, sizeof(buf) - 1, 0, reinterpret_cast<sockaddr*>(&from), &n); if (got <= 0) { if (stopping) break; continue; } buf[got] = 0; if (std::string(buf) != "GLASSDROP_DISCOVER_V1") continue; Json j = Json::obj(); j["service"] = "glassdrop"; j["protocol"] = Json::num(1); j["name"] = wideToUtf8(name); j["port"] = Json::num(port); j["deviceId"] = deviceIdUtf8; std::string out = j.dump(); sendto(discovery, out.data(), static_cast<int>(out.size()), 0, reinterpret_cast<sockaddr*>(&from), n); } }
};

Engine::Engine() : impl_(new Impl) {}
Engine::~Engine() { stop(); }
bool Engine::start(uint16_t p, const std::wstring& receiveDirectory, const std::wstring& dataDirectory) {
    auto& x = *impl_;
    std::lock_guard<std::mutex> lifecycle(x.lifecycleMu);
    { std::lock_guard<std::mutex> lock(x.mu); if (x.running) return true; }
    std::wstring chosenData, chosenReceive; wchar_t profile[MAX_PATH]{};
    if (dataDirectory.empty()) { if (SHGetFolderPathW(nullptr, CSIDL_LOCAL_APPDATA, nullptr, SHGFP_TYPE_CURRENT, profile) == S_OK) chosenData = std::wstring(profile) + L"\\GlassDrop"; else chosenData = L"."; } else chosenData = dataDirectory;
    if (receiveDirectory.empty()) { if (SHGetFolderPathW(nullptr, CSIDL_PROFILE, nullptr, SHGFP_TYPE_CURRENT, profile) == S_OK) chosenReceive = std::wstring(profile) + L"\\Downloads\\GlassDrop"; else chosenReceive = L"."; } else chosenReceive = receiveDirectory;
    std::error_code ec; fs::create_directories(chosenData, ec); if (ec) { x.setError(L"无法创建数据目录"); return false; }
    fs::create_directories(fs::path(chosenReceive) / L".glassdrop-staging", ec); if (ec) { x.setError(L"无法创建接收目录"); return false; }
    wchar_t computerName[MAX_COMPUTERNAME_LENGTH + 1]{}; DWORD computerNameLength = ARRAYSIZE(computerName); std::wstring chosenName = GetComputerNameW(computerName, &computerNameLength) ? std::wstring(computerName, computerNameLength) : L"GlassDrop";
    { std::lock_guard<std::mutex> lock(x.mu); x.port = p; x.name = chosenName; x.dataDir = chosenData; x.receiveDir = chosenReceive; x.statusText = L"正在启动"; x.error.clear(); }
    x.loadTokens();
    std::wstring e; if (!x.tls.initialize(x.pfxFile(), e)) { x.setError(e); return false; }
    { std::lock_guard<std::mutex> lock(x.mu); x.fingerprint = x.tls.fingerprint(); if (x.fingerprint.size() < 32) { x.error = L"TLS 证书指纹无效"; x.statusText = L"错误"; return false; } x.deviceIdUtf8 = x.fingerprint.substr(0, 32); x.deviceId = utf8ToWide(x.deviceIdUtf8); }
    x.rotatePairingIfNeeded(true);
    { std::lock_guard<std::mutex> lock(x.mu); if (x.pairingCode.empty()) { x.error = L"系统安全随机数生成失败"; return false; } }
    WSAData wsaData{}; if (WSAStartup(MAKEWORD(2, 2), &wsaData) != 0) { x.setError(L"Winsock 初始化失败"); return false; } x.wsa = true;
    x.listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP); if (x.listener == INVALID_SOCKET) { x.setError(L"无法创建监听套接字"); WSACleanup(); x.wsa = false; return false; } BOOL yes = TRUE; setsockopt(x.listener, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<const char*>(&yes), sizeof(yes)); sockaddr_in sa{}; sa.sin_family = AF_INET; sa.sin_addr.s_addr = htonl(INADDR_ANY); sa.sin_port = htons(p); if (bind(x.listener, reinterpret_cast<sockaddr*>(&sa), sizeof(sa)) != 0 || listen(x.listener, SOMAXCONN) != 0) { x.setError(L"无法绑定服务端口"); closesocket(x.listener); x.listener = INVALID_SOCKET; WSACleanup(); x.wsa = false; return false; }
    x.discovery = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP); if (x.discovery != INVALID_SOCKET) { sockaddr_in da{}; da.sin_family = AF_INET; da.sin_addr.s_addr = htonl(INADDR_ANY); da.sin_port = htons(39876); if (bind(x.discovery, reinterpret_cast<sockaddr*>(&da), sizeof(da)) != 0) { closesocket(x.discovery); x.discovery = INVALID_SOCKET; } }
    if (x.discovery != INVALID_SOCKET) { DWORD timeout = 250; setsockopt(x.discovery, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&timeout), sizeof(timeout)); }
    { std::lock_guard<std::mutex> lock(x.mu); x.stopping = false; x.running = true; x.statusText = L"运行中"; }
    x.acceptThread = std::thread([&x] { x.acceptLoop(); }); if (x.discovery != INVALID_SOCKET) x.discoveryThread = std::thread([&x] { x.discoveryLoop(); }); return true;
}
void Engine::stop() {
    auto& x = *impl_; std::lock_guard<std::mutex> lifecycle(x.lifecycleMu);
    { std::lock_guard<std::mutex> lock(x.mu);
      if (!x.running && !x.acceptThread.joinable()) return;
      x.stopping = true;
      for (auto& p : x.pairs) { p.second->decision = 0; p.second->cv.notify_all(); } }
    x.interruptSessions("");
    if (x.acceptThread.joinable()) x.acceptThread.join();
    if (x.discoveryThread.joinable()) x.discoveryThread.join();
    if (x.listener != INVALID_SOCKET) { closesocket(x.listener); x.listener = INVALID_SOCKET; }
    if (x.discovery != INVALID_SOCKET) { closesocket(x.discovery); x.discovery = INVALID_SOCKET; }
    std::vector<std::shared_ptr<Session>> workers;
    { std::lock_guard<std::mutex> lock(x.mu); workers.swap(x.sessions); }
    for (auto& session : workers) {
        { std::lock_guard<std::mutex> lock(session->socketMu); if (session->socket != INVALID_SOCKET) shutdown(session->socket, SD_BOTH); }
        if (session->worker.joinable()) session->worker.join();
    }
    { std::lock_guard<std::mutex> lock(x.mu); x.running = false; x.statusText = L"已停止"; }
    if (x.wsa) { WSACleanup(); x.wsa = false; }
}
Snapshot Engine::snapshot() const { const_cast<Impl*>(impl_.get())->rotatePairingIfNeeded(); const auto& x = *impl_; Snapshot s; s.addresses = x.localAddresses(); std::lock_guard<std::mutex> lock(x.mu); s.running = x.running; s.port = x.port; s.deviceName = x.name; s.receiveDirectory = x.receiveDir; s.deviceId = x.deviceIdUtf8; s.certificateSha256 = x.fingerprint; s.pairingCode = x.pairingCode; s.pairingSecondsRemaining = x.pairingExpiry > Clock::now() ? static_cast<int>(std::chrono::duration_cast<std::chrono::seconds>(x.pairingExpiry - Clock::now()).count()) : 0; s.status = x.statusText; s.error = x.error; for (const auto& y : x.outgoing) s.outgoing.push_back(y.second.value); for (const auto& y : x.uploads) { Transfer t; t.id = y.first; t.name = utf8ToWide(y.second.name); t.path = y.second.temp; t.sha256 = y.second.sha256; t.state = y.second.state; t.size = y.second.size; t.bytes = y.second.offset; t.incoming = true; s.incoming.push_back(std::move(t)); } for (const auto& y : x.pairs) s.pairingRequests.push_back(y.second->info); for (const auto& y : x.tokens) { Device d; d.id = y.second; auto name = x.tokenNames.find(y.first); d.name = name == x.tokenNames.end() ? L"" : name->second; s.devices.push_back(std::move(d)); } return s; }
void Engine::addFiles(const std::vector<std::wstring>& paths) { auto& x = *impl_; for (const auto& p : paths) { WIN32_FILE_ATTRIBUTE_DATA a{}; if (!GetFileAttributesExW(p.c_str(), GetFileExInfoStandard, &a) || (a.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue; ULARGE_INTEGER z{}; z.LowPart = a.nFileSizeLow; z.HighPart = a.nFileSizeHigh; std::string h = sha256File(p); if (h.empty()) continue; Transfer t; t.id = randomHex(16); t.name = fs::path(p).filename().wstring(); t.path = p; t.sha256 = h; t.state = "ready"; t.size = z.QuadPart; std::lock_guard<std::mutex> lock(x.mu); x.outgoing[t.id] = Outgoing{t, {}}; } }
void Engine::cancelTransfer(const std::string& id) {
    { std::lock_guard<std::mutex> lock(impl_->mu); auto it = impl_->outgoing.find(id); if (it != impl_->outgoing.end()) it->second.value.state = "cancelled"; }
    impl_->interruptSessions("", id); impl_->discardUpload(id);
}
void Engine::resolvePairing(const std::string& id, bool approved) { std::lock_guard<std::mutex> lock(impl_->mu); auto it = impl_->pairs.find(id); if (it != impl_->pairs.end()) { it->second->decision = approved ? 1 : 0; it->second->cv.notify_all(); } }
void Engine::regeneratePairingCode() { impl_->rotatePairingIfNeeded(true); }
void Engine::forgetAllDevices() {
    { std::lock_guard<std::mutex> lock(impl_->mu); impl_->tokens.clear(); impl_->tokenNames.clear(); ++impl_->trustGeneration; for (auto& p : impl_->pairs) { p.second->decision = 0; p.second->cv.notify_all(); } }
    impl_->interruptSessions(""); impl_->discardOwnedUploads(); impl_->persistTokens();
}
bool Engine::setReceiveDirectory(const std::wstring& path) { if (path.empty()) return false; std::error_code ec; fs::create_directories(fs::path(path) / L".glassdrop-staging", ec); if (ec) return false; std::lock_guard<std::mutex> lock(impl_->mu); impl_->receiveDir = path; return true; }
} // namespace glassdrop
