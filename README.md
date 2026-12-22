<div align="center">
<img src="resources/icon.png" alt="OpenSidePad" width="112"/>
<h1>OpenSidePad</h1>
<p>把 Android 平板变成 Mac 的扩展屏，支持 USB 和 Wi-Fi<br/>
<em>Use Android tablets as extra displays for your Mac, over USB or Wi-Fi</em></p>
</div>

OpenSidePad 基于 [Tran Vuong Quoc Dat](https://github.com/tranvuongquocdat) 的开源项目 [SideScreen](https://github.com/tranvuongquocdat/SideScreen) 1.3.0 修改（2026 年 12 月起），与原作者及其付费版 SideScreen Pro 没有关联。

源码地址：[GitHub](https://github.com/wanggc1724-spec/opensidepad) · [Gitee](https://gitee.com/william-occam/opensidepad)

## 功能

- **扩展屏**：平板是一块独立的屏幕，不是镜像，支持 HiDPI 和触控
- **声音跟着窗口走**：窗口拖到平板上，这个应用的声音就从平板出来；Mac 上的其他应用不受影响
- **多台平板**：最多 3 台同时使用，每台各有一块屏幕，USB 和 Wi-Fi 可以混用
- **弱网跳帧**：网络堵塞时跳过旧画面，减少延迟累积

## 系统要求

| | Mac | Android |
|---|---|---|
| 系统 | macOS 13 以上；声音功能需要 14.2 以上 | Android 8.0 以上 |
| USB | 需要 `adb`：`brew install --cask android-platform-tools` | 打开 USB 调试 |
| Wi-Fi | 和平板在同一网络，建议 5 GHz | 扫码需要相机权限，也可以输入配对码 |

## 安装

到 [Releases](https://github.com/wanggc1724-spec/opensidepad/releases/latest) 下载：

- **Mac**：`OpenSidePad-1.4.0-mac-universal.dmg`，支持 Apple 芯片和 Intel。打开后把 OpenSidePad 拖到“应用程序”。
- **Android**：`OpenSidePad-1.4.0-android.apk`，在平板上打开安装，按提示允许安装未知来源应用。

Mac 版没有经过 Apple 公证，第一次打开会被系统拦下。先点“完成”，再到“系统设置 → 隐私与安全性”，在页面下方点“仍要打开”。

## 自己编译

```bash
git clone https://github.com/wanggc1724-spec/opensidepad.git
cd opensidepad

# Mac：在项目目录生成 OpenSidePad.app 和 dmg
scripts/build_mac.sh

# Android：生成 app/build/outputs/apk/debug/app-debug.apk
cd AndroidClient && ./gradlew assembleDebug
```

## 使用

1. 打开 Mac 上的 OpenSidePad，按提示授予**录屏**权限；需要触控的话，再授予**辅助功能**权限。
2. **USB**：连接数据线，在平板上打开 OpenSidePad，选 USB，点 Connect。
3. **Wi-Fi**：在 Mac 的 Connection 页选 Wireless，用平板扫码或输入配对码。以后点 Reconnect 即可。
4. **多台平板**：在 Display 页设置 Number of displays。走 Wi-Fi 的副屏，在 Connection 页的 Pair for 里选对应的屏幕再扫码。

## 已知限制

- 声音按应用切换，不是按窗口：同一个应用在两边都有窗口时，跟着最大的窗口走。
- 多台平板共用一套分辨率和画质设置。
- 同时连接 3 台，以及 2 台同时走 Wi-Fi，还没有在真机上测试过。

## 许可证

[GPL-3.0](LICENSE)。可以自由使用、修改和分发；分发修改版时，也要以同样的许可证公开源码。SideScreen 1.3.0 及更早版本的代码原以 [MIT](LICENSE-MIT) 发布，其版权声明予以保留。
