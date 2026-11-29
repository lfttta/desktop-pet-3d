# 第三方来源与授权范围

本仓库公开可见。**代码本身见根目录 `LICENSE`（MIT）。第三方素材各自遵循下列条款，不随本项目的 MIT 许可重新授权。**

本仓库只包含 Godette 一个角色模型。`app/scripts/animation/test_audio.gd` 运行时生成本项目原创的三秒测试音及振幅包络，不使用录音、下载音频或新增音频二进制文件。

## 动作资产：不授予再分发

**`app/resources/animations/` 下的全部 GLB（`source/*.glb`、`source/*.glb.import`）与烘焙库 `godette.tres` 的再分发授权未确认，本项目不授予任何再分发许可。**

这些动作来自用户提供的、骨骼命名为 Mixamo 风格的 FBX 文件（见 `docs/reports/stage-0/assets.md` 第 73 行）。文件随仓库公开是为了让构建与测试可以复现，不构成授权声明；混合命名约定不构成再分发授权，模型级的 `publishable` 标记也不覆盖动作集。

需要再分发或商用这批动作的一方须自行取得上游授权。若你 fork 并对外分发，请先移除 `app/resources/animations/` 下的 GLB 与 `godette.tres`，或自行替换为已取得授权的动作。

## 历史中的已移除素材

下列素材曾进入本仓库历史，现已从当前树状结构移除，但**仍可通过早期提交取到**：

| 素材 | 移除提交 | 状态 |
|---|---|---|
| `app/models/alicia.vrm` | `53aa6c3`（2026-11-08） | 内嵌 `allowRedistribution=false`、`modification=prohibited`、`avatarPermission=onlyAuthor`，**不得再分发** |
| `app/models/swordsman.glb` 与 6 张 `swordsman_*.png` | `53aa6c3` | 第三方模型，许可见 `docs/reports/stage-0/assets.md` |
| `app/models/soldier.glb`、`app/motions/cache/swordsman.tres` | `53aa6c3` | 同上 |
| `docs/reports/stage-2/captures*/data-*/` 下的 `settings.json`、`pet.db`、`service.lock` | 后续清理 | 验收时的临时数据目录，非产品数据 |

这些文件不在当前 HEAD 中，公开仓库的当前树状结构不含它们。

## 当前树状里的一个例外

`tests/assets/local_only/pose_review.png`（1.5 MB）**仍在本仓库当前树状中**，而 `docs/reports/stage-0/assets.md:107` 记录它「deliberately remains local because it depicts the restricted VRM1 model」——它是 `AvatarSample_M.vrm` 的黏土渲染图，而该 VRM 的内嵌许可为 `allowRedistribution=false`、`modification=prohibited`。

任何代码和测试都不引用这个文件。它与本仓库自己的声明冲突，**不应随公开仓库分发**；要公开发布前应先将其移除（`git rm --cached` 加进 `.gitignore`，或整段重写历史时一并剔除）。

- Godot Engine 4.7.2，MIT，https://godotengine.org/license/ 。导出模板使用本机已有安装。
- AzPepoze/godot-vrm v2.6.1：VRM 导入、MToon 与弹簧骨，https://github.com/AzPepoze/godot-vrm/tree/v2.6.1 。保留 addons 下许可证。插件从旧验证工程复制，原生 DLL 保持原版本。三个图标从同标签 Git LFS 媒体地址恢复，并逐一核对原指针内 SHA-256。
- MToon shader：V-Sekai/Godot-MToon-Shader，许可证保留于 `addons/mtoon/LICENSE`。
- Godette：原模型 SirRichard94，VRM 适配 Lyuma（2021），CC BY 3.0。https://github.com/SirRichard94/low-poly-godette 。本工程使用已有 V-Sekai 样例副本，并由共享 FBX 动作生成动画适配缓存。
- 本地动作 GLB：用户提供的动作素材；逐文件来源、内嵌版权声明与摘要见 `docs/reports/stage-0/assets.md`。再分发授权未确认，详见上文「动作资产：不授予再分发」。
- 原生 Windows 桥接：本项目新增代码；若使用第三方接口头文件，其来源和许可位于 `native/`。

旧原型路径 `D:\danjigame\3D-pet\work-pet` 只作设计参考，不属于本仓库，仓库内不含其代码或资源。

- MerZlin/dsh-pet-indesktop：MIT License，Copyright (c) 2026 Merzlin。本项目在服务端会话、记忆与角色状态的交互设计上参考并移植了该项目的部分思路；原始许可证文本与版权声明保留在本条目中。

MIT License

Copyright (c) 2026 Merzlin

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
