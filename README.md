# Lumo

一个用 Flutter 写的安卓手机端 AI Agent 客户端（原名「随身智能体 · PocketAgent」）：把「会话、流式对话、工具调用审批、模型渠道、主机切换」搬到手机上，并在此基础上做了无障碍屏幕操作、Skydive DSL 自动执行、专注模式识题 + 手环答案推送、腕上触控板、超级岛通知等扩展。模型请求直连你自己配置的 OpenAI 兼容服务，App 不做中转。

- 版本：1.9.7+57
- 包名：`com.pocketagent.pocket_agent`
- Flutter：3.50.4（Dart 3.14.4）
- 最低系统：Android 8.0（minSdk 26）
- 仅 Android 平台

---

## 一、功能总览

### 基础能力

| 模块 | 说明 |
|---|---|
| 会话管理 | 新建、置顶、重命名、删除、按更新时间排序，抽屉式会话列表 |
| 流式对话 | OpenAI 兼容 `/chat/completions` + `stream:true`，SSE 逐字渲染 |
| Markdown | 代码块（带语言标签、复制按钮）、标题、列表、引用、**粗体**、`行内代码` |
| 图片输入 | `image_picker` 多选相册图片，按 `image_url` 的 base64 data URL 提交给多模态模型 |
| 模型渠道 | 多渠道（= 多个主机），填 Base URL、API Key、模型 ID，支持一键拉取模型列表、显示连通延迟 |
| 生成中插话 | 生成过程中发送的消息进队列，本轮结束自动发出；可随时停止生成 |
| 工具审批 + 权限策略 | 三档权限（仅可查看 / 工作区内修改 / 完全权限）、手机操控确认（始终免确认 / 敏感操作确认 / 每次都确认），拒绝 / 允许一次 / 以后同类工具都允许；L3 高危操作永远需要人工确认（`lib/permission_policy.dart`、`lib/pages/permission_page.dart`） |
| 预设与 Agent | 6 套对话预设（标准 / chat / PTC / 极简 / 创造 / 伙伴），chat 与伙伴不挂工具；首次启动有能力引导页 |
| 长期记忆 | 「记住……」自动写入长期记忆，新对话自动带上；可在记忆页手动增删 |
| 外观 | 跟随系统 / 纯白 / 纯黑 三套主题，字号缩放 85%–130%，全部本地持久化 |
| 通知与保活 | 任务状态通知、前台保活服务、锁屏时快速停止当前任务 |
| 深层权限（Shizuku 式） | 设置页「深层权限（Shizuku 式）」卡片（`ShizukuSupport.kt` / `lib/shizuku_bridge.dart` / `lib/widgets/shizuku_card.dart`）：借系统「无线调试」经 Shizuku 授权获得 shell（uid 2000）级能力，提供「系统无线调试」跳转、「深层权限自检」（`id` + `screencap`）、「深权开启无障碍」、「纯画面采集自检」（无障碍关闭时经 Shizuku `screencap` 截屏，返回 `1080×2400 · ~220–235KB · via:shizuku`，无需开启无障碍） |

### 手机操作（需开启无障碍服务）

| 工具 / 能力 | 说明 |
|---|---|
| `phone_screen` | 读取当前屏幕（无障碍节点树 / 可选截图回传） |
| `phone_tap` / `phone_tap_text` | 按坐标或按文字点击控件 |
| `phone_swipe` | 滑动、滚动列表 |
| `phone_input` | 向聚焦输入框输入文字 |
| `phone_open_app` | 打开已安装应用：支持简称/别名（高德、WPS、B站等 28 组）与包名重试，用户说「打开 XX」时直接尝试、不先反问 |
| 系统按键 | 返回 / 桌面 / 最近任务 / 通知栏 |
| 安全引擎（SafetyEngine） | L3 高危操作即使用户开了「自动同意」也必须人工确认；密码框识别；银行卡/身份证等敏感信息打码；支付类 App 防误触；应用「不碰名单」 |

### Skydive DSL（自动执行）

| 模块 | 说明 |
|---|---|
| DSL 解析与执行 | `lib/skydive/`：快照回传 → 看图决策 → 坐标点击 → 再截图确认的闭环；执行过程有安全闸 |
| 技能宏（skills） | `skill_list` / `skill_run` / `skill_save`：把一串 DSL 动作存成本地技能，回放时零模型往返连续执行并回传最后截图 |
| OCR 文字回执 | 纯文本模型看不到截图时，用本机 ML Kit OCR 把截图转成文字回执（`lib/ocr_receipt.dart` + `ScreenOcr.kt`），支持返回坐标网格 |
| 业务策略 | 内置斗地主出牌决策辅助（`lib/skydive/doudizhu_ai.dart`）等示例 |
| 控制台 | 设置 → Skydive 控制台：查看快照、单步执行、调试 DSL |

### 专注模式与手环联动

| 模块 | 说明 |
|---|---|
| 专注模式 | 前台服务（`FocusCaptureService`）+ ML Kit 中英文 OCR 识别屏幕上的题目 → 调用已配置的模型解题 → 把答案推到手机通知 / 手环。读屏方式二选一：「无障碍截图」（免投屏、不弹系统授权，默认，Android 11+）/「系统屏幕共享」（MediaProjection 兜底，需系统授权框）；「专注时禁用悬浮窗」开关（默认开）：运行期间隐藏并拦截 Lumo 的悬浮光标等悬浮窗，关闭专注模式后自动恢复 |
| 手环联动 | 内置 AstroBox 插件桥接（`lib/astrobox_bridge.dart` → `127.0.0.1:42873`），由 `astrobox-bridge/` 下的 AstroBox 插件（v1.3.8）把手环答案通知发给手环，并接收手环快应用发来的「开启 / 关闭专注模式」「暂停 / 继续」指令与腕上消息：手环发 `focus_start` 时（读屏方式为无障碍截图且无障碍已开）可直接免弹窗开启专注模式，`focus_stop` 直接关闭，空闲时也保持低频轮询；手环快应用源码见 `watch-app/`（小米手环 9 Pro 快应用 1.2.6，消息模式页带「开启专注模式」「关闭专注模式」按钮） |
| 腕上触控板 | 设置 → 手表鼠标：手机屏幕出现无障碍悬浮光标，并在 `18765` 端口开局域网 HTTP 服务，手表/手环浏览器打开即当作触控板遥控手机（移动、单击、长按、双击、滚动、返回等） |

### 通知与生态扩展

| 模块 | 说明 |
|---|---|
| 超级岛通知 | HyperOS 灵动岛 / 超级岛风格的任务状态横幅（`HyperIsland.kt` + `HyperIslandNotification.kt`，通过系统通知携带 `miui.focus.*` 扩展由 SystemUI 渲染；系统未放行时仅作普通通知展示，不等同原生超级岛） |
| NetPen 插件 | 连接电脑/局域网中的 NetPen（`127.0.0.1:8799`）做应用级代理分流 |
| WorkBuddy 通道 | 以 UI 驱动方式接入 WorkBuddy App 页面（`lib/workbuddy_ui.dart`），不接额外 API |
| 应用切换守卫 | 任务执行期间检测并拦截被其他 App 抢占后的自动跳转（`lib/app_switch_guard.dart`） |

### 认知与可靠性扩展（P0–P3 迭代）

| 模块 | 说明 |
|---|---|
| 任务检查点 / 版本历史 | 对话页「任务版本 / 检查点」（`lib/pages/checkpoints_page.dart`）：保存消息快照、只读回放、恢复到独立分支且不重复外部工具调用；不可用时拒绝恢复 |
| 隐私保护 | API Key 与长期记忆可加密保存；错误显示与 WorkBuddy 配置均有隐私测试（`lib/error_display.dart`、`lib/workbuddy_config.dart`、`test/workbuddy_config_privacy_test.dart`） |
| 长期计划与下一步（Horizon / Dream） | 长期计划页支持引用当前会话消息、维护下一步与计划上限（`lib/pages/horizon_page.dart`）；Dream 页可提出下一步候选并确认后更新计划（`lib/pages/dream_page.dart`） |
| 场景图谱与操作记录 | Atlas 页展示场景关联关系与本地操作元数据（`lib/scene_atlas.dart`、`lib/action_history.dart`、`lib/pages/atlas_page.dart`），不持久化敏感参数 |
| 记忆保险库 | 长期记忆可经 Android Keystore AES-GCM 加密落盘（`lib/memory_vault.dart`） |
| 跨设备接力与胶囊迁移 | Continuity 配对与签名接力协议（`lib/continuity_*.dart`，配对密钥 Keystore 加密、重放保护）；设置 →「跨设备接续」支持扫码配对/核对短码、管理可信设备、局域网发现与加密检查点传输（`lib/pages/continuity_pairing_page.dart`、`lib/pages/continuity_transfer_dialog.dart`）；加密检查点可粘贴或扫码导入并预览后创建接续会话（`lib/pages/continuity_checkpoint_import_page.dart`）；DNA Capsule 口令加密导出/导入，先预览差异再合并（`lib/p2_capsule.dart`、`lib/capsule_import.dart`） |
| 模型对比与 Nexus | 多模型候选回答竞技场评分（`lib/model_comparison.dart`、`lib/pages/comparison_page.dart`）；本机工作站地址安全校验（`lib/model_nexus.dart`） |
| 反事实模拟 | 执行前对候选步骤做审批/阻止/TTL 模拟（`lib/counterfactual.dart`、`lib/pages/counterfactual_page.dart`） |
| 认知能力实验室 | P2 实验室（`lib/pages/p2_capabilities_page.dart`）：Forge 技能生成与流程压缩、Evolution 分支/签名/回滚、Arena 标准测评与评分板、Immune 技能异常隔离、DNA Capsule 加密迁移、Lens 摄像头理解与角色配置 |
| 本地微应用工坊 | Pocket Workshop（`lib/pages/workshop_page.dart`）创建声明式本地微应用：不暴露源码、网络请求、手机操控或跨应用状态 |
| 调试构建隔离 | debug 构建使用 `.debug` 包名后缀与独立的调试服务名称（`android/app/build.gradle.kts`、`android/app/src/debug/`） |

---

## 二、权限与隐私

- 模型请求只发往你在设置里填写的服务商 Base URL，App 不做任何中转。
- API Key 只保存在本机，原生侧使用 Android Keystore（AES-GCM，见 `KeyStoreCrypto.kt`）加密存储，不会上传到除模型服务商以外的任何地方。
- 无障碍服务仅在你在对话中批准每一步操作后才读取当前屏幕并执行点击/滑动/输入；不开启时其它功能不受影响。
- 屏幕共享（MediaProjection）仅用于专注模式识别当前屏幕上的题目；截图与识题结果只发送给你配置的模型渠道，不会落盘到公共存储。
- 本仓库不包含任何 API Key、签名密钥（keystore）、`key.properties` 或 `local.properties`。
- 仓库内的源码、测试和文档已做过隐私清理：不含开发者账号、设备序列号、局域网 IP、真实聊天记录或截图。
- `.gitignore` 已排除 `build/`、`.dart_tool/`、`android/.gradle/`、`local.properties`、`*.keystore`、`key.properties`、`*.apk`、`*.abp`、`*.rpk` 等构建产物和本地敏感文件。

---

## 三、目录结构

```
.
├── android/                         # 原生壳（Kotlin）
│   └── app/src/main/
│       ├── AndroidManifest.xml
│       ├── kotlin/com/pocketagent/pocket_agent/
│       │   ├── MainActivity.kt              # 方法通道、权限、窗口、媒体投影入口
│       │   ├── PocketAccessibilityService.kt# 无障碍：节点树读取 / 手势 / 截图
│       │   ├── OverlayController.kt         # 悬浮层（光标、状态胶囊等）
│       │   ├── FocusCaptureService.kt       # 专注模式：屏幕共享 + ML Kit OCR + 识题
│       │   ├── WatchMouse.kt                # 腕上触控板（光标 + 18765 HTTP 服务）
│       │   ├── WatchBandBridge.kt           # 小米穿戴 SDK 手环互联
│       │   ├── WatchFocusBridge.kt          # 手环快应用专注控制通道
│       │   ├── HyperIsland.kt / HyperIslandNotification.kt # 超级岛状态查询与通知扩展
│       │   ├── ScreenOcr.kt                 # ML Kit 屏幕 OCR（文字回执）
│       │   ├── ShizukuSupport.kt            # 深层权限：Shizuku shell 截屏 / 改系统设置
│       │   ├── TaskNotifier.kt / TaskControlService.kt / ControlActionReceiver.kt
│       │   └── KeyStoreCrypto.kt            # Android Keystore 加解密
│       ├── res/
│   ├── app/libs/xms-wearable-lib_1.4_release.aar  # 小米穿戴开放 SDK（第三方）
│   ├── app/proguard-rules.pro        # 保留 ML Kit ComponentRegistrar 的构造器（R8 full mode 防裁）
│   └── app/build.gradle.kts
├── assets/app_icon.png              # 1024×1024 图标
├── astrobox-bridge/                 # AstroBox 手环联动插件（Rust / WASM，v1.3.8）
│   ├── src/lib.rs
│   ├── wit/                         # AstroBox 插件 WIT 接口
│   ├── manifest.json
│   └── Cargo.toml
├── watch-app/                       # 手环快应用（Vela / 小米手环 9 Pro，v1.2.6）
│   ├── src/pages/index/index.ux     # 腕上助手界面（消息、专注控制、腕上鼠标）
│   ├── src/manifest.json
│   └── package.json
├── lib/
│   ├── main.dart                    # 入口、MaterialApp、主题与字号
│   ├── theme.dart                   # M3 主题（纯白 / 纯黑）
│   ├── models.dart                  # 数据模型
│   ├── store.dart                   # 状态与 SharedPreferences 持久化
│   ├── api.dart                     # OpenAI 兼容客户端（SSE、tool_calls 聚合、超时）
│   ├── tools.dart                   # 内置工具定义与本地执行
│   ├── phone_control.dart           # 无障碍屏幕操作 MethodChannel 封装
│   ├── skills.dart                  # 技能宏
│   ├── app_switch_guard.dart        # 应用切换守卫 / 打开应用提取与别名匹配
│   ├── permission_policy.dart       # 三档权限、手机操控确认、6 套预设
│   ├── ocr_receipt.dart             # 纯文本模型的 OCR 文字回执
│   ├── watch_mouse.dart             # 腕上触控板封装
│   ├── astrobox_bridge.dart         # AstroBox 插件桥接（127.0.0.1:42873）
│   ├── focus_mode_bridge.dart       # 专注模式通道
│   ├── shizuku_bridge.dart          # 深层权限（Shizuku）通道
│   ├── workbuddy_*.dart             # WorkBuddy UI 驱动通道
│   ├── p2_capabilities.dart / p2_capsule.dart / p2_lens.dart # P2 认知能力与胶囊
│   ├── continuity_*.dart            # 跨设备接力协议（身份、配对存储、重放防护、局域网发现与检查点传输）
│   ├── assistant_turns.dart         # 助手轮次与回执归类（中途纠偏另起新轮次）
│   ├── memory_vault.dart / scene_atlas.dart / dream.dart / counterfactual.dart / model_comparison.dart / model_nexus.dart / flow_compiler.dart / capsule_import.dart / skill_release.dart # 认知与可靠性模块
│   ├── skydive/                     # DSL 解析、执行器、快照、安全闸、出牌决策
│   ├── plugins/netpen_plugin.dart   # NetPen 插件桥接（127.0.0.1:8799）
│   ├── pages/                       # 聊天页、设置页、会话抽屉、记忆页、技能页，以及检查点/长期计划/Dream/Atlas/微应用工坊/P2 实验室等页面
│   └── widgets/                     # Markdown 渲染、消息项、审批面板、输入区、专注卡片、深层权限卡片、AI 工作区面板
├── test/                            # 单元测试与真机 QA 辅助脚本（权限策略、安全闸、DSL、OCR 回执、检查点、模型对比、接力协议等）
├── pubspec.yaml
└── README.md
```

---

## 四、如何编译

### 环境要求

| 组件 | 版本 |
|---|---|
| Flutter | 3.50.4（stable） |
| JDK | 17（AGP 8 要求） |
| Android SDK | platform-tools、platforms;android-36、build-tools;36.0.0 |
| Gradle | 由 Flutter 生成的 `android/gradlew` 自动下载 |
| Rust（仅手环插件） | 1.93.0 + `wasm32-wasip2` 目标 + Python 3 |

### 命令

```bash
export JAVA_HOME=/path/to/jdk-17
export ANDROID_HOME=/path/to/android-sdk
export PATH=$JAVA_HOME/bin:$PATH

flutter pub get
flutter analyze
flutter test                       # 内置单元测试
flutter build apk --release        # 产物：build/app/outputs/flutter-apk/app-release.apk
flutter build apk --release --split-per-abi   # 按 ABI 拆分，ARM64 体积更小
```

> 说明：release 构建默认使用 debug 签名（`signingConfig = signingConfigs.getByName("debug")`），仅适合侧载安装；要上架或正式分发请自行配置 `key.properties` 与自己的 keystore（两者已在 `.gitignore` 中排除）。

> `android/app/proguard-rules.pro` 中保留了 ML Kit 的 `ComponentRegistrar` 构造器与 `com.google.mlkit.**`，缺少它时 R8 full mode 会在 release 包里裁掉 OCR 注册器，导致专注模式一启动就崩溃。

### AstroBox 手环插件

见 [`astrobox-bridge/README.md`](astrobox-bridge/README.md)。

---

## 五、使用（App 内）

1. 首次打开 → 设置 → 「模型渠道」→「添加模型渠道」
2. Base URL 填到 `/v1` 为止，例如：
   - DeepSeek：`https://api.deepseek.com/v1`，模型 `deepseek-chat`
   - 通义：`https://dashscope.aliyuncs.com/compatible-mode/v1`，模型 `qwen-plus`
   - Kimi：`https://api.moonshot.cn/v1`，模型 `moonshot-v1-8k`
3. 点「拉取模型」→ 选择模型 → 保存（会显示连通延迟）
4. 需要操作手机时，在「屏幕操作（无障碍）」里开启 Lumo 的无障碍服务；之后在对话中让助手点屏幕、打开应用等，每一步高危操作都会弹出审批
5. 专注模式：设置 → 「专注模式（识题 → 手环答案）」→ 选读屏方式（默认「无障碍截图」免投屏：需开启 Lumo 无障碍；「系统屏幕共享」会弹系统授权框）→ 开启；装有 `astrobox-bridge` 插件的 AstroBox 会把答案发到手环。手环消息模式里可「开启 / 关闭专注模式」；「专注时禁用悬浮窗」默认开，运行期间隐藏并拦截悬浮光标，关闭专注模式后恢复
6. 腕上触控板：设置 → 「手表鼠标（腕上触控板）」开启后，手环/手表浏览器打开 `http://<手机IP>:18765`
7. 深层权限（可选）：装 Shizuku 并用系统「无线调试」启动服务 → 设置 → 「深层权限（Shizuku 式）」→「授权 Lumo」；之后可用「深权开启无障碍」，或在无障碍关闭时用「纯画面采集自检」验证 Shizuku 截屏（免开无障碍）

### 腕上触控板 HTTP 接口

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/` | 触控板网页 |
| GET | `/status` | `{ok, running, accessibility, port, visible, x, y, size_dp, speed, ips[]}` |
| POST | `/cmd` | JSON 指令，如 `{"op":"move","dx":12,"dy":-8}` |
| GET | `/cmd?op=click` | 查询串形式 |

指令 `op`：`move(dx,dy)` `click` `longpress` `dblclick` `scroll(dy)` `back` `home` `recents` `show` `hide` `ping` `status`。

---

## 六、致谢与第三方组件

- 小米穿戴第三方 App 能力开放 SDK（`xms-wearable-lib_1.4_release.aar`），版权归小米所有，仅用于手环互联
- Google ML Kit Text Recognition（中英文）
- AstroBox API Level 4 WIT 接口定义（`astrobox-bridge/wit/`）

## 七、声明

本项目为独立实现，未拷贝 DSH Go 等同类项目的代码；如后续参考 AGPL 项目源码，分发时需遵守其许可协议。请遵守所在地区法律法规与目标 App 的用户协议，合理使用自动化能力。