#include <cstdint>
#include <memory>
#include <string>
#include <vector>
#define private public
#include "../src/core.hpp"
#undef private
#include "../src/core.cpp"
#include <iostream>
using namespace glassdrop;
int wmain(int argc, wchar_t** argv) {
    if (argc != 2) return 2;
    fs::path root = argv[1];
    fs::create_directories(root);
    Engine engine;
    auto start = [&] { return engine.start(43975, (root / L"receive").wstring(), (root / L"credentials").wstring()); };
    std::cerr << "host start" << std::endl;
    if (!start()) { std::cerr << wideToUtf8(engine.snapshot().error) << std::endl; return 3; }
    std::cerr << "engine started" << std::endl;
    { std::ofstream file(root / L"outgoing.bin", std::ios::binary); std::vector<char> bytes(1024 * 1024, 'X'); for (int i=0;i<64;++i) file.write(bytes.data(), bytes.size()); }
    engine.addFiles({(root / L"outgoing.bin").wstring()});
    uint64_t commandNonce = 0;
    for (unsigned tick=0;tick<18000;++tick) {
        if (fs::exists(root / L"command.json")) {
            std::ifstream file(root / L"command.json"); std::string text((std::istreambuf_iterator<char>(file)), {}); file.close(); DeleteFileW((root / L"command.json").c_str());
            Json command; if (Json::parse(text,command)) { std::string action,id; command["action"].string(action); command["id"].string(id);
                if (action=="cancel") engine.cancelTransfer(id);
                if (action=="regenerate") engine.regeneratePairingCode();
                if (action=="expire") { std::lock_guard<std::mutex> lock(engine.impl_->mu); engine.impl_->pairingExpiry = Clock::now()-std::chrono::seconds(1); }
                if (action=="forget") engine.forgetAllDevices();
                if (action=="stop") engine.stop();
                if (action=="restart") { engine.stop(); if (!start()) return 4; }
                command["nonce"].unsignedInteger(commandNonce);
                if (action=="quit") break;
            }
        }
        auto snap=engine.snapshot();
        for (const auto& pair : snap.pairingRequests) engine.resolvePairing(pair.id, pair.address == "127.0.0.1");
        Json state=Json::obj(); state["commandNonce"]=Json::num(commandNonce); state["running"]=Json::boolean(snap.running); state["name"]=wideToUtf8(snap.deviceName); state["code"]=snap.pairingCode; state["deviceId"]=snap.deviceId; state["fingerprint"]=snap.certificateSha256; state["devices"]=Json::list(); state["addresses"]=Json::list(); state["outgoing"]=Json::list(); state["incoming"]=Json::list();
        for (const auto& a:snap.addresses) state["addresses"].array.push_back(Json(a));
        for (const auto& d:snap.devices) { Json row=Json::obj(); row["name"]=wideToUtf8(d.name); row["id"]=d.id; state["devices"].array.push_back(row); }
        for (const auto& t:snap.outgoing) { Json row=Json::obj(); row["id"]=t.id; row["state"]=t.state; row["bytes"]=Json::num(t.bytes); state["outgoing"].array.push_back(row); }
        for (const auto& t:snap.incoming) { Json row=Json::obj(); row["id"]=t.id; row["state"]=t.state; row["path"]=wideToUtf8(t.path); state["incoming"].array.push_back(row); }
        { std::lock_guard<std::mutex> lock(engine.impl_->mu); state["sessions"]=Json::num(engine.impl_->sessions.size()); }
        { std::ofstream out(root / L"snapshot.tmp", std::ios::binary); out << state.dump(); }
        MoveFileExW((root / L"snapshot.tmp").c_str(), (root / L"snapshot.json").c_str(), MOVEFILE_REPLACE_EXISTING);
        Sleep(10);
    }
    engine.stop();
    return 0;
}
