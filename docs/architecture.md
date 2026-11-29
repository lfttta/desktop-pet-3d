# Pet3D 整体框架与扩展指南

更新日期：2026-11-29。适用范围：`main`（单个集成分支）。聊天、人格、记忆、桌面感知、识屏、灵动岛、动作与物理均已落地，本文描述它们的实际分层与扩展点。

## 1. 分层与文件地图

```
app/main.tscn
└─ app/scripts/main.gd                 应用启动、服务/窗口协调、设置保存
   └─ pet_window.gd                    透明置顶窗口、拖动、穿透、托盘、贴边、行走、物理
      ├─ drag_state.gd / hit_regions.gd / screen_math.gd / skin_bounds.gd
      ├─ behavior/walk_plan.gd、behavior_controller.gd    纯逻辑，可 headless 测
      ├─ motion/motion_controller.gd、leg_ik.gd           拖拽弹簧、重力、脚底接触
      ├─ character_view.gd             角色模型与动作适配
      │  └─ animation/action_controller.gd、expression_controller.gd、mouth_driver.gd
      └─ ui/
         ├─ settings_window.gd         基础/功能/AI/记忆/表达/自动化与联动/成长/用量与诊断 八个分页
         ├─ island.gd                  顶部胶囊：段组合、盒宽样本、收缩、停靠、悬停、拖拽
         ├─ island_card.gd             展开卡片：四区三列、三快捷按钮、15s 自动收起
         ├─ chat_window.gd             聊天窗口（流式、停止、重试、记忆候选确认）
         ├─ speech_bubble.gd           头顶气泡，reply_bar.gd 是它的可聚焦输入窗
         └─ action_preview.gd          动作/表情预览入口（--review）

app/scripts/service_client.gd          stdio 传输、握手、超时、指数退避重连
app/scripts/protocol_decoder.gd        JSON-lines 增量解码
app/scripts/chat/chat_session.gd       聊天请求边界与流式状态机
app/scripts/audio/tts_player.gd        tts.ready 的音频播放
app/scripts/app_settings.gd            应用侧设置默认值与几何计算

service/main.py                        服务进程入口（--data-dir）
service/runtime.py                     读循环、tick 钩子、TtsWorker、生命周期、日志
service/commands.py                    命令注册表与 hello 能力握手
service/features/__init__.py           能力表（每个模块自带 CAPABILITY）
service/features/*.py                  各能力命令实现
service/persona.py                     人格目录与提示词边界
service/settings.py                    设置校验、原子写、schema 迁移
service/island/segments.py             灵动岛段契约：段 id、五态、盒宽样本、阈值滞回、格式化（零 ctypes）
service/island/metrics.py              Win32 计数器（net/PDH 等），标准库 only
service/island/sampler.py              租约式采样器与 tick 钩子
service/island/balance.py              余额查询与 DeepSeek 峰谷计价窗口（纯本地计算）
service/vision.py                      截屏、PNG 编码、识屏命令与主动截屏
service/ai/web_search.py               联网搜索：免密引擎回退与带 SSRF 防护的页面正文抓取
service/ai/research.py                 搜索结果的提示组装（抓回内容标注为不可信参考数据）
service/desktop/monitor.py             只读桌面注意力采样
service/behavior/proactive.py          桌面感知调度器与云端主动消息
service/database.py                    SQLite 初始化与 user_version 迁移
service/locking.py                     数据目录单实例锁
```

灵动岛的应用侧是 `app/scripts/ui/island.gd`（胶囊窗）、`island_card.gd`（展开卡片）、`island_status_dot.gd`（五态点）、`island_theme.gd`（三种样式与五种强调色）。岛每分钟/每秒的采样由服务侧 `island.status` 应答，应用只负责提问与绘制。

数据目录默认 `%LOCALAPPDATA%/Pet3D`：`settings.json`、`pet.db`、DPAPI 加密的 `secrets.bin`。应用与后台服务通过 stdin/stdout 的 UTF-8 JSON-lines 通信，stdout 只允许协议帧。

## 2. 启动与请求流

1. `main.gd` 获取单实例锁、配置 Windows 原生桥、启动后台服务。
2. 客户端发送 `hello {protocol_version:1}`；服务返回 `ready`：
   - `settings`、`warnings`
   - `features`：能力表，每项 `{available, reason, commands}`
   - `personas`：公开人格列表（id + display_name，不含 prompt）
3. 应用恢复窗口位置、创建设置/聊天窗口。
4. 设置修改走 `settings.update`，服务校验后原子写盘再回 `result`。
5. 聊天请求走 `chat.send`：服务先存用户消息并回 `accepted`，随后在 worker 线程调用 Provider，流式帧以 `chat.delta` 回传，终态 `chat.done` / `chat.error`。
6. 异步命令（`tts.synthesize`、`vision.analyze`）立即应答，结果稍后以对应事件帧送达。**传输层必须把这些事件的类型列进 `TERMINAL_EVENTS`**，否则请求永不终结，超时会把整条管道拆掉。

## 3. 当前能力矩阵

| 能力 | 状态 | 入口 |
|---|---|---|
| 透明窗口、拖动、穿透、贴边、托盘、热键 | 已实现 | `pet_window.gd`、`native/` |
| 设置持久化、损坏备份、旧角色迁移 | 已实现 | `service/settings.py` |
| 设置 schema v1 → v17（v2 `persona_id`、v5 桌面组、v6 行为/性能/安静时长、v7 气泡/问候、v8 热键、v9 语气、v10 `hotkeys.chat`、v11 识屏组与 `behavior.walk_enabled`、v12 AI 多端点、v13 灵动岛组、v15 模块开关、v16 对话组与每端点 `verify_ssl`、v17 对话窗外观） | 已实现 | `settings.py`、`settings_window.gd` |
| 人格目录与公开列表 | 已实现 | `service/persona.py`、`hello.personas` |
| 聊天（流式、动作、speak、记忆候选） | 已实现，需要 API Key | `service/features/chat.py`、`chat_session.gd`、`chat_window.gd` |
| 记忆读写、整理、归档、向量索引 | 已实现 | `memory.*`、`service/memory/` |
| TTS | 已实现但**默认关闭**；合成在运行时自己的 `TtsWorker` 线程上执行，`tts.synthesize` 立即应答，WAV 随后以 `tts.ready` / `tts.failed` 事件送达；`tts.cancel` 仍为保留命令，返回 `not_available` | `service/tts.py`、`runtime.py:TtsWorker`、`tts_player.gd` |
| 桌面行为/物理（沿底边行走、拖拽物理、气泡） | 已实现 | 阶段三；`behavior_controller.gd`、`motion_controller.gd`、`speech_bubble.gd` |
| 桌面感知（全屏/勿扰/锁屏/空闲） | 已实现，默认开启 | `service/desktop/monitor.py`、`features/desktop.py` |
| 识屏（截图 + 视觉模型） | 已实现，默认关闭；命令 `vision.analyze`、主动 `vision.proactive`、应用侧「看一眼」与设置组 | `service/vision.py`、`settings_window.gd`、`reply_bar.gd` |
| 灵动岛（胶囊、卡片、五态点、停靠、指标采样） | 已实现；默认显示，命令 `island.status`、`island.balance` | `ui/island*.gd`、`service/island/`、`features/island.py` |
| 模块开关（服务端 gate 命令与后台工作） | 已实现 | `features.py`、`feature_gate.py`、设置「功能」页 |
| 联网搜索（免密引擎回退 + 页面正文抓取） | 已实现；抓回内容按不可信参考数据处理，SSRF 逐跳校验 | `ai/web_search.py`、`ai/research.py` |
| 多角色 | 未实现（Alicia 资产待放行） | 阶段二明确暂缓 |

## 4. 扩展点

### 4.1 新增服务命令

1. 在 `service/features/<feature>.py` 写 `handler(request, store) -> (event, payload)`，用 `ProtocolError` 表达错误。
2. 在 `service/commands.py` 的 `HANDLERS` 注册；需要取消语义的另注册 `*.cancel`。
3. 在 `service/features/<feature>.py` 里写好该模块的 `NAME` 与 `CAPABILITY`，并加进 `service/features/__init__.py` 的 `FEATURE_MODULES`；`hello` 会自动带出。
4. 若命令属于保留域（当前 `memory`、`tts`），从 `RESERVED_COMMANDS`/保留前缀中移除。
5. 在 `tests/service/test_framework.py` 或 `test_process.py` 加契约测试；实际实现后，把命令从 `not_available` 参数化测试移出。

### 4.2 聊天（已实现，此处记录扩展要点）

- `service/features/chat.py:send` 校验后同步存用户消息、返回 `accepted`，网络调用在 `service/ai/orchestrator.py` 的 worker 线程。
- 回归修复：模型回复需通过 `service/ai/schema.py` 的结构化校验，失败会做一次格式修复重试，仍失败则降级回复。
- **API Key 不写入 `settings.json`**：`settings.update` 拒绝该字段；密钥走 `service/secrets.py` 的 DPAPI 存储。
- 新增动作白名单项要同步 `service/ai/actions.py`、`tests/assets/test_chat_actions.py` 与 `animations/humanoid_core/manifest.json` 三处，否则一致性测试会失败。

### 4.3 人格（已实现，此处记录扩展要点）

- 在 `service/persona.py` 增加条目；`display_name` 可公开，`prompt` 不进入 `hello`。
- 用户选择通过 `settings.update {"persona_id": ...}` 持久化，取值受 `ALLOWED_PERSONA_IDS` 校验。
- 提示词组装在 `service/ai/prompt.py`；应用只显示名称。

### 4.4 新增设置字段

1. 提升 `service/settings.py` 的 `SCHEMA_VERSION`，在 `DEFAULTS` 增加字段。
2. 在 `migrate_document()` 增加上一版本 → 新版本的迁移；不要依赖“缺字段即损坏”。
3. `validate_patch` 增加类型/范围校验；`PATCH_KEYS` 自动包含新字段。
4. 更新 `app/scripts/app_settings.gd` 的默认值。
5. **`settings_window.gd` 要用 `_supports_schema(新版本号)` 把新键只发给认它的服务**：`_group()` 拒绝不认识的字段，一次多余键会让整个 patch 被拒，连 `user_name` 都存不上。
6. 测试：旧版本文件迁移后旧值不变、新字段默认值正确、非法值拒绝、未来版本备份恢复。

### 4.5 使用数据库

`service/database.py` 已建 `conversations/messages/memories/memories_fts/phrase_usage/timers/character_state/usage_ledger` 等表，迁移走 `user_version`（当前 5）。新增表先加迁移分支，再把读写放进对应 feature 模块；不要把设置复制进 SQLite。

设置 schema 当前为 17（`service/settings.py:SCHEMA_VERSION`），数据 schema 为 5（`service/database.py:SCHEMA_VERSION`）。两者版本号独立，升级时不要混用。

### 4.6 客户端与 UI 可用性

- 新功能先发布能力（各 feature 模块的 `CAPABILITY`），应用通过 `service_client.capabilities_received` 获取。
- 能力不可用时禁用控件并显示“未接入”，不要返回假数据或空壳成功。
- 传输层只负责帧与超时；请求语义放在 `app/scripts/chat/` 这类会话类中。
- 新增异步命令（立即应答 + 后续事件帧）时，两件事必须同时做：
  1. 把终端事件类型加进 `service_client.gd` 的 `TERMINAL_EVENTS`；
  2. 把命令名加进 `LOCAL_TIMEOUT_COMMANDS`，让超时只让本次请求失败，而不是拆掉整条管道。
- 服务主动推送、没有对应请求的帧（`timer.due`、`tts.ready/failed`、`vision.proactive`）会被 `ServiceClient._dispatch` 丢弃；要在 `main.gd` 的 `DesktopServiceClient` 子类里显式转发。

## 5. 测试与验收

```bat
python -B -m pytest tests/service tests/assets -q -p no:cacheprovider
"D:\danjigame\GODDOT  WORD\Godot_v4.7.2-stable_win64_console.exe" --headless --path app --import
"D:\danjigame\GODDOT  WORD\Godot_v4.7.2-stable_win64_console.exe" --headless --path app --script res://tests/test_protocol.gd
git diff --check
```

`--import` 那步只在缺 `app/.godot` 时需要（新克隆或被清理过），它会生成角色模型的导入缓存；缺缓存时 `bubble_input`、`pet_interactions`、`greeting`、`emotion_presenter` 会报 `godette.vrm` 加载失败，看起来像代码坏了。

聚焦测试通过不等于整包验收；整包清单以 `tools/build_stage2.py` 为准（当前 40 个 Godot 套件 + `baseline`/`runtime` + `preview`/`review-regressions`/`poses` + 渲染与打包）。新增 Godot 测试必须同步加进该清单，否则它永远跑不到门禁。

该脚本给 pytest 的上限是 900 秒，而整套 pytest 单独跑约 250 秒（空载）；早先的 300 秒在繁忙机器上余量不足，会报 `python-tests timed out after 300s`。

## 6. 分支与合并

- 实现分支从 `main` 开，独立 worktree，命名 `feat/<范围>-<内容>`；不要直接提交 `main`。
- 热点文件：`app/project.godot`、`app/main.tscn`、`app/scripts/main.gd`、`app/export_presets.cfg`、`docs/stage-2-plan.md`。两个分支都要改时，先合并 A，B rebase 后再改。
- 集成者按 `AGENTS.md` 第 6 节复核后合并。
