# AreaChain 技能路由与交付闭环

这是 AreaChain 的项目级路由契约。它把仓库规则、项目技能、共享组件、实现和验收串成一条冷启动也能执行的流程；它不改变全局技能的启用策略，也不授予安装、签名、真实数据或远端写入权限。

## 指定只读复核入口

本节是指定只读复核的唯一权威来源，其他文件只引用这里。

- **入口**：共享契约、持久化语义、复杂状态、跨模块行为和高风险变更的指定只读复核，由独立上下文的只读子代理承担：在 Claude Code 中使用 Claude Code `verifier` 子代理（定义在 `~/.claude/agents/verifier.md`）；在 Antigravity 或 Codex 中使用当前环境支持的独立只读子代理（如 Antigravity 的 `research` / `self` 子代理或 Codex 独立子代理）。
- **时机与输入**：执行对话在本批最终验证之后显式派发它。派发时提供原始需求或提示词、适用的项目约定、实际差异（文件列表与关键 diff）、已运行的命令与结果；要求它按"结论 / 实际运行的检查 / 整改清单 / 未覆盖项"四段格式返回，并给出 `file:line`。
- **结论处理**：结论为"通过"，才算关闭本批的复核缺口。结论为"不通过"时，只按整改清单修复，重跑受影响的检查，再派发一次复核。执行者自己不能充当复核者。
- **不可用环境**：仅当当前环境完全不支持派发独立子代理或派发失败时，保留复核缺口并报告 partial，不得冒充已复核。

## 来源优先级

发生冲突时按以下顺序核对，不能把旧提示词或模型记忆当成项目事实：

1. 用户本次明确的目标、范围和授权。
2. 仓库 [AGENTS.md](AGENTS.md) 的硬性边界。
3. 产品、使用、架构和工程文档中的已核实事实。
4. 当前代码、测试和脚本的实际行为。
5. 适用技能提供的方法和质量判据。

文档、代码和测试不一致时，先记录当前行为与目标行为，再决定是否需要改变；不能静默选择对实现最方便的一方。

## 冷启动必经流程

任何新对话、续作任务或子任务都按下面顺序开始。小任务可以合并步骤，但不能跳过“状态检查”和“复用检索”。

## 用户输入契约

用户可以只用自然语言描述目标，不需要知道项目目录、技能名称或复用规则。代理负责把“读取当前项目”“查看任务页相关代码”“把这个控件统一到全局”等表达转换为仓库内的检索、影响分析和验证动作；这些动作是默认工作流，不应要求用户重复粘贴一套操作提示词。

如果用户没有明确要求修改，默认只做读取、定位和现状说明；如果用户要求修改，默认先完成冷启动和复用检索再实施。只有技术定位会改变范围、权限、数据或不可逆结果时，才需要向用户澄清。

### 1. 接收与定界

- 判断任务属于：新增功能、界面优化、领域/服务改动、重构、诊断/审阅、验证、文档/规则维护，还是技能维护。
- 明确目标、非目标、受影响入口、必须保持的行为和可能的高风险边界。
- 执行 `git status --short`、`git diff --cached --stat`、`git diff --stat`；保留已有用户修改。

### 2. 读取最小上下文

- 所有任务先读 [AGENTS.md](AGENTS.md)；涉及跨模块协作、公共组件复用或技能衔接时再读本文件，局部单点任务可直接按 `AGENTS.md` 执行。
- 整体重构或接续任务沿 [重构接续入口](docs/redesign.md#接续入口与当前状态)恢复已确认决定、当前事实和下一步；仅加载任务相关设计，不能把未决方案或历史验证结果当作当前已完成状态。
- 产品行为读 `docs/features.md`、`docs/usage.md`。
- 模块、状态、窗口和数据契约读 `docs/architecture.md` 的相关章节。
- 总览沿[只读统计与钻取](docs/architecture.md#core-总览的只读统计和钻取)复核读锚、指标和同范围身份，并在原生验收中检查卡片、命令、原详情和返回来源。 分布改动另核[全域执行、规则和标签范围](docs/architecture.md#core-总览分布)。
- 生命周期质量、注释、安全、性能、测试、交付和维护读 [质量门禁](docs/quality-gates.md)；性能数字再读 [`docs/performance-baselines.json`](docs/performance-baselines.json)。
- 构建、脚本、恢复或诊断读 `docs/quality-gates.md` 的相关章节；签名、安装、回退与发行准备读 `docs/signing.md`。
- 普通快捷键改动先核[五项绑定、原菜单和记录编辑器边界](docs/architecture.md#普通-core-快捷键管理)。
- 需要新增或修改界面时读 [组件目录](docs/component-catalog.md) 的相关条目及实际调用方；不能只看组件名。
- `component-catalog.md` 是按领域分组的索引表，先按组件名或符号检索再读源码与调用方；`architecture.md` 只讲分层、数据、保存、隐私与窗口。

### 3. 选择技能

| 任务类型 | 主流程 | 补充能力 | 必要交接 |
|---|---|---|---|
| 新增产品能力或页面 | [areachain-workflow](.agents/skills/areachain-workflow/SKILL.md) | 有界面时用 [areachain-ui](.agents/skills/areachain-ui/SKILL.md) | [areachain-verify](.agents/skills/areachain-verify/SKILL.md) |
| 既有界面、输入、窗口或视觉调整 | [areachain-ui](.agents/skills/areachain-ui/SKILL.md) | 按实际问题选择 UI/UX 或平台方法 | [areachain-verify](.agents/skills/areachain-verify/SKILL.md) |
| Domain、Services、持久化、同步或公共状态 | [areachain-workflow](.agents/skills/areachain-workflow/SKILL.md) | [质量门禁](docs/quality-gates.md) 与架构/可靠性章节 | [areachain-verify](.agents/skills/areachain-verify/SKILL.md) |
| 重构、公共组件或跨模块契约 | [areachain-workflow](.agents/skills/areachain-workflow/SKILL.md) | [组件目录](docs/component-catalog.md) 与消费者核对 | 独立只读子代理（见[指定只读复核入口](#指定只读复核入口)）只读复核，以及 [areachain-verify](.agents/skills/areachain-verify/SKILL.md) |
| 只读诊断、代码审阅或进度查询 | 相关代码/文档和验证入口 | 不因“看起来像功能”而实施修改 | 按请求报告证据，不自动修复 |
| 验证或回归 | [areachain-verify](.agents/skills/areachain-verify/SKILL.md) | 按影响选择测试、构建和原生证据 | 报告通过、失败、跳过和未运行 |
| 文档、AGENTS、路由或项目技能维护 | [areachain-workflow](.agents/skills/areachain-workflow/SKILL.md) | 不引入第四个项目技能或本机 `skill-creator` | `check_workflow.py`（含 `skill-format`）和差异复核 |

技能不可用时，按同一表格读取项目文档和脚本完成安全部分，并明确缺口；不能冒充技能已调用。技能本身不扩大用户授权。

仓库只维护三个项目技能：`areachain-workflow`、`areachain-ui`、`areachain-verify`。不为 Domain、发行、安装、诊断或钥匙串再拆技能；那些事实分别在文档、脚本和高风险授权里。本仓库已由上述三个项目技能闭环，无需重复叠加个人级通用技能 `areasong-development`。新增项目技能的门槛仍是重复、多步骤且确需本仓库专项方法，并同时改本文件、`AGENTS.md`、`.gitignore` 和 `check_workflow.py`。

### 4. 复用门禁

在新增公共控件、领域规则、跨模块状态对象、仓储入口或测试夹具前，先完成简短的复用/影响核对（新增公共组件或跨模块契约时输出下表；局部单文件改动直接用一句话说明复用的已有入口）：

| 需求 | 已有入口或组件 | 文件与真实消费者 | 直接复用/局部扩展/新建 | 保持的契约 |
|---|---|---|---|---|

至少检索 [docs/component-catalog.md](docs/component-catalog.md)、所属 Feature、对应 Domain/Services 和相关测试。只有一个真实消费者时默认留在所属功能；多个消费者共享同一语义且需要同步演进时，才提取到公共层。新增公共组件必须补目录、调用方回归和边界测试。

复用不等于抹平差异：任务输入、手记输入、剪贴板捕获、搜索、菜单栏和独立窗口可以共享外观，但 Return、Command-Return、Escape、失焦、隐私和保存语义必须分别核对。

公共顶栏的页面接入走 `WorkspaceHeaderContent` / `workspaceHeader`；详情能力走当前页面投影登记，入口与消费者见 [组件目录](docs/component-catalog.md)。验收补 `WorkspaceHeaderStateTests`、`WorkspaceHeaderInteractionTests` 和 `WorkspaceRenderingTests`，由原生 UI 技能实施、验证技能执行，公共状态交独立只读子代理（见[指定只读复核入口](#指定只读复核入口)）只读复核。

自有窗口的[置顶](docs/unified-actions.md#自有窗口置顶)和[调整尺寸与居中](docs/unified-actions.md#自有窗口调整尺寸和居中)复用受管窗口的注册、代次和目标匹配。定向验证实际层级或几何、缺能力和输入确认。Core 宿主显式提供可用窗口。 [关闭自有窗口](docs/usage.md#关闭自有窗口)同样冻结原窗口，补看原生清理、草稿预检、过期表单和批量途中变化。

### 5. 质量门禁

- 默认从仓库根运行 `python3 -B scripts/quality_gate.py`，由它按当前差异选择静态、Swift、性能或候选包范围；需要机器读取时使用 `--format json`。干净工作区没有差异时，`auto` 只会跑 `static`。Swift 源码改动必须显式加上 `--profile swift`，不能把干净树上的通过写成 Swift 已测。Swift 门禁按变更推导定向测试，推导不了会报 `swift-test-scope` 警告，不会静默跑全量；全量回归显式用 `--profile full`。
- `failed` 和 `blocked` 不能宣称完成；`warning` 必须在交接中列出，发布/合并前可用 `--strict` 将其升级为失败。
- 注释、敏感日志、依赖、性能和恢复不是“顺手检查”的口头要求，分别对应 [质量门禁](docs/quality-gates.md)、脚本扫描、工程/架构文档和性能基线清单。
- 本地通过只证明本地命令；远端 CI、分支保护、真实钥匙串/日历、安装、恢复、公证和正式发行仍需各自证据。

- `Packages/AreaChainCore` 的纯值改动仍走同一个 `--profile swift` 入口；包/App 按实际路径分别选择 SwiftPM 与隔离 QA。包发现数、逐例 XCTest 实际执行/跳过/失败数及源码摘要必须取证；零测试或未到达不能通过。具体命令与锁边界见[共享包检查](docs/quality-gates.md#共享包检查)。
- 层级与整组完成复用单项规则。包验证覆盖实际原边、生命周期、事务及逐成员恢复证明。一次性整组的注册动作、原详情按钮和业务历史共用 [整组持久契约](docs/architecture.md#一次性事项整组完成)，跨模块变更沿原生隔离与独立只读复核。
- ApplicationCore 的结构化准备只消费 Foundation/CoreContracts/Domain；声明与类型化草稿共用同一领域准备入口，公共文本解析只绑定两个完成动作的纯准备，按钮等价仍由测试夹具模拟；原生目标解析复用CommandTargetResolver.classify并保留CommandWord引号/上下文/完整引用；上下文先freeze/核作用域及基数，命令目标走聚合端口readTarget同库一致查询快照，不回UI分页缓存找目标，不复制字符串解析或拼页冒充完整；其余公共动作绑定、完整提交运行时及授权资格未实现；另有下述临时聚合端口，不能据纯预览宣称业务已完成。

- LocalData 临时持久候选沿现有包门禁验证，真实临时数据库与两连接争用不能用内存 fake 替代；固定依赖解析与最终冻结门禁分开，端口/快照及存储行为变化须独立只读复核，不延伸到生产库/授权/云写入。

- macOS 临时库进程故障沿现有包门禁预构建 TaskStoreProcessProbe，再由 XCTest 的 PID/握手/结果断言验证；不嵌套 build、不按名称终止进程，不把 SIGKILL 或两进程通过写成断电/多设备/最终存储选型已通过。

- 普通工作台启动候选复用原身份分支、单槽会话和受管工作台。验收显式注入合成库，覆盖装配失败、迟到窗口动作、关窗重开及合成库退出保护。当前候选无生产启用入口。见[普通工作台接续](docs/redesign.md#普通工作台的启动装配接续状态)。
- 普通候选的合成截图复用原资源页、固定预览和同库原请求。三模式自绘、明确保存及不依赖采样的耐久恢复分别取证，真实屏幕目录和系统权限另行界定。见[接续](docs/redesign.md#普通工作台的合成截图接续状态)。
- 普通候选的主题和语言复用现有设置选择器和统一动作，应用命令历史保留于同一宿主并与资料库历史分开验收。设置值使用为该宿主创建的独立命名域，外观只应用于该窗口。见[接续](docs/redesign.md#普通工作台的主题语言与应用历史接续状态)。
- 普通候选的尺寸和居中复用受管窗口的现有挂载及统一动作。空槽和已开库均核对同窗内容区、当前位置、旧动作拒绝与后输保留。见[接续](docs/redesign.md#普通工作台的窗口尺寸和居中接续状态)。
- 工作台页头信息按钮和 Core 命令复用原页面说明弹层。按当前宿主能力提供文案，验证搜索或预览覆盖、旧窗口及页面回调和原输入。见[工作台页面说明](docs/unified-actions.md#工作台页面说明)。
- 普通工作台搜索聚焦复用受管窗口代次、原生输入和统一动作。验证菜单、当前窗口默认组合键、空槽及换库后的输入资格。见[普通工作台聚焦搜索](docs/unified-actions.md#普通工作台聚焦搜索)。
- 搜索快捷键自定义复用原录制控件和同一窗口聚焦动作。验收限定普通偏好域、同窗按键、实际冲突和原生编辑优先，再核重建及应用历史。见[普通工作台聚焦搜索](docs/unified-actions.md#普通工作台聚焦搜索)。
- Core 侧栏切页和普通设置菜单复用本窗的 `nav.tab` 及可用页清单。验证覆盖退役、原草稿和实际目标显示。见[Core 工作台切页](docs/unified-actions.md#core-工作台切页)。
- 普通候选的多文件导入和显式建集合复用原页、原动作及同库批次。分别验证输入能力、仅耐久恢复、替换源拒绝和旧挂载退役。测试描述书只用于固定合成来源，普通库使用原独立槽。见[接续](docs/redesign.md#普通工作台的多文件导入接续状态)。
- 普通候选的收藏离线阅读复用已登记合成抓取与同库原请求。验收搜索最新正文、固定历史版本、缺图、取消和原请求恢复。网络权限、地址资格和真实资料来源另行核验。见[接续](docs/redesign.md#普通工作台的收藏离线阅读接续状态)。
- 普通候选的交付复用已受控测试 Exports 与独立命名板。验收同一工作台的固定原件、派生像素、完整 CSV、原请求核对、碰撞及旧动作。真实路径和系统通用板不参与该候选。见[接续](docs/redesign.md#普通工作台的资源与表格输出接续状态)。
- 普通候选的图片编辑和 OCR 复用原固定版本和耐久请求。在显式隔离数据上验证实际 Vision、源版本引用、动作退役及输出。复制能力只由宿主声明，在命名板验证失败和实际写入。见[普通工作台接续](docs/redesign.md#普通工作台的图片和文字识别接续状态)。
- 普通候选剪贴板复用现有命名合成读取和正式保留。验收同库记录、固定资源、原请求恢复及退出限制，旧会话和后来输入按原身份分别核对。系统剪贴板与文件来源按原授权边界。见[接续](docs/redesign.md#普通工作台的剪贴板保留接续状态)。
- 事项与标签的原子捕获由共享包端口提供。验证使用同一资料库的真实事务、原请求回执和旧格式互拒。极速录入宿主、输入解析和系统提醒另按实际入口验收。见[捕获契约](docs/architecture.md#事项与标签的原子捕获)。
- 正式事项改期沿原统一动作保存计划与截止。历史补偿复用原执行事务，独立核对旧值类型、保持提醒与状态、历史前后显示和原请求兼容。见[计划与截止](docs/architecture.md#一次性事项的计划与截止)。
- 一次性执行提醒复用原事项详情、统一动作和业务历史。原详情中的提醒与优先级共用当前页面和端口票据。隔离验证覆盖同一执行的绝对时间、重复列表项、原输入与恢复和旧格式互拒。系统投递另按平台集成权限与证据验收。见[提醒安排](docs/architecture.md#一次性执行的显式提醒安排)。
- 派生执行的绝对提醒复用原控件和原执行事务，以明确范围内所见执行为目标。保存前后输入仍属同一执行，离开范围后的草稿可用原弃稿动作按提醒作用域单独放弃。见[派生提醒接续](docs/redesign.md#派生执行的绝对提醒)。
- 任务状态由原状态矩阵、首次保存事务与业务历史共用处理。验收明确执行来源、创建时跳过资格、原事实和补偿时间以及旧 OCR 约束。见[单次执行的状态动作](docs/redesign.md#单次执行的状态动作)。
- CoreDataCandidate 与 LocalData 对照复用同一 TaskPersistencePort/TaskStoreCoding 和独立输入预期；只共享值编码，不反向引入 ORM。不同后端的故障注入/并发机制分别记证据，context/协调器不冒称跨进程，系统 SQLite 修复与同规模性能/恢复未验项继续保留。

- 共享正文/表格纯规则优先复用 CoreContracts 的稳定位置、current/fixed 和出现关系；按稳定ID/版本拒绝过期错位、批内身份重用及非法部分操作。UI、格式转换、持久提交、资源可读性/权限及同步合并分别验收，不能据纯值测试标记接入。

- 图片处理基础复用 [ImageEditDefinition](Packages/AreaChainCore/Sources/Domain/ImageEdits.swift) 的固定版本/当前canvas顺序定义与 [CoreImageEditRenderer](AreaChain/Services/CoreImageEditRenderer.swift) 的完整解码和像素渲染；[CoreResourceImageInput](AreaChain/Services/CoreResourceImageInput.swift) 与OCR共享有界读取/SHA，不共用OCR缩放策略。工作台沿原资源预览唯一面板、CoreImageEditSession/Publication/DraftPersistence及统一动作接同渲染入口；默认新版本/独立副本与PNG是用户明确决定。输出沿ImageEditPersistencePort共用resource_outputs，未render草稿沿ImageEditDraftPersistencePort单独CAS；恢复绑定原stamp/previousSavepoint，不能拿新body重算旧输出。限定接线见[图片编辑](docs/architecture.md#固定图片编辑与耐久草稿)。验证范围见[架构](docs/architecture.md#固定图片顺序渲染基础)和[接续证据](docs/redesign.md#固定图片顺序渲染的独立验证)。
- 图片查看复用 [CoreResourceImageDecoder](AreaChain/Services/CoreResourceImageDecoder.swift) 的固定有界raw解码，和 [CoreResourceImageViewport](AreaChain/Features/Content/CoreResourceImageViewport.swift) 的唯一视口；viewer保ImageIO位深/profile并投影EXIF，editor另选sRGB8，不共用保存或编辑操作。Session/Workspace管理取消和固定来源gallery，7统一动作接按钮/本视口键盘手势，原cursor不扩容。见[查看架构](docs/architecture.md#固定图片查看与来源导航)及[组件目录](docs/component-catalog.md#固定资源图片查看)。

- 资源/图片交付复用上述fixed读取、ImageEditDefinition和renderer/encoder，原预览/编辑唯一面板共9统一动作；普通原字节不转码、结果不发布资源、固定引用只复制既有命令。CoreResourceDeliverySession保原UUID/payload/目标，unknown及探测IO/取消不解除保护；只有实证目标冲突可明确停止重试，不覆盖新目标。仅自有QA Exports与命名板、进程内恢复；原生/真实操作与包JPEG身份各自取证，见[交付架构](docs/architecture.md#固定资源与编辑结果交付)、[组件目录](docs/component-catalog.md#固定资源与编辑结果交付)。

- 正文规则与编码继续共用；当前 GRDB 的 DocumentPersistencePort 仅保留事项说明 primitive 写，record 创建/修改必须走 RecordPersistencePort，CoreData2只保留旧正文端口，分别验证后端原子失败/身份根关联；schema提升先用旧候选合成库确认只读拒绝与主/WAL/逻辑原件保持，不隐含迁移授权，身份注册不代表访问资格。
- 事项与记录已发行的固定正文由 ContentRevisionHistory 提供，当前读取、固定只读预览和新增引用沿同一资料库资格。见[固定正文版本](docs/redesign.md#事项和记录的固定正文版本)。
- 统一回收站按[同库六类投影](docs/redesign.md#core-统一回收站)验证，恢复仍核各类型墓碑与原请求事实。
- 事项定义回收与恢复沿同库原请求，原事项页可检查墓碑。执行见证、重复机会及子项归属语义见[事项回收](docs/redesign.md#事项定义回收与恢复)。
- 资源回收与恢复沿原资源事务；分块读取与图片、OCR、交付的来源资格见[资源回收](docs/redesign.md#资源回收与恢复)。
- 普通记录生命周期沿原聚合事务和请求，已回收范围由同库 RecordRecyclingPort 显式读取。普通正文打开、标签成员和反链核对活动资格，审计保留原关联，详情与动作参见[记录回收接续](docs/redesign.md#普通记录的回收与恢复)。

- 一次性事项聚合复用 TaskAggregatePersistencePort/TaskAggregatePreparation 与原 Domain；一致读、创建/双CAS编辑/单执行状态与时间、本地请求结果由临时GRDB同事务实现，UTF8输入绑定、重放/noChange/indeterminate/resolve分别验收。权威readTarget在一次读取事务完成显式目标/全库名称歧义及聚合，查询后仍按原编辑双CAS/执行CAS提交，不扩大为全聚合锁；显示分页与目标读取分开验收。当前 schema24 对旧库只读拒绝保原件，CoreData2不实现新聚合端口；聚合提交完整前后审计，ownedQueue/audit保持private且借出仍永久失格。具体入口与限制见[架构](docs/architecture.md#事项聚合与本地请求结果)和[组件目录](docs/component-catalog.md#共享纯值契约与包验证)，不推导生产权限、跨服务一致性或App运行已通过。

- 普通一次性事项父子复用 TaskHierarchy 与统一请求账本。定义归属单独修订，直接子页从存储读取，原请求重试只核历史后刷新现值。普通完成仍仅修改其执行，见[父子归属](docs/architecture.md#一次性事项父子归属)。
- 显式一次性事项计划日复用 CivilDate、执行计划与记录分页的连接读观察。使用冻结的指定时区解释，核对整页、跨连接游标失效及原引用选择器全库候选。时区转移、跳日和历史回拨由纯值样例与实际 SDK 分开记录。见[计划日查询](docs/architecture.md#一次性事项的显式计划日查询)。
- 重复事项的日期范围同样使用 CivilDate、执行计划和连接读观察。先合并已保护执行，再按实际计划覆盖筛选，未决计划另列，关库重开可用原请求读回事实。由原事项动作明确选定执行，持久层复核原槽、规则应用代次和真实物理基线，在原事务写入。见[重复事项接续](docs/redesign.md#重复事项与有界计划范围接续状态)。
- 重复事项无执行时，使用 [TaskDefinitionContentPort](Packages/AreaChainCore/Sources/ApplicationCore/TaskDefinitionContentPort.swift) 读取定义和共有正文。沿同一事项编辑器、请求账本和历史提交。执行专有操作仍按真实执行资格；固定引用按原版本读取。见[共有内容接续](docs/redesign.md#重复事项的共有内容与执行入口)。
- OCR 追加重复事项使用原 OCR 页文、固定来源和作业绑定，再调用同一事项共有内容事务。原绑定和专属子回执相互核验，界面核对提交后另读当前内容。见[识别结果追加到重复事项](docs/redesign.md#识别结果追加到重复事项)。
- 记录聚合复用 ContentDocument/DocumentEdit，不建第二正文模型；元数据标题可空、必有CivilDate、创建/修改Instant，日期时间在prepare冻结，noChange/重放不推进修改时刻。schema17 沿用 records 与统一 requests 同事务，task/record跨kind同身份须mismatch（resolve不可伪装nil）；引用替换保Block/RelationID，定位只用current/当前可得fixed版本，反链只计当前正文不计请求历史。普通范围拒private旧/新值，CoreData2不支持新端口；边界见[架构](docs/architecture.md#记录聚合与共用结构化正文)。

- 资源复用ObjectRef/ContentVersionRef/RelationRef及全局requests，不把旧AttachmentItem路径当独立资源。ResourcePort受管stage先分块验证/sync，再同事务登记metadata/不可变版本/结果；同bytes新对象共blob，重放先原结果，缺blob逐资源不可用与DB历史损坏分开。64MiB仅inline预算，stream支持更大文件；来源冻结由宿主证据核对，hash不是权限。readContentObject/search使用真实ResourceRead/版本，不能造Doc或把nil inline当空文件；唯一定点CryptoKit/Darwin许可见[项目规则](AGENTS.md)。398/391包与脚本不代替App全链、父回收/清理/私密/云/性能验收，见[资源边界](docs/architecture.md#普通合成资源与受管字节)。

- 捕获来源事实复用ResourceContentVersion.capture，不存权限/SC句柄/窗口正文；piece变换、原scale及输出密度如实记录，插值不当原细节。CapturedImportPort仅已有bytes，当前 schema24 共用 resource_outputs 确认bytes+journal确认后prepared，恢复同header忽略新source、重拍新意图；publish/resolve按原resource request，不接capture器，publication与bytes可用性分开。global身份在IMMEDIATE内复核，旧6只读拒绝保原件，CoreData不支持；437包/231源与App中间轮边界见[捕获包证据](docs/redesign.md#普通合成捕获成果包证据)，不能据包通过推导权限或完整截图平台验收。App沿CoreCaptureSession/原资源页/统一动作接真实journal，合成三模式与interactive仅登记自有opaque窗的单次SCK证据分别见[截图原生验收](docs/redesign.md#截图资源的原生验收)；真实显示器/区域、他窗、生产与其它OS仍未完成。

- 新系统截图候选复用CoreSCKCaptureDirectory/PlatformCaptureProvider与原CoreCaptureWorkspace/Panel，不另建保存模型；显式platform source、冻结目录、logical crop与原采样事实、control host生命周期分别校验。普通testing只mock/硬拒，interactive代码存在不授予真实screen范围；当前未执行系统目录/TCC/采样。后续适用验证与历史见[候选](docs/redesign.md#三模式平台候选尚未真实执行)，不得用旧own-window单次成功外推。

- OCR复用fixed资源读取、DocumentEdit及全局requests：同FD完整校验后有界读取，核心只存作业/页状态/observations与人工修订，不导Vision/AppKit或用OCR文字执行命令。schema6逐页失败保前页、明确resume，按指定fixed source发现而非跨版本历史聚合。bindings保旧完整目标请求/OCR源修订，后修订/新明确输出不覆盖unknown；单Record分源页+fixed引用只准备payload，真实保存走既有aggregate/CAS/resolve。PDF页号不是新增Relation页锚；424/220及FIFO red见[OCR包证据](docs/redesign.md#普通合成ocr结果包证据)，后续App73/导航19、native4+1及CUA范围见[OCR原生验收](docs/redesign.md#普通合成ocr的原生验收)；各层不替代，不借限定样本声称任意质量/云私密/完整流程完成。

- 剪贴板正式保留沿[ClipboardRetentionPort](Packages/AreaChainCore/Sources/ApplicationCore/ClipboardRetentionPort.swift)复用原resource_outputs/ledger保存PNG及明确选择的HTML/RTF原Data；纯文本沿[ClipboardRecordPort](Packages/AreaChainCore/Sources/ApplicationCore/ClipboardRecordPort.swift)同库clipboard_records绑定原UTF8与完整Record创建请求，发布仍走Record聚合。观测独立UUID，同观测多次明确保留可独立对象，原request重试不换源；当前 schema24 对旧库只读拒绝，不迁移。原剪贴板页按宿主实际能力提供 PNG、文字、原格式、富文本和多文件动作，正文/搜索不复制实现，旧创建核对不降当前编辑，清历史不删正式内容/原来源；仅QA命名板普通合成，见[架构](docs/architecture.md#剪贴板纯文本与正式记录)及[接续](docs/redesign.md#剪贴板纯文本正式记录的接续状态)。默认原件＋可编辑记录＋fixed来源已在[rich单元声明范围](docs/redesign.md#剪贴板富文本转换的接续状态)接通，显式原格式归档动作自身仍只保Data、不执行或下载HTML。复杂RTF及更多HTML/RTF结构、真实来源授权、监听、贴回和同步等完整迁移仍未完成；已审简单列表与矩形文字表见[RTF接续](docs/redesign.md#rtf简单列表与矩形表格的接续状态)。

- 富文本默认组合原件+可编辑记录+fixed来源：原[提案/接纳端口](Packages/AreaChainCore/Sources/ApplicationCore/ClipboardRichConversionPort.swift)冻结所有输入及精确ASCII loss IDs，沿 schema11 引入的同库 journal/ledger 预留和反向审计；零loss由原命令自动落accept事实，有损才明确选择，unknown恢复不parse。App Services独占SwiftSoup本地固定vendor/RTF Data adapter，共享值层不导入parser/AppKit。原页/动作/只读预览与正式编辑复用，RTF支持已审单层bullet/decimal与单矩形文字表，列宽等精确loss须明确接纳；复杂/merge/nest/custom等未支持项继续阻断，不能称全部富文本无损；见[架构](docs/architecture.md#剪贴板富文本提案与精确接纳)及[接续](docs/redesign.md#剪贴板富文本转换的接续状态)。

- 普通资料库搜索复用 ContentSearchPort/ContentSearchSnapshot，Task definition与Record按ObjectRef合并自身标题/当前正文，不展开引用目标；同read事务完成准入/扫描，分页只切冻结快照且cursor绑定库/query/locale/snapshot。元数据与可空正文版本分开，metadata-only任务不造正文、不选执行；open必须权威复核版本/位置。partial/cancelled不冒充完整空结果，查询不写库/标签；App复用CoreSearchSession/单结果View，后台取消、job及渲染来源代次分别验证，旧q1不取消q2、UI不消费别的命令；metadata-only与只读预览不造Doc，CoreDocumentLocationReveal按真实祖先clip/visibleRect一次显露，不用sleep或持续回拉。包与原生证据分开，见[原生搜索](docs/redesign.md#当前资料库搜索的原生验收)。入口、匹配与范围见[组件目录](docs/component-catalog.md#共享纯值契约与包验证)和[架构](docs/architecture.md#当前资料库自身文字搜索)；该377/原生搜索单元未验资源，资源名称/备注包扩展由上条另证，App资源全链与收藏/FTS/性能仍后续验收。

- App中的事项/记录结构正文必须复用 CoreDocumentEditorSession/CoreDocumentOperations/CoreDocumentEditor 两消费者链路，不复制单段字符串编辑器或平行diff；保存只走对应聚合，ACK完整校验并保尾部撤销，同对象脏稿按已确认策略拒正文命令。新块/表格/引用动作注册同一BaseAction与声明目录，帮助/补全只投影声明；当前/fixed定位、反链、输入代次、clean ACK刷新/dirty旧CAS及原请求恢复分别验证。真实原生证据见[记录与事项共用正文](docs/redesign.md#记录与事项共用正文的原生验收)，不能借包通过宣称生产、真人IME或强杀恢复。

- 存储规模探索显式选择 `quality_gate.py --profile swift --storage-experiment-scale 10|100|1000|10000|100000`，共享包配置用`--package-configuration debug|release`，engine/journal显式选择（大档与DELETE仅GRDB）；默认不跑，保持原锁/strict resolved/源码身份。种库wall、单次Port、构造器、结果核对分别解释；硬/软预算、未到达与原始失败保留，不以小档替代1万/10万或通过统计选定生产后端。

显式交互QA仍由上述工作流/UI/验证三技能衔接，使用现有 `build.sh qa-compile --qa-interactive` 独立产物与早期会话门禁；普通测试host不能靠flags变成交互，构建不代表启动或安装。仅在已有明确授权且身份/临时路径复核后操作合成库，入口与精确权限见[签名说明](docs/signing.md#验签门禁)，结果见[原生单元记录](docs/redesign.md#显式交互qa事项链路与原生验收)。

- 基础表格 CSV 复用两种正文的插入与提交，并沿固定版本资源读取和既有文件交付。对照验证字面内容、草稿代次、原请求与输出冲突，见 [CSV 交换](docs/architecture.md#基础表格-csv-交换)。

- 手动集合归属复用原集合页、统一动作、集合恢复链和共享森林校验。定向验证覆盖回收端点、分页读取与历史请求的时序；原成员编辑与事项层级是回归消费者。见 [手动集合与请求核对](docs/architecture.md#手动集合与请求核对)。

- [事项优先级](docs/usage.md#隔离-qa-中的事项优先级)沿原事项请求与全库历史。定向核两维组合、定义版本、同定义各执行和正文事实的保留。
- [共享标签](docs/architecture.md#同库标签目录与直接关系)复用名称键、全库请求和历史。定向验证名称及回收边界、五类真实直接关系、搜索投影与原详情往返来源。
- Core 命令管道复用注册表、Binder、全库搜索与事项完成事务。定向验证关注预检先于效果、实际动作实例冻结、查询与写入之间的版本变化、耐久步骤和独立进程发现、原请求核对及两种输入代次。见 [Core 命令管道](docs/architecture.md#core-命令管道)。

- Core 业务历史复用原请求账本、同库写入事务和工作台注册表。验证历史顺序、不能安全撤销时停止、跨连接版本冲突、同请求核对、执行与正文的交错恢复、引用资格和原生文本撤销。见 [同库历史](docs/architecture.md#core-同库业务历史)。

- [Core 待处理](docs/architecture.md#core-待处理)共用计划读取队列、时钟观察和原事项动作。验证冻结时间查询、物理与派生候选合并、跨时区日期截止、续页及挂起读取。原生验收覆盖范围命令、原因标签、原详情往返和单次执行，见[接续证据](docs/redesign.md#core-待处理的三种时间范围)。
- [Core 今日预览](docs/redesign.md#core-今日的昨天与即将预览)共用计划范围与待处理即将查询。验证同页三个区域独立排队、折叠清退、离开再进入和输入代次，覆盖原详情及返回。
- [Core 事项筛选](docs/architecture.md#core-事项共用筛选)共用直接标签、优先级及执行提醒。验证过滤快照、分页、旧行、两连接下的提交前置资格，以及未知请求核对与同一凭据重试。日用受影响入口沿原宿主做独立原生和只读复核。
- [Core 全部事项默认列表](docs/architecture.md#core-全部事项默认列表)沿对象身份分页，复用已有一次性聚合与共有定义详情。验证零及多次执行、规则状态、回收和空页。默认有无提醒只筛一次性执行，重复事项按次筛选复用原计划日期范围。
- [Core 安排](docs/architecture.md#core-安排)沿日历的月范围与共用读取队列，对原计划作日列投影。验证跨月、跳日、时间点、续页和原详情往返。旧甘特跨度及拖改依赖仍在原宿主。见[接续状态](docs/redesign.md#core-安排的月时间轴)。

### 6. 实施

- 沿 `Domain → Services → Features → Theme` 的责任方向修改；目录名不是依赖证明，需沿实际调用链核对。
- 规则、筛选、日期、搜索和事务只保留一个权威入口；页面不能复制第二套判断。
- 共享视觉使用语义令牌和现有基座；不以局部需求重建设计系统。
- 保存成功、通知排程、外部同步和界面反馈分别判断；失败不清除唯一草稿或虚报成功。
- 触及真实钥匙串、系统日历、签名、迁移、删除或外部发布时，先按 `AGENTS.md` 的高风险门禁停下确认。

### 7. 验证与交接

完成相关编辑后：

1. 运行本次影响对应的静态检查、定向测试、脚本测试或构建。App 测试沿本轮唯一结果包确认实际执行。见 [App 测试结果](docs/quality-gates.md#app-测试结果)。
2. UI 变更分别检查行为、焦点/键盘、双语、浅深色、最小窗口和原生宿主；网页截图不能证明 macOS 原生验收。工作台路由变更同时核对[隔离 Core 与原宿主的装配](docs/architecture.md#原生事项的显式-qa-装配)，覆盖有能力、缺能力与程序化越界。库会话变更核对[启停与缓冲世代](docs/architecture.md#普通本地新库候选)；正式启动及未接入口见[普通工作台启动](docs/redesign.md#正式应用的普通工作台启动)。
3. 共享组件或公共契约变化扩大到所有真实消费者。集合成员、固定资源版本、共享请求历史与标题搜索的复核沿[手动集合边界](docs/architecture.md#手动集合与请求核对)。批量恢复证明同时验证集合页与导入批次的整页发布、单读快照及已提交历史。跨模块契约由独立只读子代理（见[指定只读复核入口](#指定只读复核入口)）做只读复核；测试、构建和隔离原生只由 [areachain-verify](.agents/skills/areachain-verify/SKILL.md) 选择并执行。
4. 最终报告区分：已实现、已验证、已安装、已发布、跳过、未运行和残余风险。
5. 更新权威文档和组件目录；不生成重复的计划性规范。

## 完成状态

项目任务只能使用以下状态词：

- **已实现**：代码或文档已修改。
- **已验证**：对应检查已实际运行并通过。
- **部分完成**：有明确缺口，但仍有安全可交付内容。
- **阻塞**：缺少必要授权、环境或失败证据，无法继续宣称完成。
- **已安装/已发布**：只有执行并验证了对应外部动作后才能使用。

“代码存在”“构建成功”“测试目标存在”都不能单独替代运行行为或原生界面证据。

## 路由维护

- 新增项目技能时，同时更新本文件、`AGENTS.md`、`.gitignore`、`scripts/check_workflow.py` 的技能清单、`skill-format` 夹具和对应测试。默认不新增；现有三个已覆盖日常编排、界面和验收。
- 新增共享控件或公共规则时，同时更新 [组件目录](docs/component-catalog.md)、实际调用方测试和必要架构说明。
- 修改验证入口时，保持脚本、技能、README 和质量门禁文档使用同一命令来源；不维护两套互相漂移的门禁。
- 任何路由文件、技能引用或组件目录变更，都要运行 `python3 -B scripts/check_workflow.py`；修改检查器本身还要运行其定向测试。
- **统一动作与搜索架构维护规则**（本条是唯一出处，其他文件只引用）：
  - 新增或修改任何可操作功能、窗口或输入控件时，必须继承对应唯一基类（`BaseAction`、`BaseTextInput`、`BaseWindow`），并在 [统一动作与三大基类架构](docs/unified-actions.md) 与 [共享组件与复用目录](docs/component-catalog.md) 同步登记。
  - 只有路由本身变化（新技能顺序、新复核或验证入口）时才在本文件加段落；普通里程碑不在这里加路由段落。

- 普通链接收藏复用 [BookmarkPersistencePort](Packages/AreaChainCore/Sources/ApplicationCore/BookmarkPersistencePort.swift) 和原请求账本。在合成工作台沿同一收藏页、搜索、正文引用及集合使用当前对象，见[收藏架构](docs/architecture.md#普通链接收藏)。离线版本和原请求沿 [BookmarkOfflinePersistencePort](Packages/AreaChainCore/Sources/ApplicationCore/BookmarkOfflinePersistencePort.swift)，共用正文、资源查看及同库写入。网络适配留在 App，真实联网经独立授权。
- 多文件默认导入复用[FileImportBatchPort](Packages/AreaChainCore/Sources/ApplicationCore/FileImportBatchPort.swift)、原Resource stage/commit/resolve与同库ledger；schema12 引入、当前 schema24 延续的有序成员和完整 child request，成功从原回执投影，跨kind/目标/顺序及反向准入同时守住，精确旧11合成库只读拒保原件。App [FilesReader](AreaChain/Services/CoreClipboardFilesReader.swift)/[FilesSession](AreaChain/Services/CoreClipboardFilesSession.swift) 只QA命名板和已授权ResourceSources，原URL组件先审/流式hash-close/可取消，needsSource惰性同身份重开；新明确导入分新对象，retry只核原请求。原页9动作含cancel-files，累计37动作，取消仅初始观察、不撤耐久成果；默认独立受管副本按读取顺序、不自动集合，显式组合沿同一批次冻结集合与原成员，集合事务复核全部回执后发布。真实来源权限、外链持久授权/生产不由路径或fileURL推导，见[架构](docs/architecture.md#多文件有序导入与原资源事实)。
