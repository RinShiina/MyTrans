# 蓝牙协商 + Wi-Fi Direct 真机实验

目标是让一对已配对的 Mac 和 Android 设备在没有共同局域网时建立高速通道。两轮双向数据测试均通过。实验会短暂切换 Mac 的 Wi-Fi，日常客户端未启用。

## 怎么连

1. 独立测试程序用现有 MyTrans 服务 UUID 建立安全 RFCOMM 连接。Mac 使用已选择的手机，手机核对绑定状态及本次测试指定的 Mac 地址摘要。USB 调试只用于安装、启动和获取测试状态，传输通道不走 USB。
2. 手机确认没有其他 P2P 组后，通过 [WifiP2pManager.createGroup](https://developer.android.com/develop/connectivity/wifi/wifi-direct) 创建非持久组，自己充当 Group Owner。每轮使用新的组名、随机密码和会话密钥，监听地址从组信息取得。凭据及端口仅通过配对蓝牙发给 Mac。
3. Mac 做定向扫描，作为普通 Wi-Fi 客户端加入。实验中 CoreWLAN 隐藏了 SSID，直接关联返回 -3900，原网络路径在约 3.4 秒后恢复。改用唯一的定向扫描结果，核对协商信道并用不存在的随机网络名做对照，再通过系统 networksetup 按确切组名加入。密码通过标准输入传递。系统可能要求管理员权限。
4. Mac 等待组内 IPv4 地址，使用仅允许 Wi-Fi 接口的 Network.framework 连接。复用 MyTrans 的 TCP 加密分帧，双方先完成会话握手，再各发 128 个 256 KiB 块。每个方向重复一块随机数据，不压缩、不复用文件块，按 32 MiB 完整数据计算 SHA-256。
5. 完成后经蓝牙通知手机移除本轮组。手机从接受蓝牙连接起设 45 秒超时保护。Mac 清理本次新加入的临时网络记录，依靠系统自动选择原有网络。若进程意外终止，可能需要手动清理或重新连接。

## 数据

两轮均在 5 GHz 下运行，双向摘要均一致。只测内存传输，速度不含建连、磁盘、恢复时间。相同设备、近距离、样本有限。

| 轮次 | 手机建组 | 定向发现 | 启动到加密 TCP 就绪 | Mac → 手机 | 手机 → Mac | 原 IPv4 路径离开时长 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 一 | 319 ms | 1.97 s | 12.25 s | 16.08 MiB/s | 13.36 MiB/s | 18.41 s |
| 二 | 388 ms | 1.63 s | 12.44 s | 15.34 MiB/s | 13.81 MiB/s | 13.10 s |

第一轮在恢复后清理临时网络记录，第二轮在传完后立即清理。差异仍需更多轮次验证。建连时间包含约 6 秒的独立蓝牙服务发现与握手。每约 250 ms 采样默认接口、网关和本机 IPv4，三项恢复到原值后记录时间。该指标包含传输时间，无法证明 SSID 相同或外网会话连续。

**适用边界**　这条路径适合原本没有 Wi-Fi 连接时进一步试验。在已有 Wi-Fi 上网时，自动切换可能中断会议、下载或远程会话。尚未验证在不同网络、锁屏、长文件和异常退出场景中的可靠性。实验受 45 秒超时限制，不能直接用于长文件。这里没有使用 AirDrop 或 Quick Share。Apple 的[网络 API 说明](https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api)介绍了 Apple 自有的点对点 Wi-Fi 接口限制。

## 复现

先按仓库说明准备构建环境和签名，确保两端已完成 MyTrans 配对，测试手机为 Android 13 或更高版本且支持 Wi-Fi Direct。保持 Wi-Fi 和蓝牙开启。测试独占原服务 UUID，先退出 Mac 菜单栏应用，确认无活动传输，暂停普通手机客户端。

```sh
./research/direct/build.sh
adb=.build/adb/platform-tools/adb
"$adb" -d install --no-incremental --user 0 -r -g .build/direct/direct.apk
"$adb" -d shell am force-stop --user 0 my.trans
./research/direct/run.sh --scan
```

默认只建组和扫描。确认可以短暂断网后，用 `python3 research/direct/observe.py --join` 切网并测恢复时间。若没有原 IPv4 路径，直接用 `./research/direct/run.sh --join`。可选环境变量 BAND 为 auto、5 或 2。只有双方校验通过且组和临时记录均已清理才算完成。

```sh
"$adb" -d uninstall --user 0 my.trans.direct
"$adb" -d shell am start --user 0 -n my.trans/.Main
```

最后重新打开日常 Mac 客户端。
