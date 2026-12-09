#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include "core.hpp"
#include "firewall.hpp"
#include <windows.h>
#include <windowsx.h>
#include <commctrl.h>
#include <commdlg.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shlobj.h>
#include <gdiplus.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <iostream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

using namespace Gdiplus;
namespace {
constexpr UINT RefreshTimer = 1;
constexpr UINT FilesAdded = WM_APP + 2;
const Color Ink(255, 31, 42, 65), Muted(255, 111, 125, 150);
const Color Blue(255, 76, 108, 232), Green(255, 26, 151, 115);
struct Hit { RectF rect; int command; std::string value; };
enum Command { Send = 1, Receive, Devices, Settings, Add = 10, OpenFolder, ChooseFolder,
               CopyAddress, CopyFingerprint, RefreshCode, Forget, Accept = 20, Reject, Cancel, Reveal,
               RepairFirewall, CheckFirewall, NetworkSettings };

GraphicsPath* rounded(RectF r, float radius) {
    auto* p = new GraphicsPath();
    const float d = std::min(radius * 2, std::min(r.Width, r.Height));
    p->AddArc(r.X, r.Y, d, d, 180, 90);
    p->AddArc(r.GetRight()-d, r.Y, d, d, 270, 90);
    p->AddArc(r.GetRight()-d, r.GetBottom()-d, d, d, 0, 90);
    p->AddArc(r.X, r.GetBottom()-d, d, d, 90, 90);
    p->CloseFigure(); return p;
}
void shape(Graphics& g, RectF r, float radius, Color fill, Color border = Color(0,0,0,0)) {
    std::unique_ptr<GraphicsPath> p(rounded(r, radius));
    SolidBrush b(fill); g.FillPath(&b, p.get());
    if (border.GetA()) { Pen pen(border, 1); g.DrawPath(&pen, p.get()); }
}
void label(Graphics& g, const std::wstring& value, RectF r, float size=14, Color color=Ink,
           bool bold=false, StringAlignment align=StringAlignmentNear, bool wrap=false) {
    Font font(L"Microsoft YaHei UI", size, bold ? FontStyleBold : FontStyleRegular, UnitPixel);
    SolidBrush brush(color); StringFormat f;
    f.SetAlignment(align); f.SetLineAlignment(StringAlignmentCenter);
    f.SetTrimming(StringTrimmingEllipsisCharacter);
    if (!wrap) f.SetFormatFlags(StringFormatFlagsNoWrap);
    g.DrawString(value.c_str(), static_cast<INT>(value.size()), &font, r, &f, &brush);
}
std::wstring sizeText(uint64_t n) {
    wchar_t b[64]{};
    if (n >= 1024ULL*1024*1024) swprintf_s(b,L"%.2f GB",n/(1024.0*1024*1024));
    else if (n >= 1024*1024) swprintf_s(b,L"%.1f MB",n/(1024.0*1024));
    else if (n >= 1024) swprintf_s(b,L"%.1f KB",n/1024.0);
    else swprintf_s(b,L"%llu B",static_cast<unsigned long long>(n));
    return b;
}
std::wstring stateText(const glassdrop::Transfer& t) {
    if (t.state=="completed") return L"已完成 · SHA-256 校验通过";
    if (t.state=="cancelled") return L"已取消";
    if (t.state=="error") return L"传输失败 · 请重新选择文件";
    if (t.state=="preparing") return L"正在计算文件校验值…";
    if (t.state=="transferring" || t.state=="uploading") return L"正在传输 · " + sizeText(t.bytes) + L" / " + sizeText(t.size);
    return L"已就绪 · 等待 iPhone 接收";
}
void copyText(HWND hwnd,const std::wstring& text) {
    if (!OpenClipboard(hwnd)) return;
    HGLOBAL mem=GlobalAlloc(GMEM_MOVEABLE,(text.size()+1)*sizeof(wchar_t));
    if (mem) {
        auto* p=static_cast<wchar_t*>(GlobalLock(mem));
        if (p) { memcpy(p,text.c_str(),(text.size()+1)*sizeof(wchar_t)); GlobalUnlock(mem); EmptyClipboard(); if(!SetClipboardData(CF_UNICODETEXT,mem)) GlobalFree(mem); }
        else GlobalFree(mem);
    }
    CloseClipboard();
}
class App {
public:
    HWND window=nullptr;
    glassdrop::Engine engine;
    glassdrop::Snapshot snap;
    glassdrop::firewall::Controller firewall;
    glassdrop::firewall::Status connection;
    bool serviceAttempted=false;
    int exitCode=0;
    ULONGLONG lastFirewallCheck=0;
    std::vector<Hit> hits;
    int page=Send, hover=-1, focus=-1;
    float scale=1, scroll=0, scrollMax=0, width=1060, height=730;
    std::atomic<bool> preparing{false};
    std::thread prepareThread;
    std::wstring toast;
    ULONGLONG toastUntil=0;
    ~App(){ firewall.stop(); if(prepareThread.joinable()) prepareThread.join(); engine.stop(); }
    void notice(const std::wstring& message) { toast=message; toastUntil=GetTickCount64()+3500; InvalidateRect(window,nullptr,FALSE); }
    void button(Graphics& g, RectF r,const std::wstring& name,int command,const std::string& value="",bool primary=false,bool danger=false) {
        const int index=static_cast<int>(hits.size());
        Color bg=primary?Blue:Color(170,255,255,255), fg=primary?Color(255,255,255,255):Ink;
        if(danger){bg=Color(205,255,239,239);fg=Color(255,182,66,77);}
        if(index==hover) bg=primary?Color(255,61,90,216):Color(245,234,240,255);
        shape(g,r,11,bg,primary?Color(50,255,255,255):Color(190,255,255,255));
        if(index==focus) shape(g,RectF(r.X-2,r.Y-2,r.Width+4,r.Height+4),13,Color(0,0,0,0),Blue);
        label(g,name,r,12,fg,false,StringAlignmentCenter);
        hits.push_back({r,command,value});
    }
    void card(Graphics& g,RectF r,float radius=20) {
        shape(g,RectF(r.X,r.Y+4,r.Width,r.Height),radius,Color(10,68,82,128));
        shape(g,r,radius,Color(196,255,255,255),Color(220,255,255,255));
    }
    void logo(Graphics& g,RectF r) {
        std::unique_ptr<GraphicsPath> p(rounded(r,14));
        LinearGradientBrush brush(r,Color(255,112,149,255),Color(255,100,83,217),45);
        g.FillPath(&brush,p.get());
        Pen pen(Color(255,255,255,255),2.3f); pen.SetStartCap(LineCapRound);pen.SetEndCap(LineCapRound);
        const float x=r.X+r.Width*.5f,y=r.Y+r.Height*.5f;
        g.DrawLine(&pen,x,y-11,x,y+10);g.DrawLine(&pen,x-7,y-4,x,y-11);g.DrawLine(&pen,x+7,y-4,x,y-11);
        g.DrawArc(&pen,RectF(x-12,y-2,24,17),0,180);
    }
    void background(Graphics& g) {
        LinearGradientBrush bg(PointF(0,0),PointF(width,height),Color(255,233,241,255),Color(255,244,235,253));
        g.FillRectangle(&bg,RectF(0,0,width,height));
        auto glow=[&](RectF r,Color c){GraphicsPath p;p.AddEllipse(r);PathGradientBrush b(&p);b.SetCenterColor(c);Color edge(0,c.GetR(),c.GetG(),c.GetB());INT count=1;b.SetSurroundColors(&edge,&count);g.FillPath(&b,&p);};
        glow(RectF(width*.18f,-130,650,520),Color(160,186,206,255));
        glow(RectF(width-400,height-500,650,620),Color(130,206,180,253));
        glow(RectF(-250,height-430,580,600),Color(120,175,227,242));
    }
    void nav(Graphics& g) {
        shape(g,RectF(14,14,206,height-28),24,Color(134,255,255,255),Color(195,255,255,255));
        logo(g,RectF(32,35,44,44));label(g,L"GlassDrop",RectF(87,34,125,29),20,Ink,true);
        label(g,L"让文件，轻盈流动。",RectF(87,63,124,20),10,Muted);
        const wchar_t* names[]={L"发送文件",L"接收文件",L"设备连接",L"偏好设置"};
        const wchar_t* icons[]={L"↑",L"↓",L"◇",L"⚙"};
        for(int i=0;i<4;++i){RectF r(27,125.0f+i*53,180,44);int idx=static_cast<int>(hits.size());
            if(page==i+1) shape(g,r,13,Color(210,255,255,255),Color(240,255,255,255));
            else if(idx==hover) shape(g,r,13,Color(95,255,255,255));
            label(g,icons[i],RectF(43,r.Y,25,44),22,page==i+1?Blue:Muted);
            label(g,names[i],RectF(82,r.Y,120,44),14,page==i+1?Blue:Muted,page==i+1);
            if(idx==focus)shape(g,r,13,Color(0,0,0,0),Blue);
            hits.push_back({r,i+1,""});
        }
        card(g,RectF(28,height-163,178,92),15);
        const bool ready=snap.running&&connection.ruleReady&&connection.privateNetwork&&!connection.policyBlocked;
        SolidBrush dot(ready?Green:Muted);g.FillEllipse(&dot,RectF(41,height-145,7,7));
        label(g,connection.busy()?L"正在准备局域网连接":ready?L"专用网络规则已就绪":snap.running?L"连接仍需检查":L"服务尚未开启",RectF(57,height-153,140,26),11,Ink,true);
        label(g,snap.running?L"HTTPS 加密服务已开启":L"完成连接检查后启动服务",RectF(41,height-121,155,24),10,Muted);
        label(g,L"v0.1.2  ·  为你的设备而造",RectF(31,height-57,175,24),10,Muted);
    }
    void header(Graphics& g,float x,float w) {
        const wchar_t* titles[]={L"发送文件",L"接收文件",L"设备连接",L"偏好设置"};
        const wchar_t* descriptions[]={L"从 Windows 出发，即刻抵达 iPhone。",L"照片、文档和灵感，都有自己的落点。",L"一次配对，在同一个局域网里安心传送。",L"连接信息与信任，都在你的掌握之中。"};
        label(g,titles[page-1],RectF(x,26,w-270,40),26,Ink,true);
        label(g,descriptions[page-1],RectF(x,72,w-250,27),12,Muted);
        card(g,RectF(x+w-249,24,249,87),18);
        label(g,L"本机配对码",RectF(x+w-231,33,115,21),10,Muted);
        auto code=glassdrop::utf8ToWide(snap.pairingCode);
        if(code.size()==6)code.insert(3,L"  ");
        label(g,code.empty()?L"— — —":code,RectF(x+w-232,57,162,36),23,Blue,true);
        label(g,std::to_wstring(snap.pairingSecondsRemaining)+L" 秒",RectF(x+w-75,65,58,23),11,Muted,false,StringAlignmentFar);
        if(!snap.pairingRequests.empty()&&page!=Devices) button(g,RectF(x,116,w,37),L"有新的 iPhone 申请连接 · 点击前往确认",Devices,"",true);
        else if(!connection.ruleReady||!connection.privateNetwork||connection.policyBlocked)button(g,RectF(x,116,w,37),glassdrop::firewall::title(connection)+L" · 查看连接",Devices);
        else {label(g,L"●  HTTPS 加密",RectF(x,118,135,27),11,Green);label(g,L"无需互联网  /  不经过第三方服务器",RectF(x+137,118,w-137,27),11,Muted);}
    }
    void transfers(Graphics& g,float x,float y,float w,bool incoming) {
        const auto& list=incoming?snap.incoming:snap.outgoing;
        if(!incoming){card(g,RectF(x,y,w,110));
            shape(g,RectF(x+20,y+22,64,64),18,Color(170,229,235,255));
            label(g,L"↑",RectF(x+20,y+22,64,64),35,Blue,false,StringAlignmentCenter);
            label(g,L"把文件拖到这里",RectF(x+103,y+19,w-310,34),18,Ink,true);
            label(g,L"或选择文件，随后在 iPhone 上点接收",RectF(x+103,y+56,w-310,29),11,Muted);
            button(g,RectF(x+w-159,y+35,137,40),preparing?L"正在准备…":L"＋  选择文件",Add,"",true);y+=139;
        }else{card(g,RectF(x,y,w,105));
            label(g,L"文件保存位置",RectF(x+21,y+14,w-170,25),11,Muted);
            label(g,snap.receiveDirectory,RectF(x+21,y+43,w-172,27),13,Ink);
            label(g,L"同名自动编号 · 完整校验后保存",RectF(x+21,y+75,w-170,21),10,Muted);
            button(g,RectF(x+w-137,y+33,115,37),L"打开文件夹",OpenFolder);y+=133;
        }
        label(g,incoming?L"接收记录":L"发送队列",RectF(x,y,w,30),15,Ink,true);y+=44;
        if(list.empty()){card(g,RectF(x,y,w,150));label(g,incoming?L"等待来自 iPhone 的文件":L"还没有待发送的文件",RectF(x+22,y+33,w-44,33),17,Ink,true,StringAlignmentCenter);
            label(g,incoming?L"连接后，在 iPhone 上选择文件或照片即可发送。":L"选好文件后，iPhone 的接收列表会自动更新。",RectF(x+22,y+78,w-44,30),12,Muted,false,StringAlignmentCenter);y+=170;
        }else for(auto it=list.rbegin();it!=list.rend();++it){const auto& t=*it;card(g,RectF(x,y,w,91),16);
            shape(g,RectF(x+16,y+18,47,52),12,Color(160,231,237,252));
            label(g,t.incoming?L"↓":L"↑",RectF(x+16,y+18,47,52),26,t.state=="completed"?Green:Blue,false,StringAlignmentCenter);
            label(g,t.name,RectF(x+79,y+13,w-190,26),13,Ink,true);
            label(g,stateText(t),RectF(x+79,y+43,w-190,24),10,t.state=="completed"?Green:Muted);
            label(g,sizeText(t.size),RectF(x+w-121,y+13,101,24),11,Muted,false,StringAlignmentFar);
            if(t.state=="completed"&&incoming)button(g,RectF(x+w-100,y+45,79,28),L"查看",Reveal,t.id);
            else if(t.state!="completed"&&t.state!="cancelled"&&t.state!="error")button(g,RectF(x+w-100,y+45,79,28),incoming?L"取消":L"移除",Cancel,t.id);
            if(t.size&&(t.state=="transferring"||t.state=="uploading")){float progress=std::min(1.0,static_cast<double>(t.bytes)/t.size);shape(g,RectF(x+80,y+76,w-193,3),1,Color(150,218,225,243));if(progress>0)shape(g,RectF(x+80,y+76,(w-193)*progress,3),1,Blue);}
            y+=104;
        }
        scrollMax=std::max(0.0f,y-(height-76)+scroll);
    }
    void connectionCard(Graphics& g,float x,float y,float w) {
        card(g,RectF(x,y,w,248));
        const bool ready=connection.ruleReady&&connection.privateNetwork&&!connection.policyBlocked;
        label(g,glassdrop::firewall::title(connection),RectF(x+21,y+11,w-42,29),15,ready?Green:Ink,true);
        std::wstring detail=connection.detail;
        if(connection.error){wchar_t code[32]{};swprintf_s(code,L"  错误 0x%08lX",connection.error);detail+=code;}
        label(g,detail,RectF(x+21,y+45,w-42,49),11,Muted,false,StringAlignmentNear,true);
        label(g,glassdrop::firewall::networkHint(connection),RectF(x+21,y+98,w-42,73),11,Muted,false,StringAlignmentNear,true);
        if(connection.busy())label(g,L"正在准备连接，请稍候…",RectF(x+21,y+190,260,36),12,Muted);
        else {
            button(g,RectF(x+21,y+190,131,36),L"重新配置连接",RepairFirewall,"",!connection.ruleReady);
            button(g,RectF(x+164,y+190,111,36),L"重新检测",CheckFirewall);
        }
        button(g,RectF(x+w-168,y+190,147,36),L"打开网络设置",NetworkSettings);
    }
    void devices(Graphics& g,float x,float y,float w) {
        connectionCard(g,x,y,w);y+=265;
        label(g,L"等待你确认",RectF(x,y,w,29),15,Ink,true);y+=40;
        if(snap.pairingRequests.empty()){card(g,RectF(x,y,w,89));label(g,L"没有新的配对申请",RectF(x+21,y+14,w-42,28),14,Ink,true);label(g,L"在 iPhone 输入本机地址和配对码，然后回到这里允许连接。",RectF(x+21,y+49,w-42,25),11,Muted);y+=108;}
        for(const auto& p:snap.pairingRequests){card(g,RectF(x,y,w,87));label(g,p.name,RectF(x+20,y+13,w-233,28),14,Ink,true);label(g,L"来自 "+glassdrop::utf8ToWide(p.address),RectF(x+20,y+48,w-233,24),11,Muted);button(g,RectF(x+w-192,y+24,79,38),L"允许",Accept,p.id,true);button(g,RectF(x+w-102,y+24,79,38),L"拒绝",Reject,p.id,false,true);y+=100;}
        label(g,L"已信任的设备",RectF(x,y,w,29),15,Ink,true);y+=40;
        if(snap.devices.empty()){card(g,RectF(x,y,w,84));label(g,L"你的第一台 iPhone，正等着加入。",RectF(x+21,y+22,w-42,38),13,Muted);y+=99;}
        for(const auto& d:snap.devices){card(g,RectF(x,y,w,80));label(g,L"◇",RectF(x+17,y+15,42,48),27,Blue);label(g,d.name,RectF(x+73,y+12,w-100,29),14,Ink,true);label(g,L"已配对 · 保留连接凭据",RectF(x+73,y+44,w-100,24),11,Green);y+=94;}
        card(g,RectF(x,y,w,102));label(g,L"先让两台设备找到彼此",RectF(x+21,y+13,w-42,28),14,Ink,true);
        std::wstring address=snap.addresses.empty()?L"暂无私网地址，请检查网线或网络设置":glassdrop::utf8ToWide(snap.addresses.front())+L":"+std::to_wstring(snap.port);
        label(g,address,RectF(x+21,y+47,w-190,32),17,Blue,true);button(g,RectF(x+w-144,y+43,122,37),L"复制本机地址",CopyAddress);y+=117;
        label(g,L"有线电脑和无线 iPhone 可以互传，只需路由器允许设备互访。",RectF(x,y,w,34),11,Muted,false,StringAlignmentNear,true);y+=50;
        scrollMax=std::max(0.0f,y-(height-76)+scroll);
    }
    void settings(Graphics& g,float x,float y,float w) {
        card(g,RectF(x,y,w,82));label(g,L"这台 Windows",RectF(x+21,y+11,w-42,25),11,Muted);label(g,snap.deviceName,RectF(x+21,y+40,w-42,29),16,Ink,true);y+=97;
        card(g,RectF(x,y,w,116));label(g,L"局域网地址",RectF(x+21,y+11,w-42,25),11,Muted);
        std::wstring ips;for(const auto& ip:snap.addresses){if(!ips.empty())ips+=L"   /   ";ips+=glassdrop::utf8ToWide(ip)+L":"+std::to_wstring(snap.port);}
        label(g,ips.empty()?L"暂无可用的私网 IPv4 地址":ips,RectF(x+21,y+42,w-174,31),13,Blue,true);button(g,RectF(x+w-145,y+40,124,35),L"复制地址",CopyAddress);label(g,L"首次启动自动准备专用网络连接，按需请求一次管理员授权。",RectF(x+21,y+80,w-42,24),11,Muted);y+=131;
        connectionCard(g,x,y,w);y+=265;
        card(g,RectF(x,y,w,172));label(g,L"证书指纹 · SHA-256",RectF(x+21,y+12,w-42,25),11,Muted);
        std::wstring fp=glassdrop::utf8ToWide(snap.certificateSha256), formatted;
        for(size_t i=0;i<fp.size();i+=4){if(i&&i%32==0)formatted+=L"\n";else if(i)formatted+=L"  ";formatted+=fp.substr(i,4);}
        label(g,formatted,RectF(x+21,y+43,w-42,56),13,Ink,true,StringAlignmentNear,true);
        label(g,L"在 iPhone 首次连接界面核对完整指纹，再确认信任。",RectF(x+21,y+113,w-185,39),11,Muted,false,StringAlignmentNear,true);button(g,RectF(x+w-145,y+116,124,35),L"复制完整指纹",CopyFingerprint);y+=187;
        card(g,RectF(x,y,w,92));label(g,L"接收文件夹",RectF(x+21,y+11,w-42,25),11,Muted);label(g,snap.receiveDirectory,RectF(x+21,y+43,w-184,29),12,Ink);button(g,RectF(x+w-145,y+38,124,35),L"更改保存位置",ChooseFolder);y+=107;
        label(g,L"信任管理",RectF(x,y,w,30),15,Ink,true);y+=41;button(g,RectF(x,y,149,38),L"刷新配对码",RefreshCode);button(g,RectF(x+164,y,163,38),L"忘记全部设备",Forget,"",false,true);y+=59;
        label(g,L"GlassDrop 0.1.2 · C++ 原生客户端\nWindows 11 使用系统 Acrylic 背景，配合半透明玻璃卡片。",RectF(x,y,w,54),11,Muted,false,StringAlignmentNear,true);y+=74;
        scrollMax=std::max(0.0f,y-(height-76)+scroll);
    }
    void paint() {
        PAINTSTRUCT ps{};HDC dc=BeginPaint(window,&ps);RECT rc{};GetClientRect(window,&rc);
        if(rc.right<=0||rc.bottom<=0){EndPaint(window,&ps);return;}
        scale=GetDpiForWindow(window)/96.0f;width=rc.right/scale;height=rc.bottom/scale;
        Bitmap buffer(rc.right,rc.bottom,PixelFormat32bppPARGB);Graphics g(&buffer);
        g.SetSmoothingMode(SmoothingModeAntiAlias);g.SetTextRenderingHint(TextRenderingHintAntiAliasGridFit);g.ScaleTransform(scale,scale);
        hits.clear();background(g);nav(g);const float x=246,w=width-x-28;header(g,x,w);
        const size_t contentHitStart=hits.size();
        GraphicsState saved=g.Save();g.SetClip(RectF(x-3,169,w+6,height-247));
        const float y=178-scroll;
        if(page==Send||page==Receive)transfers(g,x,y,w,page==Receive);else if(page==Devices)devices(g,x,y,w);else settings(g,x,y,w);
        // Off-screen content must not receive clicks.
        for(size_t i=contentHitStart;i<hits.size();++i){auto& h=hits[i];if(h.rect.Y<169||h.rect.GetBottom()>height-78)h.command=0;}
        g.Restore(saved);
        if(scroll>0)button(g,RectF(width-62,171,30,27),L"↑",100);
        if(scrollMax>scroll+1){SolidBrush b(Color(95,131,142,176));g.FillRectangle(&b,RectF(width-11,183+(height-280)*scroll/(scrollMax+height-280),3,std::max(22.0f,(height-280)*(height-280)/(scrollMax+height-280))));}
        label(g,preparing?L"正在准备文件，请稍候…":L"在 iPhone 保持 GlassDrop 前台，传输会更顺畅。",RectF(x,height-65,w-100,30),11,Muted);
        if(!snap.pairingRequests.empty())label(g,L"有连接申请",RectF(x+w-105,height-65,105,30),11,Blue,true,StringAlignmentFar);
        if(GetTickCount64()<toastUntil){RectF r(x,height-117,w,42);shape(g,r,12,Color(240,45,58,84));label(g,toast,r,12,Color(255,255,255,255),false,StringAlignmentCenter);}
        Graphics screen(dc);screen.DrawImage(&buffer,0,0);EndPaint(window,&ps);
    }
    void addFiles(std::vector<std::wstring> paths) {
        if(!snap.running){notice(L"正在准备局域网服务，请稍候再选择文件。");return;}
        if(preparing.exchange(true)){notice(L"正在准备上一批文件，请稍候。");return;}
        if(prepareThread.joinable())prepareThread.join();
        prepareThread=std::thread([this,paths=std::move(paths)](){engine.addFiles(paths);preparing=false;PostMessageW(window,FilesAdded,0,0);});
    }
    void selectFiles(){wchar_t files[65536]{};OPENFILENAMEW ofn{};ofn.lStructSize=sizeof(ofn);ofn.hwndOwner=window;ofn.lpstrFilter=L"所有文件\0*.*\0\0";ofn.lpstrFile=files;ofn.nMaxFile=65535;ofn.Flags=OFN_EXPLORER|OFN_ALLOWMULTISELECT|OFN_FILEMUSTEXIST|OFN_PATHMUSTEXIST;ofn.lpstrTitle=L"选择要发送到 iPhone 的文件";
        if(!GetOpenFileNameW(&ofn))return;std::vector<std::wstring> paths;wchar_t* p=files;std::wstring first=p;p+=first.size()+1;if(!*p)paths.push_back(first);else for(;*p;p+=wcslen(p)+1)paths.push_back(first+L"\\"+p);addFiles(std::move(paths));}
    void chooseFolder(){IFileDialog* dialog=nullptr;if(FAILED(CoCreateInstance(CLSID_FileOpenDialog,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&dialog))))return;DWORD options=0;dialog->GetOptions(&options);dialog->SetOptions(options|FOS_PICKFOLDERS|FOS_FORCEFILESYSTEM);dialog->SetTitle(L"选择 GlassDrop 接收文件夹");if(SUCCEEDED(dialog->Show(window))){IShellItem* item=nullptr;if(SUCCEEDED(dialog->GetResult(&item))){PWSTR path=nullptr;if(SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH,&path))){if(engine.setReceiveDirectory(path))notice(L"保存位置已更新。");else notice(L"无法使用这个文件夹。");CoTaskMemFree(path);}item->Release();}}dialog->Release();}
    void dispatch(const Hit& hit){const int c=hit.command;
        if(!snap.running&&(c==Add||c==OpenFolder||c==ChooseFolder||c==RefreshCode||c==Forget||c==Accept||c==Reject||c==Cancel||c==Reveal)){notice(L"正在准备局域网服务，请稍候。");return;}
        if(c>=Send&&c<=Settings){page=c;scroll=0;focus=-1;hover=-1;}else if(c==Add)selectFiles();else if(c==ChooseFolder)chooseFolder();else if(c==OpenFolder)ShellExecuteW(window,L"open",snap.receiveDirectory.c_str(),nullptr,nullptr,SW_SHOWNORMAL);
        else if(c==RepairFirewall){firewall.repair(window,snap.port);connection=firewall.snapshot();}
        else if(c==CheckFirewall){firewall.refresh(snap.port);connection=firewall.snapshot();}
        else if(c==NetworkSettings){auto result=ShellExecuteW(window,L"open",L"ms-settings:network-status",nullptr,nullptr,SW_SHOWNORMAL);if(reinterpret_cast<INT_PTR>(result)<=32)notice(L"无法打开网络设置，请从 Windows 设置中打开“网络和 Internet”。");}
        else if(c==CopyAddress){if(snap.addresses.empty())notice(L"暂无可用局域网地址。");else{copyText(window,glassdrop::utf8ToWide(snap.addresses.front())+L":"+std::to_wstring(snap.port));notice(L"地址已复制，可在 iPhone 连接页面输入。");}}
        else if(c==CopyFingerprint){copyText(window,glassdrop::utf8ToWide(snap.certificateSha256));notice(L"完整 SHA-256 指纹已复制。");}
        else if(c==RefreshCode){engine.regeneratePairingCode();notice(L"已生成新的配对码。");}
        else if(c==Forget){if(MessageBoxW(window,L"撤销全部 iPhone 的访问权限？这些设备需要重新配对。",L"忘记全部设备",MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2)==IDYES){engine.forgetAllDevices();notice(L"已撤销全部设备的访问权限。");}}
        else if(c==Accept||c==Reject){engine.resolvePairing(hit.value,c==Accept);notice(c==Accept?L"已允许这台 iPhone 连接。":L"已拒绝连接申请。");}
        else if(c==Cancel)engine.cancelTransfer(hit.value);
        else if(c==Reveal){for(const auto& t:snap.incoming)if(t.id==hit.value){std::wstring args=L"/select,\""+t.path+L"\"";ShellExecuteW(window,L"open",L"explorer.exe",args.c_str(),nullptr,SW_SHOWNORMAL);break;}}
        else if(c==100)scroll=std::max(0.0f,scroll-180);
        snap=engine.snapshot();InvalidateRect(window,nullptr,FALSE);
    }
    int hitAt(float x,float y)const{for(int i=static_cast<int>(hits.size())-1;i>=0;--i)if(hits[i].command&&hits[i].rect.Contains(x,y))return i;return -1;}
    LRESULT handle(UINT msg,WPARAM wp,LPARAM lp){switch(msg){
        case WM_CREATE: SetTimer(window,RefreshTimer,350,nullptr);DragAcceptFiles(window,TRUE);return 0;
        case WM_ERASEBKGND:return 1;
        case WM_PAINT:paint();return 0;
        case WM_TIMER:
            connection=firewall.snapshot();
            if(!serviceAttempted&&!connection.busy()){
                serviceAttempted=true;
                if(!engine.start(glassdrop::firewall::ServicePort)){exitCode=1;auto s=engine.snapshot();MessageBoxW(window,(L"无法启动本地 HTTPS 服务。\n\n"+s.error).c_str(),L"GlassDrop",MB_OK|MB_ICONERROR);DestroyWindow(window);return 0;}
            }
            if(serviceAttempted&&!connection.busy()&&GetTickCount64()-lastFirewallCheck>=10000){lastFirewallCheck=GetTickCount64();firewall.refresh(snap.port);}
            snap=engine.snapshot();InvalidateRect(window,nullptr,FALSE);return 0;
        case FilesAdded:snap=engine.snapshot();page=Send;scroll=0;notice(L"文件已加入发送队列，请在 iPhone 上接收。");return 0;
        case WM_SIZE:InvalidateRect(window,nullptr,FALSE);return 0;
        case WM_GETMINMAXINFO:{auto* m=reinterpret_cast<MINMAXINFO*>(lp);UINT dpi=GetDpiForWindow(window);m->ptMinTrackSize={MulDiv(930,dpi,96),MulDiv(650,dpi,96)};return 0;}
        case WM_DPICHANGED:{auto* r=reinterpret_cast<RECT*>(lp);SetWindowPos(window,nullptr,r->left,r->top,r->right-r->left,r->bottom-r->top,SWP_NOZORDER|SWP_NOACTIVATE);return 0;}
        case WM_MOUSEMOVE:{int idx=hitAt(GET_X_LPARAM(lp)/scale,GET_Y_LPARAM(lp)/scale);if(idx!=hover){hover=idx;InvalidateRect(window,nullptr,FALSE);}TRACKMOUSEEVENT t{sizeof(t),TME_LEAVE,window,0};TrackMouseEvent(&t);SetCursor(LoadCursorW(nullptr,idx>=0?IDC_HAND:IDC_ARROW));return 0;}
        case WM_MOUSELEAVE:hover=-1;InvalidateRect(window,nullptr,FALSE);return 0;
        case WM_LBUTTONUP:{int i=hitAt(GET_X_LPARAM(lp)/scale,GET_Y_LPARAM(lp)/scale);if(i>=0){Hit h=hits[i];dispatch(h);}return 0;}
        case WM_MOUSEWHEEL:scroll=std::clamp(scroll-GET_WHEEL_DELTA_WPARAM(wp)/120.0f*72,0.0f,scrollMax);hover=-1;InvalidateRect(window,nullptr,FALSE);return 0;
        case WM_KEYDOWN:if(wp==VK_TAB){focus=(focus+(GetKeyState(VK_SHIFT)<0?-1:1)+static_cast<int>(hits.size()))%std::max(1,static_cast<int>(hits.size()));InvalidateRect(window,nullptr,FALSE);return 0;}if((wp==VK_RETURN||wp==VK_SPACE)&&focus>=0&&focus<static_cast<int>(hits.size())){Hit h=hits[focus];dispatch(h);return 0;}if((wp=='O')&&(GetKeyState(VK_CONTROL)<0)){selectFiles();return 0;}break;
        case WM_DROPFILES:{HDROP drop=reinterpret_cast<HDROP>(wp);UINT n=DragQueryFileW(drop,0xFFFFFFFF,nullptr,0);std::vector<std::wstring> paths;for(UINT i=0;i<n;++i){UINT size=DragQueryFileW(drop,i,nullptr,0);std::wstring s(size+1,L'\0');DragQueryFileW(drop,i,s.data(),size+1);s.resize(size);paths.push_back(std::move(s));}DragFinish(drop);addFiles(std::move(paths));return 0;}
        case WM_CLOSE:if(preparing){notice(L"文件正在准备，请稍候再关闭。");return 0;}DestroyWindow(window);return 0;
        case WM_DESTROY:firewall.stop();KillTimer(window,RefreshTimer);PostQuitMessage(0);return 0;
    }return DefWindowProcW(window,msg,wp,lp);}
    static LRESULT CALLBACK proc(HWND hwnd,UINT msg,WPARAM wp,LPARAM lp){App* self=reinterpret_cast<App*>(GetWindowLongPtrW(hwnd,GWLP_USERDATA));if(msg==WM_NCCREATE){self=static_cast<App*>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams);self->window=hwnd;SetWindowLongPtrW(hwnd,GWLP_USERDATA,reinterpret_cast<LONG_PTR>(self));}return self?self->handle(msg,wp,lp):DefWindowProcW(hwnd,msg,wp,lp);}
};
int headless(int argc,wchar_t** argv){glassdrop::Engine engine;uint16_t port=39875;std::wstring receive,data;for(int i=1;i<argc;++i){std::wstring arg=argv[i];if(arg==L"--port"&&i+1<argc)port=static_cast<uint16_t>(_wtoi(argv[++i]));else if(arg==L"--receive-dir"&&i+1<argc)receive=argv[++i];else if(arg==L"--data-dir"&&i+1<argc)data=argv[++i];}
    if(!engine.start(port,receive,data))return 1;
    auto status=[&](){auto s=engine.snapshot();std::cout<<"port="<<s.port<<" code="<<s.pairingCode<<" certificate="<<s.certificateSha256<<"\n";for(const auto& p:s.pairingRequests)std::cout<<"pair "<<p.id<<" "<<glassdrop::wideToUtf8(p.name)<<"\n";std::cout.flush();};
    status();std::string line;while(std::getline(std::cin,line)){if(line=="quit")break;if(line=="status")status();else if(line.rfind("approve ",0)==0)engine.resolvePairing(line.substr(8),true);else if(line.rfind("reject ",0)==0)engine.resolvePairing(line.substr(7),false);else if(line.rfind("add ",0)==0)engine.addFiles({glassdrop::utf8ToWide(line.substr(4))});}engine.stop();return 0;}
}
int WINAPI wWinMain(HINSTANCE instance,HINSTANCE,PWSTR,int show){
    int argc=0;wchar_t** argv=CommandLineToArgvW(GetCommandLineW(),&argc);
    if(!argv)return 1;
    if(glassdrop::firewall::isHelperInvocation(argc,argv)){int result=glassdrop::firewall::runHelper(argc,argv);LocalFree(argv);return result;}
    if(argc>=2&&std::wstring(argv[1])==L"--firewall-status"){
        if(argc!=2){LocalFree(argv);return 1;}
        auto s=glassdrop::firewall::inspect();
        std::cout<<"rule="<<(s.ruleReady?"ready":"missing-or-invalid")<<" private="<<s.privateNetwork<<" public="<<s.publicNetwork<<" policyBlocked="<<s.policyBlocked<<" firewallDisabled="<<s.firewallDisabled<<" error="<<s.error<<"\n";
        std::cout<<glassdrop::wideToUtf8(glassdrop::firewall::title(s))<<"\n"<<glassdrop::wideToUtf8(s.detail)<<"\n"<<glassdrop::wideToUtf8(glassdrop::firewall::networkHint(s))<<"\n";
        LocalFree(argv);return s.phase==glassdrop::firewall::Phase::Failed?1:s.ruleReady?0:2;
    }
    bool noUi=false;for(int i=1;i<argc;++i)if(std::wstring(argv[i])==L"--headless")noUi=true;
    if(noUi){int result=headless(argc,argv);LocalFree(argv);return result;}LocalFree(argv);
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const HRESULT comResult=CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED);
    if(FAILED(comResult)){MessageBoxW(nullptr,L"无法初始化 Windows 界面组件。",L"GlassDrop",MB_OK|MB_ICONERROR);return 1;}
    GdiplusStartupInput input;ULONG_PTR token=0;
    if(GdiplusStartup(&token,&input,nullptr)!=Ok){CoUninitialize();return 1;}
    int result=0;{
        App app;WNDCLASSEXW wc{};wc.cbSize=sizeof(wc);wc.lpfnWndProc=App::proc;wc.hInstance=instance;wc.hIcon=LoadIconW(instance,MAKEINTRESOURCEW(101));wc.hIconSm=wc.hIcon;wc.hCursor=LoadCursorW(nullptr,IDC_ARROW);wc.lpszClassName=L"GlassDrop.Window";RegisterClassExW(&wc);
        UINT dpi=GetDpiForSystem();RECT work{};SystemParametersInfoW(SPI_GETWORKAREA,0,&work,0);int ww=std::min<int>(MulDiv(1110,dpi,96),work.right-work.left-40),hh=std::min<int>(MulDiv(810,dpi,96),work.bottom-work.top-40);
        HWND hwnd=CreateWindowExW(0,wc.lpszClassName,L"GlassDrop · 局域网文件传输",WS_OVERLAPPEDWINDOW|WS_CLIPCHILDREN,work.left+(work.right-work.left-ww)/2,work.top+(work.bottom-work.top-hh)/2,ww,hh,nullptr,nullptr,instance,&app);
        if(!hwnd)result=2;else{BOOL dark=FALSE;DwmSetWindowAttribute(hwnd,20,&dark,sizeof(dark));int corner=2;DwmSetWindowAttribute(hwnd,33,&corner,sizeof(corner));int backdrop=3;DwmSetWindowAttribute(hwnd,38,&backdrop,sizeof(backdrop));COLORREF caption=RGB(236,240,254);DwmSetWindowAttribute(hwnd,35,&caption,sizeof(caption));MARGINS margins{0,0,1,0};DwmExtendFrameIntoClientArea(hwnd,&margins);ShowWindow(hwnd,show);UpdateWindow(hwnd);app.firewall.begin(hwnd);MSG msg{};while(GetMessageW(&msg,nullptr,0,0)>0){TranslateMessage(&msg);DispatchMessageW(&msg);}result=app.exitCode;}
    }GdiplusShutdown(token);CoUninitialize();return result;
}
