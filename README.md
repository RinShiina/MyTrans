# MyTrans

当前是开发分支。查看[与 v0.1 的差异及实测](research/development.md)，或切换到[已发布的 v0.1](https://github.com/RinShiina/MyTrans/tree/v0.1)。

在 Mac 菜单栏和 Android 分享面板之间收发文件、图片和文字。两台设备先用系统蓝牙配对，以后打开应用即可重连。无需账户、云端服务或共同的 Wi-Fi。

## 使用

1. 在系统蓝牙设置中配对 Mac 和手机。安装两端应用，允许蓝牙或附近设备权限。手机允许通知后，可以点通知复制收到的文字。
2. 在手机 MyTrans 中点「选择电脑」，在 Mac 菜单栏点蓝底双箭头并选择手机。每端只记住当前目标，换机时重新选择。
3. 需要后台接收时保留手机的前台服务。手机重启、主动停止服务或系统结束进程后，重新打开应用并开启接收。Mac 退出后重新打开即可。

| 从哪里发 | 操作 |
| --- | --- |
| Android 相册或文件管理器 | 选一项或多项 → 分享 → MyTrans → 发送 |
| Android 文字 | 选中文字后找「发到 Mac」或分享给 MyTrans，也可在应用中粘贴 |
| Mac 剪贴板 | ⌃⌥V 发送文字、图片或复制的文件。菜单栏也有按钮 |
| Mac 文件和选区 | 拖到菜单栏图标、点「发文件」，或在支持系统服务的应用中选「服务 → 用 MyTrans 发送」 |
| Mac 输入框 | 输入后按 ⌘↩ 发送 |

通过 MyTrans 直传时，Mac 收件目录是 `~/Downloads/MyTrans`。手机图片保存到 `Pictures/MyTrans`，其他文件保存到 `Download/MyTrans`。最近收到的文字只在内存中保留一条。Mac 可选自动复制，默认关闭。文字上限按 UTF-8 计为 512 KiB。文件按块收发，发送目录请先打包。

## 连接方式

蓝牙负责识别已配对设备、协商会话和兜底传输。建立连接时按下表选择一条数据通道。

| 优先级 | 数据通道 | 条件 |
| --- | --- | --- |
| 1 | USB | 物理数据线、已授权这台电脑的 Android USB 调试、包含 adb 的 Mac 构建。只有加速握手成功才显示 USB |
| 2 | Wi-Fi | Android 提供局域网 IPv4 地址，两端可通过 Wi-Fi 直达，网络允许设备互访 |
| 3 | 蓝牙 | 仅需系统蓝牙和运行中的两端应用。无网络也可用 |

USB 和 Wi-Fi 仍需保留蓝牙连接。USB 调试向获授权的电脑提供调试权限，只应授权可信电脑。不使用有线功能时可以关闭。界面只显示当前连接状态，发送时无需选择协议。点设备名下的状态可查看连接条件和加速提示。「无线加速」在日常版使用已有 Wi-Fi，隔离网络会退回蓝牙。Wi-Fi Direct 和 AWDL 仍在[独立实验](research/direct/README.md)中，不会自动切网。换网后可从 Mac 的「…」点「重新连接」。插线时空闲连接会重新协商。

### 仅有蓝牙时发大文件

仍然点「发送」或拖进菜单栏。当已连接的通道只有蓝牙、所选文件的已知大小合计达到 8 MiB 时，手机尝试打开三星「快速分享」，Mac 尝试打开「隔空投送」。在系统面板中选对方设备，按提示接收。系统负责传输和保存，MyTrans 无法指定系统面板中的收件人或接管续传。普通文字、Mac 剪贴板里的原始图片以及小文件继续直传。

- 两端开启蓝牙和 Wi-Fi，无需手开热点。三星需支持并开启「与 Apple 设备分享」。找不到接收端时检查接收端可见性，必要时临时允许「所有人」。部分手机可能短暂断开原 Wi-Fi。见[三星说明](https://www.samsung.com/us/support/answer/ANS10007268/)。
- 系统分享入口不可用时继续直传。手机从面板返回，或 Mac 收到分享失败回调后，可以选「仍用 MyTrans 发送」（Mac 在「…」里）。系统分享后不会自动补发第二份。

### 直传中断

两端都支持增量传输时，1 MiB 至 1 GiB 的普通文件在数据发送途中断线会尝试自动续传一次，最多等 45 秒重连。重启或超时后，可重新选相同文件直传。完整分块按 SHA-256 匹配，最终校验整份文件。缓存清理时仅保留 24 小时以内、最多 8 项、合计不超过 1 GiB 的未完成文件。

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
- `./tests/codec/test.sh` 用 Swift 和 Java 双向检查压缩兼容性、长度边界和畸形输入。
- `python3 research/multipath.py` 运行离线仿真及其自检。

[MIT License](LICENSE)
