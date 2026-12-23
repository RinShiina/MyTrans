# 蓝牙协商、Wi-Fi Direct 与并行无线链路实验

两台设备通过蓝牙交换临时网络参数，手机创建 Wi-Fi Direct 组，Mac 作为普通 Wi-Fi 客户端加入。无需共同路由器或手动开热点。当前 Mac 只有一个可用的普通 Wi-Fi 接口，加入临时组时会离开原网络。本页记录独立实验。v0.2 已接入临时建组，已有 Wi-Fi 时须手动确认，详见[客户端选路](../development.md)。

## 为什么现在仍要保留两条直连路径

**在这对设备、当前系统和现有普通应用可用的接口下，Wi-Fi Direct 不能全面替代 AWDL。** 一个反例就足够。Mac 只靠原路由器上网，需要让已有会话继续响应，现网无法直传，手机可以保持快速分享面板并暂时离开自己的 Wi-Fi。该场景下，AWDL 两轮完成双向传输，Mac 都保住了原网络。Direct 即便成功传完，也会让 Mac 离开原网络。

### 为什么调信道和传输协议解决不了这个反例

1. [Android 组主](https://developer.android.com/reference/android/net/wifi/p2p/WifiP2pManager#createGroup(android.net.wifi.p2p.WifiP2pManager.Channel,android.net.wifi.p2p.WifiP2pManager.ActionListener))允许普通客户端加入。当前 Mac 用普通 Wi-Fi 客户端连接手机创建的独立接入点，原路由器和手机是两个不同的接入点。
2. 在这里用到的传统单站点关联模型下，一个逻辑客户端同一时刻关联一个接入点。[IEEE 工作组对关联规则的讨论](https://www.ieee802.org/11/email/stds-802-11-tgbe/msg01990.html)解释了该约束。同频只能改变无线电的工作条件，无法把两个接入点合为同一关联。要同时维持两条关联，需要第二个可用的逻辑客户端，或者专门的并行对等能力。[双 STA](https://source.android.com/docs/core/connect/wifi-sta-sta-concurrency)说明单块硬件也可能实现并发。
3. [Apple 的 macOS Wi-Fi 配置接口](https://developer.apple.com/documentation/networkextension/wi-fi-configuration)指向 CoreWLAN。本机 CoreWLAN 只列出一个普通接口。它能扫到手机创建的 80 MHz 组，同时检查其他现存接口，三个没有可用信道和扫描结果，一个没有匹配的 CoreWLAN 接口。系统列出的可克隆接口类型也没有普通 Wi-Fi 客户端。
4. 反向建组也需要 Mac 能充当标准组主。[CoreWLAN 的 IBSS](https://developer.apple.com/documentation/corewlan/cwinterface/startibssmode%28withssid%3Asecurity%3Achannel%3Apassword%3A%29)创建的是 ad-hoc 网络，已经弃用。[互联网共享](https://support.apple.com/en-ie/guide/mac-help/mchlp1540/27/mac/27)没有提供普通应用在同一 Wi-Fi 上保留上游并发起标准组主协商的接口。换用有线上游、增加网卡或要求同一个路由器都会改变外部条件。没有开启互联网共享或更改系统网络配置来模拟这种能力。

该结论针对当前能用的关联方式。若以后系统开放第二个客户端或标准并发组主，应重测。两端都必须保持原 Wi-Fi 时，这两种直连都没有通过本次验证。没有原网络要保留时，Direct 仍有独立建组、免面板的优势。

### 同一条 HTTPS 连接的对照

两台设备使用独立的实验蓝牙服务，由手机发起连接。每轮开始前向本仓库主页发出 HTTPS HEAD 请求并确认返回 200。开始传输后继续在同一条 TLS 连接上发请求，关闭自动重连，单次等待上限 2 秒。另采样原 Wi-Fi 接口的 IPv4 地址、默认路由和 CoreWLAN 事件。成功轮次双向各 32 MiB，通过 SHA-256 校验。

| Direct 前手机频率 | 路径 | 传输期间保留 Mac 原地址的采样 | 原 HTTPS 连接 | 原默认路径离开时长 | 数据结果 |
|---|---|---:|---|---:|---|
| 第一组，5825 MHz | Direct，165 信道 | 0/47 | 请求超时 | 11.74 秒 | 双向通过 |
| 第一组 | AWDL | 22/22 | 3 次 200，结束后仍为 200 | 未观测到变化 | 双向通过 |
| 第二组，5300 MHz | Direct，149 信道 | 0/46 | 请求超时 | 11.50 秒 | 上传超时 |
| 第二组 | AWDL | 19/19 | 3 次 200，最后一次在传完后返回，随后复查仍为 200 | 未观测到变化 | 双向通过 |

- 两轮 Direct 在握手前都各收到 2 次链路、2 次 BSSID 和 3 次 SSID 变化通知，手机保留了原 Wi-Fi。两轮 AWDL 都未收到这三类事件，对等接口接收计数增加约 34.5 和 34.6 MiB，手机暂时离开原 Wi-Fi，退出面板后重连。计数包含其他流量。
- 两端都在 5300 MHz 时，显式同频建组被系统拒绝，未返回具体原因。自动选频改用 5745 MHz。另有一次未关联成功、两次对等测试蓝牙握手失败，都没有传输样本。外网基线超时的尝试未启动传输。表中数据用于验证保网反例，不用于估算成功率或比较速度。
- HTTPS 源地址与 Wi-Fi 原 IPv4 不同，测试沿用系统路由。超时表示这次请求没有及时完成，不能推断 TCP 一定被重置。网卡采样和链路事件独立于 HTTPS 观察。缺少事件也不能排除采样间隔内的短暂波动。

## 保留 Mac 上网连接的实验

在这对设备上，打开三星快速分享面板会出现一个带链路本地 IPv6 的无线接口。Mac 可以通过 `awdl0` 和 Network.framework 的 `includePeerToPeer` 与它建立 TCP 连接。面板保持打开，无需在里面选设备或发送文件。MyTrans 通过配对蓝牙交换接口地址、端口和一次性密钥，独立完成 AES-GCM 握手、传输和双向校验。USB 调试负责启动和观察实验。没有给 Mac 加入第二个普通 Wi-Fi 网络。

| 手机监听后等待 | 建连 | Mac → 手机 | 手机 → Mac | Mac 默认 IPv4 路径 |
|---|---:|---:|---:|---|
| 6 s | 8.32 s | 17.92 MiB/s | 29.99 MiB/s | 未见变化 |
| 2 s | 3.68 s | 41.64 MiB/s | 30.84 MiB/s | 未见变化 |
| 2 s，重新构建后 | 3.88 s | 22.26 MiB/s | 21.33 MiB/s | 未见变化 |

每轮每向 32 MiB，测速口径同下。三轮 Mac 的 `awdl0` 接收计数各增加约 34 MiB。后两轮各约 22 秒的观察窗口中，对公开仓库发出的 16 次 HTTPS HEAD 请求均返回 200。第一轮传输期间有成功响应，关闭面板后有一次 3 秒超时。采样不能保证每个外网会话连续。手机在面板打开时会离开原 Wi-Fi，可能使用移动数据，退出后观察到自动重连。

此前先用系统投送了 64 MiB 随机文件做对照，接收文件逐字节相同。系统传输过程中另起 MyTrans 连接，双向各 32 MiB 通过校验。手机发完确认后提前关闭，Mac 额外报了一次断开。随后只开面板的探测也通过了双向校验。这两次早期探测用调试线交换连接参数，表中三轮均改用蓝牙，并等双方确认后再关闭连接。

目前只验证了这对设备、现有系统可见性设置和短时传输。早期在接口刚出现时立即连接失败过，也有蓝牙服务发现或监听超时。实验没有证明首次使用、长时间传输、锁屏后或关闭面板后仍可用。不能依赖系统长期提供相同的接口名称和生命周期，日常版未开启这条路径。

### 分享面板与手机 Wi-Fi 的对照

下面均为同一对设备的独立实验，每项各一次。Mac 默认 IPv4 路径保持不变。手机用 Android 网络回调记录原 Wi-Fi 的存续，另用 USB 调试观察接口及重连。不记录地址或网络名称。

| 实验 | 对等接口和传输结果 | 手机原 Wi-Fi |
|---|---|---|
| 只开启蓝牙协商，不打开分享面板 | 12 秒内未发现对等接口 | 保持 |
| 不打开面板，使用 [Android Wi-Fi Aware](https://developer.android.com/develop/connectivity/wifi/wifi-aware) | 成功发布服务，出现 Aware 接口，12 秒内未发现目标对等接口 | 保持 |
| 先请求保留上网 Wi-Fi，再打开分享面板 | 建连 4.23 秒，双向校验通过，Mac 发 28.68 MiB/s，手机发 30.02 MiB/s | 断开，退出面板后约 12.5 秒重新观测到原网络 |
| 手机开始监听后将面板退到后台 | 约 0.94 秒后对等接口的本地 IPv6 消失，握手超时 | 断开后自动重连 |
| 加密握手后将面板退到后台 | 约 1.03 秒后同一地址消失，传输中断 | 断开后自动重连 |

这些实验没有找到能独立建立并维持这条链路的公开接口。此机的系统分享服务要求签名权限。Wi-Fi Aware 使用不同的发现机制。Android 的网络请求也无法强制系统保留这条 5 GHz 连接。[三星对 S26 的说明](https://www.samsung.com/pk/support/mobile-devices/wi-fi-connection-is-disconnected-or-drops-when-enabled-share-with-apple-devices-option-while-using-quick-share/)提到搜索 Apple 设备可能断开 5 GHz 或 6 GHz Wi-Fi。本次现场没有可用的已保存 2.4 GHz 网络，尚未验证该频段能否共存。

### 能否用发现服务代替分享面板

按 [Google Quick Share 的公开说明](https://github.com/google/nearby/blob/main/sharing/android/README.md#slice-api)订阅附近设备扫描。用户在系统提示中授权后，实验程序只记录授权状态、扫描状态和更新次数，不选择接收人。Android 从 API 35 起已弃用 [SliceManager](https://developer.android.com/reference/android/app/slice/SliceManager)，这里只用它验证发现服务能否激活链路。

| 已获授权的扫描场景 | 观察结果 |
|---|---|
| 手机仅订阅扫描 | 12 秒内没有对等接口 |
| Mac 同时打开 Finder 隔空投送 | 12 秒内没有对等接口 |
| 手机把 MyTrans Lab 界面放在前台 | 12 秒内没有对等接口 |
| 手机打开快速分享，开始监听后退出面板，保持扫描订阅 | 约 1 秒后对等地址消失，握手失败，约 12.7 秒后重连原 Wi-Fi |

前三轮手机保持原 Wi-Fi。系统日志确认扫描已启动，级别为 `MIDGROUND`。最后一轮退出面板时从 `FOREGROUND` 降回 `MIDGROUND`。每个场景各测一次。当前系统上，订阅扫描未能独立创建或维持这条链路。

### 自动选路实测

`--auto` 通过配对蓝牙协商现网 IPv4、现网链路本地 IPv6 和已存在的对等 IPv6。每条候选路径有独立的监听端口和一次性密钥。Mac 并发尝试，采用最先完成加密握手的一条，关闭其他尝试。没有候选时立即回退，有候选但 1.2 秒内没有完成握手就回退蓝牙。实验程序不会打开快速分享或切换 Wi-Fi。

两次成功的对等测试中，实验人员另外打开了手机快速分享面板。两次都只有对等路径可用，每向传输 32 MiB 并通过 SHA-256 校验，Mac 默认 IPv4 路径未见变化。手机断开原 5 GHz Wi-Fi，退出面板后自动重连。

| 蓝牙发起方 | 打开快速分享的时机 | Mac → 手机 | 手机 → Mac | 退出面板至手机重连 |
|---|---|---:|---:|---:|
| Mac | 蓝牙就绪后打开，额外等 3 秒再协商 | 29.44 MiB/s | 20.81 MiB/s | 12.55 秒 |
| 手机 | 测试前约 2 秒打开 | 42.05 MiB/s | 30.60 MiB/s | 12.43 秒 |

第二轮从收到候选地址到加密握手完成约 0.14 秒，未计入打开面板或蓝牙建连。两轮起始条件不同，无法据此判断哪一端发起蓝牙更快。仍需验证多条路径同时可达的情况。首个握手成功只表示可达，无法预测整批传输耗时。当前只在传输前选择一条链路，尚未实现传输途中迁移或多路聚合。

快速分享运行期间曾观察到手机 RFCOMM 监听通道变化，Mac 缓存的服务记录仍指向旧通道。为此增加了手机主动连接 Mac 临时服务的对照。固定首选通道的一个批次成功 2/4。每轮随机申请通道后，调试构建连续通过 5 轮，优化构建通过 5/6。优化构建成功的 5 轮都在现网握手超时后用蓝牙校验了 32 KiB 数据，另 1 轮手机在蓝牙 HELLO 阶段出错，Mac 等待连接超时。尚未定位该次失败原因。

### 其他对照

- Mac 的 CoreWLAN 仅列出一个普通 Wi-Fi 接口。主接口确认找到 2.4 GHz、5 GHz 临时组后，其他被测接口仍无可用扫描结果。同频 5300 MHz 的建组请求被手机系统拒绝。这些结果只限于本次环境。
- 现网路径上，手机主动向 Mac 的私有 IPv4 地址发起 TCP 连接，三次都超时。不同子网、网络隔离和路由策略均可能影响结果。
- 以上并行链路使用现有系统对等接口。没有使用 Wi-Fi Aware 框架，参见 [Apple 工程师对 macOS 支持情况的说明](https://developer.apple.com/forums/thread/827887)。

## Wi-Fi Direct 真机结果

两端各发送 32 MiB，所有列出速度的轮次都通过双向 SHA-256 校验。速度仅计内存传输，不计组网、落盘和恢复。每个方向重复一块随机内容，带 AES-GCM 加密，关闭压缩和增量复用。时间从 Mac 探针启动算到收到加密握手响应，包含蓝牙发现，不含安装及启动手机测试服务。

| 条件 | 数据路径 | 建连 | Mac → 手机 | 手机 → Mac | Mac 离开原网络路径 |
|---|---|---:|---:|---:|---:|
| 旧版一，手机连路由器 | IPv4，165 信道 | 12.25 s | 16.08 MiB/s | 13.36 MiB/s | 18.41 s |
| 旧版二，手机连路由器 | IPv4，165 信道 | 12.44 s | 15.34 MiB/s | 13.81 MiB/s | 13.10 s |
| 优化服务发现，手机连路由器 | IPv4，165 信道，20 MHz | 6.41 s | 13.86 MiB/s | 15.91 MiB/s | 13.23 s |
| 接口限定 IPv6，手机连路由器，窗口 8 | IPv6，165 信道，20 MHz | 4.64 s | 18.08 MiB/s | 12.67 MiB/s | 10.62 s |
| 手机未连路由器，指定频率 | IPv6，149 信道，80 MHz | 4.02 s | 54.99 MiB/s | 44.45 MiB/s | 7.08 s |
| 手机未连路由器，自动选频 | IPv6，48 信道，80 MHz | 4.87 s | 36.95 MiB/s | 43.60 MiB/s | 8.11 s |

最后两轮模拟手机 Wi-Fi 已开启且未接入路由器的场景。实验程序不会自动断开手机原有网络。各轮射频条件和参数不同，样本不足以推断日常稳定速度。约每 250 ms 比较 Mac 默认接口、网关和本机 IPv4，三项均恢复到原值后记录离开时长，包含数据传输时间。该检查不能证明外网会话连续。

### Wi-Fi Direct 建连分段和共存复测

手机保持连接 165 信道，系统在同信道建组。每向传输 32 MiB，四次均通过双向校验。时间单位为秒，建连从 Mac 探针启动计至加密握手完成，包含蓝牙和表中各阶段。建组计时来自手机。跳过预扫描时，加入命令仍可能在内部扫描。

| 方案 | 蓝牙就绪 | 手机建组 | Mac 预扫描 | 加入命令 | 建连总计 | Mac 离开原网络 |
|---|---:|---:|---:|---:|---:|---:|
| 原版，含匿名结果的对照扫描 | 0.18 | 0.30 | 1.69 | 1.45 | 3.93 | 9.86 |
| 原版，跳过预扫描 | 0.69 | 0.28 | 0 | 2.86 | 4.29 | 10.75 |
| 单次定向扫描，事件触发 IPv6 | 0.62 | 0.28 | 1.99 | 1.51 | 4.70 | 9.62 |
| 同上，手机刚重连原网络 | 0.51 | 0.30 | 1.48 | 1.42 | 4.12 | 10.20 |

这批样本中耗时主要集中在 Mac 的扫描和关联。改动消除了固定 180 毫秒等待，也允许关联完成后才到达的 IPv6 地址立即触发连接。总时间尚未表现出稳定改善。后两轮手机原 Wi-Fi 的网络回调未报告丢失，Mac 发出 16.80、15.63 MiB/s，手机发出 16.36、14.71 MiB/s。最后一轮手机在启动探针前已自动重连，不能用它验证无路由器场景。

修正了 [Android 可用信道查询](https://developer.android.com/reference/android/net/wifi/WifiManager#getUsableChannels(int,int))。查询 5 GHz 时必须包含 DFS，旧参数只适合转换信道号。查询后再与 Mac 支持的非 DFS 宽信道候选求交集。实测从查询失败变为返回 5745、5765、5785、5805 MHz。手机已接入 Wi-Fi 时仍默认由系统选频，显式指定频率只用于对照。

- 指定 5805 MHz 时，手机建组成功，Mac 三次扫描都未发现该组。
- 指定 5745 MHz 时，Mac 发现并加入了 80 MHz 组，5.06 秒完成握手，随后上传超时。手机原 Wi-Fi 仍存在，Mac 原路径离开 12.27 秒后恢复。候选可用仅表示允许尝试。
- 本次 CoreWLAN 仍只列出一个普通 Wi-Fi 接口。Mac 连接着网络时，SSID 和 BSSID 均受系统隐藏。`--auto` 回退前用工作模式、信道和系统链路状态判断网卡占用，实测报告 `Wi-Fi in use` 并完成蓝牙校验。此判断仅记录结果，不会触发切网。缺少链路状态时不得推断网卡空闲。

### 其他结果与限制

- 手机仍连路由器时，多次跨信道建组出现关联失败、DHCP 延迟或上传超时。早期一次失败后原路径约 47 秒才恢复。加入超时保护后，另两次跨信道上传失败的离开时间为 15.71 和 16.48 秒。试用 2.4 GHz 也遇到扫描失败和上传超时。能看到 80 MHz 网络不保证连接或吞吐。
- 手机未连路由器的自动选频测试中也出现过一次 Mac 未找到新网络的情况。现默认先定向扫描，检查加入命令输出并允许一次重试。重试仍可能失败。
- 保网模式在当前两张 Wi-Fi 上无法通过 IPv4 或 IPv6 直达，退回蓝牙发送 32 KiB，校验成功，未观测到默认 IPv4 路径变化。此模式只探测现网，不启动系统分享。
- 一次 20 MHz 连接上，8 轮对照均通过双向校验。每轮每向 8 MiB，分块为 64 或 256 KiB，Mac 在途帧数为 4 或 8。两轮一组，先正序再倒序。窗口 8 未显示稳定优势，暂保留 4。

| 块大小 / 窗口 | Mac 发两轮 MiB/s | 手机发两轮 MiB/s |
|---|---|---|
| 256 KiB / 4 | 14.18、10.73 | 11.23、19.55 |
| 64 KiB / 8 | 11.27、12.68 | 15.31、16.04 |
| 256 KiB / 8 | 9.31、11.56 | 14.04、16.34 |
| 64 KiB / 4 | 12.25、13.47 | 12.09、15.10 |

## 实现

1. Mac 查询配对设备的蓝牙服务，然后按 MyTrans UUID 选取 RFCOMM 记录。若记录缺失，回退到定向查询。旧版定向查询在测试 Mac 上经常等满 5 秒才继续。手机检查绑定状态及本次指定的 Mac 地址摘要。USB 调试仅负责实验部署和控制。
2. 保网模式不会创建临时组。两端同时尝试现网的私有 IPv4、限定在本机 Wi-Fi 接口的链路本地 IPv6。1.2 秒内没有加密响应则保留蓝牙传输测试样本。
3. 直连模式通过 [WifiP2pManager.createGroup](https://developer.android.com/develop/connectivity/wifi/wifi-direct) 创建非持久组。已连 Wi-Fi 时让 Android 决定信道。未连时优先从双方支持的 5 GHz 候选中选频。查询受限时交给系统选频。显式频率由 [Android 接口](https://developer.android.com/reference/android/net/wifi/p2p/WifiP2pConfig.Builder) 校验。若自适应请求被拒绝且当前无组，回退到系统默认策略。
4. 手机经配对蓝牙发送随机组名、密码、IPv4 地址、端口和密钥。Mac 定向扫描后用 networksetup 按确切组名加入，密码从标准输入传递。若组接口的 IPv6 地址稍后出现，手机另发独立的监听地址和密钥。Mac 使用本机接口限定 IPv6，成功时无需等待 DHCP。两路谁先通过加密握手就选谁，另一条关闭。
5. 加密通道选定后，每向 32 MiB 测速限时 5 秒，单次握手有单独的等待上限，手机在蓝牙连接后设 25 秒保护。完成或异常退出时，手机尝试销毁本轮组，Mac 只清理本轮新加的网络记录。系统负责重新联网，异常时可能需要手动恢复。

## 复现

先按仓库说明准备构建环境和签名，确保两端已完成 MyTrans 配对，测试手机为 Android 13 或更高版本且支持 Wi-Fi Direct。保持 Wi-Fi 和蓝牙开启。实验使用独立的服务 UUID，可以保留两端日常客户端。切网前确认没有正在传输的任务。

```sh
./research/direct/build.sh
adb=.build/adb/platform-tools/adb
"$adb" -d install --no-incremental --user 0 -r -g .build/direct/direct.apk
./research/direct/run.sh --scan
```

默认仅建组和扫描。保持 Wi-Fi 的测试用 `python3 research/direct/observe.py --safe`。只测试现网 IPv4 或 IPv6 可用 `./research/direct/run.sh --lan` 或 `--lan6`。

`python3 research/direct/observe.py --interfaces` 用普通 Wi-Fi 的结果作为对照，探测其他接口能否扫到同一临时组。`--reverse` 让手机通过现有 Wi-Fi 主动回连 Mac。

### 复现并行无线链路

手机可能暂时断开 Wi-Fi。确保系统分享功能可用，手机已解锁，Mac 处于可发现状态。通过 `adb -d shell ip -6 -o addr show scope link` 在打开和关闭分享面板时对比接口，确认新增接口名。不要公开原始地址。在本次实验环境中运行以下命令。

```sh
PHONE_IF=mosey0 MAC_IF=awdl0 PEER_DELAY=2 python3 -u research/direct/observe.py --peer
```

看到 `Peer observation ready` 后，在 12 秒内打开快速分享面板，保持到实验结束。也可在另一终端运行以下命令打开面板。它只预填测试文字，不选择接收人。结束后退出面板并确认手机 Wi-Fi 重连。

```sh
.build/adb/platform-tools/adb -d shell am start -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT MyTrans-Test -p com.samsung.android.app.sharelive
```

`WIFI_POLICY=observe` 为默认值，记录原网络有没有丢失。用 `WIFI_POLICY=hold` 在分享前申请保留带互联网能力的 Wi-Fi。用 `WIFI_POLICY=aware` 测试独立发布服务时不要打开面板。如果目标接口没有出现或传输中断，测试命令会返回非零状态。`originalWifi=present` 只表示观测到原网络仍存在，不保证互联网可用。

`PEER_DELAY` 控制拿到监听地址后的等待时间，默认 2 秒，范围 0 至 10 秒。`observe.py` 仅检查默认 IPv4 路径，接口字节计数和外网访问为独立的对照观测。

### 复现扫描和自动选路

首次测试扫描时，解锁手机并运行下面的第一条命令，点「检查附近设备」，按系统提示授权。保持快速分享面板关闭，分别测试后台订阅和前台界面。没有对等接口时，命令按预期以非零状态退出。实验结束会取消订阅。

```sh
"$adb" -d shell am start --user 0 -n my.trans.direct/.ScanPermission
PHONE_IF=mosey0 WIFI_POLICY=scan python3 research/direct/observe.py --peer
PHONE_IF=mosey0 WIFI_POLICY=scan-visible python3 research/direct/observe.py --peer
```

自动选路可以直接运行，也可先打开快速分享面板来验证已有的对等链路。按本机实际接口名调整 `PHONE_IF` 和 `MAC_IF`。实验默认由手机发起蓝牙连接，设置 `BT_INIT=mac` 可反向连接。若需在蓝牙连接后手动打开面板，设置 `AUTO_DELAY=3` 给操作留出时间，默认不等待。

```sh
python3 research/direct/observe.py --auto
BT_INIT=phone PHONE_IF=mosey0 MAC_IF=awdl0 python3 research/direct/observe.py --auto
swiftc -swift-version 5 research/direct/{Offers,DirectState,tests/main}.swift -o .build/direct/offers
.build/direct/offers
```

### 复现保网对照

以下命令会访问 GitHub 仓库主页，不发送文件、身份凭据或设备标识。第一条会临时切换 Mac 网络。第二条按前文提示打开手机快速分享面板并保持到双向校验结束，可能暂时断开手机 Wi-Fi。每轮结束后确认两端原网络已恢复再继续。星号表示响应在传输窗口外返回，退出码表示传输测试结果，保网情况单独看采样和请求结果。

```sh
python3 -B research/direct/continuity.py --join
PHONE_IF=mosey0 python3 -B research/direct/continuity.py --peer
```

### 复现 Wi-Fi Direct 切网

确认可以短暂断网后，用 `python3 research/direct/observe.py --join` 切网并测恢复时间。若没有原 IPv4 路径，直接用 `./research/direct/run.sh --join`。实验选项如下。

- `BAND=auto` 默认自适应。可显式指定 5 或 2，或用 `FREQ` 选择当地系统允许的 MHz 频率。显式设置仅用于对照。
- `WINDOW=4` 控制 Mac 在途帧数，范围 1 至 16。`TUNE=1` 运行上表的正反序对照。
- `IPV4_ONLY=1` 在临时组禁用 IPv6 尝试。`PREFLIGHT=0` 跳过加入前的定向扫描。
- `--scan` 和 `--interfaces` 会报告双方共同候选 `wideCandidatesMHz`。建组时记录手机原 Wi-Fi 的存续情况，`originalWifi=unobserved` 表示建组前没有及时观察到原网络。
- `swiftc -swift-version 5 mac/Transport.swift mac/USB.swift tests/offer/main.swift -o .build/offer-test && .build/offer-test` 离线检查地址、端口和接口限定。

完成后在两端核实网络恢复。

```sh
"$adb" -d uninstall --user 0 my.trans.direct
```
