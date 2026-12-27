# Lumo 手环联动插件（AstroBox）

AstroBox API Level 4 插件（Rust / WASM，当前版本 1.3.8）。它在 `127.0.0.1:42873` 开本机 HTTP 服务，负责两条链路：把 Lumo 的回答作为 AstroBox 通知发给手环；接收「Lumo 专注控制」快应用的「开启 / 关闭专注模式」「暂停 / 继续」指令，并转给手机 App 的专注服务（专注模式未运行时 `focus_start` / `focus_stop` 也放行入队；未运行时收到 `focus_stop` 直接回 `running:false`）。

权限：`http-server`、`device`、`notification`、`interconnect`。服务只绑定回环地址，不对局域网开放；插件不接收 API Key。

## 本机 HTTP 接口

- `GET /health`：返回 AstroBox 当前已连接设备、互联接收是否已注册；1.3.2+ 额外返回 `register_error`（最近一次互联注册失败原因，如 `permission denied`）、`register_tries`、`registered_count`、`scanned_devices`，版本字段 `version`。
- `POST /notify`：发送手环通知，JSON 为 `{"title":"Lumo","text":"回答内容"}`。
- `GET /watch/commands`：手机 App 轮询待处理的专注控制指令。
- `POST /watch/reply`：手机 App 回传指令处理状态，插件再经 AstroBox Interconnect 发回手环。
- `POST /focus/state`：手机 App 轮询时同步当前专注模式运行/暂停/腕上鼠标状态，并在同一响应里带回 `devices`、`commands`（待处理指令：`focus_start` / `focus_stop` / `focus_pause` / `focus_resume` / 腕上鼠标指令等）、`interconnect`、`exchange`、`watch_active`。

## 构建

需要 Rust 1.93.0、`wasm32-wasip2` 目标和 Python 3。运行：

```powershell
rustup run 1.93.0 cargo build --release --target wasm32-wasip2
```

产物位于 `target/wasm32-wasip2/release/lightyu_astrobox_bridge.wasm`（Cargo 包名沿用早期内部代号，不影响使用）。将该文件重命名为 `lumo_astrobox_bridge.wasm`，与 `manifest.json`、`icon.png` 一起放在 `.abp` ZIP 根目录即可导入 AstroBox。

## 屏幕查看边界

AstroBox 插件收到快应用消息并发送通知/互联消息，但没有读取手环当前屏幕帧的宿主接口。要向电脑提供真实手环画面，需要额外的手环端屏幕捕获能力。

## 安装与验证

1. 在 AstroBox 导入 `.abp` 并启用插件。
2. 授予设备枚举、手环通知、本机 HTTP 服务和快应用互联权限。
3. 打开 Lumo 设置中的「专注模式（识题 → 手环答案）」/「手表联动」，点「检测连接」和「发送测试通知」。
4. 回复交付成功只代表 AstroBox 已把通知放入传输队列；手环实际显示仍需在手环上查看。