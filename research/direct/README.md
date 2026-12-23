# 蓝牙协商与 Wi-Fi Direct 实验

两台设备通过蓝牙交换临时网络参数，手机创建 Wi-Fi Direct 组，Mac 作为普通 Wi-Fi 客户端加入。无需共同路由器或手动开热点。当前 Mac 只有一个可用的普通 Wi-Fi 接口，加入临时组时会离开原网络。日常客户端采用了蓝牙发现优化，未启用自动切网。

## 真机结果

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

### 其他结果与限制

- 手机仍连路由器时，多次跨信道建组出现关联失败、DHCP 延迟或上传超时。早期一次失败后原路径约 47 秒才恢复。加入超时保护后，另两次跨信道上传失败的离开时间为 15.71 和 16.48 秒。试用 2.4 GHz 也遇到扫描失败和上传超时。能看到 80 MHz 网络不保证连接或吞吐。
- 手机未连路由器的自动选频测试中也出现过一次 Mac 未找到新网络的情况。现默认先定向扫描，检查加入命令输出并允许一次重试。重试仍可能失败。
- 保网模式在当前两张 Wi-Fi 上无法通过 IPv4 或 IPv6 直达，退回蓝牙发送 32 KiB，校验成功，未观测到默认 IPv4 路径变化。还未实现两张不互通的网络间同时保留原 Wi-Fi 和高速直连。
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

先按仓库说明准备构建环境和签名，确保两端已完成 MyTrans 配对，测试手机为 Android 13 或更高版本且支持 Wi-Fi Direct。保持 Wi-Fi 和蓝牙开启。测试独占原服务 UUID，先退出 Mac 菜单栏应用，确认无活动传输，暂停普通手机客户端。

```sh
./research/direct/build.sh
adb=.build/adb/platform-tools/adb
"$adb" -d install --no-incremental --user 0 -r -g .build/direct/direct.apk
"$adb" -d shell am force-stop --user 0 my.trans
./research/direct/run.sh --scan
```

默认仅建组和扫描。保持 Wi-Fi 的测试用 `python3 research/direct/observe.py --safe`。只测试现网 IPv4 或 IPv6 可用 `./research/direct/run.sh --lan` 或 `--lan6`。

确认可以短暂断网后，用 `python3 research/direct/observe.py --join` 切网并测恢复时间。若没有原 IPv4 路径，直接用 `./research/direct/run.sh --join`。实验选项如下。

- `BAND=auto` 默认自适应。可显式指定 5 或 2，或用 `FREQ` 选择当地系统允许的 MHz 频率。显式设置仅用于对照。
- `WINDOW=4` 控制 Mac 在途帧数，范围 1 至 16。`TUNE=1` 运行上表的正反序对照。
- `IPV4_ONLY=1` 在临时组禁用 IPv6 尝试。`PREFLIGHT=0` 跳过加入前的定向扫描。
- `swiftc -swift-version 5 mac/Transport.swift mac/USB.swift tests/offer/main.swift -o .build/offer-test && .build/offer-test` 离线检查地址、端口和接口限定。

完成后在两端核实网络恢复。

```sh
"$adb" -d uninstall --user 0 my.trans.direct
"$adb" -d shell am start --user 0 -n my.trans/.Main
```

最后重新打开日常 Mac 客户端。
