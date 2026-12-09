#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include "firewall.hpp"
#include <initguid.h>
#include <netfw.h>
#include <shellapi.h>
#include <bcrypt.h>
#include <algorithm>
#include <cwchar>
#include <mutex>
#include <thread>
#include <vector>

namespace glassdrop::firewall {
namespace {
constexpr wchar_t HelperFlag[] = L"--firewall-helper";
constexpr wchar_t AttemptKey[] = L"Software\\GlassDrop\\FirewallAttempts";
constexpr wchar_t RulePrefix[] = L"GlassDrop.Private.LocalSubnet.TCP.v1.";

class ComApartment {
public:
    HRESULT result = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    ~ComApartment() { if (SUCCEEDED(result)) CoUninitialize(); }
};
template<class T> class ComPtr {
public:
    T* value = nullptr;
    ~ComPtr() { if (value) value->Release(); }
    T* operator->() const { return value; }
    T** out() { return &value; }
};
class Handle {
public:
    HANDLE value = nullptr;
    explicit Handle(HANDLE h = nullptr) : value(h) {}
    ~Handle() { if (value && value != INVALID_HANDLE_VALUE) CloseHandle(value); }
    bool valid() const { return value && value != INVALID_HANDLE_VALUE; }
};
class Bstr {
public:
    BSTR value = nullptr;
    Bstr() = default;
    explicit Bstr(const std::wstring& text) : value(SysAllocStringLen(text.data(), static_cast<UINT>(text.size()))) {}
    ~Bstr() { SysFreeString(value); }
    std::wstring text() const { return value ? std::wstring(value, SysStringLen(value)) : L""; }
};
bool same(const std::wstring& a, const std::wstring& b) {
    return CompareStringOrdinal(a.data(), static_cast<int>(a.size()), b.data(), static_cast<int>(b.size()), TRUE) == CSTR_EQUAL;
}
HRESULT winError(DWORD error = GetLastError()) { return HRESULT_FROM_WIN32(error ? error : ERROR_GEN_FAILURE); }
Status failure(HRESULT error, const std::wstring& detail) {
    Status s; s.phase = Phase::Failed; s.error = static_cast<unsigned long>(error); s.detail = detail; return s;
}

// Resolve the actual executable, not argv[0], the working directory, a PATH lookup,
// a caller-supplied target, or a network path whose elevation may resolve differently.
HRESULT canonicalFile(const std::wstring& path, std::wstring& result) {
    Handle file(CreateFileW(path.c_str(), FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                            nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
    if (!file.valid()) return winError();
    BY_HANDLE_FILE_INFORMATION info{};
    if (!GetFileInformationByHandle(file.value, &info)) return winError();
    if (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) return E_INVALIDARG;
    std::vector<wchar_t> buffer(32768);
    DWORD count = GetFinalPathNameByHandleW(file.value, buffer.data(), static_cast<DWORD>(buffer.size()), FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    if (!count || count >= buffer.size()) return winError(count ? ERROR_FILENAME_EXCED_RANGE : GetLastError());
    result.assign(buffer.data(), count);
    if (result.rfind(L"\\\\?\\", 0) == 0) result.erase(0, 4);
    if (result.size() < 7 || result[1] != L':' || result[2] != L'\\' || !same(result.substr(result.size() - 4), L".exe")) return E_INVALIDARG;
    wchar_t root[] = {result[0], L':', L'\\', 0};
    UINT drive = GetDriveTypeW(root);
    if (drive != DRIVE_FIXED && drive != DRIVE_REMOVABLE && drive != DRIVE_RAMDISK) return HRESULT_FROM_WIN32(ERROR_BAD_PATHNAME);
    return S_OK;
}
HRESULT selfPath(std::wstring& path) {
    std::vector<wchar_t> buffer(32768);
    DWORD count = GetModuleFileNameW(nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (!count || count >= buffer.size()) return winError(count ? ERROR_FILENAME_EXCED_RANGE : GetLastError());
    return canonicalFile(std::wstring(buffer.data(), count), path);
}
HRESULT identity(const std::wstring& path, uint16_t port, std::wstring& id) {
    std::wstring lower(path.size(), L'\0');
    if (!LCMapStringEx(LOCALE_NAME_INVARIANT, LCMAP_LOWERCASE, path.data(), static_cast<int>(path.size()),
                       lower.data(), static_cast<int>(lower.size()), nullptr, nullptr, 0)) return winError();
    lower += L"|" + std::to_wstring(port);
    BCRYPT_ALG_HANDLE algorithm = nullptr;
    NTSTATUS status = BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0);
    if (status < 0) return E_FAIL;
    unsigned char hash[32]{};
    status = BCryptHash(algorithm, nullptr, 0, reinterpret_cast<PUCHAR>(lower.data()),
                        static_cast<ULONG>(lower.size() * sizeof(wchar_t)), hash, sizeof(hash));
    BCryptCloseAlgorithmProvider(algorithm, 0);
    if (status < 0) return E_FAIL;
    constexpr wchar_t hex[] = L"0123456789abcdef";
    id.clear(); for (unsigned char byte : hash) { id += hex[byte >> 4]; id += hex[byte & 15]; }
    return S_OK;
}
HRESULT createPolicy(ComPtr<INetFwPolicy2>& policy) {
    return CoCreateInstance(CLSID_NetFwPolicy2, nullptr, CLSCTX_INPROC_SERVER, IID_INetFwPolicy2,
                            reinterpret_cast<void**>(policy.out()));
}

// Every relevant condition is checked. An existing name alone does not establish
// readiness (e.g. an old path, wrong port, disabled rule or an accidental Public rule).
HRESULT matches(INetFwRule* rule, const std::wstring& path, uint16_t port, bool& result) {
    result = false;
    Bstr application, localPorts, remotePorts, remoteAddresses, localAddresses, service, interfaceTypes;
    long protocol = 0, profiles = 0;
    NET_FW_RULE_DIRECTION direction{}; NET_FW_ACTION action{};
    VARIANT_BOOL enabled = VARIANT_FALSE, edge = VARIANT_TRUE;
    HRESULT hr;
#define READ_RULE(call) if (FAILED(hr = (call))) return hr
    READ_RULE(rule->get_ApplicationName(&application.value));
    READ_RULE(rule->get_Protocol(&protocol));
    if (protocol != NET_FW_IP_PROTOCOL_TCP) return S_OK;
    READ_RULE(rule->get_LocalPorts(&localPorts.value));
    READ_RULE(rule->get_RemotePorts(&remotePorts.value));
    READ_RULE(rule->get_RemoteAddresses(&remoteAddresses.value));
    READ_RULE(rule->get_LocalAddresses(&localAddresses.value));
    READ_RULE(rule->get_ServiceName(&service.value));
    READ_RULE(rule->get_InterfaceTypes(&interfaceTypes.value));
    READ_RULE(rule->get_Profiles(&profiles));
    READ_RULE(rule->get_Direction(&direction));
    READ_RULE(rule->get_Action(&action));
    READ_RULE(rule->get_Enabled(&enabled));
    READ_RULE(rule->get_EdgeTraversal(&edge));
    VARIANT interfaces; VariantInit(&interfaces);
    hr = rule->get_Interfaces(&interfaces);
    bool anyInterface = interfaces.vt == VT_EMPTY || interfaces.vt == VT_NULL;
    VariantClear(&interfaces);
    if (FAILED(hr)) return hr;
    ComPtr<INetFwRule2> rule2;
    READ_RULE(rule->QueryInterface(IID_INetFwRule2, reinterpret_cast<void**>(rule2.out())));
    long edgeOptions = -1;
    READ_RULE(rule2->get_EdgeTraversalOptions(&edgeOptions));
    ComPtr<INetFwRule3> rule3;
    READ_RULE(rule->QueryInterface(IID_INetFwRule3, reinterpret_cast<void**>(rule3.out())));
    Bstr package, localUsers, remoteUsers, remoteMachines;
    // An unset optional SecureFlags can return S_OK without writing its output.
    // Default to NET_FW_AUTHENTICATE_NONE; explicitly returned nonzero flags still fail below.
    long secureFlags = 0;
    READ_RULE(rule3->get_LocalAppPackageId(&package.value));
    READ_RULE(rule3->get_LocalUserAuthorizedList(&localUsers.value));
    READ_RULE(rule3->get_RemoteUserAuthorizedList(&remoteUsers.value));
    READ_RULE(rule3->get_RemoteMachineAuthorizedList(&remoteMachines.value));
    READ_RULE(rule3->get_SecureFlags(&secureFlags));
#undef READ_RULE
    result = same(application.text(), path) && protocol == NET_FW_IP_PROTOCOL_TCP &&
             localPorts.text() == std::to_wstring(port) && remotePorts.text() == L"*" &&
             same(remoteAddresses.text(), L"LocalSubnet") && localAddresses.text() == L"*" &&
             service.text().empty() && same(interfaceTypes.text(), L"All") && anyInterface &&
             profiles == NET_FW_PROFILE2_PRIVATE && direction == NET_FW_RULE_DIR_IN &&
             action == NET_FW_ACTION_ALLOW && enabled == VARIANT_TRUE && edge == VARIANT_FALSE && edgeOptions == 0 &&
              package.text().empty() && localUsers.text().empty() && remoteUsers.text().empty() &&
              remoteMachines.text().empty() && secureFlags == 0;
    return S_OK;
}
HRESULT equivalentRule(INetFwRules* rules, const std::wstring& path, uint16_t port, bool& found) {
    found = false;
    ComPtr<IUnknown> collection;
    HRESULT hr = rules->get__NewEnum(collection.out());
    if (FAILED(hr)) return hr;
    ComPtr<IEnumVARIANT> iterator;
    hr = collection->QueryInterface(IID_IEnumVARIANT, reinterpret_cast<void**>(iterator.out()));
    if (FAILED(hr)) return hr;
    for (;;) {
        VARIANT item; VariantInit(&item);
        hr = iterator->Next(1, &item, nullptr);
        if (hr != S_OK) { VariantClear(&item); return hr == S_FALSE ? S_OK : hr; }
        ComPtr<INetFwRule> rule;
        HRESULT query = item.vt == VT_DISPATCH && item.pdispVal
            ? item.pdispVal->QueryInterface(IID_INetFwRule, reinterpret_cast<void**>(rule.out())) : E_NOINTERFACE;
        VariantClear(&item);
        if (FAILED(query)) continue;
        Bstr application;
        hr = rule->get_ApplicationName(&application.value);
        if (FAILED(hr) || !same(application.text(), path)) continue;
        hr = matches(rule.value, path, port, found);
        if (FAILED(hr) || found) return hr;
    }
}
Status inspectPolicy(INetFwPolicy2* policy, const std::wstring& path, const std::wstring& id, uint16_t port) {
    Status s; s.phase = Phase::NeedsRepair;
    long profiles = 0;
    HRESULT hr = policy->get_CurrentProfileTypes(&profiles);
    if (FAILED(hr)) return failure(hr, L"无法读取当前 Windows 网络类别，请稍后重新检测。");
    s.profilesKnown = true;
    s.privateNetwork = (profiles & NET_FW_PROFILE2_PRIVATE) != 0;
    s.publicNetwork = (profiles & NET_FW_PROFILE2_PUBLIC) != 0;
    VARIANT_BOOL enabled = VARIANT_TRUE, blocked = VARIANT_FALSE;
    hr = policy->get_FirewallEnabled(NET_FW_PROFILE2_PRIVATE, &enabled);
    if (FAILED(hr)) return failure(hr, L"无法读取专用网络防火墙状态。");
    hr = policy->get_BlockAllInboundTraffic(NET_FW_PROFILE2_PRIVATE, &blocked);
    if (FAILED(hr)) return failure(hr, L"无法读取专用网络的入站策略。");
    s.firewallDisabled = enabled == VARIANT_FALSE;
    s.policyBlocked = blocked == VARIANT_TRUE;
    NET_FW_MODIFY_STATE modify = NET_FW_MODIFY_STATE_OK;
    hr = policy->get_LocalPolicyModifyState(&modify);
    if (FAILED(hr)) return failure(hr, L"无法读取 Windows 防火墙策略状态。");
    // This property applies to active profiles; only interpret it as a Private
    // policy restriction while a Private connection is actually active.
    if (s.privateNetwork && modify != NET_FW_MODIFY_STATE_OK) s.policyBlocked = true;
    ComPtr<INetFwRules> rules;
    hr = policy->get_Rules(rules.out());
    if (FAILED(hr)) return failure(hr, L"无法读取 Windows 防火墙规则。");
    Bstr name(std::wstring(RulePrefix) + id);
    if (!name.value) return failure(E_OUTOFMEMORY, L"无法准备防火墙规则名称。");
    ComPtr<INetFwRule> rule;
    hr = rules->Item(name.value, rule.out());
    if (hr == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)) {
        bool equivalent = false;
        hr = equivalentRule(rules.value, path, port, equivalent);
        if (FAILED(hr)) return failure(hr, L"无法核对当前程序的现有防火墙规则。");
        s.ruleReady = equivalent;
        s.phase = equivalent ? Phase::Ready : Phase::NeedsRepair;
        s.detail = equivalent ? L"已检测到当前程序的有效规则：TCP " + std::to_wstring(port) + L"、专用网络、本地子网。"
                              : L"尚未配置当前程序的连接规则。请在配置时允许 Windows 管理员授权。";
        return s;
    }
    if (FAILED(hr)) return failure(hr, L"无法检测当前程序的防火墙规则。");
    bool valid = false;
    hr = matches(rule.value, path, port, valid);
    if (FAILED(hr)) return failure(hr, L"无法核对防火墙规则条件。");
    s.ruleReady = valid;
    s.phase = valid ? Phase::Ready : Phase::NeedsRepair;
    s.detail = valid ? L"仅允许当前程序通过 TCP " + std::to_wstring(port) + L" 接受专用网络中本地子网的连接。"
                     : L"当前规则的路径、端口或访问范围不正确，需要重新配置。";
    return s;
}
HRESULT installRule(INetFwPolicy2* policy, const std::wstring& path, const std::wstring& id, uint16_t port) {
    ComPtr<INetFwRules> rules;
    HRESULT hr = policy->get_Rules(rules.out());
    if (FAILED(hr)) return hr;
    ComPtr<INetFwRule> rule;
    hr = CoCreateInstance(CLSID_NetFwRule, nullptr, CLSCTX_INPROC_SERVER, IID_INetFwRule, reinterpret_cast<void**>(rule.out()));
    if (FAILED(hr)) return hr;
    Bstr name(std::wstring(RulePrefix) + id), application(path), ports(std::to_wstring(port)), any(L"*"),
         localSubnet(L"LocalSubnet"), all(L"All"), description(L"GlassDrop HTTPS: this executable, Private network, LocalSubnet only.");
    if (!name.value || !application.value || !ports.value || !any.value || !localSubnet.value || !all.value || !description.value) return E_OUTOFMEMORY;
#define SET_RULE(call) if (FAILED(hr = (call))) return hr
    SET_RULE(rule->put_Name(name.value));
    SET_RULE(rule->put_Description(description.value));
    SET_RULE(rule->put_ApplicationName(application.value));
    SET_RULE(rule->put_Protocol(NET_FW_IP_PROTOCOL_TCP));
    SET_RULE(rule->put_LocalPorts(ports.value));
    SET_RULE(rule->put_RemotePorts(any.value));
    SET_RULE(rule->put_LocalAddresses(any.value));
    SET_RULE(rule->put_RemoteAddresses(localSubnet.value));
    SET_RULE(rule->put_Profiles(NET_FW_PROFILE2_PRIVATE));
    SET_RULE(rule->put_Direction(NET_FW_RULE_DIR_IN));
    SET_RULE(rule->put_Action(NET_FW_ACTION_ALLOW));
    SET_RULE(rule->put_InterfaceTypes(all.value));
    SET_RULE(rule->put_EdgeTraversal(VARIANT_FALSE));
    ComPtr<INetFwRule2> rule2;
    SET_RULE(rule->QueryInterface(IID_INetFwRule2, reinterpret_cast<void**>(rule2.out())));
    SET_RULE(rule2->put_EdgeTraversalOptions(0));
    SET_RULE(rule->put_Enabled(VARIANT_TRUE));
    // Recreate our own rule to discard hidden service/interface constraints. Never
    // modify unrelated rules, firewall defaults, profile categories or Public access.
    hr = rules->Remove(name.value);
    if (FAILED(hr) && hr != HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)) return hr;
    SET_RULE(rules->Add(rule.value));
#undef SET_RULE
    Status check = inspectPolicy(policy, path, id, port);
    return check.ruleReady ? S_OK : (check.error ? static_cast<HRESULT>(check.error) : E_FAIL);
}
bool elevated() {
    HANDLE raw = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &raw)) return false;
    Handle token(raw); TOKEN_ELEVATION elevation{}; DWORD size = 0;
    return GetTokenInformation(token.value, TokenElevation, &elevation, sizeof(elevation), &size) && elevation.TokenIsElevated;
}
bool decimal(const wchar_t* value, DWORD& number) {
    if (!value || !*value || (value[0] == L'0' && value[1])) return false;
    unsigned long long parsed = 0;
    for (const wchar_t* p = value; *p; ++p) {
        if (*p < L'0' || *p > L'9') return false;
        parsed = parsed * 10 + (*p - L'0');
        if (parsed > MAXDWORD) return false;
    }
    number = static_cast<DWORD>(parsed); return number != 0;
}
HRESULT verifyParent(DWORD pid, const std::wstring& path, Handle& parent) {
    if (pid == GetCurrentProcessId()) return E_INVALIDARG;
    parent.value = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, pid);
    if (!parent.valid()) return winError();
    if (WaitForSingleObject(parent.value, 0) != WAIT_TIMEOUT) return E_INVALIDARG;
    DWORD parentSession = 0, helperSession = 0;
    if (!ProcessIdToSessionId(pid, &parentSession) || !ProcessIdToSessionId(GetCurrentProcessId(), &helperSession)) return winError();
    if (parentSession != helperSession) return E_ACCESSDENIED;
    FILETIME parentCreated{}, helperCreated{}, exited{}, kernel{}, user{};
    if (!GetProcessTimes(parent.value, &parentCreated, &exited, &kernel, &user) ||
        !GetProcessTimes(GetCurrentProcess(), &helperCreated, &exited, &kernel, &user)) return winError();
    if (CompareFileTime(&parentCreated, &helperCreated) > 0) return E_INVALIDARG;
    std::vector<wchar_t> buffer(32768); DWORD length = static_cast<DWORD>(buffer.size());
    if (!QueryFullProcessImageNameW(parent.value, 0, buffer.data(), &length)) return winError();
    std::wstring parentPath;
    HRESULT hr = canonicalFile(std::wstring(buffer.data(), length), parentPath);
    return FAILED(hr) ? hr : (same(path, parentPath) ? S_OK : E_ACCESSDENIED);
}
// Stored in the original, unelevated user's HKCU before invoking UAC. A cancelled
// or failed automatic attempt stays suppressed across restarts at this path/port.
HRESULT automaticAttempt(const std::wstring& id, bool& allowed) {
    allowed = false; HKEY key = nullptr;
    LSTATUS result = RegCreateKeyExW(HKEY_CURRENT_USER, AttemptKey, 0, nullptr, 0, KEY_QUERY_VALUE | KEY_SET_VALUE, nullptr, &key, nullptr);
    if (result != ERROR_SUCCESS) return HRESULT_FROM_WIN32(result);
    DWORD value = 0, type = 0, size = sizeof(value);
    result = RegQueryValueExW(key, id.c_str(), nullptr, &type, reinterpret_cast<BYTE*>(&value), &size);
    if (result == ERROR_FILE_NOT_FOUND) {
        value = 1;
        result = RegSetValueExW(key, id.c_str(), 0, REG_DWORD, reinterpret_cast<const BYTE*>(&value), sizeof(value));
        allowed = result == ERROR_SUCCESS;
    } else if (result == ERROR_SUCCESS) {
        // Any existing value suppresses another automatic prompt, even if damaged.
        allowed = false;
    }
    RegCloseKey(key);
    return result == ERROR_SUCCESS ? S_OK : HRESULT_FROM_WIN32(result);
}
HRESULT invokeHelper(HWND owner, const std::wstring& path, uint16_t port) {
    std::wstring parameters = std::wstring(HelperFlag) + L" " + std::to_wstring(port) + L" " + std::to_wstring(GetCurrentProcessId());
    SHELLEXECUTEINFOW execute{}; execute.cbSize = sizeof(execute);
    execute.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI;
    DWORD ownerProcess = 0;
    if (!owner || !GetWindowThreadProcessId(owner, &ownerProcess) || ownerProcess != GetCurrentProcessId())
        return HRESULT_FROM_WIN32(ERROR_CANCELLED);
    execute.hwnd = owner;
    execute.lpVerb = L"runas"; execute.lpFile = path.c_str();
    execute.lpParameters = parameters.c_str(); execute.nShow = SW_HIDE;
    if (!ShellExecuteExW(&execute)) return winError();
    Handle process(execute.hProcess);
    if (!process.valid()) return E_FAIL;
    if (WaitForSingleObject(process.value, INFINITE) != WAIT_OBJECT_0) return winError();
    DWORD result = ERROR_GEN_FAILURE;
    if (!GetExitCodeProcess(process.value, &result)) return winError();
    return static_cast<HRESULT>(result);
}
} // namespace

Status inspect(uint16_t port) {
    if (port != ServicePort) return failure(E_INVALIDARG, L"服务端口不受支持。");
    ComApartment apartment;
    if (FAILED(apartment.result)) return failure(apartment.result, L"无法初始化 Windows 防火墙组件。");
    std::wstring path, id;
    HRESULT hr = selfPath(path);
    if (SUCCEEDED(hr)) hr = identity(path, port, id);
    if (FAILED(hr)) return failure(hr, L"无法验证当前程序路径，请将程序放在本机磁盘后重试。");
    ComPtr<INetFwPolicy2> policy;
    hr = createPolicy(policy);
    return FAILED(hr) ? failure(hr, L"无法连接 Windows 防火墙服务。") : inspectPolicy(policy.value, path, id, port);
}
bool isHelperInvocation(int argc, wchar_t** argv) {
    for (int i = 1; i < argc; ++i) if (std::wstring(argv[i]).rfind(HelperFlag, 0) == 0) return true;
    return false;
}
int runHelper(int argc, wchar_t** argv) {
    DWORD port = 0, parent = 0;
    if (argc != 4 || std::wcscmp(argv[1], HelperFlag) != 0 || !decimal(argv[2], port) ||
        port != ServicePort || !decimal(argv[3], parent)) return static_cast<int>(E_INVALIDARG);
    Handle parentProcess;
    std::wstring path, id;
    HRESULT hr = selfPath(path);
    if (SUCCEEDED(hr)) hr = verifyParent(parent, path, parentProcess);
    if (FAILED(hr)) return static_cast<int>(hr);
    if (!elevated()) return static_cast<int>(E_ACCESSDENIED);
    hr = identity(path, static_cast<uint16_t>(port), id);
    if (FAILED(hr)) return static_cast<int>(hr);
    ComApartment apartment;
    if (FAILED(apartment.result)) return static_cast<int>(apartment.result);
    ComPtr<INetFwPolicy2> policy;
    hr = createPolicy(policy);
    // Keep the verified process handle alive to prevent PID reuse during UAC/COM work.
    if (SUCCEEDED(hr) && WaitForSingleObject(parentProcess.value, 0) != WAIT_TIMEOUT) hr = E_ABORT;
    if (SUCCEEDED(hr)) hr = installRule(policy.value, path, id, static_cast<uint16_t>(port));
    return static_cast<int>(hr);
}

struct Controller::State { mutable std::mutex mutex; Status status; bool working = false; bool stopping = false; };
Controller::Controller() : state_(std::make_shared<State>()) {}
Controller::~Controller() { stop(); }
void Controller::stop() { std::lock_guard<std::mutex> lock(state_->mutex); state_->stopping = true; }
Status Controller::snapshot() const { std::lock_guard<std::mutex> lock(state_->mutex); return state_->status; }
void Controller::begin(HWND owner, uint16_t port) { launch(owner, port, true, false); }
void Controller::repair(HWND owner, uint16_t port) { launch(owner, port, false, true); }
void Controller::refresh(uint16_t port) { launch(nullptr, port, false, false); }
void Controller::launch(HWND owner, uint16_t port, bool automatic, bool repair) {
    auto state = state_;
    Status previous;
    {
        std::lock_guard<std::mutex> lock(state->mutex);
        if (state->working || state->stopping) return;
        previous = state->status;
        state->working = true;
        if (automatic || repair) state->status.phase = Phase::Checking;
    }
    // No App pointers are captured: closing the GUI while UAC is visible
    // never blocks shutdown or dereferences a destroyed App. This worker owns COM.
    std::thread([state, owner, port, automatic, repair, previous]() {
        auto stopped = [&]() { std::lock_guard<std::mutex> lock(state->mutex); return state->stopping; };
        auto publish = [&](Status s, bool finished) {
            std::lock_guard<std::mutex> lock(state->mutex);
            if (!state->stopping) state->status = std::move(s);
            if (finished || state->stopping) state->working = false;
        };
        if (stopped()) return;
        ComApartment apartment;
        if (FAILED(apartment.result)) { publish(failure(apartment.result, L"无法初始化 Windows 防火墙组件。"), true); return; }
        std::wstring path, id;
        HRESULT hr = port == ServicePort ? selfPath(path) : E_INVALIDARG;
        if (SUCCEEDED(hr)) hr = identity(path, port, id);
        if (FAILED(hr)) { publish(failure(hr, L"无法验证程序路径，请将程序放在本机磁盘后重试。"), true); return; }
        ComPtr<INetFwPolicy2> policy;
        hr = createPolicy(policy);
        if (FAILED(hr)) { publish(failure(hr, L"无法连接 Windows 防火墙服务。"), true); return; }
        Status status = inspectPolicy(policy.value, path, id, port);
        if (!automatic && !repair && !status.ruleReady && status.phase != Phase::Failed &&
            (previous.phase == Phase::Cancelled || previous.phase == Phase::Failed)) {
            status.phase = previous.phase; status.error = previous.error; status.detail = previous.detail;
        }
        if (status.phase == Phase::Failed || status.ruleReady || (!automatic && !repair) || status.policyBlocked) {
            publish(status, true); return;
        }
        if (stopped()) return;
        Handle mutex(CreateMutexW(nullptr, FALSE, (L"Local\\GlassDrop.Firewall." + id).c_str()));
        if (!mutex.valid()) { publish(failure(winError(), L"无法协调防火墙配置，请点击重新配置重试。"), true); return; }
        DWORD wait = WaitForSingleObject(mutex.value, 0);
        if (wait != WAIT_OBJECT_0 && wait != WAIT_ABANDONED) {
            status.phase = Phase::NeedsRepair;
            status.detail = L"另一个 GlassDrop 正在配置连接，请稍后点击重新检测。";
            publish(status, true); return;
        }
        // Hold the mutex until UAC/helper completes, including the registry check.
        struct Unlock { HANDLE handle; ~Unlock() { ReleaseMutex(handle); } } unlock{mutex.value};
        status = inspectPolicy(policy.value, path, id, port);
        if (status.phase == Phase::Failed || status.ruleReady) { publish(status, true); return; }
        if (stopped()) return;
        bool allowed = repair;
        if (repair) { bool unused = false; automaticAttempt(id, unused); }
        if (automatic) {
            hr = automaticAttempt(id, allowed);
            if (FAILED(hr)) {
                status.phase = Phase::NeedsRepair; status.error = static_cast<unsigned long>(hr);
                status.detail = L"无法保存首次授权记录，已暂停自动授权。请点击重新配置。";
                publish(status, true); return;
            }
        }
        if (!allowed) {
            status.phase = Phase::NeedsRepair;
            status.detail = L"此程序路径已自动请求过授权。请点击重新配置，再允许 Windows 管理员授权。";
            publish(status, true); return;
        }
        status.phase = Phase::Configuring;
        status.detail = L"请在 Windows 管理员授权中允许配置。只提升防火墙助手，文件传输继续使用普通权限。";
        publish(status, false);
        if (stopped()) return;
        hr = invokeHelper(owner, path, port);
        if (stopped()) return;
        status = inspectPolicy(policy.value, path, id, port);
        if (!status.ruleReady) {
            status.phase = hr == HRESULT_FROM_WIN32(ERROR_CANCELLED) ? Phase::Cancelled : Phase::Failed;
            status.error = static_cast<unsigned long>(FAILED(hr) ? hr : E_FAIL);
            status.detail = status.phase == Phase::Cancelled ? L"已取消管理员授权，不会自动重复弹出。需要连接时请点击重新配置。"
                                                            : L"连接规则配置未完成。请点击重新配置；若仍失败，请检查防火墙服务或组织策略。";
        }
        publish(status, true);
    }).detach();
}
std::wstring title(const Status& s) {
    if (s.phase == Phase::Checking) return L"正在检测连接准备状态…";
    if (s.phase == Phase::Configuring) return L"正在配置专用网络连接…";
    if (s.policyBlocked) return L"防火墙策略阻止入站连接";
    if (s.phase == Phase::Cancelled) return L"管理员授权已取消";
    if (s.phase == Phase::Failed) return L"连接规则检测或配置失败";
    if (!s.ruleReady) return L"连接规则需要配置";
    if (!s.privateNetwork) return s.publicNetwork ? L"当前为公用网络，尚未允许连接" : L"未检测到专用网络连接";
    return L"专用网络连接规则已就绪";
}
std::wstring networkHint(const Status& s) {
    std::wstring text;
    if (!s.profilesKnown) text = L"仅配置专用网络，不会自动修改网络类别。";
    else if (s.publicNetwork && !s.privateNetwork) text = L"当前有公用网络连接，本应用未放行公用网络。若这是可信的家庭网络，可打开网络设置自行选择“专用”。";
    else if (s.publicNetwork) text = L"当前也有公用网络连接；规则仅对专用网络生效。请使用专用网络对应的本机地址。";
    else if (!s.privateNetwork) text = L"当前网络不是专用网络，规则暂不生效。可打开网络设置，确认可信的局域网连接。";
    else text = L"iPhone 与电脑须在同一局域网；路由器需允许有线和无线设备互访。";
    if (s.firewallDisabled) text += L" 系统专用网络防火墙当前已关闭，本应用未更改此设置。";
    if (s.policyBlocked) text += L" Windows 正在阻止入站连接或由组织策略管理，应用规则可能无法生效。";
    return text;
}
} // namespace glassdrop::firewall
