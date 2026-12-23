# MyTrans

[下载 v0.3.0](https://github.com/RinShiina/MyTrans/releases/tag/v0.3.0) · [协议变更与实测](research/development.md)

在 Mac 菜单栏和 Android 分享面板之间收发文件、图片和文字。两台设备先用系统蓝牙配对，以后打开应用即可重连。无需账户、云端服务或共同的 Wi-Fi。

## 使用

发布页提供 Android APK 和 Apple Silicon Mac 无线版。Mac 无线版支持蓝牙、现网 Wi-Fi 和临时直连，采用本机临时签名，未经 Apple 公证。需要 USB 加速时，按下方[从源码构建](#从源码构建)生成包含 adb 的 Mac 版。

1. 在系统蓝牙设置中配对 Mac 和手机。安装两端应用，允许蓝牙或附近设备权限。手机允许通知后，可以点通知复制收到的文字。
2. 在手机 MyTrans 顶部点「选择电脑」，在 Mac 菜单栏点蓝底双箭头并选择手机。换设备时，点顶部的设备名重新选择。
3. 需要后台接收时保留手机的前台服务。手机重启、主动停止服务或系统结束进程后，重新打开应用并开启接收。Mac 退出后重新打开即可。

| 从哪里发 | 操作 |
| --- | --- |
| Android 相册或文件管理器 | 选一项或多项 → 分享 → MyTrans → 发送 |
| Android 文字 | 选中文字后找「发到 Mac」或分享给 MyTrans，也可在应用中粘贴 |
| Mac 剪贴板 | ⌃⌥V 发送文字、图片或复制的文件。菜单栏也有按钮 |
| Mac 文件和选区 | 拖到菜单栏图标、点「发文件」，或在支持系统服务的应用中选「服务 → 用 MyTrans 发送」 |
| Mac 输入框 | 输入后按 ⌘↩ 发送 |

通过 MyTrans 直传时，Mac 收件目录是 `~/Downloads/MyTrans`，可从「更多 → 打开接收目录」进入。手机图片保存到 `Pictures/MyTrans`，其他文件保存到 `Download/MyTrans`。最近收到的文字只在内存中保留一条。Mac 可选自动复制，默认关闭。文字上限按 UTF-8 计为 512 KiB。文件按块收发，发送目录请先打包。

## 连接方式

两端保持蓝牙开启，点「发送」即可。MyTrans 建连时自动选择直传通道。点设备名下的状态可查看加速提示。

| 优先级 | 数据通道 | 条件 |
| --- | --- | --- |
| 1 | USB 直连 | 接上数据线，手机已授权这台 Mac 进行 USB 调试，Mac 版包含 adb。连接成功才显示 |
| 2 | 无线加速 | 优先用能互访的现有 Wi-Fi。没有共同网络时，大文件可临时直连 |
| 3 | 蓝牙直连 | 两端已配对，MyTrans 正在运行。没有 Wi-Fi 也能传 |

USB 握手失败会继续试无线加速，最后保留蓝牙。USB 调试只授权给可信电脑。

### 没有共同 Wi-Fi 怎么发大文件

两端打开 Wi-Fi，手机开启无线加速。当前只有蓝牙时，发送已知大小合计至少 8 MiB 的文件，MyTrans 会重新检查现网和已就绪的 AWDL 链路。加速未能建立时，可重试或选择「用蓝牙发送」。

- **临时切网**。手机需支持 Wi-Fi Direct、运行 Android 13 或以上并允许附近设备权限。Mac 的 Wi-Fi 空闲时会自动尝试直连。Mac 已联网时，由你决定是否暂时离开原 Wi-Fi。传完会尝试恢复，也可以点「停止传输并恢复网络」提前结束。
- **保留 Mac 网络**。适用于支持与 Apple 设备共享的三星快速分享。手机发起时，选择「保留 Mac 网络」即可打开快速分享。Mac 发起时，还要点一下手机上的 MyTrans 通知。保持面板打开直到传完，无需选择收件人。手机 Wi-Fi 可能暂时断开。

选好文件后也可从「更多」手动打开手机的快速分享或 Mac 的隔空投送。系统分享需另选收件人，由系统负责传输与保存。

### 直传中断

两端升级后，1 MiB 至 16 GiB 的已知长度普通文件支持分块复用。普通连接在发送数据时意外断开，最多等 45 秒，自动重试一次。临时直连结束后不会自行再次切网，重新选择同一文件即可尝试续传，也能换用 USB。

接收端会校验完整文件并保留同名旧文件。未完成文件清理时只保留 24 小时内的最多 8 项，合计不超过 16 GiB。续传时可能同时存有旧数据和新副本，请留足空间。

## 从源码构建

当前脚本面向 Apple Silicon、macOS 14 及以上，手机最低 Android 12。需安装 Xcode Command Line Tools。用过 Swift 6.4、JDK 17、Android SDK Platform 36、Build Tools 35 和 Platform Tools 37。部分 Android 构建工具可能需要 Rosetta。

```sh
# 可选，下载固定版本的 JDK 和 Android 工具到项目 .build，校验 SHA-256
./scripts/bootstrap.sh
./build-android.sh
./build-mac.sh
open dist/MyTrans.app
# 也可以把 APK 复制到手机手工安装。指定主用户以免安装到应用分身
.build/adb/platform-tools/adb -d install --user 0 -r dist/MyTrans.apk
```

已有工具链时可跳过 bootstrap，设置 `JAVA_HOME`、`ANDROID_BUILD_TOOLS`、`ANDROID_JAR` 和可选的 `ADB_PATH`。最后两个变量分别指向 android.jar 和 adb 文件。没有 adb 时 Mac 仍可构建无线版。依赖的工具及其许可由各自提供方维护。

Mac 使用本机临时签名。Android 首次构建会在 `~/Library/Application Support/MyTrans/signing` 生成本地签名密钥和密码文件。请妥善备份，后续更新同一应用需要原密钥。Git 不收录安装包、工具链、日志或签名材料。

## 协议和实验

- [传输协议与实测](research/protocol.md) 记录分帧、校验、连接方式和吞吐对照。
- [多路径调度](research/multipath.md)、[真机补发实验](research/device/README.md)和[双 TCP 断线实验](research/pair/README.md)独立于日常客户端，客户端不做多路分流。
- `./tests/check.sh` 运行压缩、增量、续传、路径协商和切网恢复策略的离线测试。
- `python3 research/multipath.py` 运行离线仿真及其自检。

[MIT License](LICENSE)
