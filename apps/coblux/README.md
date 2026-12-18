# 妙耀 CobLux App

此目录保存 Android 和 Web 预览所用的 Flutter 源码。固件项目的构建目录可独立清理。

```powershell
flutter pub get
flutter test
flutter build apk --debug
```

Android 调试版显示为「妙耀 RGB 测试」，包名为 `com.mrzy.coblux.rgbbench`，可与正式版并装。正式版沿用 `com.mrzy.coblux`。覆盖安装正式版须使用原发布签名，在本机按 `android/key.properties.example` 配置后执行 `flutter build apk --release`。

单灯页在连接支持 RGB 的固件后显示「色温 / 彩光 RGB」。通过 BLE 发送 HSL 参数，松手后提交，并显示灯具回传的模式和参数。旧固件仍可使用色温和亮度控制。本机布光方案可保存和还原色温或彩光，云端布光仍使用色温参数。
