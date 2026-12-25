<div align="center">
<img src="resources/icon.png" alt="OpenSidePad" width="112"/>
<h1>OpenSidePad</h1>
<p>把 Android 平板或 iPad 变成 Mac、Windows 电脑的扩展屏<br/>
<em>Use Android tablets and iPads as extra displays for your Mac or Windows PC</em></p>
</div>

OpenSidePad 基于 [Tran Vuong Quoc Dat](https://github.com/tranvuongquocdat) 的开源项目 [SideScreen](https://github.com/tranvuongquocdat/SideScreen) 1.3.0 修改（2026 年 12 月起），与原作者及其付费版 SideScreen Pro 没有关联。

源码地址：[GitHub](https://github.com/wanggc1724-spec/opensidepad) · [Gitee](https://gitee.com/william-occam/opensidepad)

## 功能

- **扩展屏**：平板是一块独立的屏幕，不是镜像，支持 HiDPI 和触控
- **声音跟着窗口走**：窗口拖到平板上，这个应用的声音就从平板出来；Mac 上的其他应用不受影响
- **多台平板**：最多 3 台同时使用，每台各有一块屏幕，USB 和 Wi-Fi 可以混用
- **弱网跳帧**：网络堵塞时跳过旧画面，减少延迟累积

各平台目前支持的功能：

| | Mac 主机 | Windows 主机（测试版） |
|---|---|---|
| Android 平板 | USB、Wi-Fi、触控、声音、最多 3 台 | USB、Wi-Fi、触控；没有声音，一次 1 台 |
| iPad（测试版） | Wi-Fi、触控、声音 | Wi-Fi、触控；没有声音，一次 1 台 |

## 系统要求

| | Mac | Android |
|---|---|---|
| 系统 | macOS 13 以上；声音功能需要 14.2 以上 | Android 8.0 以上 |
| USB | 需要 `adb`：`brew install --cask android-platform-tools` | 打开 USB 调试 |
| Wi-Fi | 和平板在同一网络，建议 5 GHz | 扫码需要相机权限，也可以输入配对码 |

## 安装

到 [Releases](https://github.com/wanggc1724-spec/opensidepad/releases/latest) 下载：

- **Mac**：名字以 `mac-universal.dmg` 结尾的文件，支持 Apple 芯片和 Intel。打开后把 OpenSidePad 拖到“应用程序”。
- **Android**：名字以 `android.apk` 结尾的文件，在平板上打开安装，按提示允许安装未知来源应用。

Mac 版没有经过 Apple 公证，第一次打开会被系统拦下。先点“完成”，再到“系统设置 → 隐私与安全性”，在页面下方点“仍要打开”。

### 更新

从 1.4.3 开始，有新版时会弹窗询问，点一下就能下载更新：Mac 每天检查一次，也可以在菜单里点 Check for Updates…；Android 在打开应用时检查，安装前系统会再确认一次。更早的版本需要先手动装一次新版。Windows 和 iPad 版暂时要手动更新。

### Windows（测试版）

需要 Windows 10 2004 以上，64 位。

1. 安装虚拟屏幕驱动 [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest)（另一个开源项目，MIT 许可，有签名）。不装也能用，但只能把现有的屏幕镜像到平板。
2. 下载 [OpenSidePad-1.5.0-beta.1-windows-x64.exe](https://github.com/wanggc1724-spec/opensidepad/releases/tag/v1.5.0-beta.1) 并运行，防火墙询问时允许“专用网络”。
3. 在 Display to send 里选虚拟屏幕，再到 Windows 的“设置 → 系统 → 屏幕”调整它的位置和分辨率。
4. 在平板上输入窗口里显示的地址、端口和配对码。Android 走 USB 的话，点 Connect Android over USB（需要 `adb`）。

程序没有代码签名，第一次运行 SmartScreen 会提示，点“更多信息 → 仍要运行”。

### iPad（测试版）

需要 iPadOS 16 以上，只支持 Wi-Fi。苹果不允许直接下载安装，目前要用 Mac 上的 Xcode 自己装：

1. 打开 `iPadClient/OpenSidePad.xcodeproj`，在 Signing & Capabilities 里选自己的 Team；提示标识符被占用时，改一下 Bundle Identifier。
2. 用数据线连接 iPad，选中它，点运行。免费的 Apple 账号装的应用 7 天后要重新安装。
3. 用 iPad 自带的“相机”扫 Mac 上的配对二维码，或在应用里输入配对码。

## 自己编译

```bash
git clone https://github.com/wanggc1724-spec/opensidepad.git
cd opensidepad

# Mac：在项目目录生成 OpenSidePad.app 和 dmg
scripts/build_mac.sh

# Android：生成 app/build/outputs/apk/debug/app-debug.apk
cd AndroidClient && ./gradlew assembleDebug

# Windows：需要 Visual Studio 2022 和 CMake，生成 build/Release/OpenSidePad.exe
cmake -S WindowsHost -B build -A x64
cmake --build build --config Release
```

## 使用

1. 打开 Mac 上的 OpenSidePad，按提示授予**录屏**权限；需要触控的话，再授予**辅助功能**权限。
2. **USB**：连接数据线，在平板上打开 OpenSidePad，选 USB，点 Connect。
3. **Wi-Fi**：在 Mac 的 Connection 页选 Wireless，用平板扫码或输入配对码。以后点 Reconnect 即可。
4. **多台平板**：在 Display 页设置 Number of displays。走 Wi-Fi 的副屏，在 Connection 页的 Pair for 里选对应的屏幕再扫码。

## 已知限制

- 声音按应用切换，不是按窗口：同一个应用在两边都有窗口时，跟着最大的窗口走。
- Mac 正在用耳机或蓝牙音箱时，所有声音都留在那里，不会从平板外放。
- iPad 版只在模拟器里测试过；Windows 版只在没有显卡的虚拟机里测试过，显卡硬件编码还没有验证。
- Windows 版不能在以管理员身份运行的窗口里触控，这是 Windows 的限制。
- 多台平板共用一套分辨率和画质设置。
- 同时连接 3 台，以及 2 台同时走 Wi-Fi，还没有在真机上测试过。

## 许可证

[GPL-3.0](LICENSE)。可以自由使用、修改和分发；分发修改版时，也要以同样的许可证公开源码。SideScreen 1.3.0 及更早版本的代码原以 [MIT](LICENSE-MIT) 发布，其版权声明予以保留。
