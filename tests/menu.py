"""Run with MyTrans open, connected and idle on an unlocked Android phone.

Opens the overflow menu and device picker without changing the selected peer.
"""
import os
import re
import secrets
import subprocess
import time
import xml.etree.ElementTree as ET


def shell(command):
    return subprocess.check_output(
        [os.environ.get("ADB_PATH", "adb"), "-d", "shell", command], text=True, timeout=20
    )


def foreground():
    return " my.trans/.Main " in shell("dumpsys activity activities | grep topResumedActivity")


def controls():
    if not foreground():
        raise RuntimeError("Open the MyTrans main screen first")
    path = "/data/local/tmp/mytrans-" + secrets.token_hex(8) + ".xml"
    xml = shell(f"trap 'rm -f {path}' EXIT; uiautomator dump {path} >/dev/null && cat {path}")
    return [n for n in ET.fromstring(xml).iter("node") if n.get("package") == "my.trans"]


def tap(node):
    x, y, right, bottom = map(int, re.findall(r"\d+", node.get("bounds")))
    if not foreground() or node.get("enabled") != "true":
        raise RuntimeError("MyTrans is not ready")
    shell(f"input tap {(x+right)//2} {(y+bottom)//2}")
    time.sleep(0.3)


def check():
    home = controls()
    assert any(n.get("text") == "发送文字" for n in home)
    more, = [n for n in home if n.get("content-desc") == "更多"]
    device, connection = [n for n in home if n.get("text", "").endswith("⌄")
                          and n.get("clickable") == "true"]
    assert "已连接" in connection.get("text")
    tap(more)
    menu = [n.get("text") for n in controls()]
    assert menu.count("停止后台接收") == 1
    assert "选择电脑" not in menu and "快速分享" not in menu
    if not foreground():
        raise RuntimeError("MyTrans lost focus")
    shell("input keyevent BACK")
    time.sleep(0.4)
    tap(device)
    assert any(n.get("text") == "选择已配对的设备" for n in controls())
    if foreground():
        shell("input keyevent BACK")
    print("Single device picker and connected menu OK")


if __name__ == "__main__":
    check()
