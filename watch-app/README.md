# Lumo 腕上助手（手环快应用）

小米手环 9 Pro（Vela 快应用，当前版本 1.2.6）端界面，配合 `astrobox-bridge/` 的 AstroBox 插件与 Lumo 手机端使用：

- 接收 Lumo 的回复通知 / 专注模式答案，并可从手环回传暂停、继续、接收回执；
- 消息模式页带「开启专注模式」「关闭专注模式」按钮与专注状态标签（`focus_start` / `focus_stop` 经 AstroBox 互联发给手机端，手机回执后更新状态）；
- 腕上鼠标（触控板）模式：点击、移动、返回等指令通过 AstroBox 互联发给手机端 `WatchMouse`；
- 最近消息缓存（最近 5 条）。

## 目录

```
watch-app/
├── src/app.ux                    # 快应用入口
├── src/manifest.json             # 快应用配置（包名 com.pocketagent.pocket_agent）
├── src/pages/index/index.ux      # 腕上助手主界面
├── src/common/logo.png
├── src/i18n/                     # 多语言文案
└── package.json                  # aiot-toolkit 构建配置
```

## 构建

需要 Node.js 与 `aiot-toolkit`（`npm install` 后）：

```bash
npm run build      # aiot build
# 或
npm run release    # aiot release
```

生成的 `.rpk` 通过 AstroBox 安装到手环（AstroBox 已连接手环时可在插件/资源里推送，或参考 AstroBox 的 rpk 安装方式）。

> 权限与互联说明：手环快应用与手机端的互联依赖 AstroBox 的「快应用互联」能力；AstroBox 插件需要把「设备互联通信」权限设为「允许」，否则插件注册互联接收器会被拒绝（`permission denied`）。

## 声明

本目录为 Lumo 自研快应用源码，不含任何账号、设备序列号或用户数据。