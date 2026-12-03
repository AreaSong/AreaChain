# 统一动作与三大基类架构（Unified Actions & Base Architecture）

本文件记录 AreaChain **可操作功能、输入控件、独立窗口、Linux 风格命令行搜索、修改历史及外部接口门禁**的现行架构要求。规则不表示所有消费者已经接入或通过验收；`BaseArchitectureGateTests` 与 `scripts/check_workflow.py` 仅覆盖各自检查范围。

2026-11-07 的[源码盘点](redesign-inventory.md)核出 96 个标准动作 ID，下面的历史目录仍有 ID、权限和覆盖差异。完整命令创建已有直接执行路径，但部分 UI、Widget、通知和数据维护仍有平行调用；跨重启业务撤销及备份等也存在待处理差异。当前事实沿源码核对，新增修改仍遵守本页规则；不要把历史目录当作运行通过的证明。

---

## 核心原则：唯一真相源，派生重载，绝不双写

全软件严格遵循 **「三大唯一基类 + 单点注册自动派生」** 原则，禁止在页面、菜单栏或搜索框中各自手写平行实现：

1. **所有可操作动作唯一基类 [`BaseAction`](../AreaChain/Services/BaseAction.swift)（契约见 [`BaseActionContract.swift`](../AreaChain/Domain/BaseActionContract.swift)）**：
   - 软件内任何一个可以点击的按钮、切换的开关、触发的命令或快捷键动作，都必须继承自 `BaseAction` 并统一注册到 [`ActionRegistry.shared`](../AreaChain/Services/ActionRegistry.swift)。
   - 页面按钮（通过 [`DaybookActionButton`](../AreaChain/Theme/DaybookActionButton.swift)）、快捷键、统一搜索框 Linux CLI 命令（`/command` 与管道 ` > `）以及外部接口（[`ExternalActionGateway`](../AreaChain/Services/ExternalActionGateway.swift) 的 `areachain://` URL Scheme）最终调用的是**同一个 `BaseAction` 实例**。
   - 动作一旦注册，系统从 `ActionRegistry` 自动派生：搜索框动作匹配、Tab 参数补全、工作台「搜索与指令」页全量动作目录及 CLI 帮助说明，**绝不手写第二份命令表**。
2. **所有文本输入框唯一基类 [`BaseTextInput`](../AreaChain/Theme/BaseTextInput.swift)（AppKit 宿主见 [`BaseTextInputNative.swift`](../AreaChain/Theme/BaseTextInputNative.swift)）**：
   - 全软件只有一套输入底层：统一封装 AppKit `NSTextField` / `NSTextView` 的中文输入法组合态保护（`hasMarkedText` 期间不乱触发提交或丢字）、光标与选区同步、系统级原生撤销栈（`allowsUndo`）、Daybook 边框/圆角/焦环令牌、左/右侧自定义插槽（`prefix` / `suffix`）与语法着色插件（`SyntaxHighlightPlugin`）。
   - 通过配置模式派生 `.singleLine`（单行输入/搜索/快速录入）、`.multiLine(minHeight:maxHeight:)`（多行备注/手记正文）与 `.secure`（私密口令输入），业务页面不再私自拼装裸 `TextField` 或 `TextEditor`。
3. **所有独立窗口唯一基类 [`BaseWindow`](../AreaChain/Services/BaseWindow.swift)（注册中心 `WindowRegistry.shared`）**：
   - 全软件全部 6 个独立窗口控制器（工作台/设置/回收站 `PanelWindowController`、手记小窗 `DiaryWindowController`、剪贴板浮层 `ClipboardHistoryPanel`、快速录入浮窗 `QuickEntryPanelController`、附件预览窗 `AttachmentImageViewerWindowController`、控件预览窗 `ControlsPreviewWindowController`）全部继承自 `BaseWindow`。
   - 基类内置窗口生命周期、未保存草稿关闭拦截、置顶状态切换（`isPinned`）、尺寸档位调整（`compact` / `standard` / `expanded`）、居中复位，以及基于可见主窗口数量的 Dock 图标策略（`.regular` / `.accessory`）自动切换，并自动映射为标准窗口管理动作。

---

## 新功能必须满足的规则

以后每次新增或修改功能，实施与验收都必须逐条核对以下硬性规则：

1. **凡是可操作的功能，都必须继承 `BaseAction` 并登记到 [`StandardActionCatalog`](../AreaChain/Services/Actions/StandardActionCatalog.swift)**：
   - 无论该功能在任务页、日程表、手记、剪贴板、设置、回收站还是独立小窗，只要用户能点、能切换、能触发，就必须定义为 `BaseAction` 子类，声明稳定 `ActionID`、中英文标题、`commandNames`（命令与简写）、`parameters`、`permissionLevel`（权限等级）与 `riskLevel`（风险等级）。
2. **所有动作都必须能从统一搜索框以 Linux CLI 风格执行**：
   - 支持 `/命令 参数` 直接执行（如 `/todo 买牛奶 !p1 @15:30 #生活 // 备注`、`/theme dark`、`/win-pin`）。
   - 支持 `搜索词 > 命令 参数` 管道操作（如 `买牛奶 > move tomorrow`、`周报 > prio p1`）。
   - 支持不带 `/` 直接输入动作中英文名或别名匹配执行。
3. **零表单轻快交互（Zero-Form CLI Feedback）**：
   - 普通动作（`riskLevel == .direct`）回车**立即执行**，搜索框底部 [`UnifiedSearchCLIPanel`](../AreaChain/Features/Search/UnifiedSearchCLIBridge.swift) 显示单行状态回显，**不弹出重型表单卡片**。
   - 破坏性动作（`riskLevel == .confirm`，如删除、彻底清除、清空回收站）回车后在搜索框下方显示**单行内联二次确认提示**，再次按 `Return`（或附带 `--confirm` / `--yes`）立即执行，按 `Esc` 取消。
4. **修改类动作必须接入持久化修改明细与双向撤销/重做**：
   - Core 业务历史与正式修改在同库登记，显示窗口最多一千条。不能安全撤销的修改保留在原顺序并阻止向前跳过。见 [Core 同库业务历史](architecture.md#core-同库业务历史)。
   - 现用日用宿主由 [`ActionHistoryStore`](../AreaChain/Services/ActionHistoryStore.swift) 管理 `areachain-action-history.json` 中的显示记录。作用域区分见 [Core 业务历史、撤销和重做](#core-业务历史撤销和重做)。
   - 支持 `⌘Z` 和 `⇧⌘Z`，以及 `/undo`（`/u`）、`/redo`（`/r`）、`/history [关键词]`（`/h`）。文本焦点优先处理原生输入撤销或重做。
5. **界面按钮必须绑定 `ActionID`，可见文字支持中英双语，样式只用 Daybook 令牌**：
   - 新增动作按钮优先使用 [`DaybookActionButton`](../AreaChain/Theme/DaybookActionButton.swift) 绑定 `ActionID`，自动共享启用状态、本地化文案与快捷键提示。
   - 所有界面可见文案同时提供简体中文与英文（维护在 [`Localizable.xcstrings`](../AreaChain/Resources/Localizable.xcstrings)），严禁把内部类名或机器标识直接展示给用户。

---

## 必须继承的安全规则

1. **三档权限分级（`ActionPermissionLevel`）与外部调用门禁**：
   - 每个 `BaseAction` 必须声明 `permissionLevel`：
     - `.normal`（普通）：新建/修改待办、打卡、窗口切换、视图切换等日常操作。
     - `.privacy`（隐私）：手记读写、私密锁状态、剪贴板历史读取与贴回等涉及个人敏感数据的操作。
     - `.system`（系统）：备份导入导出、清空回收站、权限变更等系统级高风险操作。
   - 外部接口网关 [`ExternalActionGateway`](../AreaChain/Services/ExternalActionGateway.swift)（支持 `areachain://action/<ActionID>?...` 与 `areachain://cli?cmd=...`）严格受设置页 `AppPreferences.externalAccessPolicy` 四档开关控制：
     - `disabled`（完全关闭外部调用）
     - `normalOnly`（仅允许 `.normal` 普通动作，**默认档位**）
     - `normalAndPrivacy`（允许 `.normal` 与已解锁状态下的 `.privacy` 动作）
     - `allIncludingSystem`（允许全部动作，但 `.confirm` 破坏性动作仍强制要求确认标志）
2. **私密锁（`PrivacyVault`）对动作执行与历史明细的双重保护**：
   - 当私密锁处于锁定状态（`!isVaultUnlocked`）时，所有 `permissionLevel == .privacy` 的动作自动返回 `.requiresUnlock` 拒绝执行，且禁止通过命令参数泄露未解锁手记内容。
   - 标记为 `isSensitive == true` 的历史记录在锁定时自动脱敏为 `私密操作（已锁定隐藏明细）`，且屏蔽对敏感字段明文的关键词搜索探测，防止通过 `/history 关键词` 侧信道套取私密手记内容；同时阻止在锁定状态下撤销/重做敏感记录。
3. **跨重启持久化载荷不存敏感明文**：
   - `areachain-action-history.json` 中的 `ActionUndoPayload` 仅保存目标 UUID 与非敏感状态快照，绝不落盘手记明文长正文或钥匙串密码凭据。
4. **事务保存成功才入栈**：
   - Core 业务沿同库事务保存修改与历史事实。旧日用入口沿 [`ModelChanges.swift`](../AreaChain/Services/ModelChanges.swift) 保存并发布。保存失败保留用户输入草稿并回显错误。

---

## Linux 风格命令行语法速查（[`ActionCLIParser`](../AreaChain/Domain/ActionCLIParser.swift)）

以下按当前源码说明输入与执行边界；重构目标另见[共同调用与命令推荐契约](redesign.md#命令表达与共同调用契约)，不能将目标语法当作当前已实现能力。

| 形态 | 语法示例 | 说明 |
| --- | --- | --- |
| **1. 斜杠命令（`/`）** | `/todo 买牛奶 !p1 @15:30 #生活 // 顺便买面包` | 解析单个动作，支持位置及命名参数、引号分词和部分捕获语法（`@HH:mm`、`!p1..p4`、标签、备注）；新建日期来自 `--date` 或上下文，不能据此认为裸日期词会被解析。输入框的 `/trash`、`/clipboard` 当前另走范围搜索 |
| **2. 查询文本定目标（` > `）** | `买牛奶 > move tomorrow` | 左右都须非空，分隔符至少一侧有空白；左侧作为 targetQuery 交单个动作解析，不是类型化查询结果或多步骤流水线 |
| **3. 普通词与动作发现** | `暗色模式` / `置顶窗口` / `清空回收站` | 普通词走搜索打开路径，匹配动作按钮可点击执行；不能假定输入框回车与直接调用 Registry 的名称匹配行为相同 |
| **4. 历史入口** | `/undo` · `/redo` · `/history 牛奶` | 发起撤销、重做或查询最近修改明细；历史持久化不代表跨重启业务撤销已经闭合 |

当前 `|` 没有流水线含义；解析器的引号、转义、备注切分、NLP 与重复参数处理也不等同 shell。缺参主要回显错误，长正文仍受单行输入宿主限制。具体差异及目标验收见[命令推荐契约](redesign.md#命令现状差异与验收样例)，此处不以说明文字补足尚未实现的行为。

---

## 普通工作台聚焦搜索

应用菜单的「搜索」、当前普通工作台已启用的搜索快捷键（默认 ⌘F），以及搜索框内的 `/focus-search` 或 `/聚焦搜索` 共用 `nav.focusSearch`。它们聚焦本窗口原统一搜索框，空槽则聚焦资料库控制输入。聚焦不选择页面、不打开或创建资料库，也不改变原搜索条件。菜单和快捷键保留输入。完整命令按回车后只清除这次已执行的命令。

输入框需要在当前工作台实际挂载。正在组合输入时先完成组词。普通工作台设置可录制、停用或恢复搜索快捷键。用 `/search shortcut set --key K --modifiers command+shift` 或 `/搜索 快捷键 设置 --key K --modifiers command+shift` 提交完整组合。用 `/search shortcut disable` 或 `/搜索 快捷键 停用` 停用，用 `/search shortcut reset` 或 `/搜索 快捷键 恢复` 恢复默认 ⌘F。停用后仍可用菜单和聚焦命令。

使用包含 Command 的组合。录制以当前窗口的实际按键为准，命令中的键名表示物理键。与应用菜单或原生编辑按键存在冲突时拒绝新绑定，保留原设置。键盘布局改变后，实际字符若与原有动作冲突，仍交给原动作处理。录制时按 Esc 保留原值。普通工作台在自己的偏好域保存键。已确认的合法配置变更可在本次运行通过 `/undo --scope app` 和 `/redo --scope app` 回放。

## 普通 Core 快捷键

在侧栏「快捷键」或用 `/tab shortcuts`（`/去页面 快捷键`）打开唯一管理页。 `/shortcut set workspace --key J --modifiers command+shift` 重绑工作台，也可用 `/快捷键 设置 workspace`。项目为 `search`、`workspace`、`settings`、`quit`、`record-save`。用 `disable`、`reset` 分别停用或恢复该项，`reset-all` 恢复这五项。中文动作分别为「停用」「恢复」「恢复全部」。原 `/search shortcut` 和 `/搜索 快捷键` 命令继续使用同一搜索绑定。已确认的变更可用 `/undo --scope app` 或 `/redo --scope app`。

停用只关掉快捷键，原按钮或菜单动作可继续使用。新的非搜索键使用原目录支持的键，带 Shift 时只接受字母以保持录入与菜单等效键一致。冲突保留原值。全部恢复按项读回，若部分成功会提示仍需核对。

## 工作台页面说明

在有说明的 Core 页面，页头信息按钮、`/help page` 和 `/帮助 页面` 共用动作 `help.page` 和原页头弹层。命令输入后按回车显示。加 `close` 或 `关闭` 关闭，加 `toggle` 或 `切换` 切换。Esc 或点击弹层外也可关闭。

说明根据本窗口当前可见页面提供。换页、切库、标签打开、搜索覆盖或内容预览会结束原说明，原页的按钮与回调随之失效。没有说明时，显示或切换会返回不可用，关闭可清理本窗口的帮助状态。帮助不改记录、旧草稿或搜索条件。旧 SwiftData 工作台继续使用页头按钮和该宿主的页面说明。

隔离原生验证以英文浅色常规窗和中文深色最小窗分别操作信息按钮、完整命令、Esc、外点和页签，并核对输入焦点与未保存草稿。服务验证另覆盖同页正文预览、带筛选的搜索覆盖，以及已离开窗口和页面的旧回调。

## Core 工作台切页

侧栏与 `/tab today`、`/go "All Items"`、`/去页面 四象限` 共用当前工作台的 `nav.tab`。命令只在回车后切页，接受侧栏的中英文名称、稳定页签名和已有别名。只有本窗实际装配的页面可切换。普通工作台可从菜单或命令打开自己的设置页，空槽切页不打开或创建资料库。

切页结束旧搜索覆盖和正文预览，保留草稿和本窗搜索输入。当前展示对象存在待核对输出时保留原页面和输入，并提示原因。

## 普通工作台搜索与指令

侧栏「搜索与指令」、`/tab searchGuide`（`/去页面 搜索与指令`）和短帮助中的「查看全部指令」打开同一个指南。问号和单独输入 `/` 后按 Return 显示当前窗口的简短帮助。空槽也可查看当前宿主注册的命令，无需打开资料库。

目录和短帮助都读取当前注册声明。目录列出真实路径、别名及参数，部分命令需要切到相关页面或指定目标。点选只把命令名填入原搜索框，不会提交执行。

## 日用诊断报告

普通工作台设置与 `/diagnostics export`、`/诊断 导出` 共用注册动作。可导出当前语言的预览，也可用完整命令生成同格式的本地报告。文件名由应用生成，保存在应用自身的诊断报告目录。按钮和 `/diagnostics reveal`、`/诊断 显示` 可在访达定位当前宿主本次运行最后确认的报告。打开资料库前也可执行这些动作。

报告只包含版本、运行环境、界面语言、已观察的存储、日历同步和通知权限类别。外部 URL 与外部 CLI 均在动作分派前拒绝。Core 命令不接受目的路径或管道。旧支持区保留原入口，「报告问题」继续独立进行。

## 普通工作台的启动动作

非 Debug 的正式应用启动时显示原单槽工作台。尚无独立工作台来源的 Debug 会提示暂不能启动。显式创建、打开和关闭资料库仍使用 `/library create`、`/library open`、`/library close` 和原按钮。 `/app quit` 或 `/应用 退出` 经同一会话确认和检查草稿，应用菜单与 Dock 重开沿该宿主。旧外部 URL 指令与极速录入暂不可用，`areachain://workspace` 只打开工作台。见[正式应用的普通工作台启动](redesign.md#正式应用的普通工作台启动)。

## 显式交互 QA 的共享内容适配

显式 QA 与搜索测试都由 [CoreWorkspaceAssembly](../AreaChain/Services/CoreWorkspaceAssembly.swift) 把已打开的端口接到既有工作台内容会话。事项、记录和搜索沿同一个输入缓冲与动作注册表，侧栏和正文按实际装配的页面能力显示。

同一工作台“全部事项”与“灵感手记”的显式 QA 分支使用 CoreWorkspaceSession 的同一 registry/buffer；[CoreTaskActions](../AreaChain/Services/Actions/CoreTaskActions.swift)、[CoreRecordActions](../AreaChain/Services/Actions/CoreRecordActions.swift)、[CoreDocumentAction](../AreaChain/Services/Actions/CoreDocumentAction.swift) 、[CoreObjectAction](../AreaChain/Services/Actions/CoreObjectAction.swift) 与 [CoreSearchActions](../AreaChain/Services/Actions/CoreSearchActions.swift) 均继承 BaseAction，由 StandardActionCatalog 注册。既有47项QA动作加资源13项、OCR18项、截图12项、图片编辑24项及图片查看7项，共121项，不是下面96项生产动作的迁移。按钮与完整命令直接使用同一typed应用入口；公共 parser/binder/classify 保留引号、上下文与完整引用，不回分页缓存取目标。

- `task create/edit/open/complete/reopen`、刷新/分页/重连/核对/同请求重试及 `draft-save/draft-discard`；`record create/edit/open/refresh/more/resolve/retry/draft-save/draft-discard/draft-new`，均有中英文路径。
- `/record list --day YYYY-MM-DD` 或 `/记录 列表 --day YYYY-MM-DD` 在原记录页按已保存的归属日显示，`/record list` 回到全部。原 `refresh`、`more` 默认为记录页，显式 `--scope references` 刷新或继续引用选择器的全部记录结果。
- 装配记录回收端口后，`/record list --recycled` 或 `/记录 列表 --recycled` 切到同一页的已回收范围。 `record recycle`、`record restore`、`record inspect-recycled` 的中文路径为「回收」「恢复」「检查回收记录」，接受明确记录名或对象引用。恢复和检查从墓碑范围消歧；检查只读。回收前有该记录未保存输入或待定写入时停止。原请求核对照常进行；已隔离的本机草稿可用 `record draft-discard` 明确放弃。
- `content block-add/text-set/block-remove/block-move/checklist/table-add/cell-set/row-add/row-remove/row-move/column-add/column-remove/column-move/reference-add/reference-change/draft-undo/draft-redo` 共用 CoreDocumentOperations；`--owner task|record` 明确消费者，`--draft` 只修改本机草稿，省略时直接提交持久操作。undo/redo 只对草稿开放。
- 表格命令接受 [从 1 开始的表格、行和列序号](usage.md#隔离-qa-中的基础表格)，也保留原块/行/列 ID 参数。每个目标或插入位置只能指定一种定位方式；同份已读正文或显式草稿把所有序号一次解析为稳定 ID。正文修订冲突沿原提交检测，核对或重试沿原请求。
- `content open/backlinks` 接对象和可选版本/块/格参数，`content close` 与预览返回按钮同入口；固定版本或确切位置不可得就拒绝，不回退最新/邻块。任务定义多执行不能任取执行。
- `search query/next/open/cancel/clear` 与 `搜索 查询/下一页/打开/取消/清空` 共用CoreSearchAction。普通文字查询当前库Task+Record自身标题/结构正文，结果按对象合并位置；分页只切该次冻结结果。open可用明确id或完整当前结果中唯一标题，partial不按名称猜唯一；可明确title/block/row/column位置。旧UI来源不影响新查询，控制动作只消费自己的输入；content.close从搜索预览回原query/结果。


`/` 与问号帮助从已注册 CommandDeclaration 派生路径和参数，点候选只填文字，完整命令提交才执行。普通正文参数不能覆盖富结构；同对象脏稿拒正文/争同字段编辑命令，先保存或明确放弃，读取导航和其它对象不挡。恢复定位原本机请求，不要求创建已落库；原输入代次与请求身份保留到确定回执。当前只支持普通合成库，私密明确不支持；本节历史验收未接持久整组、完整查询语言/FTS或生产权限，收藏见下节；资源后续限定接入见下节。入口与证据见[架构](architecture.md#原生事项的显式-qa-装配)与[本单元记录](redesign.md#记录与事项共用正文的原生验收)。

固定事项说明或记录正文继续用原 `content open --version` 和 `content reference-add --version` 等动作。选中固定版本后即使该对象被更新，已发行的所选正文仍可按原块或格只读打开。标题、反链与访问资格沿当前对象，记录回收时固定正文暂不可读。见[固定正文版本](redesign.md#事项和记录的固定正文版本)。

### Core 命令管道与恢复

在显式隔离工作台，用引号外的 `|` 串联 `/search query "准备讲稿" | search tasks | task complete`，或 `/搜索 查询 "准备讲稿" | 搜索 筛选事项 | 事项 完成`。全库查询沿原查询端口，`search tasks` 明确筛出事项并保留该次完整结果的对象和版本。`task complete` 要求唯一匹配的事项执行，才沿原完成动作提交。直接运行 `/task complete` 时仍需给出目标。管道已经提供目标时，再给出目标会使整条命令在执行前拒绝。

同一查询命令可加 `--types task --tags "工作,待定"`。可省略文字，只按类型或直接标签筛选。全部所选标签必须直接附着。标签名在首次登记核对并保存为标签身份。之后普通改名仍可继续。若原查询结果已保存，标签回收后恢复，或所选关系解绑后重绑，都需要重新发起管道。已有完成结果仍可按原请求核对。筛选只用于这条持久三步管道。

持久控制动作共用原注册表。 `/pipeline runs`（`/管道 运行列表`）打开运行列表，可查看更早记录并选择；`/pipeline select --run <运行ID>`（`/管道 选择`）直接选择。 `/pipeline close`（`/管道 关闭列表`）只关列表。 `/pipeline status`、`pause`、`resume`、`cancel`、`resolve`、`retry` 的中文分别为「状态」「暂停」「继续」「停止」「核对」「重试」。运行控制可指定 `--run`。按钮固定渲染时的当前资料库挂载、原运行和保存修订。打开、选择、状态及核对均只读。暂停保留运行，用户明确继续时使用已保存的步骤和请求。停止后不再继续，已确认的业务效果保留。控制命令在相应操作确认后才消费其输入，运行原输入仍按原代次独立确认。见 [管道契约](architecture.md#core-命令管道) 和 [操作方法](usage.md#隔离-qa-中的命令管道)。

### Core 总览

侧栏「总览」和 `/tab dashboard`（`/去页面 总览`）进入同一页面。 `/dashboard show --zone UTC`（`/总览 打开`）指定统计时区，`--zone system` 恢复跟随系统。 `/dashboard refresh`（`/总览 刷新`）重读当前范围。指标按钮与 `/dashboard drill <metric>`（`/总览 查看明细`）共用动作。指标包括 `today`、`trend`、`children`、`completion`、`unknown-completion` 以及 `record`、`resource`、`bookmark`。 `trend` 和 `completion` 支持 `--day YYYY-MM-DD`。计划类指标可用 `--status planned|processed|completed|skipped|cancelled|unresolved`，默认查已安排执行。例如 `/dashboard drill trend --day 2026-03-08 --status completed` 与当天趋势柱共用条件。

明细用 `/dashboard more`（`/总览 更多`）继续。点击明细行或提交 `/dashboard open <完整引用或唯一可见标题>`（`/总览 打开条目`）打开原详情。派生机会打开原事项定义。 `/dashboard back`（`/总览 返回`）从原详情回到同条件的新读明细，也可从明细回到总览。已读数据变化时刷新后再钻取。待处理预览的链接复用原待处理范围动作。

总览的四象限、未来排期、启用规则和标签数使用同一个钻取动作。`/dashboard drill quadrants --priority p1` 可选象限，省略优先级查看全部未关闭执行。`/dashboard drill future-plan`、`enabled-rules`、`matching-tags`、`active-tags` 各绑定对应卡片。`/dashboard drill tag --tag "工作"` 查看指定活动标签的全部统计执行，加 `--status completed` 只查当前有效完成。中文前缀为 `/总览 查看明细`，参数共用。类型页的标签名称打开原标签详情，旁边总数及完成数仍打开总览对应统计明细。共用打开条目、更多和返回动作。

### Core 待处理

`/pending show`（`/待处理 打开`）打开待处理。`/pending filters plan-passed|deadline-overdue|upcoming` 选择范围，中文路径为 `/待处理 范围`。即将默认从今天起七个民事日期，`/pending filters upcoming --days 14` 可调整窗口。页面的刷新、更多、选择、完成、打开执行及返回沿同一动作。明确选中时仍可用原 `/task complete @current` 或给出原区间参数的 `/task schedule @current`。重开已完成的执行用其完整引用或原业务撤销；已关闭执行不在待处理列表。

### Core 今日

`/today show`（`/今日 打开`）打开当前系统时区的今日安排。`/today refresh`、`/today more` 与刷新和更多按钮共用动作。方向键选择执行，空格完成该次执行，Return 打开原事项详情。可以使用 `/task complete @current` 和 `/task reopen @current`。原详情的「返回今日」重读当天安排。若在详情中跨日或变更显示时区，需要重新打开今日再选择执行。

`/today yesterday show`（`/今日 昨天 展开`）和 `/today upcoming show`（`/今日 即将 展开`）展开两个预览。各区的 `collapse`、`refresh`、`more`、`select`、`open`、`complete` 和 `back` 对应区内控件及键盘操作。完整执行引用或当前区的明确选择可作为动作目标。今日页首刷新重读当天列表及已展开预览。

### Core 事项共用筛选

从今日、待处理、全部事项、日历、四象限或安排输入 `/task filter --tag 工作 --priority p1 --reminders set`（`/事项 筛选`）。标签单选，可用 `/task filter --tags untagged` 查看无活动直接标签的执行。`--priority all` 或 `--reminders all` 分别清除单项，无参数的 `/task filter` 清除当前页全部筛选。`/task filter --more-tags` 继续读取筛选菜单的标签选项。命令与页内筛选控件使用同一动作。时间范围、当前文档及其它事项页的筛选保持独立。

在今日、待处理、日历、四象限或安排中，`@current` 和 `@selected` 只供可绑定当前列表执行的命令。命令不支持该列表目标时保留输入并反馈不可用。明确对象引用可继续使用原直接操作，打开详情后可沿详情原语义使用 `@current`。

### Core 全部事项默认列表

`/task list` 打开默认事项列表，包含一次性执行与重复定义。使用 `/task open-definition <原事项名称或完整对象引用>`（`/事项 打开定义`）打开已载入的重复定义，`/task back-to-list`（`/事项 返回列表`）重读同一列表。按名称存在歧义时需明确对象。暂停、恢复和结束使用原明确槽界限动作；完成、重开和提醒仍需进入显式执行范围选择该次执行。`/task open` 继续支持明确对象的原独立操作。

默认列表的 `/task filter --reminders set` 和 `--reminders unset` 只匹配一次性执行。按次筛选重复事项时，使用原「计划日期范围」，或用 `/task list --plan-from 2026-03-08 --plan-through 2026-03-10 --zone UTC` 进入明确范围。

### Core 计划日历

计划日历使用原事项资料库。月、周、选日、前后段、今天、更多和刷新有同一套按钮和命令。可输入 `/calendar mode week`（`/日历 视图 week`）或 `/calendar day 2026-03-09 --zone Asia/Shanghai`（`/日历 选日`）。方向键移动日期，Return 进入当日清单，选中条目后可打开原事项详情。明确选择执行后，`/task complete @current` 和带原区间参数的 `/task schedule @current` 使用该次执行。返回时重读原日期范围。阅读和打开详情不生成执行记录。

### Core 安排

`/gantt show`（`/安排 打开`）打开安排。`/gantt month 2026-03-15 --zone Asia/Shanghai`（`/安排 选月`）打开日期所在的月份。`/gantt previous`、`next`、`current` 分别对应上月、下月和本月。页面刷新及更多沿 `/gantt refresh`、`/gantt more`。选择、打开详情和完成操作可传当前执行或完整执行引用，原详情沿 `/gantt back` 返回。统一搜索仍支持用原事项命令对明确执行提交区间改期。

安排页的下拉排序与 `/gantt sort stable`、`/gantt sort priority`（`/安排 排序`）共用动作。两种顺序都保留原月份和筛选。优先级在已安排和未决两个区块内各自排序。

### Core 四象限

在原四象限页用 `/quadrant day 2026-03-08 --zone UTC`（`/四象限 选日`）选择计划日期。可前后换日、回今天、加载更多、刷新及打开明确的执行。方向键选卡片，空格完成所选执行，Return 打开原事项详情。拖格或使用卡片菜单修改实际事项的定义优先级。可用 `/task priority @current --priority p1` 或 `/quad-move @current --quadrant p1`，撤销和重做沿原业务历史。同一重复事项的所有执行会重新分组。

### Core 业务历史、撤销和重做

`/history [关键词] --limit 20`、`/undo`、`/redo` 默认当前资料库。同一注册表还支持 `/历史`、`/撤销`、`/重做`。在已有应用设置装配的工作台，显式 `--scope app` 查看或撤销本会话的应用设置操作。工作台顶栏的更多菜单使用资料库作用域。原生文本编辑继续使用系统撤销和重做。

资料库中的集合改名、普通事项完成和重开、已保存事项说明和记录编辑可撤销和重做。事项与记录的页面保存、直接命令和正式正文编辑沿原聚合提交进入同一历史。撤销重做事项状态保留原有效完成时间，事项说明恢复标题与正文，记录恢复标题、归属日与正文。其它已提交的业务修改排在实际发生顺序中，轮到不能安全撤销的修改时显示原因。历史查询的关键词和条数只影响显示。结果未明可从历史面板核对或重试，也可提交 `/history resolve` 或 `/history retry`。显式 `--invocation` 与 `--request` 用于核对已保存结果。见 [同库历史契约](architecture.md#core-同库业务历史) 和 [操作方法](usage.md#隔离-qa-中的业务历史)。

### 基础表格 CSV 动作

`/content table-import <事项或记录> --owner task|record --resource <资源名或 ID>` 直接导入一张表。`--version` 固定已有资源的内容版本，`--before` 和 `--before-table-index` 沿原插入锚点，`--draft` 仅改当前本机草稿。原编辑器的「导入 CSV 表格」经既有资源选择器调用同一动作，提交由原「保存」负责。

`/content table-export <事项或记录> --owner task|record --table-index <序号> --name <文件名.csv>` 选择一张已保存的表，也可用 `--block`。原表格的「导出已保存表格」使用同一动作和安全文件名。发布到已装配的 `Exports` 后才确认成功。原交付的 `/delivery resolve`、`retry`、`cancel` 和 `abandon` 继续适用。中文路径用 `/正文 导入表格` 或 `/正文 导出表格`。见 [CSV 使用说明](usage.md#隔离-qa-中的基础表格-csv-交换)。

### 普通收藏动作

[CoreBookmarkActions](../AreaChain/Services/Actions/CoreBookmarkActions.swift) 在装配收藏端口时登记 `bookmark create/edit/open/save/discard/recycle/restore/list/refresh/more/resolve/retry` 及对应的 `收藏` 中文路径。完整创建及编辑直接提交。原收藏页的输入沿 `save`，`--draft new` 选择新建草稿，省略时使用当前详情草稿。列表 `--scope active|recycled` 切换同一页面，`refresh` 和 `more` 可用 `--scope references` 读取引用候选。行操作以所见修订提交。核对与重试使用原 `--request` 和 `--invocation`。

`content open --owner bookmark`、正文引用 `--to-owner bookmark` 和 `collection add --kind bookmark` 接活跃收藏。收藏只支持当前对象位置。`search open` 可用 `--title`、`--url` 或 `--notes` 选择真实命中字段。见[操作示例](usage.md#普通链接收藏)与[持久边界](architecture.md#普通链接收藏)。

### 离线收藏动作

[离线收藏动作目录](../AreaChain/Services/Actions/CoreBookmarkArchiveActions.swift) 登记 `bookmark fetch`、`snapshot-list`、`snapshot-more`、`snapshot-open`、`snapshot-close`、`snapshot-resolve`、`snapshot-retry`、`snapshot-stop` 及中文路径。停止抓取须提交该次活动请求的完整身份，只停止仍可取消的尝试。抓取动作只在显式装配可用取回能力后可见。本轮隔离 QA 只登记既有合成网页和图片。固定版本及深块定位复用 `content open`，正文引用的 `--version` 用该收藏已保存的离线版本。抓取、打开和核对调用同一工作台及原输入身份。

### 普通合成资源动作

[CoreResourceActions.swift](../AreaChain/Services/Actions/CoreResourceActions.swift) 仅在显式资源QA装配向同一StandardActionCatalog/registry登记 `resource.import/update/edit/open/source/refresh/more/resolve/retry/abandon/draft-new/draft-save/draft-discard`，中英文声明共用帮助/补全与完整命令，页面不另写提交逻辑。import需要 `--source`，update接受名称/备注和可选来源；open可指定 `--version` 与PDF `--page`，source仅在显式ResourceSources根逐层核验文件。完整命令可直接执行，候选点击仍只填参数。正文引用目标 `--to-owner resource` 与只读 `content.open --owner resource` 沿既有统一动作扩展，不让资源成为可编辑ContentDocument。

提交开始返回processing而非success；确认回执才消费原命令/草稿代次，后续输入保留。resolve/retry沿原请求；只有未形成提交请求的非在途prepare可abandon并保留草稿，unknown/indeterminate不可弃。PDF页按钮绑定当前presentation，旧source/id不取消新操作，按钮与完整content.close恢复原query/结果。资源动作未宣称持久业务撤销；AppKit输入撤销、内容版本和业务历史分别验收。限定证据与未覆盖项见[资源原生验收](redesign.md#普通合成资源的原生验收)。


普通库回收站使用 `/trash list`、`find` 和 `more`。前两项支持 `--sort recent` 或 `--sort name`，新会话默认最近回收。通过 `/trash inspect` 检查原详情，用 `/trash back` 返回并重读原筛选，用 `/trash restore` 恢复选中墓碑。检查及恢复可传同库明确 ID，或给 `--kind` 后按唯一名称查找。见[Core 统一回收站](redesign.md#core-统一回收站)。

事项定义用 `/task recycle` 回收，子项保持活动。输入 `/task recycled-list` 查看已回收事项，再以 `/task inspect-recycled` 只读检查或用 `/task restore` 恢复所选定义。单次执行操作和重复规则暂停独立。见[事项定义回收与恢复](redesign.md#事项定义回收与恢复)。

资源回收与恢复走原资源页与 `/resource recycle`、`/resource restore`。已回收范围用 `/resource list-recycled`，明确选定墓碑可用 `/resource inspect-recycled` 在原查看器中只读检查。旧回执核对仍可查看原效果，当前资源和新输出另验资格。见[资源回收与恢复](redesign.md#资源回收与恢复)。

### 一次性事项的计划与截止动作

[CoreTaskActions](../AreaChain/Services/Actions/CoreTaskActions.swift) 在合成 Core 工作台登记 `/task schedule` 和 `/事项 改期`，共用原事项读取、请求、回执和原请求重试。创建可附时间，修改以明确事项为目标并仅写给出的时间字段。清除两类时间各有独立参数，完整指令可直接执行。用 `/undo` 或 `/redo` 恢复该次执行的原计划和截止。历史面板展示实际前后值。旧草稿或回执不能替换当前显示。见[参数示例](usage.md#隔离-qa-中的一次性事项时间)。

原「全部事项」中的计划日控件和 `/task list --plan-day YYYY-MM-DD --zone Zone` 共用动作，日期与时区必须同时提供。中文路径为 `/事项 列表`，省略两个参数回到全部。`/task refresh` 和 `/task more` 面向当前事项范围，附加 `--scope references` 可刷新或继续引用选择器的全部候选。计划日按已有一次性执行的计划覆盖计算，筛选与切换保留草稿和待处理的写入。见[计划日示例](usage.md#隔离-qa-中按计划日查看事项)。

已装配重复事项的工作台沿用原事项页和动作。示例 `/task create Review --repeat weekly --repeat-weekdays mon,wed,fri --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day` 创建规则，`/task list --plan-from 2026-03-02 --plan-through 2026-03-06 --zone UTC` 查看实际计划相交的执行。范围可以翻页，计划待处理的执行单独显示。完成、改期或固定某次派生执行需要从当前范围明确选择该次执行。更改未来规则、暂停、恢复及结束重复沿用事项命令和原页，作用边界为原槽。见[重复事项接续](redesign.md#重复事项与有界计划范围接续状态)。

重复事项的共有内容可以用名称或定义 ID 通过原 `/task open`、`/task edit`、`/task priority` 和正文动作操作。搜索和当前正文引用先定位预览，可明确进入同一事项编辑器。标签成员用相同动作打开。只读固定引用与执行专有的状态、改期和提醒保持原资格。见[共有内容与执行入口](redesign.md#重复事项的共有内容与执行入口)。

原 `/ocr append-task @current --target 名称` 和识别面板的「追加事项」可向重复事项的共有说明追加已确认文字和固定来源。原作业绑定后用同一输出请求核对与重试。见[识别结果追加到重复事项](redesign.md#识别结果追加到重复事项)。

派生执行的绝对提醒沿原 `/task reminders`。先显示涵盖该次执行的计划范围，再明确指定该执行，使用带偏移的绝对时间或 `--clear`。`/task draft-discard occ:… --scope reminders` 只放弃该次执行尚未提交的提醒输入。见[派生执行的绝对提醒](redesign.md#派生执行的绝对提醒)。

`/task start`、`/task cancel`、`/task skip` 与原完成、重开同样作用于明确执行。重复事项先显示含该次执行的范围，再指定这次执行。创建时用 `--allow-skip` 显式启用跳过，原表单共用该选项。见[单次执行的状态动作](redesign.md#单次执行的状态动作)。

### 一次性事项的提醒动作

普通合成 Core 工作台的原事项详情共用 `task.reminders`。`/task reminders` 或 `/事项 提醒安排` 接收一个明确执行和完整绝对时刻列表。`--at` 可重复并按提供顺序保留每一项，`--clear` 单独清空。创建用可重复的 `--remind-at`。回执和重试沿事项会话，撤销和重做沿资料库业务历史。系统投递尚未启用。见[参数示例](usage.md#隔离-qa-中的一次性事项时间)。

### 一次性事项父子归属动作

可用 `/task parent "子事项" --parent "父事项"` 与 `/task unparent "子事项"`，也可用 `/事项 设父项`、`/事项 解除归属`。标题分别按原事项目标查找，父项和子项都须唯一。改变同一子项的父命令即可移动原事项。详情中点击父项或子项打开原事项，`/task children-more` 与详情按钮沿同一分页动作。归属请求的 `/task resolve` 与 `/task retry` 仍操作原意图，失败保留原输入或后来输入。

### 一次性事项整组完成动作

原事项详情的「整组完成」与 `/task complete-group "事项"`、`/事项 整组完成 "事项"` 共用 [CoreTaskGroupAction](../AreaChain/Services/Actions/CoreTaskGroupAction.swift)。已回收的中间事项保持原样，沿原归属仍可覆盖活动后代。结果不确定时 `/task resolve` 读取原回执，`/task retry` 在明确未提交时沿原冻结范围重试。撤销与重做共用原业务历史命令。当前重复定义不适用整组完成。

### 普通工作台的菜单栏入口

菜单栏的「工作台」「搜索」「设置」与应用菜单使用同一 [普通菜单项](../AreaChain/App/OrdinaryWorkspaceMenu.swift) 和 AppDelegate 路由。搜索走 `nav.focusSearch`，设置走 `nav.tab`，打开工作台保留现有页面和会话。「退出」进入系统退出流程，沿用原确认与未保存状态检查，对应工作台内的 `/app quit`。菜单只显示已启用的搜索快捷键，停用后仍可点选。

### 合成工作台的本地资料库动作

[OrdinaryLibraryActions](../AreaChain/Services/Actions/OrdinaryLibraryActions.swift) 由 StandardActionCatalog 的宿主方法局部登记。闭合会话支持 `/library create`、`/library open`，已打开会话支持 `/library close`，均有「资料库」中文路径。顶栏按钮与同一会话的指令执行同一动作实例。旧注册实例及旧缓冲不能消费新会话的输入。日用菜单栏、全局注册表和外部命令网关未登记三项生命周期动作。见[普通本地新库候选](architecture.md#普通本地新库候选)。

### 事项优先级动作

`/task create "事项标题" --priority p2` 可明确给定优先级。已有事项详情的重要、紧急按钮和 `/task priority "事项标题" --priority p3` 共用 `task.priority`。中文路径为 `/事项 新建` 和 `/事项 优先级`。优先级在全库业务历史中形成明确效果，沿原撤销、重做和请求核对入口。

### 共享标签动作

普通合成库使用原标签页。 `tag create`、`rename`、`list`、`find`、`assign`、`unassign`、`open-member`、`back`、`recycle`、`restore`、`resolve`、`retry` 同时接注册表和原生按钮。指定对象需明确 `--kind task|record|resource|bookmark|collection` 和 `--target`。 `tag find` 展示直接成员，`tag list --kind … --target …` 展示对象自身标签。 `list`、`find` 和 `rename` 可通过 `--recycled` 定位相应范围。按名称恢复查询已回收范围，重复墓碑名需使用明确身份。 `resolve` 与 `retry` 核对原请求或续用本会话所持的原始提交。详见[共享标签使用](usage.md#隔离-qa-中的共享标签)。

### 手动集合动作

[CoreCollectionActions](../AreaChain/Services/Actions/CoreCollectionActions.swift) 通过 StandardActionCatalog 装配到普通工作台与隔离 QA 的原注册表。集合页按钮和统一搜索命令共享动作与 CoreCollectionsSession。完整命令使用 `/collection create`、`open`、`rename`、`add`、`remove`、`move`、`delete`、`restore`、`save`、`discard`、`list`、`more`、`resolve`、`retry`、`open-member`，并提供中文「集合」路径。

成员的事项、记录、收藏和资源目标由原入口读取。资源省略版本时跟随当前，显式版本按固定版本处理。移除、移动与打开定位稳定关系，移动的位置参数从 1 开始。回收仅写集合墓碑；进程内保留的原意图允许明确重试，新会话中 `resolve` 与 `retry` 均只读核对历史后刷新当前。当前验收覆盖隔离资料库中的直接命令和页面动作。管道目标适配与实际日用留待后续。见[作用域与证据](redesign.md#手动混合集合的接续状态)。

原页的「活动」「已回收」对应 `/collection list --scope active|recycled`。省略范围回到活动列表，`/collection more` 继续当前范围。以 `/collection restore <标题或对象引用>` 或 `/集合 恢复 <标题或对象引用>` 恢复原集合。名称从全库墓碑精确消歧，重名须明确对象。按钮提交所见墓碑的修订；命令也可传 `--revision`。同对象存在未保存标题或待定写入时保留相关状态，拒绝新恢复。

[CoreCollectionParentActions](../AreaChain/Services/Actions/CoreCollectionParentActions.swift) 在同一工作台注册表追加归属操作。`/collection reparent <子集合> --parent <父集合>`（`/集合 设置父集合`）设置或移动单一父集合，`/collection detach-parent <子集合>` 解除归属。`hierarchy`、`children-more`、`open-parent`、`open-child <父集合> --child <子集合>` 查看和打开直接关系。设父、解除与导航在原集合资料中执行，并保留未保存的标题。原 `move` 继续调整集合内容成员顺序。

`parent-history`、`parent-history-more` 读取原归属请求，已回收对象可用明确引用查历史。`parent-resolve`、`parent-retry` 以 `--request` 和 `--invocation` 核对同一原请求。重试只提交本进程已有意图，新会话仅核对已有事实与当前关系。

### 智能集合动作

原集合注册表支持 `/collection create-smart --title <名称>` 和 `/collection edit-query <集合>`，两者可带 `--text`、`--types`、`--tags`。名称和查询可在原集合页保存，也可用完整命令直接提交。智能集合类型固定，结果来自同库原对象。

`/collection refresh-query <集合>`、`/collection more-results`、`/collection open-result <候选>` 和 `/collection back-to-query` 共用原结果区与原详情的动作；中文路径可从统一输入帮助查询。刷新结果以后才确认刷新命令，创建或编辑确认的是已保存的集合。已保存查询变化进入库撤销和重做。见[智能集合用法](usage.md#智能集合)。

### 剪贴板正式保留动作

[CoreClipboardActions](../AreaChain/Services/Actions/CoreClipboardActions.swift) 在同一StandardActionCatalog/registry登记 `clipboard sample/observe/retain/clear/list/more/resolve/retry/open` 与中文“剪贴板”命令，原剪贴板页按钮调用同实例。sample仅向自身QA命名板写自生成PNG并冻结观测，observe只显式读该命名板；retain必有完整observation UUID与name，每个新的明确调用产生新资源身份。resolve/retry/open使用完整request+invocation，不按UUID片段或当前选中项猜目标。原request未知只核对/重试同payload，不重读板或重建资源。

正式保留和正文固定引用是两个明确动作，后一步复用原content reference-add/引用选择器，失败分别反馈。clear仅清当前观测历史，不删正式资源/请求；fresh list默认未核对，publication核验后才打开既有资源预览。此接线只涵盖PNG首链与普通合成QA；完整剪贴板格式/文件、生产监听、复制贴回及同步目标未被替代。见[架构](architecture.md#剪贴板观测与正式保留)。

### 剪贴板纯文本记录动作

同一[CoreClipboardActions](../AreaChain/Services/Actions/CoreClipboardActions.swift) 增加 `clipboard sample-text/observe-text/retain-record/record-list/record-more/record-resolve/record-retry/record-open` 及中文路径，原页按钮与完整命令共用typed入口。retain-record显式observation UUID与name，正文来自冻结原UTF8，不把原文再次拼成命令或Markdown；PNG retain拒文本观测，两个提交目标不混用。同观测新的明确保留可创建独立Record，原request重试不重复创建。

Record恢复仍使用完整request/invocation，fresh列表默认未核对；打开复用record.open读取当前内容，正常编辑后再次核对原创建请求不降级正文。原命令晚到ACK不清后来输入，坏页/错回执不污染可信行。原始来源、正式Record和编辑后的当前正文分别保留；清历史不删任一正式成果。只有独立命名板与普通合成库，不据此宣称HTML/RTF/多文件或真实贴回已完成，见[架构](architecture.md#剪贴板纯文本与正式记录)。

### 剪贴板富文本转换动作

[CoreClipboardRichActions](../AreaChain/Services/Actions/CoreClipboardRichActions.swift) 登记 `clipboard convert/convert-original/conversions/more-conversions/accept-conversion/conversion-resolve/conversion-retry/open-conversion` 及中英路径。convert用明确observation/name组合原件保留与转换，convert-original可用原归档request/invocation继续；恢复、选择和打开均完整定位提案request/invocation。accept-conversion的losses是逗号分隔的具体ASCII ID集合，必须与提案完全一致，重复/漏/多/异字节ID拒绝，没有force。完整无损命令自动保存接纳事实并直接完成，不强制新表单或第二次确认；存在损失才等待用户选择。

原.clipboard页新增组合默认按钮和同页选择/预览/恢复区，原归档按钮语义明确只保原件。record.open、正文编辑、fixed资源引用与搜索复用已有入口。接受后正常编辑，重开核对/重试原提案不降当前正文；机器ID与友好中英解释分开，engine原诊断不进入界面。RTF支持已审单层bullet/decimal和单矩形文字表，列宽等有具体双语loss且须精确接纳，编号按原3/4等值显示并保持可编辑；复杂/merge/nest/custom仍阻断，限定证据见[RTF接续](redesign.md#rtf简单列表与矩形表格的接续状态)，支持矩阵见[架构](architecture.md#剪贴板富文本提案与精确接纳)。

### 普通合成OCR动作

[CoreOCRActions](../AreaChain/Services/Actions/CoreOCRActions.swift) 注册recognize/results/more/open/resume/cancel/revise/discard/resolve/retry/copy/page；[CoreOCROutputActions](../AreaChain/Services/Actions/CoreOCROutputActions.swift) 注册new-record/append-record/new-task/append-task/output-resolve/output-retry。中英文声明共用registry/help/binder，面板按钮调用同实例；完整命令显式执行，OCR文字本身始终是数据。recognize只创建/处理结果，不写Task/Record；新Record默认一条按源页分段+fixed引用，新Task标题必须显式。每个目标完整payload/源修订先耐久bind，再原request提交，后修订不改旧binding；请求UUID若跨Invocation歧义拒绝，可用--invocation限定，UI始终绑完整ref。

异步开始只报告处理中，完整/无文字/失败停待/未知各自表达；原buffer代次与CAS不被后到结果覆盖。选结果页及首次指定页使用完整fixed输入页，旧preview/selection/list来源在入口拒；只成功且仍属当前readOperation的job读取可揭示，close失效成功/错误/待揭示回调。恢复列表按fixed source发现，所有持久bindings重开默认未核对、可从UI核对/原请求重试；已确认效果后的视图刷新失败不伪装未知。见[OCR原生验收](redesign.md#普通合成ocr的原生验收)。

### 剪贴板HTML与RTF原格式动作

同一CoreClipboardActions新增 `clipboard sample-original/observe-original --format html|rtf`（format必填）与 `clipboard retain-original --observation UUID --name 名称`，共用中文路径、原Clipboard页按钮与原Resource恢复/打开动作。一次读取明确选择表示，不从HTML/RTF/plain共存项猜优先级；retain-original只接原格式快照，PNG retain拒HTML/RTF，文本retain-record仍只收UTF8字面正文。此操作仅原bytes归档，不自动生成可编辑Record、下载外链或执行HTML；用户已确认原件＋可编辑记录默认目标，转换损失须显式接受；这是原格式归档动作本身的边界，组合转换已另由[富文本动作](#剪贴板富文本转换动作)接通。见[架构](architecture.md#剪贴板html与rtf原格式归档)。

### 固定图片编辑动作

[CoreImageEditActions](../AreaChain/Services/Actions/CoreImageEditActions.swift) 的24动作与原资源预览按钮共用registry：`image open/crop/rotate/text/arrow/redact/undo/redo/preview/discard/close`，`save-new-version/save-copy`、输出 `list/more/resolve/retry/origin`，草稿 `save-draft/drafts/more-drafts/restore-draft/restore-command` 及 `adopt-output`；中英完整路径由同声明提供。`image save` 是同一new-version动作别名，默认PNG在App构造层补齐；copy须明确name，错误format拒绝；JPEG须显式 `--quality 0…1 --background R,G,B`，参数与默认PNG共用解析。原fixed source/metadata CAS始终冻结，自己的image draft不当作冲突peer拒绝，另一个同对象metadata脏稿仍挡覆盖。

输出恢复以完整request+invocation定位，不按单UUID任选；fresh重开从原journal发现、只核对/发布原payload，不从当前plan重算。adopt-output只在原source、previousSavepoint、当前完整Resource仍该receipt及当前draft CAS匹配时采用已知提交，保后来raw/ops/command；不以历史回执降级新marker。草稿自动耐久与正式资源保存分开；弃稿CAS不删资源。恢复命令只回显原文，未知/不完整head及别族不抢原文，控制命令逐键前缀也不抢；完整已知head后参数未完成仍可保留。详见[图片编辑](architecture.md#固定图片编辑与耐久草稿)与[限定验收](redesign.md#固定图片编辑工作台的限定验收)。

### 固定资源图片查看动作

`viewer fit/actual/zoom/pan/rotate/previous/next` 与对应中文 `看图` 路径由CoreResourceImageViewActions登记；原资源预览内按钮、视口手势和仅视口获焦点后的键盘走同typed入口。zoom显式factor，pan显式x/y逻辑点；1:1是一归一图像像素对应一屏幕backing像素。查看旋转不同于image.rotate编辑，不修改资源版本、草稿操作或保存基线。完整图只读取已显示fixed版本，预算/解码失败保明确说明，不把缩略图冒作原尺寸。

资源页按钮冻结有序refs、列表代次与100条游标；搜索沿原query snapshot与原pageSize继续，刷新/新查询/旧presentation回调拒绝。无结果来源上下文时前后图不可用，不从当前列表补一个首项。命令使用当前查看上下文，旧UI按钮仍须携完整来源/preview身份。目标失效停止，不换邻图；查看不隐式复制、导出或写系统剪贴板。

### 固定资源与编辑结果交付动作

[CoreResourceDeliveryActions](../AreaChain/Services/Actions/CoreResourceDeliveryActions.swift) 在同一registry登记9动作：`resource copy-original/export-original/copy-reference`，`image copy-result/export-result`，`delivery resolve/retry/cancel/abandon`；中英声明、完整命令及原资源预览/编辑按钮走同一实例。原始动作可显式target/--version，结果动作同步冻结当前编辑definition，导出必有--name且只写当前QA的Exports，格式默认PNG；JPEG须显式quality/background。引用只复制原fixed版本的resource open命令，不执行。

每次独立外部交付有会话UUID，核对/重试以该身份取原payload+目标，不与资源发布请求混同。开始返回processing，真实回执才ACK对应buffer代次；晚到结果不替换后来的命令或草稿。unknown保关闭/重连保护，普通取消只停止尝试。实际目标变化后conflicted禁重试，明确abandon仅停止该冲突项、保留未知提示并不覆盖目标；普通unknown不可放弃。当前只进程内恢复、独立命名剪贴板和自有Exports，不接通用板/任意目录/生产权限。见[交付架构](architecture.md#固定资源与编辑结果交付)与[接续](redesign.md#图片复制与导出的接续状态)。

普通候选显式注入原命名板及受管测试 Exports 时，固定资源、编辑图像和已保存表格使用同一交付会话。缺少目标时对应动作及原页控件不出现。测试输出留在指定合成目标，关库后旧请求不能再重试。

### 截图成果动作

[CoreCaptureActions](../AreaChain/Services/Actions/CoreCaptureActions.swift) 向同一registry注册12项：`capture display/window/region/platform-sources/own-window/cancel/save/discard/list/more/resolve/retry`，并有中文路径。display/window只按已注入目录的确切ID；region严格四项有限`x,y,width,height`，不丢坏token猜新目标。own-window只在interactive显式提交时创建本次opaque自绘窗并进平台候选；初始化、list和普通合成按钮不调用SCK，新的系统三模式候选仅显式platform-sources加载目录、display/window/region带--source platform才走；省略仍synthetic，未知source拒绝。初始化零IO，普通testing硬拒真实backend，权限不足停不申请；当前没有真实目录/采样证据，不构成执行授权。

普通合成工作台仅在装配自绘源时提供三种采样动作，无真实平台目录或自有窗口动作。显式平台或未知来源会拒绝。已有耐久捕获请求可在未装采样源时列出、核对及继续，且只用同库原请求。

按钮冻结batch/取消identity、恢复完整Invocation+RequestRef及More代次；完整命令与同typed入口一致。capture只取得像素，save明确独立资源；已捕成果保存未知仅核对/重放原bytes/request，不重拍。discard仅对未受耐久或未知提交保护的捕获可用，未知/已耐久项不可弃；取消不删除已耐久journal，prepare/list/recover确认原项后可正常关闭。异步成功才ACK自己的输入代次，后输保留；固定预览、明确OCR和Task/Record引用复用原动作，不自动把识别文字执行成命令。仅普通合成QA，不接持久业务撤销或生产权限。

## 全软件标准 `BaseAction` 动作目录（7 大族）

实际标准集合由 [`StandardActionCatalog`](../AreaChain/Services/Actions/StandardActionCatalog.swift) 在启动时装配至 `ActionRegistry.shared`。以下为历史登记表，存在与源码不一致的条目，具体差异与当前完整 ID 集合见[能力去向盘点](redesign-inventory.md#标准动作的静态集合)。运行时目录仍从注册定义派生，不手写第二份命令表。

### 1. 窗口、导航与历史族（[`WindowAndNavActions.swift`](../AreaChain/Services/Actions/WindowAndNavActions.swift) + [`ActionHistoryStore.swift`](../AreaChain/Services/ActionHistoryStore.swift)）

| `ActionID` | 主命令与常用别名 | 中文名称 | 权限 / 风险 |
| --- | --- | --- | --- |
| `history.undo` | `/undo`, `/u`, `/撤销`, `/上一步` | 撤销上一步 | `.normal` / `.direct` |
| `history.redo` | `/redo`, `/r`, `/重做`, `/下一步` | 前进一步 | `.normal` / `.direct` |
| `history.query` | `/history`, `/h`, `/hist`, `/历史` | 查看修改历史 | `.normal` / `.direct` |
| `win.open` | `/open-window`, `/win-open`, `/打开窗口` | 打开窗口 | `.normal` / `.direct` |
| `win.close` | `/close-window`, `/win-close`, `/关闭窗口` | 关闭明确的自有窗口，`--all` 批量预检打开目标，有草稿或待处理对话框时拒绝 | `.normal` / `.direct` |
| `win.pin` | `/pin-window`, `/win-pin`, `/置顶窗口` | 置顶窗口 | `.normal` / `.direct` |
| `win.unpin` | `/unpin-window`, `/win-unpin`, `/取消置顶` | 取消置顶 | `.normal` / `.direct` |
| `win.resize` | `/window-size`, `/win-size`, `/窗口尺寸` | 窗口尺寸档位 | `.normal` / `.direct` |
| `win.center` | `/center-window`, `/win-center`, `/窗口居中` | 窗口居中 | `.normal` / `.direct` |
| `nav.tab` | `/tab`, `/go`, `/去页面` | 切换工作台页面 | `.normal` / `.direct` |
| `nav.focusSearch` | `/focus-search`, `/聚焦搜索` | 聚焦搜索框 | `.normal` / `.direct` |

#### 自有窗口置顶

[`WindowPinAction`](../AreaChain/Services/Actions/WindowPinAction.swift) 同时供日用命令、手记标题栏和剪贴板历史小窗按钮调用。日用输入可用 `/win-pin --target window.clipboard`、`/pin-window --target "#2"` 或 `窗口标题 > unpin`。省略目标时取当前窗口。显式 `--all` 要求作用域内只有一个登记窗口，该窗口也须已打开。命令按实际窗口层级确认成功，反馈不带窗口标题；原输入已变化时保留后来输入。

Core 宿主安装能力后可用 `/window pin --target window.clipboard` 和 `/窗口 取消置顶 @current`。其中窗口 ID 由宿主已登记的名单决定，`@current` 指宿主明确提供的窗口。Core 也支持原单词别名和 `--all` 的唯一目标语义。未接能力的 Core 工作台不登记置顶。主工作台和截图测试靶既有的不可置顶规则继续生效。

#### 自有窗口调整尺寸和居中

日用可输入 `/win-size 1120x740 --target window.workspace`、`手记窗口标题 > resize compact` 或 `/win-center --target window.workspace`。可以用原 `compact`、`standard`、`expanded`、`wide`、`tall` 及对应中文预设；省略尺寸用 `standard`。自定义宽高用逻辑点，起点为 240 × 180。输入保护上限每轴取当前可用屏幕和原预设中较大的尺寸，超限报告失败。窗口另有最小尺寸时，回显 AppKit 调整后的实际内容尺寸。

Core 宿主明确登记窗口后，可用 `/window resize compact --target @current`、`/窗口 居中 @current`。目标和尺寸分开解析，目标必须唯一、已打开且属于当前装配。未登记能力的工作台不接几何命令。居中按当前屏幕可用区域移动，保持窗口尺寸，缺屏时保留原窗口与命令输入。 普通候选在空槽与已开库使用同一工作台窗口，目标限定为当前挂载，屏幕取该窗口自身所在屏幕。重新挂载或切换资料库后，旧动作不能调节现窗口。空槽与开库均回显 AppKit 的实际内容区。

日用置顶和几何命令的 `--target` 必须有值，且同一命令只可写一次。已明确输入的标题或序号保留原匹配规则。

### 2. 待办任务族（[`TaskMutationActions.swift`](../AreaChain/Services/Actions/TaskMutationActions.swift)）

| `ActionID` | 主命令与常用别名 | 中文名称 | 权限 / 风险 |
| --- | --- | --- | --- |
| `todo.create` | `/todo`, `/add`, `/t`, `/新建任务` | 新建待办 | `.normal` / `.direct` |
| `todo.done` | `/done`, `/complete`, `/完成` | 完成待办 | `.normal` / `.direct` |
| `todo.reopen` | `/reopen`, `/undone`, `/重开` | 重开待办 | `.normal` / `.direct` |
| `todo.rename` | `/rename`, `/title`, `/改名` | 改名待办 | `.normal` / `.direct` |
| `todo.notes` | `/notes`, `/note`, `/备注` | 修改待办备注 | `.normal` / `.direct` |
| `todo.move` | `/move`, `/defer`, `/推迟`, `/改期` | 移动待办日期 | `.normal` / `.direct` |
| `todo.priority` | `/priority`, `/prio`, `/p`, `/优先级` | 设置待办优先级 | `.normal` / `.direct` |
| `todo.remind` | `/remind`, `/at`, `/提醒` | 设置待办提醒 | `.normal` / `.direct` |
| `todo.clearRemind` | `/clear-remind`, `/unremind`, `/清除提醒` | 清除待办提醒 | `.normal` / `.direct` |
| `todo.due` | `/due`, `/deadline`, `/截止` | 设置待办截止日期 | `.normal` / `.direct` |
| `todo.clearDue` | `/clear-due`, `/undue`, `/清除截止` | 清除待办截止日期 | `.normal` / `.direct` |
| `todo.tagAdd` | `/tag-add`, `/贴标签` | 为待办添加标签 | `.normal` / `.direct` |
| `todo.tagRemove` | `/tag-remove`, `/tag-rm`, `/移除标签` | 移除待办标签 | `.normal` / `.direct` |
| `todo.delete` | `/todo-delete`, `/rm`, `/del`, `/delete`, `/删除任务` | 删除待办（移入回收站） | `.normal` / `.confirm` |

### 3. 例行习惯与子任务族（[`RoutineAndSubtaskActions.swift`](../AreaChain/Services/Actions/RoutineAndSubtaskActions.swift)）

| `ActionID` | 主命令与常用别名 | 中文名称 | 权限 / 风险 |
| --- | --- | --- | --- |
| `routine.create` | `/routine`, `/habit`, `/新建习惯` | 新建习惯 | `.normal` / `.direct` |
| `routine.check` | `/check`, `/checkin`, `/打卡` | 打卡习惯 | `.normal` / `.direct` |
| `routine.uncheck` | `/uncheck`, `/取消打卡` | 取消打卡 | `.normal` / `.direct` |
| `routine.rename` | `/routine-rename`, `/改名习惯` | 改名习惯 | `.normal` / `.direct` |
| `routine.notes` | `/routine-notes`, `/习惯备注` | 修改习惯备注 | `.normal` / `.direct` |
| `routine.schedule` | `/routine-schedule`, `/routine-freq`, `/习惯频次` | 设置习惯频次 | `.normal` / `.direct` |
| `routine.pause` | `/routine-pause`, `/暂停习惯` | 暂停习惯 | `.normal` / `.direct` |
| `routine.resume` | `/routine-resume`, `/恢复习惯` | 恢复习惯 | `.normal` / `.direct` |
| `routine.remind` | `/routine-remind`, `/习惯提醒` | 设置习惯提醒 | `.normal` / `.direct` |
| `routine.delete` | `/routine-delete`, `/routine-rm`, `/删除习惯` | 删除习惯 | `.normal` / `.confirm` |
| `subtask.add` | `/subtask-add`, `/subtask`, `/sub`, `/添加子任务` | 添加子任务 | `.normal` / `.direct` |
| `subtask.done` | `/subtask-done`, `/sub-done`, `/完成子任务` | 完成子任务 | `.normal` / `.direct` |
| `subtask.reopen` | `/subtask-reopen`, `/重开子任务` | 重开子任务 | `.normal` / `.direct` |
| `subtask.rename` | `/subtask-rename`, `/sub-rename`, `/改名子任务` | 改名子任务 | `.normal` / `.direct` |
| `subtask.delete` | `/subtask-delete`, `/sub-rm`, `/删除子任务` | 删除子任务 | `.normal` / `.confirm` |

### 4. 日程表与规划面板族（[`PlanningBoardActions.swift`](../AreaChain/Services/Actions/PlanningBoardActions.swift)）

| `ActionID` | 主命令与常用别名 | 中文名称 | 权限 / 风险 |
| --- | --- | --- | --- |
| `cal.layout` | `/cal-layout`, `/月历布局` | 切换月历布局 | `.normal` / `.direct` |
| `cal.today` | `/cal-today`, `/回到今天` | 回到今天 | `.normal` / `.direct` |
| `cal.prev` | `/cal-prev`, `/上一天` | 上一天 | `.normal` / `.direct` |
| `cal.next` | `/cal-next`, `/下一天` | 下一天 | `.normal` / `.direct` |
| `cal.selectDay` | `/day`, `/跳转到日期` | 跳转到指定日期 | `.normal` / `.direct` |
| `quadrant.move` | `/quad-move`, `/移入象限` | 移入四象限 | `.normal` / `.direct` |
| `gantt.shift` | `/gantt-shift`, `/甘特顺延` | 甘特图日期顺延 | `.normal` / `.direct` |

### 5. 手记与标签族（[`DiaryAndTagActions.swift`](../AreaChain/Services/Actions/DiaryAndTagActions.swift)）

| `ActionID` | 主命令与常用别名 | 中文名称 | 权限 / 风险 |
| --- | --- | --- | --- |
| `diary.save` | `/diary`, `/journal`, `/写手记` | 写手记 | `.privacy` / `.direct` |
| `diary.append` | `/diary-append`, `/追加手记` | 追加手记 | `.privacy` / `.direct` |
| `diary.mood` | `/mood`, `/心情` | 设置手记心情 | `.privacy` / `.direct` |
| `diary.tagAdd` | `/diary-tag-add`, `/手记贴标签` | 为手记添加标签 | `.privacy` / `.direct` |
| `diary.tagRemove` | `/diary-tag-remove`, `/手记移除标签` | 移除手记标签 | `.privacy` / `.direct` |
| `diary.delete` | `/diary-delete`, `/diary-rm`, `/删除手记` | 删除手记（移入回收站） | `.privacy` / `.confirm` |
| `tag.create` | `/tag-create`, `/tag`, `/new-tag`, `/新建标签` | 新建标签 | `.normal` / `.direct` |
| `tag.rename` | `/tag-rename`, `/改名标签` | 改名标签 | `.normal` / `.direct` |
| `tag.color` | `/tag-color`, `/标签颜色` | 设置标签颜色 | `.normal` / `.direct` |
| `tag.delete` | `/tag-delete`, `/删除标签` | 删除标签 | `.normal` / `.confirm` |

### 6. 剪贴板与回收站族（[`ClipboardAndTrashActions.swift`](../AreaChain/Services/Actions/ClipboardAndTrashActions.swift)）

| `ActionID` | 主命令与常用别名 | 中文名称 | 权限 / 风险 |
| --- | --- | --- | --- |
| `clip.paste` | `/clip-paste`, `/贴回剪贴板`, `/贴回` | 贴回剪贴板 | `.privacy` / `.direct` |
| `clip.pin` | `/clip-pin`, `/置顶剪贴板`, `/固定剪贴板` | 置顶剪贴板 | `.privacy` / `.direct` |
| `clip.unpin` | `/clip-unpin`, `/取消置顶剪贴板` | 取消置顶剪贴板 | `.privacy` / `.direct` |
| `clip.toTodo` | `/clip-to-todo`, `/clip-todo`, `/转为待办` | 剪贴板转为待办 | `.privacy` / `.direct` |
| `clip.toDiary` | `/clip-to-diary`, `/clip-diary`, `/转为手记` | 剪贴板转为手记 | `.privacy` / `.direct` |
| `clip.delete` | `/clip-delete`, `/clip-rm`, `/删除剪贴板` | 删除剪贴板条目 | `.privacy` / `.confirm` |
| `clip.clear` | `/clip-clear`, `/清空剪贴板` | 清空剪贴板 | `.privacy` / `.confirm` |
| `clip.toggleCapture` | `/clip-capture`, `/切换剪贴板捕获`, `/剪贴板监听` | 切换剪贴板捕获 | `.privacy` / `.direct` |
| `trash.restore` | `/trash-restore`, `/restore`, `/恢复回收站`, `/恢复` | 恢复回收站条目 | `.normal` / `.direct` |
| `trash.purge` | `/trash-purge`, `/purge`, `/彻底删除` | 彻底删除单条回收站记录 | `.system` / `.confirm` |
| `trash.empty` | `/trash-empty`, `/empty-trash`, `/清空回收站` | 清空回收站 | `.system` / `.confirm` |

### 7. 设置、安全与数据备份族（[`SettingsAndPrivacyActions.swift`](../AreaChain/Services/Actions/SettingsAndPrivacyActions.swift)）

| `ActionID` | 主命令与常用别名 | 中文名称 | 权限 / 风险 |
| --- | --- | --- | --- |
| `pref.theme` | `/theme`, `/appearance`, `/外观`, `/主题` | 切换外观主题 | `.normal` / `.direct` |
| `pref.language` | `/lang`, `/language`, `/语言` | 切换界面语言 | `.normal` / `.direct` |
| `pref.truncation` | `/truncation`, `/省略方式` | 切换省略方式 | `.normal` / `.direct` |
| `pref.calendarSync` | `/cal-sync`, `/日历同步` | 切换日历同步 | `.normal` / `.direct` |
| `pref.stampApp` | `/stamp-app`, `/记录来源应用` | 切换记录来源应用 | `.normal` / `.direct` |
| `privacy.lock` | `/lock`, `/锁定隐私` | 锁定隐私保险箱 | `.privacy` / `.direct` |
| `privacy.unlock` | `/unlock`, `/解锁隐私` | 解锁隐私保险箱 | `.privacy` / `.direct` |
| `data.exportJSON` | `/export-json`, `/导出快照` | 导出快照 | `.system` / `.direct` |
| `data.importJSON` | `/import-json`, `/导入快照` | 导入快照 | `.system` / `.direct` |
| `data.exportBackup` | `/backup-export`, `/导出加密备份` | 导出加密备份 | `.system` / `.direct` |
| `data.restoreBackup` | `/backup-restore`, `/恢复加密备份` | 恢复加密备份 | `.system` / `.confirm` |

原设置的主题、语言选择器和 `pref.theme`、`pref.language` 完整命令共用 [AppearanceLanguageAction](../AreaChain/Services/Actions/AppearanceLanguageAction.swift)。命令按实际读取的当前值处理无参数轮转，保留原别名；写入和呈现效果分别反馈。选择器保持原来的同值写入与通知，命令只对已确认的值变化登记撤销。显式注入偏好的 Core 宿主在自己的注册表提供这些命令及局部撤销、重做。 普通合成工作台的空槽和已开库都支持原主题与语言命令。用 `/history --scope app`、`/undo --scope app` 或 `/redo --scope app` 明确操作应用设置。关闭重开资料库保同宿主应用历史。选择器不登记命令历史。若原字段已由其它入口更改，旧撤销或重做停止并保留历史；默认撤销仍处理当前资料库。

### 多文件默认导入动作

[CoreClipboardFilesActions](../AreaChain/Services/Actions/CoreClipboardFilesActions.swift) 在原剪贴板页提供对应中英动作，按钮与完整命令共用同实例：

- `/clipboard sample-files`、`observe-files`：只自有QA命名板及当前ResourceSources，冻结本次读取顺序/成员；初始流式hash时 `/clipboard cancel-files` 可用，取消只本次观察，旧work退前不能新读取，不取消已耐久批次或已发布成果。
- `/clipboard import-files --observation UUID`：新明确执行分配独立batch/member/object/version/request；同一观察可多次明确导入，不能以来源hash或观察ID永久去重。
- `/clipboard file-batches`、`more-file-batches`：发现耐久批次，fresh/incoming列表未核对；完整页先核库/唯一/次序/原cursor/next/全部input与receipt，坏页不替换或ACK。
- `/clipboard file-resolve --batch UUID`、`file-retry --batch UUID`：只沿原完整child请求核对，needsSource才按原身份重开；失败保成功/停后续，unknown先resolve，不换新板/重做成功资源。
- `/clipboard file-open --batch UUID --member UUID`：已核对后打开原固定版本；正文引用继续用原content reference-add，引用失败不撤销已导入资源，分别反馈。

默认逐文件独立保存，保留读取顺序，空文件可导入。原剪贴板页另登记 `/clipboard import-and-collect`（「剪贴板 导入并建集合」）及 `/clipboard file-open-collection`，前者必填观察及集合标题，可选 `--mode fixed`，否则跟随当前版本。原批次核对和继续动作恢复两类导入；组合需在原集合账确认后才消费原输入。打开沿唯一集合页并读当前集合。读取新文件限显式 QA 和普通合成候选装配的独立命名板及受限来源；没有该输入时只提供既有耐久批次的列表、核对、继续与打开。继续按原身份读取；缺少原来源且未准备的成员停止。关库成功后旧动作与来源退役。见[架构](architecture.md#显式导入并建集合)。
