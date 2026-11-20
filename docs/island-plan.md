# 灵动岛复刻方案（对齐参考实现 `dsh-pet-indesktop`）

更新日期：2026-11-19。目标：把参考实现的灵动岛功能面完整搬进 Godot + Python 双进程架构，并遵守本项目的隐私与打包纪律。

## 1. 参考实现的完整功能面

| 类别 | 参考实现 | 现状 | 本轮处置 |
| --- | --- | --- | --- |
| 指标段 | network / cpu / mem / gpu / fps | 有 cpu/mem/net | 加 gpu；fps 见 §4 |
| 主信息段 | time / custom / balance / balance_tier | 仅 time | 四模式全做 |
| 段状态 | ok / sampling / unknown / error / unsupported，`--` 绝不伪造 0 | 只有数值或 `--` | 全做五态 |
| 告警 | CPU 80/92、内存 85/95，3pt 滞回 | 无 | 全做（纯函数 + 调用方持状态） |
| 宽度 | 每段声明 `max_text` 最坏样本，读数不进宽度 | 宽度随读数变 | 全做（盒宽 + 右省略护栏） |
| 收缩 | 名字省略 → 名字隐藏 → 尾部折 +N → custom 省略 → 保底 | 无 | 全做 |
| 展开卡片 | 三列（名/值/详情）+ 概览 + 状态行 + 三按钮，15s 自动收起 | 无 | 全做 |
| 停靠 | 四边 40px 阈值，压成 16px 细条（侧边 64px 长），悬停滑出 800ms | 无 | 全做 |
| 悬停 | 1.02 倍速缩放；卡片展开时暂停自动收起 | 无 | 全做 |
| 点击 | expand / toggle_pet / hidden_chat 路由 | 无 | 全做 |
| 拖拽 | 起手收起卡片+解除停靠，落点判定停靠并写配置 | 已可拖，无阈值/停靠 | 全做 |
| 置顶 | 事件重申 topmost，不轮询 | 仅 `always_on_top` | Godot 侧保留 + 事件重申 |
| 配置 | 18 个键（enabled/style/accent/info_mode/click_action/edge_dock/dock_edge…） | island.json 只有 placement+segments | 升设置 schema v13 |

## 2. 分层落位

参考实现是 Qt 单进程，代码不可复制，只复刻概念。落到我们的结构：

```
service/island/segments.py    纯契约：段 id、五态、标签、宽度样本、阈值+滞回、格式化（零 ctypes）
service/island/metrics.py     Win32 ctypes 采集：cpu/mem/net（迁入）+ gpu（PDH 新增）
service/island/sampler.py     租约式采样器 + tick 注册
service/island/balance.py     DeepSeek /user/balance + 峰谷档位（纯函数为主）
service/island/fps.py         帧率段后端的接口与 unsupported 兜底
service/features/island.py    薄命令层：island.status / island.balance
app/scripts/ui/island.gd      胶囊：段注册表、盒宽、收缩、停靠、悬停、点击、拖拽
app/scripts/ui/island_card.gd 展开卡片：三列行、概览、状态、三按钮、自动收起
```

`features/` 保持薄是本项目既有分层（`service/desktop/monitor.py` 就是这种切法）。

## 3. 已实测的平台事实（不是推测）

1. **GPU 可用**：`pdh.dll` 经 ctypes 读到 664 个 `\GPU Engine(*)\Utilization Percentage` 实例，单次读取 median 0.97ms / max 1.41ms，1Hz 采样可以留在服务主线程。
2. **GPU 首次采集必失败**（`0xC0000BBA`），正好映射成 `unknown`，不会伪造 0。
3. **GPU 聚合口径取参考实现**：按 `(luid, phys, eng)` 跨 pid 求和 → 每个适配器取最忙引擎 → 钳到 0..100。朴素全量求和会把同一引擎的多进程读数叠成假高值。
4. `GetIfTable2` 的 `MIB_IF_ROW2` 1352 字节布局此前已在本机验证过。

## 4. 三处有意偏离参考实现（附理由）

- **FPS 段**：参考实现跑 PresentMon，按「前台程序 PID」出帧率。那要读前台进程身份，与红线「窗口标题、进程名一律不读」冲突。处置：段照常注册、五态齐全、常态 `unsupported`，卡片写明原因；不静默换口径，也不偷偷读进程。用户若要，另行决定口径。
- **碰撞（collision_enabled）**：参考实现把岛注册成静态碰撞体，供宠物撞击。我们的宠物脚底在屏幕底边、岛默认在顶边，行走系统没有障碍物模型；把岛塞进物理是行走子系统改造，不属于灵动岛范围。不实现，不伪装成已实现。
- **图标（show_icon）**：参考实现有头像/emoji 图标资源，我们没有对应素材。不引入新二进制资产，改为可选的 8px 状态点（`show_status`）。

## 5. 落地顺序（每步独立可验）

- **W1 服务层**：`segments.py` 契约 → `metrics.py` 迁移 + GPU → `sampler.py` → `island.status` 新载荷（含每段 state/severity/detail）→ pytest。
- **W2 余额**：`balance.py` + `island.balance` 命令 + 峰谷档位 → pytest。
- **W3 胶囊**：`island.gd` 重写（段注册表、盒宽样本、五态、分隔线、chip 折叠、主信息四模式、收缩流水线三分区锚点）。
- **W4 交互**：卡片 `island_card.gd`、停靠、悬停、点击路由、拖拽阈值、topmost 重申。
- **W5 设置**：schema v13 的 `island` 组 + 设置页分区 + 迁移回归。
- **W6 验收**：新 Godot 套件进 `build_stage2.py` 名单；全量 pytest + 全套件；文档更新。

## 6. 不变量（沿用既有纪律）

- 读数永不进宽度：盒宽只取声明样本，现文案超宽走右省略并记 warning。
- `--` 只在无读数时出现，0 只能是真 0。
- 段的 `sampled_at` 用它自己的采样时刻，不是 GUI 收到它的时刻。
- 服务停摆时岛显示 `--`，不留上一拍的旧值冒充当前。
- 新测试必须进 `tools/build_stage2.py` 的套件名单，否则构建门不覆盖。
