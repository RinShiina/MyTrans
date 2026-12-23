# USB 与蓝牙并传实验

主程序没有启用多路。这个独立实验让同一台手机同时在两个通道接收一个 16 MiB 随机样本。每次发送 512 个 32 KiB 块，双路策略只把其中一个块交给 RFCOMM，其余经加密 USB 通道传输。接收端按序号重组，位图去重，收齐后计算 SHA-256，发送端核对整份摘要。

计时从开始推送到收到完整摘要，不含握手、落盘、下一轮前等待慢路径排空的耗时。实验把接收端的蓝牙处理额外延迟 250 ms，模拟单路卡顿。USB 对照组没有蓝牙数据块。早派发用第 0 块，晚派发用第 384 块。补发组在 USB 发送结束后询问缺块，只允许补发一个 32 KiB 块，额外数据量不超过 0.196%。

## 60 轮真机结果

每格是 6 次中位耗时，单位为毫秒。运行顺序轮换，60 次均通过哈希校验。

| 策略 | 无额外延迟 | 蓝牙增加 250 ms | 12 次中最慢一轮 |
| --- | ---: | ---: | ---: |
| 单 USB | 471 | 462 | 479 |
| 蓝牙早派发 | 512 | 476 | 824 |
| 蓝牙晚派发 | 473 | 735 | 1,079 |
| 晚派发，缺块时 USB 补发 | 474 | 473 | 657 |
| 早派发，缺块时 USB 补发 | 468 | 468 | 674 |

晚派发卡顿的 6 次都由 USB 抢先补齐。补发能够收敛部分长尾，单 USB 的最慢一轮依然更短。样本量不足以估算真实 P99。实验也没有证实 USB 和 Wi-Fi 聚合后的速度。使用独立链路前应先测各自吞吐、共享瓶颈、乱序开销和断线，最后用同一组文件比较整批完成时间。

## 在自己的设备复现

先安装与测试 APK 同一密钥签名的 MyTrans 并完成配对，在空闲时退出 Mac 菜单栏客户端。测试使用 Android Instrumentation，会暂时中断手机的日常接收服务。收发样本仅保存在内存中。

```sh
./research/device/build.sh
adb=.build/adb/platform-tools/adb
"$adb" -d install --no-incremental --user 0 -r .build/lab/lab.apk
"$adb" -d shell am instrument -w --user 0 my.trans.lab/.Runner &
runner=$!
sleep 3
.build/lab/MyTrans.app/Contents/MacOS/MyTrans
wait "$runner"
"$adb" -d uninstall --user 0 my.trans.lab
"$adb" -d shell am start --user 0 -n my.trans/.Main
```

结束后重新打开 Mac 客户端。若测试没有输出 `all verified`，请检查连接并排除该次结果。参见[独立尾延迟仿真](../tails.md)。
