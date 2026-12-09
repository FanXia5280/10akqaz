#pragma once
#include <windows.h>
#include <cstdint>
#include <memory>
#include <string>

namespace glassdrop::firewall {
// The GUI currently serves HTTPS on this fixed port. Headless mode is independent.
constexpr uint16_t ServicePort = 39875;
enum class Phase { Checking, Configuring, Ready, NeedsRepair, Cancelled, Failed };
struct Status {
    Phase phase = Phase::Checking;
    bool ruleReady = false;
    bool profilesKnown = false;
    bool privateNetwork = false;
    bool publicNetwork = false;
    bool firewallDisabled = false;
    bool policyBlocked = false;
    unsigned long error = 0;
    std::wstring detail;
    bool busy() const { return phase == Phase::Checking || phase == Phase::Configuring; }
};
std::wstring title(const Status& status);
std::wstring networkHint(const Status& status);
// Read-only: never changes firewall settings or records an automatic attempt.
Status inspect(uint16_t port = ServicePort);
// A helper flag anywhere in argv must route here, so mixed modes cannot start a GUI.
bool isHelperInvocation(int argc, wchar_t** argv);
int runHelper(int argc, wchar_t** argv);

class Controller {
public:
    Controller();
    ~Controller();
    Controller(const Controller&) = delete;
    Controller& operator=(const Controller&) = delete;
    // Does not terminate a helper or wait for UAC; it prevents new work on shutdown.
    void stop();
    void begin(HWND owner, uint16_t port = ServicePort);
    void repair(HWND owner, uint16_t port = ServicePort);
    void refresh(uint16_t port = ServicePort);
    Status snapshot() const;
private:
    struct State;
    std::shared_ptr<State> state_;
    void launch(HWND owner, uint16_t port, bool automatic, bool repair);
};
} // namespace glassdrop::firewall
