# AreaChain 项目协作约定

本文件适用于本仓库，在全局与当前会话约束基础上补充项目事实和验证入口，不扩大操作授权。只检查本次变更相关的约定；改变已有产品边界时先说明并按风险分级处理。

本仓库与个人会话规则冲突时，以本文件和 [技能路由](skill-routing.md) 为准。日常任务不把 `.cursor/plans` 当项目路线：不读取、不写入、不提交该目录；Cursor 若在本地生成草稿，忽略它，不把它当任务清单。不另开总任务执行器或平行于本仓库规则的计划文件。

## 开发技能分层

- **项目级工作流编排**：[areachain-workflow](.agents/skills/areachain-workflow/SKILL.md) 负责冷启动定界、上下文加载、复用检索、技能衔接和交付交接；不替代实现或验收技能。
- **项目级原生界面**：[areachain-ui](.agents/skills/areachain-ui/SKILL.md) 负责本仓库的双语、Daybook 样式、原生输入和窗口契约应用。
- **项目级验证**：[areachain-verify](.agents/skills/areachain-verify/SKILL.md) 根据改动范围选择项目测试、构建和隔离验收，并报告真实证据与缺口。
- 本仓库已具备完整项目技能与门禁，日常任务直接由上述三个项目技能闭环，无需重复叠加个人级通用技能 `areasong-development`。本文件和原有项目文档保留具体事实；[技能路由](skill-routing.md) 负责复杂任务的选择顺序，[共享组件与复用目录](docs/component-catalog.md) 负责可复用入口索引。
- 按当前会话实际发现的技能使用；项目技能缺失时说明并按现有文档/脚本完成允许部分，不自动安装或冒充调用。仅项目专用技能目录纳入版本管理，其他 `.agents` 本地状态继续忽略。仓库只维护上述三个项目技能，不为 Domain、发行、安装或诊断再拆技能。

## 按任务读取上下文

- 涉及多模块协作、新增公共组件或技能衔接时读 [技能路由](skill-routing.md)；局部单点任务可直接按本文件执行。新增控件、公共规则或界面时再读 [共享组件与复用目录](docs/component-catalog.md)，并沿实际调用方核对，不只按名称猜测。
- 入口、环境要求和命令见 [README.md](README.md)；产品定位、功能与边界见 [docs/features.md](docs/features.md)。
- 涉及整体重构、继续重构讨论或接续重构任务时，先读 [重构接续入口与当前状态](docs/redesign.md#接续入口与当前状态)，再按任务阅读已确认方向、对应设计与未决事项；该草案区分目标和现状，不代替当前授权或质量门禁。
- 新增或修改任何可操作功能、页面或窗口时，先读 [统一动作设计](docs/unified-actions.md)。
- 界面、快捷键和保存行为见 [docs/usage.md](docs/usage.md)；分层、数据与隔离验收见 [docs/architecture.md](docs/architecture.md)。
- 质量门禁、覆盖缺口、工程环境、恢复演练与诊断方法见 [docs/quality-gates.md](docs/quality-gates.md)，发行准备见 [docs/signing.md](docs/signing.md)；通用标准由全局规则按需引用，项目手册只保存本项目证据、入口和缺口。
- 触及构建、签名、安装或系统解锁时先读 [docs/signing.md](docs/signing.md)。不要把安装、启动或真实认证当作普通检查的隐含步骤。
- 文档与实现有差异时先核对相关代码和测试，说明现状与目标；不凭单一旧说明扩大权限或修改无关行为。

### 白话请求默认行为

- 用户不需要在对话中提供技能名、文件路径或额外的“冷启动/复用”提示词；只要当前工作目录是本仓库，代理就应自行读取本节规定的项目入口。
- 当用户用白话说“读取当前项目”“看看任务页”“调整这个页面”或“新增一个类似的功能”时，代理先根据请求定位相关 Feature、Domain、Services、Theme 和测试，再建立最小影响/复用表；不要要求用户先把路径或流程翻译成技术术语。
- 只有在多个候选入口会导致不同实现范围、权限边界或不可逆影响时，才向用户提出澄清；普通的代码定位、组件检索和技能衔接由代理自行完成。
- 用户未要求实现时只阅读并报告现状；用户明确要求修改时，沿同一冷启动、复用和验证闭环继续执行。

## 新任务闭环

- **新功能硬性约束**（细则唯一出处见 [统一动作设计的规则一节](docs/unified-actions.md#新功能必须满足的规则)）：任何可操作功能都要接入统一动作、能从统一搜索框执行；可见文案中英双语；界面只用 Daybook 令牌与自研组件；同一功能只保留一个页面或入口；界面不显示实现层说明。
- 修改前先判断任务类型，检查工作区状态并完成复用检索（新增公共控件、领域规则或跨模块状态时列出简短影响/复用表；局部修改一句话说明复用入口即可）；没有完成复用检索，不先新增控件、领域规则、保存入口或平行状态。
- 实施沿现有 `Domain → Services → Features → Theme` 责任方向进行；任务、手记、搜索、菜单栏和独立窗口的外观可以复用，提交、快捷键、隐私和草稿语义必须分别核对。
- 修改后按影响选择验证：默认运行 `python3 -B scripts/quality_gate.py`，Swift 改动加 `--profile swift`——门禁按改动推导定向测试（改什么测什么），分前台轮／后台轮走隔离 QA；全量 `--profile full` 只在用 `--single` 替换日常应用之前或用户明确要求时运行，不作为每批或每个检查点的默认动作；核心文件与整次推导超上限时收敛到同名测试＋冒烟集，已知既有失败按 `scripts/known_test_failures.json` 单列；规则/技能/文档仍需 `python3 -B scripts/check_workflow.py`，Swift/UI 交给项目验收技能选择定向测试和构建。共享契约或跨模块行为变化走独立只读复核入口：Claude Code `verifier` 子代理或当前环境的独立只读子代理（见[指定只读复核入口](skill-routing.md#指定只读复核入口)）做只读核对，测试、构建和隔离原生交给 [areachain-verify](.agents/skills/areachain-verify/SKILL.md)。
- 交付时明确区分已实现、已验证、已安装、已发布、跳过、未运行和残余风险；旧测试结果、代码存在或构建成功不能单独宣称完成。
- 新增或改变公共组件、路由、技能或验证入口时，必须同步维护 [技能路由](skill-routing.md)、[组件目录](docs/component-catalog.md)、相关文档和检查脚本测试。

## 代码质量与安全默认门禁

- 注释解释原因、不变量、平台限制或安全边界，不重复代码；不写批次、检查点、阶段或文档章节编号，由 `check_workflow.py` 的 progress-notes 守住；`TODO`/`FIXME`/静态检查豁免必须有可追踪原因。
- 质量、安全和性能的统一入口是 [质量门禁](docs/quality-gates.md)；不要为单个任务复制一套私有检查脚本或把警告写成通过。
- 涉及用户正文、附件、密码、令牌、钥匙串、外部响应或通知内容时，先检查日志和测试产物是否泄露；疑似高置信秘密必须阻断。
- 性能数字必须关联数据规模、环境、冷/热状态和测量方法；没有基线时报告未建立，不猜测产品预算。

## 技术与分层

- 这是原生 macOS 应用，使用 SwiftUI、AppKit 和 SwiftData，不是 Web 前端。界面技能与验证工具须适配原生平台，网页截图不能证明原生界面已通过验收。
- [AreaChain/Domain](AreaChain/Domain) 放领域模型与规则，不引入 SwiftUI/AppKit；模型可使用 SwiftData。系统 IO、持久化和平台集成在 [AreaChain/Services](AreaChain/Services)，界面组合在 [AreaChain/Features](AreaChain/Features)，共享视觉在 [AreaChain/Theme](AreaChain/Theme)。
- 复用已有领域规则、仓储及变更入口，不在多个页面复制解析、过滤和保存逻辑。不要为了新增一个实现建立额外接口或框架。
- Xcode 使用文件系统同步组；常规新增 Swift 文件放入对应源码或测试目录，不因添加文件而机械改写工程配置。App 仍由 `AreaChain.xcodeproj` 管理；仓库根无 `Package.swift` / `buildServer.json`，共享纯值契约包的 manifest 位于 `Packages/AreaChainCore/Package.swift`，LSP（`sourcekit-lsp`）报出的跨文件 `Cannot find X in scope` 属缺少工程上下文的误报，不要为此修改代码，编译结果以 `./scripts/build.sh` 或 `quality_gate.py` 为准。

- [共享包](Packages/AreaChainCore/Package.swift) 当前有 `CoreContracts`、依赖它的 `Domain`、依赖两者的 `ApplicationCore`，以及依赖三层与固定 GRDB 的 `LocalData`、旧 Task/Document 有限对照 `CoreDataCandidate`、共用非产品 `TaskStoreCoding` 和 `AreaChainCoreTests`；同一 App 的显式交互 QA 分支已接共享事项/记录聚合、共用结构正文、当前库自身文字搜索及普通手动集合，非 Debug 正式应用启动只装配现有受管普通新库与工作台，尚无独立工作台身份的 Debug 禁止接触正式来源，旧资料库及日用启用仍须各自验证；工程部署下限为 macOS 15，跨版本运行仍需各自证据；CoreContracts 仅可导入 Foundation，Domain 仅可导入 Foundation/CoreContracts，ApplicationCore 仅可导入 Foundation/CoreContracts/Domain，不放数据库、UI、网络或安全运行时。LocalData 仅可导入 Foundation/CoreContracts/Domain/ApplicationCore/TaskStoreCoding/GRDB；[LocalData/ResourceByteStore.swift](Packages/AreaChainCore/Sources/LocalData/ResourceByteStore.swift) 可额外导入 CryptoKit/Darwin，用于普通受管字节的 SHA-256 完整性、去重与受控文件 IO。[LocalData/RecurrenceOccurrenceIdentity.swift](Packages/AreaChainCore/Sources/LocalData/RecurrenceOccurrenceIdentity.swift) 只额外导入 CryptoKit，使用标准 SHA-256 生成版本固定的重复执行命名 UUID，完整槽键仍由资料库核对。[LocalData/ManagedStoreFiles.swift](Packages/AreaChainCore/Sources/LocalData/ManagedStoreFiles.swift) 仅额外允许 Darwin，用于目录描述符、锁、同步和独占发布。[LocalData/OrdinaryStoreOpening.swift](Packages/AreaChainCore/Sources/LocalData/OrdinaryStoreOpening.swift) 仅额外允许 SQLite3，用于查询实际主库连接只读状态；CoreDataCandidate 仅可导入 Foundation/CoreData/SQLite3/CoreContracts/Domain/ApplicationCore/TaskStoreCoding，数据库和 ORM 对象不向上层暴露；SQLite3 仅供候选只读 journal 模式准入观察，不作为 Core Data 内部版本/写连接证据。非产品 TaskStoreCoding 仅可导入 Foundation/CoreContracts/Domain/ApplicationCore，共用既有编码，低层不反向依赖编码或候选；`Package.resolved` 纳入源码与 Git，最终门禁使用 `--force-resolved-versions`，初次依赖解析与最终验收分开。 macOS 专用 `TaskStoreProcessProbe` 仅是隔离 XCTest 辅助进程，不是共享库依赖或 App；共享库及编码层禁止引用 Process/NSTask，探针须原锁严格构建、固定 scratch 定位，不能把辅助进程退出当测试通过。包变更由 `quality_gate.py --profile swift` 发现并运行 SwiftPM 测试及类型编译反例，复用 `build/.build.lock` 和源码身份核对；仅包变更不启动 App 构建或原生测试，混合变更分别验证。声明的多平台下限不代表各端 SDK 编译或设备验收已通过。

事项与记录聚合的当前边界见[架构](docs/architecture.md#记录聚合与共用结构化正文)：ApplicationCore 声明窄端口与领域准备，临时 GRDB 以 [TaskStoreSchema](Packages/AreaChainCore/Sources/LocalData/TaskStoreSchema.swift) 为当前格式准入权威，将收藏及聚合元数据、正文/资源版本、OCR作业结果、集合及其父子归属、事项定义父子归属、执行修订历史与请求事实同库事务保存；task/record/resource/ocr/collection/taskParent/bookmark/bookmarkOffline/collectionParent 共用 requests 身份，错 kind 的 commit/resolve 明确 mismatch。GRDB 旧 DocumentPort 记录创建/修改均 metadataRequired 拒绝，不猜元数据；CoreData 仍 schema2，不支持 Record/Resource/OCR/Collection/Bookmark、聚合及新对象投影端口。普通合成范围拒绝私密旧值/提议，不构成授权或加密实现；资源stage不等于发布，受管字节先校验/同步再登记，缺字节只在逐资源打开报不可用，DB元数据/历史损坏仍拒准入。64MiB仅内联预算，分块入口不以此限制资源总大小；资源App全链另行验收，见[资源边界](docs/architecture.md#普通合成资源与受管字节)。OCR结果基础边界见[架构](docs/architecture.md#普通合成ocr作业与固定版本读取)：固定源同FD有界读取、逐页状态/人工修订及不可覆盖的目标请求关联，不自动写入目标、不以读取句柄充当生产授权；后续原生限定证据见[OCR验收](docs/redesign.md#普通合成ocr的原生验收)，明确输出才绑定/提交原目标请求。捕获成果准备只在受管bytes与完整request journal确认耐久后返回prepared，同header恢复忽略新source、重拍须新身份；publication不是当前字节可读性凭据，见[捕获包边界](docs/architecture.md#捕获成果的耐久准备与发布)。旧格式只读拒绝保留，不迁移真实库，也不自动安装或发行。

截图三模式默认使用自绘合成。普通 testing 候选仅在显式注入源时采样，无平台目录、真实窗口登记或权限探测。交互 QA 的既有实机证据仅覆盖当时登记的自建不透明窗口；`currentProcess` 不构成单窗授权，普通 testing 拒绝登记。真实显示器、区域和其他窗口留待明确授权后验证，不能从合成帧、来源 ID 或包测试推断。成果保存和恢复沿 CapturedImportPort 原请求记录，见[原生验收](docs/redesign.md#截图资源的原生验收)与[普通候选](docs/redesign.md#普通工作台的合成截图接续状态)。

图片编辑复用固定版本ImageEditDefinition/完整解码renderer，默认保存同Resource新版本、另存新对象、无损PNG保透明；命令样文字只作像素输入。当前 GRDB 格式的 resource_outputs 共用 capture/imageEdit/clipboard/fileImport 四类与原resource request ledger，image_drafts保存完整基线/操作历史/raw字段/命令数据，详见[图片编辑](docs/architecture.md#固定图片编辑与耐久草稿)。真实interactive QA只允许自身Bundle及Info匹配的固定Support会话根；默认descriptor与Store共用LocalData位置规则，普通temporaryRoot限制仍在，不接受调用方任意base或放行bool，见[隔离验收](docs/architecture.md#隔离验收与真实启用门禁)。旧tmp和缺前像的中间格式不迁移/填假值，合成资料不等于生产授权。

富文本转换仍限普通合成QA：原件先沿ClipboardRetentionPort耐久保存，ClipboardRichConversionPort 沿用 schema11 引入的 clipboard_conversions冻结结果、具体损失/阻断及完整Record请求，精确接纳后才发布，零loss由原命令自动落接纳事实。当前 GRDB 格式对旧库只读拒绝，不做真实迁移。HTML解析仅App Services使用固定本地vendor SwiftSoup，禁止系统HTML importer/WebKit/URL读取；RTF 先做有界 token 审查，声明范围内支持简单列表和矩形文字表格，未支持结构明确阻断。原件/Record结果分开，恢复不再次parse，不用旧创建回执覆盖当前正文，见[转换架构](docs/architecture.md#剪贴板富文本提案与精确接纳)。第三方来源、两处只读诊断补丁及校验见[依赖说明](docs/quality-gates.md#固定的本地第三方解析依赖)，不放宽共享值层import边界。

手动集合与已保存请求核对沿 [CollectionPersistencePort](Packages/AreaChainCore/Sources/ApplicationCore/CollectionPersistencePort.swift)，仅显式隔离 QA 装配。成员引用同库原事项、记录、资源或收藏，回收保墓碑和成员，恢复沿集合原身份并证明跨过已观察的墓碑。新进程只读原请求后单独读取当前值，未落盘意图仍限原进程。归属沿 CollectionParentPersistencePort 复用原集合页和请求账本，回收保留层级。当前 GRDB 格式拒绝旧库，见[架构](docs/architecture.md#手动集合与请求核对)。

## 原生界面任务的技能协作

- `ui-ux-pro-max` 的规则以网页和触屏为主，只在新界面、视觉重塑或可访问性/复杂交互有未决问题时使用：局部问题做聚焦检索，实现建议按 `swiftui` 检索，返回结果仍需核对 macOS 适用性，不能因 iOS 或网页建议就重写现有 AppKit 输入、焦点或窗口管理。文案、间距、令牌替换和已知原因的焦点修复直接按 Daybook 令牌与现有组件实施，不必检索。
- 需要新 UI 或视觉重塑时，适用的 `frontend-design` 以本项目已有风格为约束，与 UI/UX 检查共用同一方案；调整文案、间距或局部交互不自动重建全应用设计系统。
- 浏览器技能只用于实际 Web/Electron 任务或对应外部网页；本应用界面的验收走下文原生验证入口。缺少某个 REPL、MCP 或设计工具时说明缺口，不改工程技术栈、全局开关或签名来迁就工具。

## 语言与界面一致性

- 已支持英文 `en` 与简体中文 `zh-Hans`。可见文案维护在 [Localizable.xcstrings](AreaChain/Resources/Localizable.xcstrings)，遵循 [L10n.swift](AreaChain/Domain/L10n.swift) 和 [AppPreferences.swift](AreaChain/Services/AppPreferences.swift) 的语言选择与格式化方式；机器字段、稳定标识和用户正文不随翻译改变。
- 新增或修改文案时同时核对两种语言，以及相关提示、错误、占位符和可访问性标签；检查格式参数和长文本布局。语言资源已有无关缺口时单独说明，不顺手全量重写。
- 复用 [DaybookPalette.swift](AreaChain/Theme/DaybookPalette.swift)、[DaybookMetrics.swift](AreaChain/Theme/DaybookMetrics.swift)、[DaybookTokens.swift](AreaChain/Theme/DaybookTokens.swift) 中的语义色、尺寸、字号、圆角、间距令牌与已有共享组件。菜单栏、工作台与手记小窗共用同一套令牌与外观；工作台只在 [WorkspaceLayout.swift](AreaChain/Theme/WorkspaceLayout.swift) 保留页头、侧栏与内容宽度等布局尺寸，并用 `workspaceEmbedded` 环境值表达"有无侧栏/页头"这类能力差异，不得用它切换颜色、字体或尺寸。
- 受影响界面检查中英文、浅深色、正常与最小支持窗口；共享组件覆盖其相关宿主。动效遵守系统减弱动态效果，操作保留键盘、焦点、输入法组合文本和撤销能力。
- 输入外壳统一用 `DaybookInputShell`（composer / search / editor 三种 kind，尺寸可用 configure 重载，颜色不可），正文控件复用现有 `DaybookTextField`、`DaybookTextEditor`、`SyntaxTextField`、`SyntaxTextEditor`。新增、搜索、标题编辑和手记保存有各自语义，不以统一外观为由改变 Return、⌘Return、Esc 或失焦行为。

## 输入输出与数据约定

- 新功能沿输入、解析/校验、领域规则、仓储/事务、展示与反馈追踪；新增字段、状态或筛选条件只检查真实受影响的列表、详情、搜索、导入导出及系统集成。
- 复用 [NaturalLanguageParser.swift](AreaChain/Domain/NaturalLanguageParser.swift)、[TagSyntax.swift](AreaChain/Domain/TagSyntax.swift) 与现有标签解析入口。剪贴板捕获保留原文、只解析标签，与普通任务输入不同；搜索不能创建标签。这些是产品约定，不是待统一消除的差异。
- 日期键遵循 [DayKey.swift](AreaChain/Domain/DayKey.swift) 的民事日期语义；快照日期遵循 [ExportDates.swift](AreaChain/Domain/ExportDates.swift) 的编码与旧格式兼容。不要把本地日期、提醒时刻和时间戳互相替换。
- 保存复用 [ModelChanges.swift](AreaChain/Services/ModelChanges.swift) 的事务与失败处理；只有保存成功才发布变更。失败不能清掉唯一草稿或虚报保存成功；本地保存、通知排程和日历同步分开判断结果。
- 模型、软删除、子任务及附件归属、快照兼容和隐私投影遵守架构文档；相关语义变化交给独立只读子代理（见[指定只读复核入口](skill-routing.md#指定只读复核入口)）做只读复核，不直接操作真实用户库来验证。

## 按影响选择验证

- 并发构建/测试默认沿原 `build/.build.lock` 等待最多 900 秒，取得锁后核对源码变化再继续；超时报告未完成，只有当前任务明确要求非等待时才立即退出。源码身份、运行后复核及历史记录边界统一见[并发构建与测试](docs/quality-gates.md#并发构建与测试)。
- 仅改文档、协作规则、技能或组件目录：检查差异、引用路径、规则冲突与适用场景，运行 `python3 -B scripts/check_workflow.py`（含技能格式），不因此运行整套应用或安装流程。
- 文档/技能引用、Domain 显式 UI 导入或项目技能共享边界受影响时，运行 `python3 -B scripts/check_workflow.py`；修改该检查器时运行其定向测试及 `scripts/tests` 回归。该脚本不读取个人配置、不启动应用，也不证明完整依赖图、技能发现或远端 CI 通过，详见[质量门禁的检查器范围](docs/quality-gates.md#检查器的范围与边界)。
- Swift 变更：先选相关测试，按真实调用方补充，不因改了共享层就默认跑整层或全量；需要编译验证时运行 `./scripts/build.sh`。此命令只构建并验签 Debug，不安装、不启动，也不替代运行验收。
- 定向测试默认走门禁推导；需要手动指定时用 `python3 -B scripts/quality_gate.py --profile swift --only-testing AreaChainTests/DayBoardLogicTests`（自动分前台／后台轮、走隔离 QA）。全量回归用 `--profile full`，只在替换日常应用之前或用户明确要求时运行，前台轮期间需离开电脑。直接 `./scripts/build.sh test` 使用与日用应用同一标识的开发宿主，不作为原生测试的验收结果。普通测试不得启用真实钥匙串授权。
- 构建、签名或应用管理脚本变更：运行 `python3 -B -m unittest discover -s scripts/tests -v`，Shell 脚本另做语法检查。这些隔离测试不代替真实安装、系统认证或恢复验收。
- 样式与交互分别选择 [AreaChainTests/Theme](AreaChainTests/Theme) 和 [AreaChainTests/Features](AreaChainTests/Features) 的相关测试，例如 `DaybookTokenTests`、`WorkspaceLayoutTests`、`WorkspaceRenderingTests`、`InputSyntaxInteractionTests`；不能只做编译就宣布界面通过。
- 原生窗口验证先读 [架构文档的隔离验收说明](docs/architecture.md#隔离验收与真实启用门禁)，采用独立 QA 标识、隔离构建目录和内存/临时数据，保持测试串行。`build.sh qa` 默认开启前台守护（用户空闲 5 秒以上时把 QA 应用切回前台，不用人去点测试窗口）；只选中后台套件时自动关闭，也可用 `--no-keep-front` 关闭。焦点敏感测试期间不要同时操纵其他窗口；截图查看与交互执行分开，不能用跳过焦点断言消除失败。
- 最终列出实际运行的检查和未覆盖项；相关编辑后重跑受影响检查，不把旧结果作为新改动的通过证据。

## 系统集成与交付边界

- 涉及私密锁、签名身份、钥匙串权限的变更，真实数据转换或真实钥匙串/系统日历写入，须按高风险边界先确认；普通验证使用合成数据和隔离环境，不读取真实手记、附件或凭据来凑测试材料。
- `./scripts/build.sh release` 只生成并验签候选包，不自动运行测试，不表示完成公证或发布。安装、卸载、启动、Apple 端签名资源写入均不是代码修改的默认后续动作。
- `scripts/install.sh`、`scripts/uninstall.sh` 和 `--allow-provisioning` 的使用须符合本次明确授权；不能把 `--yes` 当作绕过用户确认的办法。应用本体回退与数据备份不是同一件事，完整门禁以签名文档为准。
- 未经明确授权不修改个人签名配置；个人签名配置、构建产物、真实数据和验收凭据不提交。项目无云端账号，设置里的 iCloud 只说明本版本不同步；新增功能不能据此假设云同步已实现。
