# GlassDrop 协议 v1（实现约定）

Windows 是唯一 HTTPS 服务端，默认 TCP 39875。iPhone 使用原生 URLSession 连接，Windows 不依赖 iOS 后台监听，因此双向传输均可靠地由 iPhone 发起请求：iPhone 上传到 Windows；Windows 把用户选中的文件加入发送队列，iPhone 轮询并下载。这不需要微信、互联网或第三方传输服务器。

## 配对与 TLS

- Windows Schannel TLS 1.2/1.3；自签名 RSA/SHA-256 证书用 DPAPI 保护的 PFX 持久化。
- iPhone 首次连接必须显示实际 TLS 证书 SHA-256 指纹，并让用户与 Windows 界面上显示的指纹核对确认。绝不在后台接受任意证书。确认后只允许对应叶证书，永久配对后保存到 Keychain。
- Windows 显示 6 位一次性配对码；`POST /v1/pair` 发送 code、deviceName、clientId，必须由 Windows 用户显式同意。等待 60 秒；拒绝/超时返回 403。每 IP 配对尝试限频，配对请求仅允许局域网来源。
- 成功返回随机 256-bit bearer token；Windows DPAPI 和 iOS Keychain 持久化。令牌不放 URL。取消信任立即撤销。
- 客户端未经配对只能请求 info 和 pair。所有文件路由校验 Authorization: Bearer <token>。

## API

所有 JSON UTF-8，HTTP/1.1，Connection: close（首版不用 WebSocket）。控制正文 <=64 KiB，文件块 <=4 MiB，默认 1 MiB。错误 JSON：`{"error":"CODE","message":"..."}`。

- `GET /v1/info` → `{protocol:1,version:"0.1.0",deviceId,name,port:39875,platform:"windows"}`
- `POST /v1/pair` body `{code,deviceName,clientId}` → `{token,deviceId,deviceName}`
- `GET /v1/status`（认证）→ `{deviceName,files:[...],received:[...],version}`
- `GET /v1/files`（认证）→ `{files:[{id,name,size,sha256,state,bytesTransferred}]}`；只暴露用户明确选择发送的文件，绝不允许远程请求任意路径。
- `GET /v1/files/{id}/content`：支持单一标准 Range: bytes=N-，返回 200/206；正文流式发送。总文件 SHA-256 已在队列准备阶段计算。
- `POST /v1/files/{id}/received` body `{sha256}`：校验与队列元数据相同，标记已收到。不会自动删除本地源文件。
- `POST /v1/uploads` body `{name,size,sha256}` → `{id,offset:0}`；只接受 basename；拒绝路径遍历、保留 Windows 设备名及非法名称，size 非负，sha256 为 64 位十六进制。
- `GET /v1/uploads/{id}` → `{id,offset,size,state}`；仅创建者可读。
- `PUT /v1/uploads/{id}` raw body，header `X-Offset: N`：必须从当前 offset 连续写入，<=4 MiB；成功 `{id,offset}`。不同 offset 返回 409 和 `{error:"OFFSET_MISMATCH",offset:...}`，便于在同一服务会话内断线续传。
- `POST /v1/uploads/{id}/complete`：验证长度与完整 SHA-256，FlushFileBuffers 后原子改名，避免覆盖已有文件。返回 `{id,name,size,state:"completed"}`。
- `DELETE /v1/uploads/{id}`：取消并删除临时 .part 文件。
- `DELETE /v1/pairing`：撤销当前客户端的 token。

文件上传临时存储在接收目录内的隐藏 .glassdrop-staging 子目录，仅最终验证成功后出现在最终目录。默认 `Downloads/GlassDrop`。最多 4 个同时上传，保留同会话断点，不宣称跨进程重启断点。

## 分享扩展直传（0.1.6）

- 主 App 成功连接后，把配对记录发布到当前 App Group 的 Keychain；扩展复用同一 Endpoint / LANClient / HTTPS pin。共享文件中不保存 token，首次升级需先打开主 App 连接一次。
- 主 App 与扩展消费同一稳定分享文件 ID，使用 App Group 内固定锁文件的非阻塞 `flock`，等待可取消，进程结束由系统释放；锁文件不能在使用后删除。读取源文件时重新核对批次、ID、大小、路径和 inode。
- 每个分享文件在独立状态记录中原子保存上传 ID、目标设备/证书、源哈希和完成结果。Windows 返回完成或经过严格核对的 completed 状态后，先持久化结果，再写队列确认并清理本地副本。重试先查本地完成记录，避免已完成文件重复发送。主 App 的取消也使用同一锁。
- 分享窗口只在持有真实 Windows 确认时显示「已收到」，显示分文件准备/进度/校验、暂停和重试。普通前台 URLSession 不保证关闭扩展、锁屏或宿主挂起后继续传输；未完成源文件与已知断点保持供下一次继续。
- Windows 的上传 registry 仍只在当前服务进程中保存。POST 创建的回复丢失时，客户端可能不知道远端 ID；已发送完成请求后若 Windows 重启并返回 404，无法确定最终文件是否已落盘。此类结果不明时保留源文件并提示用户核对电脑，不自动重新创建任务。

## 发现

Windows 用 Winsock UDP 39876，收到 `GLASSDROP_DISCOVER_V1` 后向来源 IP:port 回应单一 UTF-8 JSON `{service:"glassdrop",protocol:1,name,port:39875,deviceId}`。iPhone 前台扫描可用 UDP 广播（需要 multicast entitlement）；首版必须始终提供手动 IP 输入兜底，Windows 显示所有可用私网 IPv4。Bonjour `_glassdrop._tcp` 若 Windows DNS-SD 注册可用再启用；不得把不能在个人自签配置运行的发现能力作为传输前置条件。

## 首版边界

- 两台设备必须网络互通；访客 Wi-Fi/AP 隔离可能阻止连接。
- iOS 必须保持应用前台进行 LAN 文件传输；锁屏/后台可能暂停，返回后可在会话内重试/续传。
- 文件只通过局域网 HTTPS 传送。唯一互联网访问是用户配置的 GitHub Releases HTTPS 更新查询；iOS 仅检测/展示/打开新版 IPA，不会尝试越过签名机制自安装。
- iOS 26+，苹果官方 SwiftUI Liquid Glass；Windows 10 1903+，Windows 11 上优先 DWM Mica/Acrylic 及圆角，旧系统保留自绘玻璃渐变。
