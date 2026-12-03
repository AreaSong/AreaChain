# 架构与目录

本页说明分层、数据模型、关键算法、保存与同步、私密锁与隔离验收、窗口路由。各共享组件与统一搜索入口的位置与要点见[组件目录](component-catalog.md)。

## 仓库根目录

```text
AreaChain.xcodeproj
AreaChain/                 应用 target 主源码
AreaChainTests/            测试 target：Domain、Services、Features、Theme 与 E2E
Packages/AreaChainCore/    SwiftPM 共享核心与临时持久候选；原生接入独立验收
scripts/                   本机 Debug 编译、安装与测试脚本
docs/                      产品、架构、功能与用法文档
skill-routing.md           项目级技能选择与交付闭环
.agents/skills/            可共享的 AreaChain 项目技能
README.md                  项目快速入门
.gitignore
```

> **注意**：禁止将 `build/`、`DerivedData/`、`xcuserdata` 提交到仓库。

## 共享核心的当前边界

[AreaChainCore](../Packages/AreaChainCore/Package.swift) 当前包含 `CoreContracts`、仅依赖它的 `Domain`、依赖这两者的 `ApplicationCore`、依赖三层及固定 GRDB 的 `LocalData`、旧 Task/Document 有限对照的 `CoreDataCandidate` library target、非产品 `TaskStoreCoding` 及 `AreaChainCoreTests`。CoreContracts 提供强类型身份、资料库绑定引用、修订/版本选择、ExpectedState 与基本结果值；Domain 提供事项定义、稳定执行身份、当前执行状态转换、独立计划/截止/绝对提醒及显式适用性/冻结去重规则；本轮新增独立的事项/执行单父无环层级与整组完成候选值计算。前三层不实现具体仓储、访问资格、数据库事务、加密或同步；LocalData 的 SQLite/GRDB 支持临时目录和下文的普通本地库候选，现有日用 SwiftData 装配仍在使用。CoreContracts 源码仅导入 Foundation，Domain 仅导入 Foundation/CoreContracts，ApplicationCore 仅导入 Foundation/CoreContracts/Domain，类型和 UUID 不构成安全授权。整组规则只消费调用方声明的同库活执行闭合快照：冻结根及后代，不完整或未知覆盖直接拒绝，已完成/跳过/取消逐项保留，变更项复用单项完成规则。它不证明来源完整、访问资格或持久原子性。ApplicationCore 既有完成动作层包含单项/整组完成的声明、类型化草稿和纯准备：使用真实 Domain 规则计算预览，保留显式目标、覆盖及完整基线，定义候选以完整绑定快照判断唯一并核对候选一致性；本轮公共命令词法/解析、声明驱动参数与管道端口预检及 TextCommandPreparer 接入这两个动作的纯准备；命令只返回搜索、帮助、准备预览或结构化错误，当前完成预览输出不能绑定为下一步执行目标，且尚无管道运行器。既有完成准备的按钮等价由测试夹具验证；本轮另增加下文的窄聚合端口及临时 GRDB 提交，不等于完整动作接纳、授权、认证或系统副作用。显式交互 QA 已接下文的窄事项原生链路并取得本机证据，生产运行路径仍未替换。后续一次性整组的持久提交与撤销见[一次性事项整组完成](#一次性事项整组完成)。其余动作文本绑定、完整命令交互及动作提交运行时、重复规则生成和统计见[重构设计](redesign.md#共享核心接口草案)；本轮不改生产动作目录或现有 App 的父子完成行为；旧 `SwiftDataTaskRepository.completeTodo` 仍会级联完成子项，尚未接入新 Domain。

LocalData 的 `TemporaryTaskStore` 实现 ApplicationCore 的 `TaskPersistencePort`，公开临时构造仅接受已存在的系统临时子目录；另仅实际interactive QA自身固定Support会话通过共享位置准入（见隔离验收），不接受任意base，数据库句柄不在端口暴露。Domain 快照重建复用单项纯转换判据校验完整事实序列与终态，不重放历史命令读取状态；LocalData 编码当前状态、时间及事实，通过 Domain 修改后在本地事务中保存。已有库先只读检查 FK；执行读取同事务验证 scope 与可解码父定义，受控写审计或完整回退核对关系，损坏关系拒绝且不自动修补；实验规模证据见重构接续记录，生产规模门槛仍未完成。旧 TaskPersistencePort 不提供聚合请求去重；新增本地请求结果见下文，仍不是生产装配、授权/加密、Outbox、同步或资源文件原子协议，临时库结果不能当作 U02 全部选型门槛通过。

共享 Domain 的 ContentDocument 同时描述记录正文与事项说明，使用稳定 BlockID、表格块内 row/column ID 及 CoreContracts 位置/引用值。当前是平铺正文与至少1×1的纯文字表格，资源/对象引用仅在块级；owner.kind 是描述，不证明真实对象存在、类型或访问资格。纯编辑按 owner/ContentRevision 校验并返回完整合法新值，批内身份删后重用拒绝；正文及公开文字编辑载荷比较按 UTF-8 字面值，移动保身份，整正文复制显式新结构/出现ID及 object/block/cell 位置映射，current/fixed 目标保留。纯规则不执行 IO；DocumentPersistencePort 已将相同正文模型/编辑规则接入两个临时后端，未接现有 App 模型、编辑器、Markdown/CSV、权限或同步合并。

CoreDataCandidate 为旧 Task/Document 端口的临时 SQLite-backed 有限对照，保持 schema2，不支持新 Record/聚合/ObjectDoc 端口，Core Data 上下文/ORM 对象保留在模块内部。两个候选共用非产品 TaskStoreCoding，原 StoredTaskValues/StoredTiming 原样移动并由 package 薄门面封装；ApplicationCore/Domain 不反向依赖编码或具体后端。Core Data 的独立 context/协调器、NS 验证与乐观锁须按实际证据解释，不把旧 GRDB 的跨进程/故障证据转移给它，也不从测试宿主已有系统 SQLite 链接推断其私有存储连接的版本、配置或补丁。

正文临时持久化共用 DocumentPersistencePort/TaskStoreCoding，而不复制第二套编辑规则。原正文持久基线为 schema2 仅新建（CoreData 仍保持该格式，GRDB 自 schema4 扩展记录元数据，当前为 schema24）：私有 ObjectRoot 只登记 task/record，维持资料库+ObjectID 的身份边界；taskDescription 必须归属已有 Task/root，该旧格式的 record 只有根与正文；新 schema4 必须有真实记录元数据，不能由旧正文反推。根注册不是权限模型。旧 schema 1 以真实旧格式合成库和 live WAL 验证只读拒绝及原件保留，不迁移/重建。已有 Task/root 而无 description 合法返回 nil；record 根丢正文、根丢 Task、正文丢根或 owner 索引/载荷不一致拒绝为损坏，不隐式修补。全局根键/关联/正文扫描与解码仍有规模成本，实验结果不代替生产目标验证。引用值保存也不证明目标资源存在、可读或已保留；当前正文不构成版本历史/完整备份或同步格式。

`TaskStoreProcessProbe` 是 macOS 主机条件加入的专用测试 executable，共享库不依赖它。唯一包门禁预构建后，XCTest 通过同构建目录的精确 executable 启动隔离子进程，以 JSON/PID/阶段握手控制 CAS、忙锁、提交后和事务内终止；Process 控制只存在于测试/探针边界，进程终止不证明断电耐久或系统 SQLite 已修复。

存储探索只通过唯一包门禁显式opt-in，默认不运行。现有probe独立子进程逐条走真实Port，阶段JSONL与源/设备/构建配置关联，180s硬限回收后才清理。种库、操作、构造器与核对范围分开；Core Data DELETE仅内部不兼容诊断，public仍WAL。GRDB显式3000 profile的Release1万两模式完整，10万分别CAS busy失败与180s硬限；具体证据见重构接续，CoreData大档/生产性能与最终选型未验证。

CoreData候选对已有文件先以SDK SQLite3只读连接观察持久journal mode并拒错模式，再做只读model/库scope准入；不能先用请求mode写打开再验证。该观察不访问Core Data私有表，也不是其内部引擎版本/写连接证据。

LocalData完整正文验证用精确LEFT JOIN批取父Task，保留每Doc/父载荷验证和缺父/重复结果拒绝。临时候选受控写在私有串行连接的IMMEDIATE事务内核对data_version、total_changes、schema/config；已有完整审计记录精确匹配、固定SQL/行数且无trigger/未知对象时，采用目标后验。首次或外部变化执行完整前审计；失去资格执行完整前后审计。记录使用事务内stamp，仅COMMIT成功后仍在queue内封存，失败/关闭清除。测试借出queue可触达native句柄，因此一次借出永久回退完整审计；total_changes不覆盖native blob写，不能单独证明健康。main/temp trigger回退，未知TEMP表/视图或ATTACH直接拒绝。读不生成审计记录，保留原canonical验证并检查namespace；没有普通read跨操作缓存。该证明只适用于候选封闭连接的固定SQLite操作，不覆盖任意文件/VFS/进程内native注入。CoreData普通context观察与实现未改。LocalData另提供package只读连接设置值快照，固定PRAGMA不借句柄、不提供SQL参数/回调、不封印审计；Probe以此核请求与实际A/B。

包验证复用[唯一质量入口](quality-gates.md#共享包检查)，在 `build/AreaChainCore` 构建、使用原 `build/.build.lock` 串行，记录申请前、锁后及执行后的源码摘要；包内合成测试与编译反例不能替代 App、磁盘、密码、同步或真实系统验收。

### 普通本地新库候选

[OrdinaryLocalLibrary](../Packages/AreaChainCore/Sources/LocalData/OrdinaryLocalLibrary.swift) 提供明确的创建和仅重开入口，沿同一 `TemporaryTaskStore` 存储、schema24 和现有应用端口。App 的 [OrdinaryLocalWorkspaceLocation](../AreaChain/Services/OrdinaryLocalWorkspaceLocation.swift) 只在应用运行身份下推导自身沙盒 Application Support 内的固定候选位置。项目当前日用入口仍走原 SwiftData。原临时入口、QA 描述符和位置准入继续沿原路径。

创建按明确的 LibraryID 在固定父目录独占准备私有目录。中断后只恢复同一身份、形状受支持的准备目录。先持久化数据库和受管字节目录，检查点后关闭 SQLite，同步文件及目录，再加就绪标记、独占重命名发布和同步父目录。准备残留和不识别的内容保留；仅重开所见缺失、错误身份或格式明确报错。重复创建已发布身份也沿该库的重开校验。

[OrdinaryStoreOpening](../Packages/AreaChainCore/Sources/LocalData/OrdinaryStoreOpening.swift) 在锁定的资料库目录内核对数据库、资源目录和就绪标记身份。先只读验证 SQLite URI 实际指向同一主文件，再用编码后的 URI `mode=rw` 进入 writer，缺主文件不会创建。用 SQLite3 查询 main 连接实际只读状态，拒绝驱动静默降级。SQLite 活连接期间只取文件身份元数据，避免打开关闭同 inode 的外部描述符影响进程级锁。只读 immutable 预审无 WAL 帧时完整校验；存在 WAL 时只预审主文件中的固定格式与库标识，writer 在真实 WAL 视图再审计，包括当前事项与执行载荷。已识别库通过身份预审后，SQLite 的 WAL 恢复或关闭可整理物理文件；逻辑坏库仍拒绝。写连接沿原 WAL 模式与 FULL 同步，关闭成功后才归还目录锁。目录锁和身份核对约束项目内协作进程。

[ManagedStoreFiles](../Packages/AreaChainCore/Sources/LocalData/ManagedStoreFiles.swift) 承担目录描述符、路径身份、锁、同步及独占发布的 Darwin 调用。普通库要求自己的受管资源目录已存在，缺失或替换不补建；临时库仍在资源首次写入时按原规则建立目录。普通库的写入与重开只在合成根验收，实际日用创建、切换与旧库迁移另有边界。

普通库单槽在同一个父目录锁内发现现有准备与就绪身份。创建可续唯一未发布准备；已发布后若工作台装配失败，下次可用「打开资料库」核对已发布的原库。仅重开从就绪目录取身份；只有准备目录时会显示未就绪，有多个候选或非法名称时拒绝选择。用户无需输入库的 UUID，也没有另一个持久选择标记。

[OrdinaryLibraryWorkspaceRoot](../AreaChain/Features/Workspace/OrdinaryLibraryWorkspaceRoot.swift) 与 [OrdinaryLibraryWorkspaceSession](../AreaChain/Services/OrdinaryLibraryWorkspaceSession.swift) 在合成 App 宿主共用原工作台、顶栏、命令输入和内容页。成功打开后才装配同一个已打开库的事项、记录、资源与搜索；无资源来源只开放现有资源的读取和元数据编辑。每代会话持有自己的注册表与输入缓冲，转场只转移当前尚未消费的文本。关闭先核草稿、未确认请求及原关闭命令，再关闭 SQLite；完成后才清显示并退役会话。失败保留当前页、输入和预览。

[OrdinaryLibraryWorkspaceHost](../AreaChain/App/OrdinaryLibraryWorkspaceHost.swift) 由实际 testing 启动身份下的 AppDelegate 显式注入合成单槽。由原受管工作台窗口挂载相同根视图。共享界面的 SwiftData 内存容器只服务视图环境，合成库业务始终走注入的 SQLite 会话。创建或打开失败保留空槽和命令输入。挂载来源变化时旧关窗动作失效。空槽建库和打开在途、未提交命令会挡关闭，普通查询文字可保留在同一窗口会话。关窗与关库分开，退出沿会话保护实际关闭资料库。生产启动源码由[正式应用的普通工作台启动](redesign.md#正式应用的普通工作台启动)接续，交互 QA 继续沿既有独立工厂。

普通候选可显式注入已受限的命名合成剪贴板读取器。打开后用同一个库、命令缓冲和原剪贴板会话提供 PNG 资源保留、文字记录、HTML 与 RTF 原件归档及转换。文件来源仍需原受控根及专用读取器。可耐久追回的保留请求按原规则恢复，无法确认准备已耐久时仍阻止关库和退出。已完成库关闭后才退役旧观察与操作能力。保留请求只确认原创建，打开记录重新读取当前正文。

普通候选对当前库的已发布固定资源版复用原图片编辑、草稿、保存和 OCR 端口。OCR 从同库固定版本读取受管字节，经原像素预算和系统 Vision 处理。输出须明确创建或追加，记录中的来源引用固定到实际识别版本。候选默认不装配外部交付，未接真实文件选择、截屏或通用剪贴板。仅显式提供独立命名输出板时登记 OCR 复制，并检查写入和该板当前内容。旧交互 QA 保留原通用板纯写能力。

普通候选显式装配原交付会话时，输出目标是经现有测试描述验证的独立 Exports 与独立命名板。资料库仍从原普通单槽打开。原固定资源复制和导出、冻结编辑结果导出及已保存表格 CSV 复用该会话。正在工作或结果未确认时不能关库。关库确认后退役旧交付请求及动作，保留已交付文件。外部交付核对只限同一会话。

普通候选的收藏离线阅读随同一已打开资料库装配。默认提供已保存版本读取和原请求恢复。实际 testing 身份可显式注入原登记的合成抓取源，读入范围仍受原抓取资格限制。准备或发布结果不明确时保留原身份和已确认的最低阶段，先回读该阶段对应的同一请求。确认未准备时保留输入，已准备可明确重试发布。当前查询覆盖最新离线正文，旧版本沿固定引用定位。关库成功后退役原离线动作及阅读身份。

### 事项聚合与本地请求结果

事项定义保存两维优先级。 `p1` 同时重要和紧急，`p2` 仅重要，`p3` 仅紧急，`p4` 为未标记。修改核对定义修订，正文和每次执行原样保留。业务历史按确知定义及本次原优先级生成补偿修订。共享定义或正文变化同样推进该定义下各个已证明执行的历史头，每次执行自身的安排及事实照旧。

schema27 的非默认定义用格式 2，优先级请求和非默认优先级创建用格式 6。默认定义和未涉及这一字段的原请求编码沿旧格式。旧库和旧程序拒绝不兼容格式。Core Data 候选保留其原有限能力。


[TaskAggregatePersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/TaskAggregatePersistencePort.swift) 是一次性事项的窄应用端口，投影直接组合 TaskDefinition、显式 TaskOccurrence 与 taskDescription ContentDocument。`readTask` 在一个读取事务内返回完整聚合，缺说明明确报 incompleteAggregate；`listTasks` 按稳定事项/执行引用做有界 keyset 读取（1…200），每页独立一致，不把 UI 已见 ID 当权威列表，也不承诺跨页冻结。

[CommandTargetResolver](../Packages/AreaChainCore/Sources/ApplicationCore/CommandTargets.swift) 公开 init/resolve 与共用 classify，宿主传入共享 binder 保留的 CommandWord，统一区分引号字面值、上下文与完整引用；旧 resolve 复用同一分类，不另建 UI 字符串解析。上下文仍须 freeze、作用域及动作基数检查，再权威读取并进入同一提交链，不能充当授权或最终准备。

`readTarget` 接受 [TaskTargetLookup](../Packages/AreaChainCore/Sources/ApplicationCore/TaskTargetLookup.swift) 的 occurrence/definition/name，返回定义、明确执行、正文及真实修订。LocalData 在同一个 read 事务完成准入、唯一性判断及聚合组装；[TaskTargetReads](../Packages/AreaChainCore/Sources/LocalData/TaskTargetReads.swift) 对名称扫描绑定库内全部定义并复用既有解码校验，沿用公共解析器的 Swift String==（含 Unicode 规范等价、区分大小写），不改 SQL collation/LIKE。零匹配、名称歧义、定义多执行分开拒绝；两执行已足以证明歧义，不能 LIMIT 1 选首项。显式 occ:/id: 不依赖显示页；@current/@selected 由宿主冻结引用并核作用域/基数后再读取，不伪造完整页或访问能力。查询之后的写入仍走编辑双 CAS 或执行 CAS，不增加无关字段依赖；该权威查询基线未改 schema3/私有队列和准入；记录单元先提升schema4，资源单元为schema5，OCR结果单元为schema6，捕获单元为schema7、当前 schema24 保留共用输出、图片草稿与手动集合，并加入执行修订历史，CoreData 不实现新端口。345包历史证据见[当前单元](redesign.md#跨分页命令的权威目标查询)。

[TaskAggregatePreparation](../Packages/AreaChainCore/Sources/ApplicationCore/TaskAggregatePreparation.swift) 复用 Domain 编辑/状态规则；LocalData 在同一 IMMEDIATE 事务创建定义、执行、初始正文与请求结果，或先核定义/正文双修订再原子编辑。完成/重开仅修改明确执行。标题与请求输入按 UTF-8 字面处理。LocalTaskRequest 绑定 CommitRequestRef，同身份同输入返回历史 committed/noChange；错输入拒绝，后续目标变化不会令原请求重新执行。COMMIT 结果不确定返回 indeterminate，调用方保留原请求并 resolve；未找到结果与读取失败分开表达。

[TaskRequestRecord](../Packages/AreaChainCore/Sources/LocalData/TaskRequestRecord.swift) 与 [RecordRequestRecord](../Packages/AreaChainCore/Sources/LocalData/RecordRequestRecord.swift) 保存各自请求、必要基线、结果与提交身份，当前由 [LocalRequestLedger](../Packages/AreaChainCore/Sources/LocalData/LocalRequestLedger.swift) 共用 schema24 的 requests 表。主键为 library/invocation/request，不含 kind；同身份跨 task/record/resource/ocr/collection/taskParent/bookmark/bookmarkOffline/collectionParent 的提交及核对明确拒绝，不返回错类型结果或伪装 nil。编码含正文，仅限合成临时库，不是保护或日志格式；新格式只读拒旧保留，不迁移。CoreData 保持原 schema2，未实现新聚合端口。

聚合提交完整前后审计，不借用旧单对象固定行数快速资格；`TemporaryTaskStore` 的 ownedQueue/audit 保持 private，公开聚合入口与队列同文件，内部 SQL/编码拆文件，借出 queue 仍永久失格。该单库事务不承担跨服务一致性、生产访问/加密、Outbox、同步或整组持久提交。328例实际包证据及连接重开、COMMIT busy、分页的覆盖限制见[重构接续](redesign.md#事项聚合与本地请求结果证据)；App/交互式QA接入属于独立进行中的单元，不能据包通过宣称原生已运行。

### 事项与标签的原子捕获

[TaskCapturePersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/TaskCapturePersistencePort.swift) 接收已准备的事项定义、执行及说明，保留原计划、截止、提醒值和优先级。调用方显式提供文字标签名称，单次最多登记 64 个原始名称，重复拼写也计入原请求预算。以共享标签规范键按首次出现去重，并在同一写事务读取当前活跃同名标签。只存在同名墓碑时新建独立标签。普通事项可经原关联端口继续添加标签，父请求预算不限制其标签总数。

schema28 以一笔 IMMEDIATE 保存事项、实际创建的标签、直接关联、原子请求及原业务历史。父请求不追加业务事件。已发出的子请求与父记录双向核对，未使用的候选子请求身份也保留。独立事项或标签写入和核对不能接管这些子请求。用原父请求重试或核对返回原来选择的标签和关联回执，当前对象及关系仍由各自读取端口返回。结果不明确时调用方保留原请求。该端口不解析自然语言，也未接入日用极速录入或系统提醒投递。

### 一次性事项的计划与截止

[OccurrenceTimingPatch](../Packages/AreaChainCore/Sources/Domain/TaskPlanning.swift) 分别表达区间和截止的保留、设置或清除。领域规则保留已有日计划或时间点、提醒、完成事实、执行身份和未改字段。[TaskAggregatePreparation](../Packages/AreaChainCore/Sources/ApplicationCore/TaskAggregatePreparation.swift) 沿一次执行修订比较并交换（CAS）提交，不需要标题或正文修订。时间回执保留完整原执行结果，经校验后再从权威当前值刷新草稿和列表。

schema14 新增 [OccurrenceRevisionHistory](../Packages/AreaChainCore/Sources/LocalData/OccurrenceRevisionHistory.swift)。两个 SQLite 事项写入口在同一事务登记已发布执行修订，变化与新修订必须同时成功，重复使用同一执行的历史修订拒绝。无变化和请求重放不登记新修订。准入同时核对当前修订、关系和历史回执中的基线及输出。请求格式与整库版本独立。创建、标题正文修改和状态请求维持 format 1 的原编码，时间补丁仅用 format 2。新程序对旧 schema13 执行只读预审后拒开，旧程序也拒 schema14。无真实迁移，CoreData 对照仍是旧端口。

[CoreTaskTimingInput](../AreaChain/Services/CoreTaskTimingInput.swift) 复用绝对时刻与民事日期解析。区间端点显式带偏移，归属时区用于展示。日期截止单独带归属时区，时刻截止作为绝对时刻显示。界面分别显示计划及截止，也保留已有全天计划和时间点的可读性。该入口仍限 Core 普通一次性事项。系统提醒保持原值，「今天」与逾期筛选后续接同一时间模型。

schema30 为原正式改期登记可撤销业务效果。普通改期仍用原格式 2，完整前后值来自原事项聚合请求记录。新格式 8 补偿沿统一历史重新核对执行、当前修订和原计划与截止，恢复原值。计划可为未安排、全天计划、时间点和时间区间。日期截止保留归属时区，绝对截止保留时刻。历史补偿保持当下的提醒顺序与状态事实，原始低层写入缺合法前像时仍阻止跨越。

### 一次性执行的显式提醒安排

事项详情和统一命令共用同一执行写入口。创建可附多个绝对提醒，编辑提交完整列表，保留输入顺序和重复时刻。详情的单项移除绑定所见列表的序号和该次执行修订。提醒时间要求显式 UTC 偏移。计划、截止、状态事实和其它执行保持原值。提交未确认时保留原请求和输入。

schema29 的提醒和补偿使用独立请求格式。补偿沿统一业务历史核对原来源和当前执行修订，恢复原提醒列表并保留实际状态事实。此范围只保存提醒安排，系统投递尚未启用。

### 一次性事项的显式计划日查询

[OccurrencePlanDay](../Packages/AreaChainCore/Sources/Domain/OccurrencePlanDay.swift) 使用必填 CivilDate 和查询时区冻结匹配解释。全天计划按存储日期的半开区间匹配。绝对时间点须落入查询时区的当地日，区间须至少与当天一个有效时刻相交。查询精确保留跨午夜与历史回拨的多个时刻段。时区跳过整天时只有字面的全天计划可命中。范围为存储中的一次性执行，所有状态沿原执行事实。只有截止或未安排计划的事项留在全部列表。

UTC 日序沿 `CivilDate` 的前推公历闰年规则。当地日期的绝对时刻原像由时区偏移平移得到，偏移搜索范围从 TZif 的有符号 32 位秒数上界推导。每段采用系统报告的偏移转移点并核对边界与推进。Swift Foundation 的开源实现沿 ICU 一般时区转移，本机验证包含非夏令时跳日及回拨。Apple 公开接口说明较窄，跨系统版本及非 Mac 运行另需证据。游标保存同一冻结日期解释及系统时区数据版本。参见 [TZif 格式](https://www.rfc-editor.org/rfc/rfc9636.html#section-3.2)、[Foundation 时区接口](https://developer.apple.com/documentation/foundation/timezone/nextdaylightsavingtimetransition%28after%3A%29)、[Swift Foundation 实现](https://github.com/swiftlang/swift-foundation/blob/main/Sources/FoundationInternationalization/TimeZone/TimeZone_ICU.swift#L128)及 [ICU 时区转换接口](https://github.com/unicode-org/icu/blob/main/icu4c/source/i18n/unicode/ucal.h#L1512)。

[事项计划日端口](../Packages/AreaChainCore/Sources/ApplicationCore/TaskPlanDayPage.swift) 与旧全部事项各沿原 `(task, occurrence)` 顺序分页。LocalData 在同一读事务完整准入，在页大小限制前匹配计划，只组装需要发布的聚合。游标绑定库、连接、冻结查询及同连接与外部写观察，失效后可刷新。[CoreTaskSession](../AreaChain/Services/CoreTaskSession.swift) 整页通过后才发布计划日投影。通用引用选择器沿原全部列表分页，选择引用后返回原计划日页。改期及已保存请求核对沿当前投影刷新，草稿和编辑器由原会话继续持有。[时间行](../AreaChain/Features/Workspace/CoreTaskTimingDisplay.swift) 继续使用原安排时区及截止时区规则。历史计划端点、时间点和绝对截止共用前推公历显示，保留毫秒和历史偏移的秒数。超出可显示民事日域的值明确提示，最后一天的区间端点可显示次日零时。

### 一次性事项父子归属

[TrashReadPort](../Packages/AreaChainCore/Sources/ApplicationCore/TrashReadPort.swift) 提供普通库的六类墓碑分页及明确对象定位。页游标绑定库、查询及连接读代次，名称排序按显示值的二进制键，检查与恢复沿原类型资格。见[Core 统一回收站](redesign.md#core-统一回收站)。

schema40 的六类有效回收时间沿原业务账本和原生命周期请求核证。最近排序用当前墓碑对应的最后一次有效回收时刻，普通修改时刻独立，精确原请求重放不会再次记时。见[六类回收时刻与排序](redesign.md#六类回收时刻与排序)。

[TaskRecyclingPort](../Packages/AreaChainCore/Sources/ApplicationCore/TaskRecyclingPort.swift) 在 schema39 为事项定义登记独立生命周期和全局请求身份。普通共有内容与执行写入保留各自原修订；活动写入复核所见生命周期。原请求回执以写入时的活动见证审计。回收墓碑和恢复形成明确的业务历史屏障；子项归属与旧固定正文仍在。事项关系分页除图修订外，还绑定活动读取代次。参见[事项定义回收与恢复](redesign.md#事项定义回收与恢复)。

[`TaskParentPersistencePort`](../Packages/AreaChainCore/Sources/ApplicationCore/TaskParentPersistencePort.swift) 从 schema16 起保存同库一次性事项定义的父边和库级图修订。变更复用 [TaskHierarchy](../Packages/AreaChainCore/Sources/Domain/TaskHierarchy.swift)，要求父子端点可打开、每项单父且无环。原请求、被修改的归属基线、结果和提交身份与父边同一 IMMEDIATE 事务保存，发布前核对原回执。相同归属只保存无变化回执，历史图修订不得重新发布。图审计从初始化修订重放已提交链，复用森林的父边验证，并将结果逐边核对当前表；每步沿父祖先检查，避免每次重建全图。已链接定义拒绝转换到非一次性，解除后保留原独立定义写能力。

直接父与分页子项从同一存储读取得到，游标绑定所属项、图修订和上一页位置。原事项详情打开真实父子编辑器，保留正文草稿和一次执行的全部事实。设父、移父和解除写当前定义关系。普通完成继续仅写指定执行。结果未知时与原事项共用关闭检查和核对／重试，确认历史回执后重新读当前归属。原事项聚合 format 1/2 和 OCR 请求保持原契约。旧 schema15 只读拒绝，当前依旧限普通合成库。

### 一次性事项整组完成

[整组读取与提交端口](../Packages/AreaChainCore/Sources/ApplicationCore/TaskGroupPersistencePort.swift) 在同库完整读取真实定义边和全部结构节点的生命周期。回收中间节点的原边留在冻结快照。复用 Domain 规则时投影最近的活动祖先，该投影仅用于筛出活动执行。写事务复核根的原过滤资格、图修订、原始范围与各执行版本。单条整组请求关联单条整组历史效果。成员写入沿原聚合和执行修订保留，整组无变化只登记请求结果。

schema43 审计重放每条请求当时的原结构和生命周期。原始执行写入保存规范执行证据，维持回收与状态历史的独立事实。无变化请求对照事务见到的业务头，以及历史里原始写入的请求前缀。整组撤销和重做以原实际改动成员的版本向量作为历史候选，逐条核对原完成时刻及恢复关系，再一次写入全部事实。成员证明索引指向同一个原历史请求，逐条读取可核对原效果与整个成员集合。旧构建在普通库只读预审拒绝新格式。

### 记录聚合与共用结构化正文

[RecordMetadata](../Packages/AreaChainCore/Sources/Domain/RecordMetadata.swift) 保存可空独立标题、必有 CivilDate、创建/修改 Instant 和保护意图；摘要仅展示，不回写成标题。日期/时间由准备入口冻结，实际无变化或同请求重放不推进修改时刻，列表仍按创建时刻倒序。创建时刻不可由编辑替换。当前只支持普通合成记录，旧值或提议为 private 均明确不支持；意图字段不等于授权、密钥或已经加密。

日期列表在同一个读事务内按既有创建时刻倒序、同刻按对象 ID 排序，逐条比较已验证元数据中的 CivilDate，收集首批 `limit + 1` 匹配后只为返回页组装正文。存储仍使用 schema24，并继续执行已有全库准入检查。日期游标绑定日期、资料库和发出游标的连接。后续读观察到连接内或外写入时要求刷新，重开后也须重新开始。无日期的原列表游标继续沿既有规则使用。

[RecordPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/RecordPersistencePort.swift) 提供真实记录创建/编辑、同读事务列表/详情/目标查询、commitRecord/resolveRecord；当前 schema24 沿用记录单元schema4的同一 IMMEDIATE 事务写对象根、records 元数据、ContentDocument 与统一请求结果。编辑校验元数据及正文双修订，失败不发布半份状态；COMMIT 不确定沿原身份核对。GRDB 的 createDocument(record)/applyDocument(record) 均 metadataRequired 拒绝，不能绕开元数据修订/修改时刻/请求身份；旧测试与 Probe 用显式合成元数据迁到聚合入口，CoreData2保留旧正文能力但不冒充新记录端口。已有 schema3 先只读拒绝，保留主库/WAL/逻辑内容，不清空或迁移真实库；所有新表/编码进入完整准入与受控资格边界。

正文继续共用 ContentDocument/DocumentEdit。replaceReference 显式换目标并保 BlockID、RelationID/source；块移动和基础表格保原定位，编辑不能扁平覆盖引用或表格。[DocumentObjectPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/DocumentObjectPersistencePort.swift) 只读定位对象/块/格；current 读当前正文。schema37 的 fixed 在当前对象可读时按库、对象和修订读取已发行的不可变正文，缺少对应版本时返回 versionUnavailable。缺位置不跳邻块，反链只扫描当前 documents 的实际出现关系，不把请求历史计入；RelationRef.target 仍只保存对象及 current/fixed，目标块/格位置不是新增持久引用字段。365包例与 Probe 实际回执核对证据见[记录单元](redesign.md#记录聚合与共用正文包证据)。事项与记录的原生消费者现复用下述同一编辑会话/组件；包证据与本机QA分别解释，不代表生产替换。

在普通记录生命周期中，[RecordRecyclingPort](../Packages/AreaChainCore/Sources/ApplicationCore/RecordPersistencePort.swift) 单独提供已回收记录和带作用范围的游标读取。回收、恢复仍为 `commitRecord` 的新变体。schema36 的活动投影校验回收列与元数据一致。写入使用所见元数据修订，保留正文版本、创建时间、引用和原关系。普通名称/日期/搜索/反链和引用选择只读活动记录。显式回收只读预览保留原正文，但不会提供编辑资格。固定记录引用新增或改向时在事务内复核目标仍活动、所选已发行版本仍可读；已经存在的关系可在目标不可读时保留，资源的独立固定版本不受此规则影响。详见[记录回收与恢复](redesign.md#普通记录的回收与恢复)。

schema37 在 [ContentRevisionHistory](../Packages/AreaChainCore/Sources/LocalData/ContentRevisionHistory.swift) 的正文修订行保存确定编码的正文。当前表和修订行共用本次事务的一份编码；原请求格式不变。准入解码全部历史正文并核对所有者、种类、版本及确定编码。普通读取对当前正文及原请求按键和字节核对，选中的固定正文按精确键重新解码。底层直接写入没有独立的全文请求回执，结构校验无法证明这类历史正文未被重新编码后改写。从原固定版本定位块和表格格，标题及反链仍取当前对象。详见[事项和记录的固定正文版本](redesign.md#事项和记录的固定正文版本)。

### 基础表格 CSV 交换

[DocumentTableCSV](../Packages/AreaChainCore/Sources/Domain/DocumentTableCSV.swift) 往返矩形 UTF-8 文字格。接受可选文件 BOM、CRLF 或 LF 行分隔，保留引号内原换行、空格、空末格及 Unicode 字面值。首行作为正文格，任何公式样式文字都保留原值。坏引号、非法 UTF-8、空文件或非矩形整份拒绝。本次双向处理上限为 1 MiB、1,000 行、128 列及 32,768 格。写出预算包含所有分隔符和引号转义。独立资源与现有表格容量继续沿其原契约。

[导入协调](../AreaChain/Services/CoreDocumentTableImport.swift) 复用已发布资源的固定版本，受限读取在打开和校验全文前检查声明字节数。后台解析前后复核提交输入、窗口页签、存储端口和活动草稿代次。合法结果作为单次表格插入沿原正文操作提交，另取新的块、行和列身份。显式草稿和持久化各走原路径，持久化遇到同对象脏稿拒绝。未知提交继续沿原冻结请求恢复。

[导出动作](../AreaChain/Services/Actions/CoreDocumentTableExportAction.swift) 从已保存正文冻结 owner、正文版本和表格块。按钮要求所见表格及基线与存储当前值一致。表格和原资源共用 [交付协调](../AreaChain/Services/CoreResourceDeliverySession.swift)，保持来源类型，文件回执核对叶名、长度、摘要。CSV 使用既有显式宿主的 `Exports`，没有新的路径授权。未知结果的核对和重试沿原编码字节与请求，目标冲突保外来文件。原编辑器按正文所有者展示归属请求，表移走或删除后仍可核对旧交付。CSV 交换未增加持久格式。

[原表格编辑器](../AreaChain/Features/Content/CoreDocumentTableEditor.swift) 对超过 48 格的表局部展示每组最多 8 行与 6 列，控件常驻数与整表容量分开。行列仍用全局编号与稳定身份。结构变化时夹取当前显示范围，原生组字结束前保留当前格。经验证的精确格定位先选出对应范围，再走原原生显露链。导出始终使用整个已保存表格。

### 普通合成资源与受管字节

[ResourceMetadata](../Packages/AreaChainCore/Sources/Domain/ResourceMetadata.swift) 与 [ResourcePersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/ResourcePersistencePort.swift) 分开资源ObjectRef、元数据修订、不可变ContentVersionRef和受管字节；名称/备注独立，原文件名/格式/长度/SHA-256属于内容版本，不是路径。重复导入同字节仍创建独立对象，底层blob复用；明确引用已有资源才共用身份。元数据/内容编辑校验旧修订，noChange/重放不推进修改时刻；current读当前版本，fixed读真实指定旧版，不回退当前。旧版本保留，未实现自动物理清理。

[ResourceByteStore](../Packages/AreaChainCore/Sources/LocalData/ResourceByteStore.swift) 只使用经过库准入的受管根。临时库在 stage 时懒建字节目录，普通本地候选库在发布前建立该目录；旧schema先只读拒绝，不先建目录或改原件。来源协议由宿主冻结真实来源，offset读取有界并核完整长度/EOF；包不把字节hash当原生文件访问资格。1MiB分块写/hash/受管读取，文件/目录实际sync后，才允许DB登记；用户文件名不拼地址，root、leaf与父路径拒越界/符号链接。这里以 CryptoKit/Darwin 实现标准 SHA-256 和受管读取；同步复用 ManagedStoreFiles，后者仅额外导入 Darwin，检查器拒绝其他位置和嵌套同名文件。

资源单元schema5增加resources/resource_versions，当前 schema24 沿用OCR并共用capture/imageEdit/clipboard输出journal及图片草稿，复用不含kind的全局requests主键；metadata/版本/对象根/请求结果在一个IMMEDIATE事务登记，跨task/record/resource错身份明确拒绝。stage侧车绑定请求及完整版本描述，stage不是业务成功；字节准备失败或DB登记回滚不发布资源，未登记字节保留供核对/重试。COMMIT不确定按原请求resolve，不重造对象。文件与SQLite不是天然原子，该可恢复次序不宣称断电原子性。完整准入核资源历史请求的baseline/output与版本行精确一致；删改已提交旧版本是DB损坏，不能伪装从未有此版本。外部blob缺失/损坏不纳入全库准入，逐资源打开实际分块校验并明确不可用，不能阻断无关Task/Record正常操作。

ResourceStageInput的64MiB仅Data入口/内联处理预算，不是资源文件总大小上限；ResourceStreamStageInput可分块导入更大文件。ResourceRead.bytes为nil时表示实际完整校验已过、超内联预算，预览必须说明能力限制，不能显示空文件或缺失。测试实际为64MiB+1字节，不是65MiB或产品规模上限。readContentObject明确返回document或resource投影，资源不伪装ContentDocument；正文current/fixed与RelationRef复用，解除一处关系不删资源，反链仍只计当前正文。搜索只资源自身名称/备注，resourceVersion与metadata修订独立，未接PDF全文/OCR或引用目标扩展。

仅普通显式临时合成库；private旧值/提议均不支持，CoreData2不实现Resource或新资源对象投影。398包例/391脚本及200源证据见[资源包证据](redesign.md#普通合成资源包证据)。App资源服务/界面已在下述显式QA装配完成限定本机链路，证据见[资源原生验收](redesign.md#普通合成资源的原生验收)；父回收缺真实Core API，自动清理/永久删除、真人文件迁移、密钥/云、性能与断电仍未验，不借包结果补齐。

schema38 的资源回收经原资源事务和修订索引，附加独立生命周期代次。活动读取、引用注册和新输出复核资源资格，审计继续保留发行的版本、业务和回执。已发布输出按本身资源身份读取。只读回收检查需要确切墓碑，复用原查看器且不提供普通图片处理或交付权限。详见[资源回收与恢复](redesign.md#资源回收与恢复)。

### 捕获成果的耐久准备与发布

[CaptureProvenance](../Packages/AreaChainCore/Sources/Domain/CaptureProvenance.swift) 可空附在ResourceContentVersion，保存模式、capturedAt、实际像素尺寸、piece来源种类/可得numeric ID、显式坐标空间、sourceRect→output像素仿射与clip、原屏scale和共同output密度。native ID只是事实，不是跨进程定位/权限；无窗口标题、正文、SC对象或授权句柄。每piece四角映射必须finite，合法裁剪可超canvas；各屏采样与输出重采样分开，不把插值当原生细节。元数据随不可变版本进入canonical编码/请求绑定，与blob去重独立，不塞用户notes。

[CapturedImportPort](../Packages/AreaChainCore/Sources/ApplicationCore/CapturedImportPort.swift) 仅接一次已捕字节：首次prepare分块验证/sync bytes，再在当前 schema24 的 resource_outputs的capture purpose保存完整input及LocalResourceRequest；只有两者确认后prepared，COMMIT未知返回indeterminate按原ref读journal核对。stage本身不等于可恢复准备或资源发布。同header且journal已有时核原受管bytes，忽略新source并返回原digest/请求，不能称已比较或保存新的B；重拍必须新ref/version。同ID换header、已有global kind/payload冲突均拒绝，IMMEDIATE内重查避免read→stage竞态，孤立bytes保留不自动删。

[ResourceOutputJournalStore](../Packages/AreaChainCore/Sources/LocalData/ResourceOutputJournalStore.swift) 与 [ResourceOutputJournalRecord](../Packages/AreaChainCore/Sources/LocalData/ResourceOutputJournalRecord.swift) 保持队列/audit私有；publish/resolve只接ref、使用原resource ledger/payload，不接受捕获器，也不嵌套公开事务。read/list按完整原request核publication，nil仅无发布回执，不等bytes-ready；published后blob缺失仍保原receipt，openCapturedImport单独核对并报缺损。关库重开可发现准备项并发布原bytes，不读原场景/路径。旧schema6先只读拒绝保库/WAL/目录，不迁移；新表/编码进入完整准入和受控资格，CoreData2不支持。

437包例/231源及编译0、几何overflow red、并发边界见[捕获包证据](redesign.md#普通合成捕获成果包证据)。包fixture是合成opaque bytes，不证明PNG尺寸或来源与像素一致；App真实合成PNG桥7方法9实例、几何3是各自中间轮；后续限定原生证据见[截图原生验收](redesign.md#截图资源的原生验收)，不把包opaque bytes当像素证明。此包没有调用真实屏幕/权限，不扩钥匙串/云/真实文件或生产访问；没有进程崩溃/断电、图像质量或性能结论。

### 截图的显式QA装配

[CoreCaptureSession](../AreaChain/Services/CoreCaptureSession.swift) 仅持一次运行时像素和冻结目标；[CoreCapturedResourceBridge](../AreaChain/Services/CoreCapturedResourceBridge.swift) 把真实PNG及模式/piece/原scale交原CapturedImportPort，App不另存journal。CoreCaptureWorkspace在同步动作边界冻结batch/name/notes及共享buffer代次，异步开始不作成功；prepare明确拒绝或提交前失败保像素且可明确弃，unknown保原ref/bytes，已耐久项重开由journal发现。列表按原cursor分页，旧More代次拒绝，核对/重试只发布原请求而不调用捕获器；发布回执与字节可用性分开。

CoreCaptureCompositor以相关源最高密度生成一张canvas，保相对位置、透明空隙、每piece原采样和实际仿射；预算超出明确拒绝，不降质量或把插值称新增细节。控制窗ID由宿主注入，明确选择本软件窗口只豁免该目标ID。当前真实平台只在interactive双编译门禁下接受CoreCaptureQATargetWindow自绘opaque窗，construct/show/layout/display后登记PID/完整bundle/windowID和代次，currentProcess唯一匹配、capture前后严格几何验证，不回退其它来源。普通testing只验证拒分支或注入来源；另有下面三模式平台候选，未真实执行，不把代码完成等同采样通过。无权限请求、他窗/真实桌面采集或生产承诺。

CoreSCKCaptureDiagnostic只在QA局部保稳定阶段/原因、系统allowlist domain/code及已唯一匹配自有目标的有限expected/actual SC rect，附直接owned清理事实，不含标题、目录或错误描述。原两次live失败与后续单次成功分别留证；自绘窗禁动画和显示完成是受控变量消除，不构成已证根因。原资源页唯一面板、统一动作和后续明确OCR/引用沿现有资源能力，见[动作](unified-actions.md#截图成果动作)及[验收](redesign.md#截图资源的原生验收)。

### 三模式系统截图候选边界

[CoreSCKCaptureDirectory](../AreaChain/Services/CoreSCKCaptureDirectory.swift) 初始化零IO，显式load在实际interactive双flag/完整Info/Bundle身份及既有权限后读取来源事实；不申请权限/开设置，普通testing在preflight前拒系统backend。冻结generation/ID/PID/frame/采样facts，旧snapshot或目标重排/缩放/消失拒绝，不fallback。现screen范围未获新答复，尚未实际load或capture。

[CoreSCKPlatformCaptureProvider](../AreaChain/Services/CoreSCKPlatformCaptureProvider.swift) 的display/region只读取冻结交集，logical sourceRect配显式ceil栅格、preservesAspectRatio=false，clipped图保原全屏几何映射；所有源成功才batch。window独立保SC identityFrame与filter原contentRect/nativeScale，不能从outerframe反算密度；局部content像素span乘scale一次，ceil canvas精确clip/透明尾，raw origin不假解为frame偏移。

[CoreCaptureControlWindowHost](../AreaChain/Features/Workspace/CoreCaptureControlWindowHost.swift) 专用probe同步登记pending、每实例独立token，nil/dismantle只更新自身，旧回调不覆盖重挂。动作同步冻结当前已登记控制ID；未resolve拒平台，headless mock可空，不扫NSApp全窗；显式目标只豁免自己的ID。源选择、区域输入和保存均沿原面板/统一动作，地区字段与名称独立输入状态。该平台候选P未改当时schema7；当前整合使用 schema15，像素事实/服务mock/原生证据见[候选记录](redesign.md#三模式平台候选尚未真实执行)，真实坐标/采样仍待限定验收。

### 固定图片顺序渲染基础

独立分支 `codex/image-processing` 从已提交的 `813d9f5` 验证纯渲染基础，没有合入同目录外的主工作区平台候选。[ImageEditDefinition](../Packages/AreaChainCore/Sources/Domain/ImageEdits.swift) 固定输入 ContentVersionRef、EXIF归一后的原像素尺寸和有序操作；裁剪、90度顺时针旋转、文字、箭头及实色遮挡均使用该步当前canvas的左上像素坐标。纯值验证逐步计算尺寸、拒绝越界/溢出，文字定义保UTF8字面输入，不选择保存目标、文件格式或持久发布策略。

[CoreImageEditRenderer](../AreaChain/Services/CoreImageEditRenderer.swift) 仅消费固定版本 ResourceVersionRead，经有界SHA校验后用 ImageIO完整 `CreateImageAtIndex` 解码，先核原像素/显式预算，再按EXIF八方向归一；不使用2048预览或OCR缩略图作为编辑原图。[CoreImageEditRaster](../AreaChain/Services/CoreImageEditRaster.swift) 采用明确sRGB8预乘RGBA工作像素，按定义顺序生成新内存图；原字节与版本不修改。文字使用显式字体及像素字号，记录实际字体，文字放不下则失败；箭头沿声明几何绘制；遮挡直接替换目标RGBA且alpha=255，不仅是可移除覆盖层。这不承诺原色彩/HDR/任意多帧无损编辑。

[CoreResourceImageInput](../AreaChain/Services/CoreResourceImageInput.swift) 是从原OCR提取的同一有界CGDataProvider/SHA输入，供两消费者复用；OCR仍自行决定DPI/预算与缩略图策略，page/count及迟到来源核对保留旧错误映射。渲染输出包含固定来源、完整定义、原方向、实际字体和图像；本纯渲染基线当时没有保存/编码默认，后续用户决定及工作台接线见下节，不能把历史纯值证据冒作App验收。独立包442、后台QA25实例及文字箭头12实例的范围见[验证记录](redesign.md#固定图片顺序渲染的独立验证)。

### 固定图片查看与来源导航

ResourcePresentation已显示的read.content.reference是完整图片升级的唯一输入，不重读current。CoreResourceImageSession独立持原ImageIO CGImage、EXIF及归一尺寸；Workspace切换/关闭失效读任务，完整图/错误只在fixedRef、previewID和代次仍匹配时发布。预算先核原尺寸，失败不把2048缩略图冒作1:1。完整解码的bounded/hash/header与编辑共用，viewer不额外转工作位深/色彩，editor才进入既有sRGB8 raster；不据P3/16bit合成例保证任意HDR/屏幕显示profile往返。

CoreResourceImageViewerState只含视图几何。scale为逻辑点/归一pixel，actual为1/backingScale；viewport直接绘原编码CGImage并投影EXIF，再应用用户查看旋转/缩放/平移，不创建资源版本或修改ImageEditDraft。视口局部键盘/指针由同typed动作驱动，不用全窗事件monitor抢输入焦点。

gallery来自显式资源列表按钮或搜索结果，保存稳定有序fixed refs、来源代次及其原cursor/pageSize。资源页100条、搜索原快照分页分别继续，不扩大限额或用实时index。新查询/refresh使旧来源不可用；直接打开无结果上下文只看单图，目标缺失明确停留错误、不换首项/邻图。PDF原分页与普通文本预览保持独立。

### 固定资源与编辑结果交付

[CoreResourceDeliverySession](../AreaChain/Services/CoreResourceDeliverySession.swift) 只在显式QA装配，复用固定ResourceVersionRead、ImageEditDefinition、完整renderer与编码器。原文件按所选fixed源逐字节流出，不从缩略图转PNG；编辑结果同步冻结原definition/encoding，再准备一次像素/字节。复制固定引用只生成既有 `/resource open id:Library/Object --version UUID` 字面命令，不执行或自造URI。仅新版本/副本保存才写resource_outputs，交付不会发布资源版本或更改草稿/savepoint。

[CoreResourceDeliveryFiles](../AreaChain/Services/CoreResourceDeliveryFiles.swift) 只接受经原会话校验的Exports：祖先O_SEARCH/逐层NOFOLLOW、固定自有叶目录FD、独占stage、有界读取/摘要、sync及无覆盖link，确认原inode/digest后回执；原文件可分块超内联预算。目录/文件链接或替换、已发布目标丢失/原位改字节均拒绝，不用原ID重造被外部删改的目标。无法open/stat是未能核验，不能猜作冲突。命名[剪贴板](../AreaChain/Services/CoreResourceDeliveryPasteboard.swift) 构造前拒通用板，仅显式QA名称；完整校验≤64MiB后才清板写唯一item/精确类型和字节，板级系统自动转换类型不冒作应用多representation。写前复查取消/changeCount，外部改板不被原请求覆盖。

会话内保存原UUID、payload和目标；未知结果阻止正常关闭/重连，核对/重试先查原效果，不重读current或重渲染新草稿。探测IO失败/取消保留未知；取消一次尝试不代表撤销外部效果。明确目标身份/字节冲突才标conflicted且禁重试，显式 `delivery abandon` 只对该状态停止重试、释放pending，仍保未知提示与本会话事实，不改目标、不做补偿。普通未知不能借abandon跳过核对；重启恢复尚未实现。UI仍在原预览/编辑面板，命令与按钮共用[动作](unified-actions.md#固定资源与编辑结果交付动作)，边界与当前证据见[接续](redesign.md#图片复制与导出的接续状态)。

### 固定图片编辑与耐久草稿

同一资源预览中的 [CoreImageEditPanel](../AreaChain/Features/Content/CoreImageEditPanel.swift) 调用 [CoreImageEditActions](../AreaChain/Services/Actions/CoreImageEditActions.swift)，共24动作/完整中英命令；不另起页面或保存模型。[CoreImageEditSession](../AreaChain/Services/CoreImageEditSession.swift) 冻结固定source、完整操作、目标metadata基线及输入代次，异步开始不作成功。用户已确认默认“保存”为同对象新版本、current跟随新版本而fixed仍精确；另存生成独立对象。App默认选择PNG，核心ImageEditPreparationInput仍显式编码；[编码器](../AreaChain/Services/CoreImageEditEncoding.swift) 仅输出新像素，不复制源GPS/UserComment/描述/IPTC/OCR/plan，允许新尺寸/sRGB技术字段，保透明；JPEG显式有限quality 0…1与不透明RGB背景，先在sRGB8预乘像素上合成背景再编码，不保证任意原色/HDR。编码参数完整进入原journal身份，裸jpeg名不能推导参数。

[ImageEditPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/ImageEditPersistencePort.swift) 与capture共用一个resource_outputs表，capture/imageEdit/clipboard/fileImport四purpose；原LocalResourceRequest及全局resource ledger发布，未增加business kind。同完整header重放忽略替代bytes，换target/plan/编码/evidence/ref上下文拒绝；publish核本机expectedInput。publication与source/output bytes可读性分开，按output ContentVersionRef直接查唯一来源/plan，不全扫pending或在ResourceContentVersion复制plan。schema11旧10及更早只读拒绝保原件，不迁移；缺previousSavepoint的中间prepared值也不猜前像。

[ImageEditDraftPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/ImageEditDraftPersistencePort.swift) 独立保存未render草稿：原ResourceSnapshot CAS、固定source、完整ops/undo/redo、raw参数及命令原文/代次。控件/操作变化自动走同一CAS队列，失败保输入；正式save先确认冻结A的真实耐久stamp，再render/prepare，晚B不会被当作A。正式savepoint与草稿持久版本分开；marker丢回复按原candidate只读确认或原CAS重试，再保晚C续写。恢复只在原stamp/前像及完整当前Resource仍匹配时自动ACK；晚B需同页显式adopt-output以当前draft CAS采用已提交基线、保B/raw/command，外部R3/crossDraft/其它marker拒绝，旧回执不降级。明确弃稿用revision墓碑，不删正式资源/输出。

统一buffer的命令原文只恢复为数据，不自动提交或覆盖新输入。捕获和关闭proof共用实际命令声明的完整图片动作head，参数不完整可存，控制命令及其前缀不抢旧原文，别族/未知头不获豁免。[CoreImageEditCloseProof](../AreaChain/Services/CoreImageEditCloseProof.swift) 仅对当前owner/source/fullBody已耐久、无pending/work、同buffer身份且UTF8+generation精确匹配的命令豁免Task的slash关闭分支；不ACK/清文本，Task自身create/edit/pending与新代次照旧保护。限定证据与失败历史见[验收](redesign.md#固定图片编辑工作台的限定验收)。

### 资源的显式QA装配

[CoreResourceSession](../AreaChain/Services/CoreResourceSession.swift) 与 [CoreResourceRequests](../AreaChain/Services/CoreResourceRequests.swift) 直接使用 ResourcePersistencePort；[InteractiveQAWorkspace](../AreaChain/App/InteractiveQAWorkspace.swift) 在原工作台注入同库端口和共享 CoreCommandBuffer，生产装配保持旧路径。[CoreResourcesPage](../AreaChain/Features/Workspace/CoreResourcesPage.swift) 是该QA装配唯一资源页，不使用 AttachmentStore 冒充独立对象，也不创建资源 ContentDocument。列表/目标查询/名称备注元数据读取仍同步，不能据异步字节处理宣称所有读取已离开主线程。

[CoreResourceSourceReader](../AreaChain/Services/CoreResourceSource.swift) 只接受会话描述根下明确的 `ResourceSources` 来源根；装配先核根不是链接，读取逐层 openat/O_NOFOLLOW、普通单链接文件及固定FD身份/长度/修改时刻，命令里的字符串不构成读任意目录授权。来源固定后按至多1MiB分块读取，不把64MiB变成资源文件大小上限。来源变化在stage拒绝，不能悄悄改读同路径的新文件；原名只展示，不参与受管存储地址。本轮只使用自己生成的PNG、PDF、文本和二进制文件。

[CoreResourceAction](../AreaChain/Services/Actions/CoreResourceActions.swift) 与 StandardActionCatalog 统一注册13种资源操作，页面和完整命令调用同实例。同步 `beginSaveCreator/beginSave` 先冻结元数据、来源、请求/对象身份和草稿代次，再由异步 `finishSave` 执行stage/commit；开始只反馈processing，不当作保存成功。确认回执后仅消费原命令代次，晚到ACK保留后续name/notes/source编辑。明确rejected解除pending并保草稿；只有尚未形成提交请求且不在处理中的prepare允许显式abandon，保留草稿供重新选择来源。已形成请求后抛错、indeterminate和resolve未找到结果仍保原请求，不开放弃，重试不换身份。本机pending尚未持久恢复到App重启；业务历史/跨重启撤销没有据此完成。

[CoreResourcePreviewDecoder](../AreaChain/Services/CoreResourcePreview.swift) 仅消费已核受管字节：图片缩略图、PDF指定页栅格与有界UTF-8文本；PDF无外部链接/执行路径。超内联预算的verified metadata-only与不支持格式、受保护、损坏、版本不可用分别反馈，不把nil bytes当空成功。fixed固定确切内容版本，不等于历史元数据快照，缺旧版本不回current。[CoreResourcePreviewView](../AreaChain/Features/Content/CoreResourcePreviewView.swift) 的翻页按钮绑定当前presentation身份；过期按钮/旧searchSource先拒，不取消新意图。显式资源或正文open在发起点失效旧search-open；后发search-open失效旧资源job，按用户意图发起顺序而非IO完成顺序决定发布。PDF翻页及按钮/完整content.close保原query与结果来源。

原 [CoreReferencePickerView](../AreaChain/Features/Content/CoreReferencePickerView.swift)、对象预览和正文 `to-owner resource` 走真实resource分支；事项/记录可current或fixed引用同一ObjectRef，解除出现关系不删除资源。原搜索结果页按资源名称/备注命中与resourceVersion复核，资源不生成假正文、不索引字节/文件名/PDF全文/OCR；收藏、父回收与物理清理仍未验；截图与OCR的后续限定入口分别见对应原生验收，完整生产入口仍未完成；OCR结果包基础见下节。运行与失败证据集中见[资源原生验收](redesign.md#普通合成资源的原生验收)。

### 剪贴板观测与正式保留

[ClipboardRetentionPort](../Packages/AreaChainCore/Sources/ApplicationCore/ClipboardRetentionPort.swift) 保存独立观测UUID、时刻、representation、长度与摘要及完整资源准备输入；观测是来源关系，不是唯一资源键。同观测的新的明确保留可产生独立对象并复用底层blob，原完整request重试仍使用原对象/版本/payload。PNG单元在当时schema9增加clipboard purpose与非唯一observation列，当前 schema24 继续复用原bytes暂存/校验、IMMEDIATE审计事务及统一resource ledger；不存在剪贴板与正文的跨服务原子事务。当时旧8保留证据与下节旧9保留证据分别解释，不迁移真实资料。

[CoreClipboardObservation](../AreaChain/Services/CoreClipboardObservation.swift) 仅在显式动作中读取QA独立命名板、冻结该次PNG原有可用字节，不读general、不建轮询或申请TCC、不把历史PNG冒称原始任意格式。每次读取分配新观测UUID，不复用旧历史hash去重UUID或changeCount；读取前后changeCount变化拒绝本次观测。显式HTML/RTF原格式归档见下节，多表示组合保留、可编辑转换和文件提升继续保留完整目标。

[CoreClipboardSession](../AreaChain/Services/CoreClipboardSession.swift) 同步冻结目标/请求后异步prepare→publish，返回processing不是正式成功。prepared/read完整input、指定ref/library、原request及所有publication回执均核验；页先核limit、重复ref、游标及完整项，再替换列表。unknown保原pending，未证耐久前阻关闭/清历史，已证journal耐久后允许正常关闭并从原映射发现恢复。fresh/刷新列表不自动信任publication，核对原请求后才可打开；回执ACK仅消费自身command代次。清历史只清观测缓存，不删journal/资源/bytes；正常重开后的观测历史缓存本身未做持久恢复。

[CoreClipboardContent](../AreaChain/Features/Clipboard/CoreClipboardContent.swift) 只在显式QA替换原剪贴板工作台路由的内容，侧栏、Daybook令牌和统一搜索不新增平行页面；[CoreClipboardActions](../AreaChain/Services/Actions/CoreClipboardActions.swift) 的PNG分支9动作共用按钮/完整中英命令，文字分支8动作见下节。正式保留后可通过已有资源预览及正文reference-add/引用选择器连接fixed版本；引用失败不撤销已保留资源，分别如实反馈。生产仍沿旧历史实现，未接真实通用板、权限/贴回、同步/私密或全部剪贴板迁移；PNG运行证据见[接续](redesign.md#剪贴板正式保留的接续状态)。

### 剪贴板HTML与RTF原格式归档

原[CoreClipboardObservation](../AreaChain/Services/CoreClipboardObservation.swift) 增加显式html/rtf选择：只取同一item声明的所选UTI的Data，冻结representation/原bytes/长度/SHA与独立观测UUID，不通过String解码再编码；UTF16 BOM、非UTF8和RTF转义属于原始字节。缺表示、空值、超既有64MiB内联预算或读取前后changeCount变化拒绝，不在多表示间猜优先级。sample-original仅向自身QA命名板放同时存在的HTML/RTF/plain合成表示，再按明确format观测，不调用general或系统权限。

Session的retain-original与既有PNG retain/文本Record入口分开守卫，之后共用原ClipboardRetentionPort、resource_outputs/全局resource请求、受管字节与fixed引用；包契约/schema10不变。未知恢复只用冻结完整header/request，不再读板、换名或重造对象；clear只清观测，正式资源/来源/journal不删。原页和同一动作注册表增加3动作，格式参数必填，按钮显式选择HTML/RTF，没有新增页面或默认转换。

归档不是编辑转换：只保留本次选中表示的原bytes，不自动下载HTML外链或执行脚本，不保证网页完整离线；原资源预览继续只用Data图/PDF/字面Text或metadata，不接HTML/RTF渲染器或外部打开。用户已确认富文本默认目标为原件＋可编辑记录并保来源引用，有损转换须列损失并明确接受；该归档单元本身不代替默认转换，当前组合行为见[富文本提案与精确接纳](#剪贴板富文本提案与精确接纳)，也不包含多文件/RTFD/监听/系统贴回/同步/生产。当前证据见[接续](redesign.md#剪贴板html与rtf原格式归档的接续状态)。

### 剪贴板纯文本与正式记录

[ClipboardRecordPort](../Packages/AreaChainCore/Sources/ApplicationCore/ClipboardRecordPort.swift) 与PNG资源保留并列，不把文字伪装为图片资源。输入保留原UTF8 bytes、独立观测、完整LocalRecordRequest和单个字面paragraph；首尾空白、空行、CRLF、组合Unicode及命令/Markdown样文字都不是待解析指令。schema10的clipboard_records耐久绑定原始来源与创建请求，发布仍用既有Record聚合和统一requests，不新增业务kind。新明确保留创建独立Record，同request重试只核原payload，不把编辑后的正文或变化的系统板重新计算成原请求。

耐久准备同时预留完整request和目标对象，原ledger及primitive/aggregate/resource写入口拒绝跨kind或其它payload抢占；不是仅检查请求同kind就放行。捕获/图片输出和文字准备互相核对预留，原IMMEDIATE事务及前后审计复用。正常编辑已发布Record合法，后续核对创建回执保持原创建事实，不能用它覆盖当前正文。schema9及更早库只读拒绝，精确旧9非空库的主/WAL/受管字节保留由合成测试证明，不迁移真实库。

[CoreClipboardRecords](../AreaChain/Services/CoreClipboardRecords.swift) 冻结文字来源和原请求，逐分支核library/ref、完整input/SHA、publication及完整回执，列表整页先校验再替换/ACK。未证耐久的unknown阻关闭/清历史；已证journal耐久后可正常关并从映射发现。旧输入回执只消费其command代次；新明确操作总产生独立记录。打开映射复用原record.open权威读取当前对象，onPublished只刷新列表，不把旧创建快照灌入后来编辑；原sourceBytes不随编辑变化。

原[CoreClipboardContent](../AreaChain/Features/Clipboard/CoreClipboardContent.swift) 同页显示PNG与文本观测和各自恢复区，共17个统一中英动作；显式text读取只接自身QA命名板的UTF8 representation，不读general，不轮询或申请权限。记录正文编辑、普通搜索、日期和保存沿原实现，清历史只清观测缓存。HTML/RTF可编辑转换、多文件、多表示组合、监听排除、系统复制/贴回、同步及生产迁移继续属于完整目标，当前纯文本首链不能替代它们。当前证据见[接续](redesign.md#剪贴板纯文本正式记录的接续状态)。

### 剪贴板富文本提案与精确接纳

[ClipboardRichConversion](../Packages/AreaChainCore/Sources/ApplicationCore/ClipboardRichConversion.swift) 只承载既有ContentBlock、转换器版本、编码决定及具体issue，不导入parser或平台。loss ID限制非空ASCII机器语法，详情与中英解释分开；unknownFeature/invalidEncoding/budget强制blocking。提案[ClipboardRichProposal](../Packages/AreaChainCore/Sources/ApplicationCore/ClipboardRichConversionPort.swift) 冻结原观测、完整已发布ResourceContentVersion、所有块/issue及完整LocalRecordRequest，正文最后追加同库fixed原件引用；parser不能自己产出任意引用。接纳必须是该提案全部具体loss IDs的精确集合，不能靠Unicode规范等价、漏/多ID、通用force或新输入替代。

schema11在[ClipboardRichJournal](../Packages/AreaChainCore/Sources/LocalData/ClipboardRichJournal.swift) 保存不可变input与一次性接纳事实，原ResourceOutputJournalStore私有队列/IMMEDIATE事务/前后审计和Record聚合发布复用。source必须与真实已发布版本完整descriptor及clipboard原producer完整observation相符，不只hash/长度。新表预留request与目标对象；原ledger各写入口及反向完整准入同时核rich/plain Record/resource producer三对矛盾，不禁止Resource同类型多版本。精确旧10非空库及main/WAL/受管bytes只读拒绝保留，不真实迁移；CoreData不实现此端口。

[CoreClipboardRichSession](../AreaChain/Services/CoreClipboardRichSession.swift) 先确认原件，再从受管fixed bytes调用一次decoder，耐久准备完整提案。零loss且无blocking时，在同一原命令中自动保存明确接纳事实并发布Record，用户不多点一次确认；有loss只保存提案并等待具体选择。原件已保留/提案待选择/Record待核对/明确失败分别反馈。unknown保原header/payload，恢复不decode、不读取变化后的系统板；明确rejected释放本次未知保护并保原件/已耐久提案。接受事实不可被nil回复回退，坏页整体不污染/ACK，lateACK不清后来输入。旧创建回执只证明原创建结果，onPublished仅refresh，record.open权威读取当前编辑。

[CoreClipboardRichPanel](../AreaChain/Features/Clipboard/CoreClipboardRichPanel.swift) 位于原.clipboard页，显示本地化具体变化及独立机器ID，不展示engine诊断；预览复用CoreDocumentEditor的readOnly结构，未发布目标的block/table cell定位都禁用，原消费者默认能力不变。完整命令与按钮共8个[rich动作](../AreaChain/Services/Actions/CoreClipboardRichActions.swift)。原件归档动作仍只保bytes；组合转换的默认目标是原件+可编辑Record+fixed来源，两个结果如实分开，不增加通用Saga/事务框架。

HTML的[内存adapter](../AreaChain/Services/CoreClipboardRichHTMLDecoder.swift) 使用固定[SwiftSoup来源](../ThirdParty/SwiftSoup/UPSTREAM.json)，支持实际测试到的标题、段落、块引用、pre/code、列表及基础矩形文字表格；嵌套/样式/链接/图片等按具体issue处理，未知/复杂结构阻断或等待明确损失选择。不开WebKit/系统HTML importer，不调用URL重载、读取图片或执行脚本；原Data不重编码，BOM/声明冲突阻断。上游无公开完整错误枚举，显式vendor仅两处只读诊断桥接，语法树算法未改，截断与达到容量分别验证，不以严格闭合预检缩小合法HTML。

RTF的[Data adapter](../AreaChain/Services/CoreClipboardRichRTFDecoder.swift) 先由[有界token审核](../AreaChain/Services/CoreClipboardRichRTFScanner.swift) 拒未知控制词、对象/字段/图片/二进制及未证实编码，再仅调用RTF Data解码；当前可靠范围是声明的ansi1252/Unicode控制与段落、实际返回的headerLevel，以及已审单层简单bullet/decimal和单矩形文字表。原token的list/override/ls/ilvl/start/template与textLists互证，原cellx/cell/row与NSTextTableBlock行列/span1互证；保空cell/Unicode/多段与原编号。列宽、marker尾缀等未映射属性明确loss并精确接纳，复杂/merge/nest/custom结构仍blocking，字体/强调/布局等列为变化；这不是完整RTF无损或所有RTF结构已支持的结论。转换2MiB/1000块/10000节点/64层是处理预算，不是原件容量或产品数量上限。运行证据和剩余范围见[富文本基线](redesign.md#剪贴板富文本转换的接续状态)与[RTF简单结构接续](redesign.md#rtf简单列表与矩形表格的接续状态)。

### 普通合成OCR作业与固定版本读取

[OCRInputs](../Packages/AreaChainCore/Sources/Domain/OCRInputs.swift) 与 [OCRResults](../Packages/AreaChainCore/Sources/Domain/OCRResults.swift) 固定有序ContentVersionRef/页号、方向/区域及engine revision、语言/模式、correction/auto/min-height和栅格DPI/尺寸/像素预算。结果保留实际尺寸/来源方向、文字、置信/位置及engineSequence；readingOrder仅确有依据时提供。原始observations与人工editedText分开，源版本不因资源current变化而改绑；核心不导Vision/AppKit，不据这些纯值宣称识别质量或平台能力。

[ResourceVersionRead](../Packages/AreaChainCore/Sources/ApplicationCore/ResourcePersistencePort.swift) 是openResourceVersion固定版本的受管读取：同一FD先完整分块hash，再提供每次≤1MiB的offset读取；起终核inode/size/mtime/ctime，EOF也验证，超inline资源不回原用户路径、不整文件载入Data。fixed、legacy blob、stage侧车及sync均非阻塞/no-follow打开后核实际FD类型，FIFO/特殊文件明确拒绝，避免把存储队列卡死；字节地址不出端口，句柄不是生产访问资格。

[OCRPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/OCRPersistencePort.swift) 在schema6用ocr_jobs与全局requests保存作业、逐页attempt/status、人工修订及原请求结果。OCRJobRef不冒充正式Record/Resource对象；作业有独立ObjectRevision CAS，错误页/顺序/配置/重复attempt拒绝，noText是有效空成果，failed保前页并停待明确resume。当前行关联最后实际变更请求，完整准入核定义/来源版本/当前结果一致，旧schema5只读拒绝保原件，CoreData2不支持。listOCRJobs仅按指定fixed source发现，一次同源多页只返回一个job，每页一致；不是跨版本历史聚合查询。与Task/Record/Resource共用请求身份，错kind/错UTF8载荷拒绝，未知提交按原请求resolve。

bindings追加保存OCR源修订和完整typed目标请求，旧payload不可覆盖；后续人工修订产生新的OCR修订，明确新输出用新目标请求追加关联，不永久锁死结果或要求重跑OCR。bind本身不写目标，原目标unknown先核对，不能拿后修文字重建已发payload。[OCRRecordPreparation](../Packages/AreaChainCore/Sources/ApplicationCore/OCRRecordPreparation.swift) 仅准备一条新记录或append-only DocumentEdit：按调用方冻结的来源/页标题分段，保fixed资源引用，不复制bytes、不覆盖notes/已有正文。新标题/归属日/时刻由明确准备输入固定；追加仍须原aggregate双CAS。页号保存在结果及标题，RelationRef仍只对象/版本，没有PDF页锚，不宣称点击直达该PDF页。

424包例/220源及FIFO red、编译0边界见[OCR包证据](redesign.md#普通合成ocr结果包证据)。App62263的19实例是历史中间轮；后续限定本机链见[OCR原生验收](redesign.md#普通合成ocr的原生验收)。仅普通临时合成资料与本机处理，未接云/私密转换、真实来源权限、通用流程引擎、OCR普通全文索引或生产授权；截图/clipboard/自动串联完整目标继续保留，性能、跨OS、强杀/断电未验。

### OCR的显式QA装配

[CoreOCRVisionRecognizer](../AreaChain/Services/CoreOCRVision.swift) 使用本机Vision accurate/revision3，运行时核支持revision与实际语言列表，显式优先zh-Hans/en-US，不静默换语言/版本。[CoreOCRPageRecognizer](../AreaChain/Services/CoreOCRPageRecognizer.swift) 只从ResourcePort取得固定受管版本；[CoreOCRRasterizer](../AreaChain/Services/CoreOCRRaster.swift) 解码前以≤1MiB分块核digest，用CGDataProvider随机回调供像素解码，不退原路径/整文件Data。PDF采用明确300DPI、24MP/12000边当前实现能力，超出拒绝而非按2048预览上限降质；尺寸精确转换与乘法溢出检查先于分配。图像按EXIF归一，保实际尺寸/来源方向；当前平台入口只实现整图/up输入，区域/额外旋转与多帧没有冒充支持。无文字、坏页/预算、取消分别反馈；observations保真实confidence、归一左下坐标与engineSequence，不伪造readingOrder。

[CoreOCRSession](../AreaChain/Services/CoreOCRSession.swift) 在原InteractiveQAWorkspace注入同库端口与buffer，[CoreOCRResultsPanel](../AreaChain/Features/Content/CoreOCRResultsPanel.swift) 仅嵌既有资源预览。多源和页顺序/fixed版本先冻结，逐页识别并保存；失败/取消保已存页而停，明确resume只处理未完成页，重开未完成不报成功。原observations与人工修订分开；修订草稿保原job级CAS与输入代次，回baseline仍是新输入，晚ACK/外连接新修订不自动吞掉或升CAS。未知OCR提交保原请求核对；pending来源页/操作摘要在登记时冻结，后续job完成仍可见；列表及More绑定source/代次/cursor，不把A条目拼入B。

结果页选择、首次指定页及open成功揭示都传完整OCRInputPage，固定版本和input.page与visibleSource同步。previewID/selection generation及独立job-read generation在入口拒旧UI、成功/错误晚回调；已完成读取但尚未揭示时close同样失效旧意图。来源不可用只显示该fixed/page错误，不留旧图/回current，亦不改变OCR/target数据。这是应用内部页导航；持久RelationRef仍无PDF页锚。

[CoreOCRTargetPreparation](../AreaChain/Services/CoreOCRTargetPreparation.swift) 复用包OCRRecordPreparation与原Task/Record聚合规则；仅明确输出才冻结完整请求。默认新Record一条，按来源/页码标题分段及fixed资源引用；新Task标题显式，append保已有富正文并走原双CAS，同对象dirty拒覆盖。[CoreOCROutputs](../AreaChain/Services/CoreOCROutputs.swift) 在job耐久bind完整payload/源修订后才提交目标；bind未知尚未确认时target调用为0，核对未找到也不绕过。目标unknown用原request先resolve，不用后修文字重算，不重复append。真实成功回执单独确认效果，再读权威当前目标并复用Task/Record的clean ACK；精确Task执行/Record对象同步，晚dirty保输入旧CAS，历史回执不降级当前clean编辑器，刷新失败不抹成unknown。

[CoreOCROutputPanel](../AreaChain/Features/Content/CoreOCROutputPanel.swift) 始终列出每个持久binding的目标/操作/源修订及完整Invocation+Request，重开states空仍显示未核对与同typed核对/重试入口。确认耐久的unknown意图可重开从source发现恢复；未确认OCR请求或唯一草稿仍拦关闭。结果/输出/资源预览采用实际AX逻辑组，保子按钮可达；识别文字不自动进入命令执行或普通全文索引，明确写入Task/Record后才按其既有正文检索。原生与CUA范围/失败证据见[OCR原生验收](redesign.md#普通合成ocr的原生验收)，不扩大来源授权或生产边界。

### 普通链接收藏

[BookmarkSnapshot](../Packages/AreaChainCore/Sources/Domain/BookmarkSnapshot.swift) 持有独立的资料库对象引用和修订。网址原样保存，重复网址可以各自有标题和备注。HTTP(S) 地址需有有效主机及选填端口；支持国际化网址、普通 IPv6、查询与片段，拒绝凭据、非法转义和不合法的地址分隔。IPv6 区域标识与 IPvFuture 当前未纳入。没有手工标题时显示主机名，保存值仍为空。此入口只做本地语法验证。

[BookmarkPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/BookmarkPersistencePort.swift) 复用对象根、预期修订和全局请求表。schema18 新增 bookmarks 表、bookmark 请求种类及集合成员种类。创建、改动、回收及恢复在原 IMMEDIATE 事务同时保存快照和原请求。回收保留身份、字段与已有引用。历史按前像拼成完整的已提交链，无变化结果也须逐值来自该链。不确定结果按原请求核对；应用在确认原提交后另读当前头，留住较新的文本输入。旧格式先只读拒绝。原受控写审计与完整准入使用同一表名单。

收藏没有正文版本。共用正文引用和集合成员按对象读取当前活动收藏，回收期间显示不可用，恢复后重新可达。搜索匹配收藏自身手工标题、原网址及备注，打开时复核对象修订与命中位置，正文引用不会扩张来源匹配。合成工作台只装配一个[收藏页](../AreaChain/Features/Workspace/CoreBookmarksPage.swift)，按钮、完整命令与文本草稿使用同一动作。离线版本在下节描述。真实联网和日用迁移另行验收。

### 离线收藏正文和固定图片

离线抓取先登记 [BookmarkOfflineIntent](../Packages/AreaChainCore/Sources/ApplicationCore/BookmarkOfflinePersistencePort.swift)，冻结收藏、原网址、对象修订与离线版本。schema19 新增准备请求、成员与版本表。准备清单中的成功图片沿原受管资源写入做字节校验，成功发布事务同时登记这些资源与离线版本并复核原收藏修订。准备中断不造空版本。已准备的原请求可核对和重试，既有准备字节按原路径保留。提交成功事实与以后图片是否能读分开。重新抓取按提交序号追加版本，手工标题、备注和已保存的旧版本保留。内容版本引用进入同一原生收藏页，当前对象引用仍打开元数据，固定引用打开指定离线版本。全库搜索只加入该收藏最新已发布正文。

[平台取回策略](../AreaChain/Services/CoreBookmarkHTTP.swift) 在每次请求、重定向与图片资源读取前批准目标。地址策略拒绝 IANA 特殊用途、本机接口地址、混合公私地址和非公开名称。NIO 传输以通过的数字地址拨号，核同一对端并保留原 Host 和服务证书身份。TLS 采用系统根和原名核验，在受控后台使用本地证书与吊销事实，禁止补取中间证书及在线吊销查询。处理不使用代理、浏览器会话、凭据、自动重定向或自动压缩解码。公开地址策略约束应用自身实际拨号目标，运行环境透明路由与 VPN 不在本单元的控制范围。

正文 UTF-8 输入最多 2 MiB。每个响应的头限制为 32 KiB。每链至多 5 次跳转，本次获取和准备共享 45 秒预算。图片最多 20 个固定版本，单个最多 2 MiB 与 1600 万像素，全部传输分配 12 MiB，失败传输消耗已分配额度。静态正文抽取忽略脚本、表单及不能保存的交互内容。图片缺项在原位置显示原因。原生缩略图串行解码，每个限制长边 512 像素和 2 MiB 像素缓存。本轮隔离 QA 只装配登记的合成响应，真实适配器未在日用启用。

### 手动集合与请求核对

[CollectionSnapshot](../Packages/AreaChainCore/Sources/Domain/ManualCollection.swift) 保存集合标题、修订、时间及墓碑。手动集合保存有序成员，智能集合保存查询。类型一经创建即固定。手动成员有稳定的 RelationID，引用同库原事项定义、记录、资源或收藏。资源 current 与各个 fixed 版本是可并存的完整目标。同一目标重复加入保留原快照，移动保留关系身份，回收保留成员关系和原对象。

智能集合显式保存四类内容范围或其子集，使用同一 `ContentSearchQuery` 及原直接标签谓词。查询修改沿同一个集合请求及撤销账本保存精确前后值，名称和查询可同时撤销。创建时冻结匹配 locale，后续只改条件不重算 locale。标签后来进入回收站时，集合和条件仍可读，执行时返回条件不可用。集合回收、检查和恢复只处理集合本身，不执行查询。持久化集合 payload 和原请求仅智能变体使用新格式。schema 41 保留对旧库的拒开边界，旧手动请求仍沿原编码。

页游标与打开命中绑定集合修订、查询及同次搜索快照。发布结果前再次核当前资格，资源在实际呈现前也核原视图来源。回到原集合重新读取已保存查询。工作台确认内容或标签改动后，重读可见的智能集合并保留未保存草稿。另一连接的改动通过显式刷新、返回及旧操作票失效反映。结果只引用原对象，未创建成员或副本。

[CollectionPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/CollectionPersistencePort.swift) 统一提交、列表、权威目标读取与历史核对。手动集合在 schema13 引入 collections 和 collection_members，当前 schema24 沿用原对象根、写审计与全局 requests。提交以预期修订校验，在同一 IMMEDIATE 事务保存快照、成员索引与请求结果；集合变更不可重复使用该对象已发布的修订，历史准入也核对成功修订的唯一性。准入检查快照、关系顺序、目标种类、固定版本与完整请求历史。task、record、resource、ocr、collection 共用请求主键，错类型明确拒绝。旧 schema12 非空合成库通过原格式夹具验证只读拒绝，主库、WAL 与受管字节保留。CoreData2 未装配集合。

schema17 新增集合恢复请求的持久编码，表结构沿用。schema16 及更早库在可写打开之前拒绝，保留原件。恢复以当前墓碑的预期修订为前置条件，只翻转状态并生成新修订与修改时间。集合身份、创建时间、标题和有序关系保持不变；以明确对象 ID 和相同活动修订提交恢复时记录 noChange。

已观察墓碑之后，活动候选须与同一读事务的权威头逐值匹配，并沿已提交请求的完整前像链证明从该墓碑到活动头经过恢复。集合页、单项核对和导入批次复用同一窄验证。每批在一个读事务内完成全库准入，按对象读取当前头，一次扫描相关提交历史并复用每对象的完整前像链。调用方去除逐值重复的核验请求，检查逐项返回的原核验值、顺序及结论，整页通过后才发布结果和游标。旧回执继续只证明历史请求，当前集合作为独立读投影。批次恢复复用原导入请求和成员成果。

[CollectionStoredResult](../Packages/AreaChainCore/Sources/ApplicationCore/CollectionStoredResult.swift) 从完整原请求、必要基线、输出及提交身份重建并校验成功或 noChange。会话内不确定提交保留原意图，先 resolve，再按明确的 retry 决定是否提交同一请求；未落盘意图尚无跨进程恢复。无本地意图时 resolve/retry 均只读核对原请求，再走独立的当前集合读取。核对历史只确认旧效果，随后单独读取当前头。曾见墓碑后的活动值依恢复链资格发布；当前读取失败保留命令输入。

[CoreCollectionsSession](../AreaChain/Services/CoreCollectionsSession.swift) 在显式 QA 工作台装配。只开放单一集合页和普通合成库，成员打开复用事项、记录和资源入口，统一搜索只读自身标题。直接打开后续页的集合可先加入展示；加载更多先核对整页版本、顺序和游标，再按对象合并展示。日用 SwiftData、菜单栏与原搜索装配仍在运行。查看[限定验收及待接范围](redesign.md#手动混合集合的接续状态)。

[CollectionParentPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/CollectionParentPersistencePort.swift) 读写单父无环图。schema20 引入归属图修订、边和原请求的同事务保存，schema24 沿用该布局。新请求须匹配全图和两个活动端点的预期修订。旧已保存请求可按原身份重放，包括端点已回收时。准入按本机追加账本顺序核对该请求当时的图修订和活动端点头，再重放森林并比对持久边。该顺序服务于当前本机格式的准入与历史分页。

回收、恢复、标题编辑和内容排序仍沿原集合快照。父集合回收时保留图边，子集合仍在活动列表，详情标明父已回收。父恢复后原关系重新可打开。直接子集合分页的游标绑定图修订、发出连接与读快照观察值，活动状态变化时重新读取首页。归属详情按当前选择代次发布，先完成整页和恢复资格检查，再记录所见墓碑。归属历史回执只证明原效果，恢复输入按当前子集合的单独读取结果确认。原集合页与统一命令共用动作和输入代次。见[嵌套集合限定范围](redesign.md#嵌套手动集合的接续状态)。

### 普通 Core 快捷键管理

同一「快捷键」页根据宿主注入绑定。普通工作台只编辑搜索、工作台、设置、退出与当前记录保存五项。搜索继续沿独立域原键；其余使用白名单动作的固定键。值只保存默认、停用或键码和修饰位的版本字节，应用内确认、失败和未知读回沿同一实现。碰撞、失效的录制或命令保留原值及后来输入。已存在的搜索自定义 ⌘0 优先于工作台尚未自设的默认键，默认键暂不响应；不会据此注册系统键或改写保存值。新分配仍保留各项默认归属。撤销与重做使用应用历史，回放核原值、版本和当前绑定资格。全部恢复逐项确认，遇失败或未知停止，已确认效果仍可逐项撤回。

普通应用菜单的工作台、设置及退出各有一个等效键。原生项目保持原动作和明确菜单身份。冲突检查只排除同一个原生项目。菜单更新及派发分别核已捕获绑定。退出仍沿原确认和待定请求保护。当前记录只在工作台现有窗口事件链处理，原生等效键、文字组合及撤销优先。编辑器须仍可见、已挂载、属于当前同库端口和草稿，且没有待定保存请求。切页或切换到预览后不使用原编辑器。普通设置不启用旧热键中心及其系统注册。

### Core 同库业务历史

[BusinessHistoryPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/BusinessHistoryPersistencePort.swift) 从同库 [BusinessEffectLedger](../Packages/AreaChainCore/Sources/LocalData/BusinessEffectLedger.swift) 读取业务顺序。schema22 引入了在修改事务内登记显式递增的效果序号并推进持久上界，正式请求关联原 `requests` 身份和提交，基础事项和正文操作登记确切来源与修订。收藏离线发布聚合其事务内的图片资源。OCR 自动进度、编辑草稿和发布准备由各自日志保存。用户主动修改识别文字生效时进入业务历史。读入时核序号、原证据、分支与集合物理头。一千条只是查询展示窗口，存储保留事实。[接续记录中的分类表](redesign.md#core-业务历史与撤销的接续状态)列出实际写入口。

集合改名沿原 [CollectionLocalStore](../Packages/AreaChainCore/Sources/LocalData/CollectionLocalStore.swift) 的 `replace`，授权的撤销和重做也由该事务生成新版本。新请求绑定冻结的业务头、原效果、方向、当前物理修订、新修订与时间。原记账、生成的集合回执和分支关联一起提交。连续撤销依历史重放确认当前物理修订及完整集合内容，恢复标题时保留成员身份和顺序。后来成功的业务修改结束重做分支，失败、无变化及原请求回放保留分支。不能安全撤销的栈顶阻止继续向前查找。

[CoreBusinessHistorySession](../AreaChain/Services/CoreBusinessHistorySession.swift) 只保留会话中的待核对请求和界面投影。已保存的历史回执可按明确身份重读，再独立刷新当前集合。当前 Core 工作台窗口的快捷键沿 [WorkspaceBusinessHistoryKeys](../AreaChain/Features/Workspace/WorkspaceBusinessHistoryKeys.swift) 检查挂载和焦点，文字编辑交当前 AppKit 管理器，其余走同一个 Core 业务动作。App 设置作用域沿工作台注入的会话历史，资料库历史在同库持久保存。日用的旧历史及其外部 JSON 继续由原宿主负责。

普通事项完成和重开沿同一历史处理。schema23 起业务候选与回执区分集合和具体事项执行。恢复在原事项事务内追加 format 4 状态恢复事实，写入前核对全库历史头、原请求与当前物理执行，以及完整未改字段。新事实携带当次操作时间与原有效完成事实，包括未知发生时间，原事实保留。有效完成时间由领域投影读取，普通新完成仍生成新的时间。当前执行含恢复事实时，读取核对其位置、内容和已提交恢复回执。普通任务提交、旧候选及只读查询均无权创建此类恢复。管道的原搜索条件保存在原请求的既有历史中。

schema24 的普通事项说明与记录编辑撤销从原请求提取完整前像和结果。历史补偿以原对象和当前元数据、正文修订校验，写入新的 Task format 5 或 Record format 2 请求。已实际发布的元数据及正文修订登记在同库身份索引。只有核对过的历史补偿建立各字段修订到逻辑端点的映射。编辑恢复保留原结构身份，事项执行及其持续追加的事实保持当前值。记录的标题、归属日与正文一起恢复，保留创建时间并更新修改时刻。重新引入的引用在写入事务内核对目标及版本元数据，自身固定引用可绑定已发行的同对象旧版，或同一提交实际发行的最终新版。受管字节沿原打开入口检查，实际缺失时反馈。原固定选择保持，反链根据当前正文关系读取。

### Core 总览的只读统计和钻取

[DashboardReadingPort](../Packages/AreaChainCore/Sources/ApplicationCore/DashboardReadingPort.swift) 以资料库、统计时区和读取时刻冻结查询。今日及近 7 个民事日读取当前计划，过去 365 个民事日包含今天，按当前有效完成的真实时刻归日。只在全阶段完成后发布计数。计划待定独立于分母，当前顶层完成时刻未知的执行另列为全库无法归日的项目。无适用分母以空状态表示。源扫描页有候选预算，现行同库完整性审计仍在每次读阶段执行。

默认以没有当前父关系的活动定义之执行计量。今日子项另读活动顶层定义的直接子定义。回收父定义保留关系，存活的孩子不会升成顶层。计划扫描复用物理执行及规则派生的互斥判据，保持完整执行身份。跨日计划可以进入多个日桶，同一范围只消费该执行一次。完成活动只读当前有效事实，重开移除当前量，业务历史保留原事实。记录、资源和收藏的近期范围是近 30 个民事日的创建时间。活动普通对象进入元数据统计，打开资源时沿原入口校验实际字节可读性。

总览各源阶段及其明细使用同一连接读观察。原钻取票绑定固定指标和读锚，覆盖不足继续读取，跨连接或库变化明确过期。摘要仅显示最近 12 个内容预览，精确类型计数按全覆盖计算，明细按稳定身份分页。待处理沿原三通道只读首扫描片，包含所有层级，既有排序预算可能只产生空续页。链接打开原待处理当前查询，沿用该页自己的系统时区与事项筛选。详细数据仍走原事项、记录、资源和收藏入口。返回原指标时重新查当前有效范围，已保留的编辑草稿由原会话管理。

### Core 总览分布

四象限读全域活动顶层的一次性未关闭执行，状态为未开始或进行中，未安排和仅有截止也入四象限。四类按当前定义优先级互斥。未来排期用同一范围的有效计划开始民事日严格晚于统计区今天，全天沿原开始日，时点与区间按选定时区分类。已知时刻在民事日期可存范围以外仍可比较先后。今天开始并跨到明天、只有截止和计划待定均不计。原待处理预览保持独立的通道及日期范围。

启用规则按活动顶层重复定义的规则头计数，定义无执行或有限规则的机会已经耗尽仍可计。暂停、结束和回收排除。标签逐个计活动顶层一次性执行的全状态总数和当前有效完成数。不同标签可以有同一次执行。已回收标签及非活动关系不参与，子项不会继承标签或在父回收后成为顶层。前四个有匹配的标签和完整标签目录以 Core 的稳定对象次序展示。全部活动标签目录含空标签。

原物理阶段合并计算四象限、未来计划与完成活动。标签沿关系主键取有界原候选后才筛活跃资格，成员内沿执行主键续扫。原库可表示的同定义多执行逐次计数。候选预算不含每次数据库读沿用的完整性审计。摘要、标签目录与钻取共用原锚。规则行进入原事项定义，标签行进入原标签，原标签页继续有自己的成员范围。对应数字的明细保持原分布条件。普通改名可回返重读，标签换对象或回收清退原详情返回票。相同名字、恢复后的对象或替换后的端口均须重新读取。

### Core 待处理

待处理使用同一个事项资料库及执行身份。领域匹配读取冻结的观察时刻、显示时区和范围，区分实际计划结束、独立截止与未来开始。日期截止在原时区的每次跨界或回拨时重新判定，保存值仍是原日期和时区。即将的日期截止可等于窗口右边界，绝对时刻截止在半开窗口内。全天计划按照显示区民事日期判定资格，实际日界只用于排序。

过去按实际时刻的 UTC 日期分段，从最近到更早。每段保守投影到显示区生成候选，在物理记录与规则应用都查完后发布排序结果。即将在所选窗口内合并后由近到远排序，同一执行可显示两个原因，由最早匹配的事件决定位置。小页保存有界的候选键与选择凭据，可在空页继续，并核对原查询及连接读版本。现有全库完整性审计与有限候选扫描分开。已发行执行及受保护例外作为原物理行读取，派生使用原应用、暂停区间、回收时间及槽身份。阅读不创建执行。

待处理保有独立查询、焦点和详情返回。与今日、日历和四象限共用一个计划读取队列，实际写入仍沿原事项动作。读取回包核对请求、页面和资料库端口，选择变化只使旧行操作失效。页面随激活、时钟、时区、民事日或已知事件边界更新。打开原详情后，返回凭据在原查询的已知边界到达时失效。未扫描完的读取得不到完整计数。后台常驻提醒和无法取得原始开始时刻的回收规则留待各自定义。

### Core 今日

原今日页签共用日历与四象限的计划浏览会话、工作队列和原执行动作。今日的单日范围独立，以当前系统显示时区求实际民事日和下一日边界。应用激活、时区或时钟变化时重新核对。旧行、续页、详情返回和后台回包在使用前复核当前日期和时区。跨日重新读取，草稿和待定提交仍由原事项会话持有。

当前安排按执行身份展示各状态。已完成、已跳过、已取消独立计数，待处理计划另列。候选尚未读完时不展示总数，未安排及仅有截止的执行不进入今日计划。今日日期变化不产生执行事实。

「昨天未完成」读取显示时区的前一民事日，沿原计划范围保留未关闭执行。「即将」使用待处理的同一七日查询、排序和原因，预览只持有自己的页、游标及选择。区块和完整执行引用一起识别页面位置，跨日计划可在两个区块出现，原完成动作始终提交明确的一次执行。

原计划读取队列全程串行。同页主清单与两个预览各自保留最新待查请求，切页清退旧页等待项，折叠只停止相应区块。回包核对实际民事日、区域、页面、端口和读取身份。只读发布不依赖后来有没有更改指令，确认命令仍核对精确输入代次。打开原详情验证执行资格，回退核对原窗口、编辑器、区块和时间，重读该区块并保留原草稿。

### Core 事项共用筛选

今日的当天、昨天及即将共用今日所选筛选，待处理和全部事项各自持有同样规则的独立会话条件。直接标签使用同库活动标签及任务定义上的直接关联，未标标签以无活动直接关联判断；优先级来自定义，提醒只看该次执行已保存的实际提醒。未物化派生执行无已保存提醒。全部事项普通或指定计划日仍读一次性事项，重复范围沿原规则，零执行定义保留原搜索、引用和定义详情入口。

全部事项、计划范围和待处理分页均在原读事务内筛选。游标绑定完整条件、范围及数据库读版本，工作预算耗尽可返回空页和继续游标。已读页的凭据与原完整执行引用绑定，作用于范围来源的行操作。过滤行写入在原事务中先核原请求与可能存在的回执，再于第一次物化或写入前核原读版本和原筛选资格。无关写入也可能使旧读版本失效。未知写的原请求与原凭据只在当前会话保存，原回执可核对；未提交并且凭据失效时须由用户重新选择和发起。原请求格式、同库账本及 schema42 沿用。

列表筛选保护列表选择，不改变通过明确对象身份发起的独立动作。详情及编辑草稿沿原会话持有，过滤后的返回重读原范围。Core 条件只在当前工作台会话中保存；旧偏好、菜单栏共享及捕获来源未接。

日历、四象限和安排各自按原日期范围复用这组条件。四象限从已过滤的重复执行更改共有优先级时，窄提交入口只接受优先级编辑，沿原定义事务的原请求及回执检查。在实际写入前，同快照核对指定执行、原筛选及读取版本。已记录执行须仍开放且受原重复机会保护。派生执行验证原槽依据，改优先级不物化执行。未知结果恢复先查原回执，未记录时沿原请求及原读取凭据重试。本次接入沿用现有资料库格式。

### Core 全部事项默认列表

普通活动列表按对象身份稳定分页。在同一资料库读事务内，一次性定义读取其唯一执行，重复定义只读取当前定义及共有正文修订。零执行与多次执行的重复定义都只出现一行。暂停、结束的定义保留，墓碑只在原回收路径读取。候选和筛选都受固定扫描预算约束，游标包括条件、顺序和连接读版本。

默认列表选择有提醒或无提醒时，只核对一次性执行实际保存的提醒。重复定义不按历史执行或零执行推断提醒，重复事项按次筛选使用原「计划日期范围」。范围内的执行各自核对提醒，原一次性事项的显式单日查询保持原范围。

定义行打开核原页面、端口、过滤读版本和所见定义及正文修订，进入原共有编辑器。原规则操作仍要求明确槽边界。执行操作沿原日期和范围入口，保持完整执行引用。返回普通列表重读首页，已有草稿保存在原编辑会话；从较深页返回时继续翻页才可定位旧行。搜索及引用候选各用原查询。

### Core 计划日历

原日历页签只在工作台具备事项计划范围端口时装配。日期、月周范围、展示时区和焦点归日历浏览会话。与全部事项共用同一范围页校验及原事项动作。月格、周日期和键盘沿现有 Daybook 组件，日期排列使用前推公历和工作台地区首日。实际计划按展示时区的半开交叠查询。未决计划按原日期单列。

每个工作台同时运行至多一次日历范围读取，并只保留最新待读请求。结果及命令确认核对当前工作台、日期界面世代和输入代次。结果分页尚未结束、游标失效或时刻无法确定时，不报告完整数量。打开派生条目只读检查原执行凭据并打开原定义。状态和明确区间修改仍由原事项会话接受后提交。详情返回票核对原窗口及实际编辑器，再重读原范围。

### Core 安排

安排复用 `CorePlanBrowseSession` 的月范围、当前资料库端口、分页及共用读取队列。以 `OccurrencePlanRange` 核对每个日列的实际交叠。同一读取结果发布时生成执行到日列的展示投影，续页重新投影累计结果。排期使用半开结束边界，跳日可留空列，时间点单独标记。原计划和截止保留完整值，图形裁剪只用于呈现。物理与派生执行沿完整执行引用选择，未决计划从原范围单列。

回包核对读请求、月份、页面和资料库代次。页面仍显示原月时，读到的结果可以发布并保留后来输入。只有精确匹配的提交代次可确认命令。原详情返回继续核对端口、页面和草稿身份，原完成动作触发同月刷新。旧 `GanttSpanStore`、SwiftData 投影和直接拖改由原宿主持有。

优先级排序使用 [窄有序计划读端口](../Packages/AreaChainCore/Sources/ApplicationCore/TaskOrderedPlanReadingPort.swift)。原扫描在两种来源上核对真实交叠和筛选，先按已安排与未决分组，再按优先级及完整执行引用排序。游标绑定顺序、原日期范围与时区、筛选、页大小和读取版本。每批最多保留页大小加一条轻候选，扫描未完成时只返回续页，已完成后才读取输出候选的完整结果。下一批以已经输出的末键为严格下界重新扫描。派生执行仍不写入，原前置全审继续执行。

扫描每次沿原 512 步与时区转换预算，候选内存随页大小增加。若扫描源候选为 N、匹配行有 M、页大小为 L，完整有序读取需要约 N × max(1, ⌈M/L⌉) 次候选检查。前置全审及读取完整结果的成本另计。该方案沿用现有格式，未建立大库有序首屏耗时上限。

### Core 四象限

四象限与日历、今日共用计划范围读取、校验和工作队列，各页独立保留日期、展示时区、范围和选中项。四象限按真实计划交叠选择所见日，只分组未关闭的执行。待处理时刻计划另列。尚未完整分页时不显示零条空态。

四象限卡片和命令使用完整执行引用。原生拖放在工作台内只传临时标识，目的地先接管后读取载荷，回包仍复核原布局、选中行、挂载和输入代次。最后一次实际读取确认该行资格后，建立修改原定义优先级的意图。定义事务沿原定义和正文修订检查。该事务不锁定此前读到的执行槽。一次提交只改事项优先级，不产生执行或改动原计划、提醒和事实。

### Core 命令管道

[CommandBinder](../Packages/AreaChainCore/Sources/ApplicationCore/CommandBinding.swift) 按原词法树和实际已登记声明检查最多 32 步。`search.query` 的当前契约为 v3，供独立查询、帮助和新管道共用。App `task.complete` 保留原 v2。[CoreCommandPipeline](../AreaChain/Services/CoreCommandPipeline.swift) 捕获界面输入代次、运行和库身份、端口世代、时间及实际登记动作，按序等待该次类型化结果。旧管道的 v2 查询只从原持久绑定进入兼容执行。管道使用与界面相同的查询条件、正文匹配和直接标签谓词，结果独立于当前搜索页和显示分页。`search tasks` 只从完整搜索快照筛选，结果为零或不唯一时完成步骤拒绝。

事项完成先权威读取命中的定义和唯一执行，核对定义与正文版本。schema21 引入把这两个版本纳入原状态请求 format 3 的一部分，沿同一完成事务再次核对这些版本、唯一执行与原执行修订。普通直接状态请求沿用 format 1，时间请求沿用 format 2。相同请求身份下有无版本条件或条件不同均拒绝。写入后按完整领域变化、回执类型和原请求身份核对，刷新失败仍保留已经提交的结果。

普通合成资料库 schema 25 开始保存运行描述、有序步骤和运行修订，见 [PipelineRunPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/PipelineRunPersistencePort.swift)。登记先于第一步，保存原输入、完整绑定声明及参数、库、匹配语言、提交时间和预算。步骤保存完整查询快照及事项筛选结果，两者各有 32 MiB 编码上限。运行列表只取轻量摘要、每页至多 100 项，选中后读取完整运行。冷打开、选择和核对均无业务写。恢复时使用已封存的结果，仅未取得耐久记录的读步骤可重做。

schema 42 为 v3 查询及阶段结果使用带版本编码，旧 v2 编码保留。首次登记在同库事务内核对输入中名称或显式标签 ID 与提议身份的映射。筛选读取使用保存的查询，不重新解析名称。查询与唯一待完成事项的标签边身份、边修订和标签生命周期见证取自同一读取。临时连接身份只用于首次封存。准备和提交只复核该次选定事项、查询和见证，不以界面所有内容的读版本作为写资格。无关写入不会使筛选失效，后来新增的命中也不会加入。

最后一步先在写事务复核唯一执行、定义和正文版本，再耐久准备原任务请求，并固定当时的完成时间。普通事项及 OCR 入口拒绝占用此请求身份。业务效果、原请求回执、业务历史与运行完成在同一 IMMEDIATE 事务提交。提交按执行及正文等修订检查，首次准备之后的重试沿原请求和时间。暂停和停止与提交竞争同一运行修订；已提交效果保留。异步工作或结果未明时阻止关闭和重连，已核对的耐久运行可安全留待用户在新会话继续。当前只实现两读一步本地写，多次业务写入或跨服务流程另外维护。

标签只改名可继续。查询后已选关系解绑重绑，或已选标签回收恢复，则旧运行的写资格失效。拒绝会保留前两步和已有准备请求，准备前拒绝不会产生任务请求。跑完的运行按历史回执核对，条件后来变化不会重新执行它。智能集合的查询来源不进入管道。

### 同库标签目录与直接关系

[TagPersistencePort](../Packages/AreaChainCore/Sources/ApplicationCore/TagPersistencePort.swift) 保存稳定标签身份、展示名称和元数据修订。schema26 在普通合成库内以活跃名称键唯一、关系身份及独立修订存储事项定义、记录、资源、收藏和集合自身的直接标签。名称键共用 [TagName](../Packages/AreaChainCore/Sources/Domain/TagName.swift) 与旧 TagSyntax 的修剪、规范组合、POSIX 大小写及宽窄折叠。SQLite 键再以 NFC 序列化，展示名称仍保原字样。

回收保留关系和身份，解除其在当前查询中的生效资格。新活跃标签可用同名，恢复时重名拒绝。可以明确为已回收标签改名后再恢复。关系增删按独立关系修订检查，目标的正文和对象修订保持原值。原请求编码、真实效果与全库业务历史同事务保存，无变化和回放不追加历史。暂未支持业务撤销的标签效果在到顶时明确停止。

普通文字查询只按标签自己的名称产生标签命中，并计入全库对象预算。标签不参与正文、引用计数或旧事项筛选。打开标签命中回原标签页，保留原查询输入及结果。成员读取使用同事务的真实关系和各类元数据投影。它不为成员造文字命中，也不沿父子、集合成员或引用查询继承标签。活列表分页位置绑定原查询范围。原标签页打开成员须核对当前标签修订、直接关系及对象物理修订。返回原标签时按已加载成员数量重新读取当前关系。

### 当前资料库自身文字搜索

[ContentSearchPort](../Packages/AreaChainCore/Sources/ApplicationCore/ContentSearchContracts.swift) 的 query 固定资料库、原始查询文字与 locale；LocalData 在同一次只读事务完成既有完整准入及 Task definition/Record 的自身标题和当前正文扫描，Resource 按自身名称与备注参与，活 Collection 按自身标题参与，均按 ObjectRef 合并命中。段落、标题块、引述块、列表、代码文字及表格格文字可命中；对象引用块自身无文字，不展开目标标题/正文或引用环，关联内容继续走 backlinks。匹配显式忽略大小写及重音、保留全半角差异，不搜索原始 JSON、机器字段或代码语言标记；不宣称与每个 OS 的 localizedStandardContains 完全等价。

ContentSearchSnapshot 已物化命中及标题/块/表格 BodyLocation，按稳定对象身份排序；page 只切该快照，cursor 同时绑定 library、原始 query、locale 和 snapshot ID，页大小1…200，不拼接 live 列表页。命中分别携真实元数据 ObjectRevisionRef 与可空正文 ContentVersionRef；合法无说明任务仅标题命中，open 返回 metadata-only 结果，不补造正文/版本、不选择某次执行。打开前 openSearchHit 在新只读事务权威核对身份、两类修订及原位置，失效明确 staleHit/重查，不跳相邻块。

查询不写根、正文、请求或标签，不在搜索查询中改动 schema 或索引，不封存受控写资格；private、错库或损坏沿普通临时合成库边界拒绝，CoreData2不实现此端口。对象/命中预算耗尽为 partial；协作取消为 cancelled，均不能展示为完整空结果。取消在准入逐行、对象/块/格与完成边界检查，单次 SQLite 语句或单文档解码不能硬中断，预算不跳过完整准入。377包例及源码证据见[搜索包证据](redesign.md#当前资料库搜索包证据)；App异步会话、统一动作与单一结果区已有本机合成QA证据，见[原生搜索验收](redesign.md#当前资料库搜索的原生验收)。377及该轮原生搜索证据未覆盖资源；资源名称/备注的包扩展由上节398证据另证，App资源限定全链见[资源原生验收](redesign.md#普通合成资源的原生验收)。收藏、FTS与搜索性能预算未覆盖，完整目标继续保留。

[CoreSearchSession](../AreaChain/Services/CoreSearchSession.swift) 在可取消的detached worker运行同步Port读，输入沿既有120ms合并；新查询、清空、命令模式或换库立即失效旧job，发布核代次/库/query。分页仅切冻结snapshot；CoreSearchSource在渲染时冻结context/snapshot与明确位置，旧q1按钮先拒且不取消q2，同一当前快照的新open意图（包括无效目标）才失效旧open。UI控制不取得其它命令的输入消费权，完整命令只按自身原文+输入代次恢复或消费；新输入、原页草稿和pending继续保留。

Domain 的 [ContentSearchQuery](../Packages/AreaChainCore/Sources/Domain/ContentSearchQuery.swift) 统一承载查询条件。普通搜索缺省仍含六类。显式类型取并集，直接标签取交集，均在候选预算前过滤，文字仍查原对象自身。任一指定标签不可用则整个请求失败。仅有过滤条件时，命中以整对象位置打开。筛选结果的翻页与打开核连接快照，打开另复核当前对象与标签关系，即使目标修订未变。资源在异步读取与解码之后还核同一过滤资格，条件核对不读受管字节。旧管道继续绑定原查询契约，原编码拒绝持久化筛选值，本单元不升 schema。

[CoreSearchResultsView](../AreaChain/Features/Content/CoreSearchResultsView.swift) 嵌在原MainSplit内容槽，标题明确搜索结果，不继承旧tab/日期/过滤器。query/next/open/cancel/clear同registry动作可达，候选只填命令；空、错误、partial、cancelled分别反馈。搜索打开用权威复核返回的对象快照，沿同一只读预览；无说明任务只展示真实标题/无正文提示，既不造Doc也不选执行。按钮与完整content.close均回原query/结果，只消费本次控制命令。

[CoreDocumentLocationReveal](../AreaChain/Features/Content/CoreDocumentLocationReveal.swift) 只附当前只读对象/块/格，待实际clip/document几何就绪后沿自身祖先链显露外纵向/内横向目标，不找全窗口第一个scroll。真实visibleRect满足才完成；frame及各doc目标转换rect去重，布局变化可重试，无timer/固定sleep。完成后不持续回拉用户滚动，新的文档导航身份才重新显露；搜索与引用共用同一正文锚。首次深格原CUA失败及修后双clip/再次导航证据单列于原生搜索验收，未修改数据或匹配规则。

### 原生事项的显式 QA 装配

[CoreWorkspaceAssembly](../AreaChain/Services/CoreWorkspaceAssembly.swift) 从已打开的事项、记录、对象定位与搜索端口组装基础会话。它用事项会话的资料库身份、输入缓冲与动作注册表连接记录和搜索，使用调用方提供的工作台导航。真实 QA 和搜索测试夹具共用此入口。QA 宿主独立负责描述符、临时库、内存壳、受限文件来源、命名剪贴板、截图服务及关闭与重连。

隔离 Core 工作台使用 [IsolatedCoreWorkspace](../AreaChain/Features/Workspace/IsolatedCoreWorkspace.swift) 按已装配能力提供侧栏、页头和正文。事项只在「全部事项」显示；记录、集合、资源和剪贴板分别依赖对应会话。未提供或程序化跳至不支持的页签显示不可用，也不显示旧任务检查器或隐私入口。日用工作台仍沿原宿主与 SwiftData 路由。

同一 App 的 [InteractiveQAWorkspace](../AreaChain/App/InteractiveQAWorkspace.swift) 只在通过早期身份门禁的交互 QA 分支构造：显式合成会话供 LocalData 使用，旧 SwiftData 只建立无自动保存的内存外壳。不经过生产启动服务、App Group 资料库、钥匙串、云、通知或日历。App/测试链接本地共享包，工程部署下限为15；正式应用源码已接现有普通工作台启动装配。编译链接与 QA 接入只提供隔离证据。

现有“全部事项”宿主注入 [CoreTaskSession](../AreaChain/Services/CoreTaskSession.swift)，按钮与顶栏命令共用 `StandardActionCatalog.coreTaskActions` / `CoreTaskAction`，文本走共享 parser/binder/目标 resolver 与 Domain freeze，再提交真实聚合端口。`CoreTaskEditDraft` 按对象保留输入和双 CAS 基线；原请求身份与来源保留到结果确定，resolve/retry 只结束对应提交，期间新输入按 UTF-8 字面比较保留。未提交命令与唯一草稿阻止正常退出并显示反馈，窗口关闭不销毁会话；不宣称拦截强杀或实现草稿灾难恢复。

当前 QA 在原“全部事项”和“灵感手记”入口分别装配 CoreTaskSession 与 [CoreRecordSession](../AreaChain/Services/CoreRecordSession.swift)，由 [CoreWorkspaceSession](../AreaChain/Services/CoreWorkspaceSession.swift) 共用 registry、输入 buffer 和导航。记录标题可空、归属日必有，首次 prepare 冻结今日/时刻/新身份；编辑保创建时刻，重试原请求不重新取今日。恢复命令绑定本机明确 pending 身份，不要求创建对象已经落库；卡片展示冻结请求的标题/日及可得正文摘要。创建待定的对象保持唯一 creator 编辑 owner，ACK 不覆盖后续输入。CoreCommandBuffer 的输入代次与原文共同绑定回执，同文重输也不会被旧请求清除。

[CoreDocumentEditorSession](../AreaChain/Services/CoreDocumentEditorSession.swift) 与 [CoreDocumentEditor](../AreaChain/Features/Content/CoreDocumentEditor.swift) 是两个真实消费者共用的正文会话/组件：直接准备 DocumentEdit，保 BlockID、表格行列/单元格及 RelationID，不用整段字符串重建。空批为 no-op；ACK 以完整冻结 submission 经 Domain 重算完整文档（含 revision/noChange），只移去已保存前缀，并保留等待期间尾部及其 undo/redo。记录只走 RecordPersistencePort，任务只走聚合 edit，不借旧 DocumentPort 绕元数据。普通 `--body` 只允许空或单段正文；富块/表格/引用必须用结构操作，不能静默扁平覆盖。

同对象未保存草稿拒绝完整正文/争同字段的编辑命令，输入保留，先保存或明确放弃；其它对象、读取导航及任务状态动作不受这道 dirty 门槛阻挡。保存/放弃均有统一动作/完整命令。核对或重试先按历史回执确认原请求，包括 noChange，再按同一事项执行或记录对象读取当前正文，刷新仍干净的编辑器。待定期间留下的修改保留原输入和 CAS 基线。读失败单独反馈已保存、刷新失败；请求仍结束。另一执行明确打开时读取自己的权威快照。A pending 时 B 保存先检查资格，不产生没有持久请求归属的孤儿 submission。

[CoreDocumentActions](../AreaChain/Services/Actions/CoreDocumentAction.swift) 和 CoreObjectAction 注册块、表格、引用、草稿及 open/backlinks/close；按钮与完整命令使用同一 typed 入口。帮助与准备式补全从实际注册声明投影，点选只填命令。对象预览仍用同一组件只读模式；current/fixed 与反链/精确位置沿上述端口，任务定义多执行不能静默选首个执行。尚未访问的引用在进程重启后可显示 `↗` 占位，定位仍按稳定身份；命名展示留待后续优化。

应用日期筛选时，记录页保留单独的日期分页结果，引用选择器继续读取全部记录。未筛选时两处复用全部记录分页。切换范围在新页校验完成后生效；记录保存及请求恢复刷新当前范围，与已打开编辑器的确认和当前正文读取各自进行。全库文字搜索和既有局部标题筛选沿各自入口。

命令目标继续 readTarget 权威查询，不回 UI 分页 `items` 取目标；201项仅加载首100仍可操作未加载目标。记录单元的普通搜索原先仅筛已加载列表；当前全库自身文字搜索的包契约见上节，App新证据单列于本轮原生搜索验收，不把旧记录证据移作新搜索通过。持久整组、循环事项与完整查询/动作运行时仍未交付。记录/任务原生运行、历史失败及正常重开证据见[记录单元](redesign.md#记录与事项共用正文的原生验收)，不是生产、真人IME、强杀/断电或三代OS验收。

## 应用架构分层

```text
AreaChain/
  App/            入口生命周期、主应用 App 定义
  Resources/      Assets.xcassets、Localizable.xcstrings
  Domain/         纯领域层：日期、模型、过滤、解析、连击
  Services/       系统服务：SwiftData、时钟、通知、快照、热键、附件、日历同步
  Features/       界面（按模块）：
    Workspace/    三栏工作台、今日事项、重复事项面板、检查器抽屉、子任务、备注、2×2 四象限
    Dashboard/    总览摘要、趋势、热力图与活动（工作台默认 tab）
    Board/        行铬、命令条、筛选选项与共用清单组合
    Tasks/        今日清单、待办行、键盘导航、过滤条、变更动作、批量栏、待沉底协调器 (PendingCompletionManager)
    MenuBar/      菜单栏浮层、捕获框、可切换底栏与语法搜索
    Calendar/     日历月网格（工作台 tab）
    Quadrant/     四象限（工作台 tab）
    Gantt/        当月单日色块安排（工作台 tab）
    Diary/        手记摘要、工作台卡片、编辑会话与可置顶小窗
    Attachments/  附件浏览（工作台 tab，侧栏名「附件」）
    Search/       跨天搜索命中分组与行；工作台顶栏与菜单栏共用分组，打开路由不同
    Settings/     设置、快捷键、隐私与解锁、数据与备份（页面分离）
    Trash/        回收站（工作台 tab）
  Theme/          令牌（DaybookPalette / DaybookMetrics / DaybookTokens / DaybookColor）、基座（输入壳、按钮、表面、芯片、分节头）与页壳；完整复用边界见 [共享组件与复用目录](component-catalog.md)
```

各 `*StandaloneView` 仍是工作台 tab 的包装。`AppWindows.openWorkspace(tab:)` 负责工作台；新增的单条手记小窗由 Features/Diary 中的 `DiaryWindows` 注册和持有，不声明额外 SwiftUI Window Scene，不复制数据模型。

### 已采用的结构模式

这些是现有代码里为了解决具体问题才留下的做法，不是待推广的框架。

| 模式 | 位置 | 解决的问题 | 不改成更简单写法的原因 |
|---|---|---|---|
| 统一动作基类 | `BaseAction`、`ActionRegistry`、`StandardActionCatalog` | 按钮、快捷键、`/` 命令、` > ` 管道与外部 URL 共用唯一实例 | 各入口各写一份回调会导致命令与界面行为漂移 |
| 输入唯一基类 | `BaseTextInput` | 统一管理 AppKit `markedText`（输入法组合态保护）、光标、撤销栈与语法着色 | 散落拼装 `TextField` / `TextEditor` 会在中文输入法下吞字或误提交 |
| 窗口唯一基类 | `BaseWindow`、`WindowRegistry` | 全部 6 个独立窗口统一管理置顶、尺寸档位、未保存草稿关闭确认与 Dock 图标策略 | 各窗口各自维护委托与激活策略会导致关窗丢草稿或 Dock 图标残留 |
| 持久化双向历史 | `ActionHistoryStore` | 滚动持久化最近 1000 条字段级修改明细，支持 `⌘Z` / `⇧⌘Z` 与 `/undo` / `/redo` / `/history` | 仅内存撤销在应用重启后丢失修改脉络，且无法按字段审计 |
| 事务后通知 | `ModelChanges` | 只有保存成功才发布变更 | 页面直接 `save` 会在失败时清掉草稿或虚报成功 |
| 能力环境值 | `workspaceEmbedded` | 工作台有侧栏和页头，外观仍与菜单栏相同 | 用它切换颜色会把两个宿主拆成两套主题 |
| 输入外壳 | `DaybookInputShell` | 外观共用，提交语义按入口区分 | 每个页面自绘边框会让快捷键和高度一起漂 |
| 待沉底 | `PendingCompletionManager` | 勾选后 0.4 秒可反悔；普通测试直调，时序用例关闭跳过 | 立刻写库会让列表在防反悔期间重排 |
| 隐私投影 | `DiaryPrivacy` | 锁定、搜索和总览不带出正文 | 各页面自己判断会漏一种入口 |

单文件超过 500 行时拆文件，不拆行为。总览快照值在 `DashboardModels.swift`，计算留在 `DashboardProjection.swift`。

### 分层设计原则

- **Domain**：禁止 `import SwiftUI` / `import AppKit`（模型可用 SwiftData `@Model`）。纯函数：NLP、连击、四象限排序、日期键。
- **Services**：封装 `UNUserNotificationCenter`、`EventKit`、Carbon HotKey、`SMAppService`、磁盘与持久化。决策走 Domain。
- **Features**：组合 Domain 与 Services，不重复领域过滤规则。
- **Theme**：令牌层是 `DaybookPalette`、`DaybookMetrics`、`DaybookTokens`、`DaybookElevation`、`DaybookColor`；基座层是 `DaybookInputShell`、`DaybookButtonStyle`、`daybookSurface`、`DaybookChip`、`DaybookSectionHeader`、`DaybookDivider`、`DaybookSegmentedBar`。基准是菜单栏浮层任务页：输入高 34、聚焦为墨色 35% 描边、列表是纸底加分隔线、浮层阴影是黑 14% / 模糊 8 / 偏移 2。搜索框高 28、圆角 6。按钮悬停是淡灰圆角底，点击区 regular 28 / compact 22 / inline 18。工作台只在 `WorkspaceLayout` 保留页头、侧栏和内容宽度。新增 UI 先查 [共享组件与复用目录](component-catalog.md)，Feature 复合视图不反向塞入 Theme。`LiveComposerPreviewHeader` 与 `LiveDiaryComposerPreview` 保持为 Theme 中的历史例外，不新增生产业务消费者、不搬文件；设置控件预览仅复用固定合成展示并接管复制反馈，不产生业务或系统写入；实时预览只接主外壳，不扩大业务职责。生产搜索只走工作台顶栏和菜单栏底栏，没有无入口的独立搜索页。

### 主题与界面语言

设置中的两项选择器和原命令共用 [AppearanceLanguageAction](../AreaChain/Services/Actions/AppearanceLanguageAction.swift)，由 [AppPreferences](../AreaChain/Services/AppPreferences.swift) 执行现有读回确认及发布。命令从可表示的已读偏好取轮转前像和撤销值。同值设置保持已有写入和通知，命令撤销栈只记录已确认的值变化。通知或外观效果异常时保留已确认值并反馈。

生产共享实例显式装配全局外观及语言镜像。注入偏好默认隔离，宿主可明确接本进程的原生外观和观察效果。Core 原生宿主把同一偏好交给内容界面与动作注册，不借全局存储或历史；缺少偏好注入的工作台维持原动作范围。文件候选仍按自己的原结果与就绪状态运行。

### 工作台公共顶栏

`MainSplitWorkspaceView` 在主内容区消费 `WorkspaceHeaderContentKey`，由 `WorkspaceHeaderBar` 统一呈现标题、帮助、居中搜索和操作。页面经 `workspaceHeader` 提供动作描述与原回调，不另建导航、筛选或保存状态。顶栏固定为单行：WorkspaceHeaderRowLayout 只放置一个搜索输入，左右空间相等；操作候选按真实本地化控件、菜单箭头和状态宽度测量，按声明顺序收纳到原生更多菜单。搜索以不含侧栏及检查器的主内容区居中，标题单行截断并保留完整提示。`DaybookPage` 的普通页标题在工作台中由公共顶栏承担，实体/分组标题及非工作台宿主页头保留。重复事项 sheet 显式使用非工作台页头能力。

各任务页经 `workspaceInspectorTargets` 登记当前投影的目标 ID；搜索登记任务、子任务的父任务和可打开附件拥有者。`WorkspaceNavigation` 按当前内容和有效目标决定详情能力，切页或查询改变使旧目标失效。检查器只在当前目标有效且空间允许时展示；MainSplitWorkspaceView 采集主区及检查器实际宽度，WorkspaceNavigation 独占空间可用性与呈现状态。过窄收起只改变呈现，保留有效选择和检查日；变宽不自动重开，用户通过原入口恢复，恢复需额外余量以避免阈值振荡。关闭前只退出详情区域内的编辑器，不改变搜索焦点。标题草稿复用 `EditDrafts.titles`，备注继续使用 `EditDrafts.notes`，都不写偏好或新建保存事务。备注的同一草稿在失焦与随后卸载时合并为一次保存尝试；失败仍保留草稿，显式保存可重试，继续编辑后可产生下一次生命周期保存。

工作台正文与侧栏各自启用 `daybookScrollTopEdge`，由原 DaybookScrollTargetModifier 与同一 ScrollScope 承担顶部羽化；不在根视图叠加遮罩，也不增加外层 ScrollView。默认关闭，其他宿主保持原参数；已有 `featherEdges` 的底部反馈保留。侧栏原生窗口按钮保留，列表从固定顶部区域下方独立滚动。降低透明度时掩膜保持不透明，减弱动态效果沿原 DaybookMotion。

详情标记只在实际挂到窗口后登记，离屏测量视图不能替换它；卸载按实例身份清理。详情空间收起前，`WorkspaceInspectorFocus` 使用字段编辑器所属的真实字段判断区域，在 AppKit 退出 first responder 之前记录是否仍有 marked text，并经原生委托把待输入缓冲同步到原 Binding；保留字符后结束即将隐藏的原生组合会话。瞬时标志经 `workspaceInspectorFocus` 只传入当前详情，标题与备注继续把内容留在原 `EditDrafts`，该次失焦/卸载不调用产品提交；实际重新呈现时重置标志，不依赖 NSView 重建。它不持有正文、不增加保存事务。统一搜索导航收起详情前：隔离宿主只把编辑留在 `EditDrafts`（零写入取证）；正式版宿主先让详情编辑器失焦，按原失焦规则保存后再切页，保存失败仍留草稿。同步撤销被隐藏控件的焦点绑定后，主工作台把确实来自详情的焦点交给原可见搜索入口；已有搜索焦点、查询文本及其他宿主默认行为保持。

### 开发时的边界与状态核对

目录层次不是编译隔离保证。修改边界时沿入口、调用方及实际状态确认责任，不把理想依赖图当成全部现有代码的证明。`python3 -B scripts/check_workflow.py` 只守住旧 App Domain 禁止显式导入 SwiftUI/AppKit，以及共享 CoreContracts/Domain 的显式导入白名单，以及 Features 里未豁免的字面颜色、字号、圆角、阴影和旧主题名；不证明视觉一致，也不检查完整符号依赖或运行语义。

- 无 UI 的解析/过滤/日期规则沿 Domain 复用；持久化与系统 IO 沿 Services 及已有仓储入口，界面沿 Features，公共展示沿 Theme。窗口装配等现有平台协调按实际调用链理解，不借治理任务重排全仓库。
- `ModelChanges` 拥有事务提交和保存后通知；编辑会话拥有草稿与冲突基线，展示筛选不成为第二份持久化真相。变更需说明权威状态、写入者、生命周期、线程/actor 与失效责任。
- 先在所属功能内复用；多个真实消费者共享同一语义时再提取到已有公共层。剪贴板捕获、普通任务输入和搜索的解析/写入差异必须保留，不能为了“统一”合并业务契约。
- 公共接口变化列出真实消费者、旧默认值和错误/副作用；重构先固定不变量，再比较输出、保存/通知次数与失败恢复。文件变短或构建成功不单独证明等价。
- 只为公共边界、数据/安全、重要依赖或难以撤销的取舍在原有文档记录理由、后果与重访条件；普通局部提取不另建决策报告。验证选择与维护责任见 [质量门禁](quality-gates.md)。

### 交互微动效与待沉底状态协调 (`PendingCompletionManager`)

为了实现 macOS 原生品质的物理反馈与防反悔机制，应用采用 UI 待沉底队列与持久化解耦的架构：
1. **视觉完成态与数据隔离**：用户在 UI 点击复选框或按 `Space` 时，`PendingCompletionManager` 立即在 UI 层标记该项为临时完成态，驱动贝塞尔路径生长（`CheckmarkShape` Trim 动画）、删除线平滑横向拉伸（`ModernTaskTitle`）与触控板触感（`NSHapticFeedbackManager`），但暂不向 SwiftData 发起写入。
2. **0.4 秒防反悔窗口**：任务在原列表中原位停留 400ms，期间再次触发会取消后台计时器并立即还原，完全不引发数据库重排与列表闪动。
3. **平滑折叠沉底**：计时到期后，以 `DaybookMotion.collapse` 弹簧曲线折叠列表行并提交真实持久化，任务顺畅流入「已完成」折叠区域。
4. **测试与无障碍自适应**：默认在 XCTest 运行环境或系统开启 `accessibilityReduceMotion` 时直调底层提交，跳过 400ms 等待。`PendingCompletionTimingTests` 把 `skipDelayOverride = false` 后覆盖该时序；不要把默认跳过写成“XCTest 永远测不到驻留”。

### 工作台公共外观

`MainSplitWorkspaceView` 在根部注入 `workspaceEmbedded = true`，只用于页内筛选条、独立窗口最小尺寸、页头最小高度、行数与气泡宿主宽度这类能力/布局分支；颜色、字体与尺寸令牌两宿主一致，来自 `DaybookPalette` / `DaybookMetrics` / `DaybookTokens`，工作台布局常量在 `WorkspaceLayout`。`DaybookPageHeader` 保持标题起点一致并在嵌入时使用页头最小高度；`DaybookInputShell` 是全应用唯一的输入外壳：composer / search 固定单行高（34 / 28），editor 多行不锁高；聚焦为菜单栏捕获框的灰描边，没有蓝色聚焦环。

正文继续使用 13pt 系统字体，页标题使用 16pt 半粗；字号由 `DaybookType` 共用，原生 `DaybookTextField` 同时接受字重，避免详情标题进入编辑后变细。工作台内的可用尺寸由三栏容器决定，页面的独立宿主最小尺寸不撑大工作台；日历宽窄布局、时间轴滚动及设置原生分组保持独立。设置子分组显式接收当前环境中的偏好对象，使正常窗口和隔离渲染测试使用同一注入路径。

`DaybookTokenTests` 核对令牌数值与对比度，`WorkspaceLayoutTests` 核对原生字段字重与页头几何；`WorkspaceRenderingTests` 用内存模型渲染全部工作台路由、浅深色和最小窗口，包含六周月历、窄窗展开检查器以及手记换行与单次保存。系统材质未必能进入整窗位图缓存，侧栏与检查器另用独立原生宿主截图核验，不能把缓存占位当作应用画面。附件页面在此矩阵中使用空态，避免读取真实图片目录。

界面回归使用独立的 `PRODUCT_BUNDLE_IDENTIFIER=com.areachain.workspace-ui-qa` 和构建目录，以 `INFOPLIST_KEY_LSUIElement=NO` 将测试宿主作为前台应用运行，并逐套串行执行；生产构建保留菜单栏启动方式，不安装或覆盖现用应用。`CaptureOverlayLayoutTests` 为工作台分支显式注入 `workspaceEmbedded`，通过原生事件队列投递点击与按键，并限时等待浮层实际呈现；测试窗口失去焦点会按产品规则关闭浮层，因此焦点敏感测试期间应保持测试窗口激活，截图查看与交互测试分开进行。

## 数据模型设计 (SwiftData 7 张表)

| 模型类名 | 所属领域 | 职责与字段 |
|---|---|---|
| `DailyRoutine` | 重复事项（底层仍是该实体） | `id`, `title`, `sortOrder`, `isEnabled`, `createdDayKey`, `weekdayMask`（及兼容字段 `weekdaysOnly`）, `createdAt`, `remindMinutes`, `deletedAt`, `tagIDs`, `isImportant`, `isUrgent`, `sourceBundleID`, `notes`, `pausedOnDayKey`（停用当天；旧数据可空）；对 `RoutineCheck` cascade。 |
| `RoutineCheck` | 习惯打卡 | `id`, `dayKey`, `isDone`, `isSkipped`，反向关联 `DailyRoutine`。跳过时 `isDone = true && isSkipped = true`。 |
| `TodoItem` | 临时待办 | `id`, `title`, `isDone`, `dayKey`, `createdAt`, `remindMinutes`, `deletedAt`, `tagIDs`, `isImportant`, `isUrgent`, `sourceBundleID`, `calendarEventID`, `notes`；对 `SubtaskItem` cascade（硬删除）。 |
| `SubtaskItem` | 待办子任务 | `id`, `title`, `isDone`, `sortOrder`, `createdAt`, `deletedAt`, `tagIDs`（默认空），一层，归属 `TodoItem`。 |
| `DiaryEntry` | 灵感手记 | `id`, `text`, `dayKey`, `createdAt`, `deletedAt`, `tagIDs`, `isPinned`；新增 `isPrivate`, `encryptedText`, `privacyVaultID`。受保护正文的 `text` 为空，普通 JSON 排除私密记录；旧库新增字段默认未保护，不自动迁移真实内容。 |
| `TagItem` | 平面标签 | `id`, `name`, `sortOrder`, `deletedAt`, `isPrivateDiary`（默认 false）, `colorToken`。没有父标签。隐私规则按稳定 UUID 关联。`colorToken` 是稳定语义色标识，不是平台颜色对象。 |
| `AttachmentItem` | 附件元数据 | `id`, `ownerKind`（todo/routine/diary）, `ownerID`, `filename`, `createdAt`, `deletedAt`, `storageID`, `privacyVaultID`, `retiredStorageID`。图像在 `Application Support/areachain-attachments/<storageID 或 id>`；私密图为密文，普通 JSON 不含二进制，加密备份包含。退休指针保留待清理原文件，清理完成前禁止再次转换覆盖它。 |

### 数据约束与设计考量

1. **CloudKit 边界**：不用 `@Attribute(.unique)`；对外稳定 UUID。设置页只说明本版本不做 iCloud 同步，不保存相关偏好；打开说明不改变本地库。
2. **日期键 (`DayKey`)**：`yyyy-MM-dd` 字符串，避免时区与「当天零点 Date」错位。
3. **软删除 (`deletedAt`)**：优先标时间进回收站；彻底删除才物理移除。回收站 UI 列习惯、待办、手记、附件与标签。永久清除标签会先解除事项、重复事项、子任务和手记上的关联。手记分类可以软删除和彻底删除，打开手记不会把已删除的分类再建回来；改名、改色和合并仍然拒绝。父项软删时，当时活着的子任务与同类型拥有者附件共用同一戳。附件中心通过 `AttachmentAccess` 校验拥有者类型、存活状态和手记隐私。回收站和附件浏览只 `@Query` 墓碑或活附件，再按 owner key 做 id predicate。工作台搜索的待办/习惯/手记仍整表 `@Query`，否则 `isSingleLive` 看不到重复 UUID；附件只拉未删除行。清空回收站经 `emptyListed` 按 owner matching 收集活附件与墓碑，再删父项，再按附件 id predicate 清文件。重复 UUID 仍判不可用。父项未知或已删时附件不能单独恢复。
4. **软删除与级联**：父待办勾完成时，应用层把未完成子任务标完成。取消父待办完成不撤回这些子任务。父待办进回收站时，当时未删的子任务和附件打上同一 `deletedAt`；恢复时只还原时间戳相同的项。SwiftData `.cascade` 只管硬删除。
5. **快照日期**：JSON 使用带小数秒的 ISO8601，旧备份整秒日期仍能导入。

## 关键领域算法

- **`HabitStreakLogic`**：规范民事日按该习惯的 checks 建只读索引并跳过空档，非规范日期键仍游标按日推进；两种路径输出与旧逐日游标等价。得 `currentStreak` / `bestStreak`。跳过与非排定日桥接；当天未打卡不破击；历史排定日漏打清零；非排定日若仍 `isDone` 则连击 +1。停用区间（`pausedOnDayKey` 起，旧数据则整段停用）当桥接。启用时把暂停日到今天之前的空排定日补成跳过。索引路径内存仍是 O(U) map，另排序 O(U) 个键，不为 D 个空日分配字符串；产品 RSS 未建立。`DashboardProjection.streakPeaks` 先按 `routineId` 分组再调用同一入口。
- **`DashboardProjection`**：今日、近 7 日和 365 日热力图共用一次日统计。`project` 只生成一份闭合日键和打卡合并索引；每个未删除习惯只解析一次创建日，在热力窗口与停用起点之间按民事日递增星期，不对每个日期再扫一遍习惯。只把排定日上的实际完成计入完成数和热力图强度；跳过、非排定日和停用后的标记不计完成；同一天既完成又跳过时跳过优先，与 `HabitStreakLogic` 一致。逾期/即将复用 `AgendaProjection.pending`。视图不自己写公式，也不调用 `context.save()`。活动不进入 SwiftData schema，不读取手记正文，不触发解锁。索引另有 O(D) 日桶和 O(U) 打卡 map；产品 RSS 未建立。
- **`NaturalLanguageParser`**：正则提取时间（含 `@HH:mm`、带时段的「下午3点开会」、无时段时「点」后须空白/标点/`#@!`/「和跟与在去到给把从向」；「点」后直接「问题」不当时刻）、优先级（预览「重要且紧急 / 重要 / 紧急 / 其余」）、`#tag`、多行备注。待办捕获（`parseTaskCapture`）跳过「密码 / 小巧思 / 日记」，把这些 hashtag 留在标题里并收集其余全部普通标签；备注各行中的标签也会关联，原文保留。不提取日期词。没有项目字段。高亮与搜索时刻/优先级正则编译一次，不在每个字符上新建 `NSRegularExpression`。
- **`DayBoardLogic`**：今天 / 昨天 / 即将 / 某月未完成等聚合；昨天未完成含习惯。`DayBoardCheckIndex` 是看板 first-wins 闭合索引；`DayBoardPageProjection` / `DayBoardDayProjection` 在一次调用里切分今日可见行、昨天/即将芯片和当日 open/done。`TasksPage` 与 `DayBoardList` 各自在一次 body 里建这份投影，今日页嵌套日看板时仍会再切分当日行。筛选与空态断言走 `DayBoardPageProjection.project`，不从 `TasksPage` 另算一份快照。行上连击和附件走该次索引，不要每行再扫 checks 或附件表。`Classification.precedes`：四象限 → 提醒时刻 → `createdAt`。`BoardFocusDay.key` 把 leftover/即将映射到检查日；`BoardFocusDay.checkDay` 让空格跟点选检查日，避免同一习惯既在昨天芯片又在今日清单时总勾昨天。`InspectDayPolicy` 让标签专属清单打开检查器时把检查日钉到今天，切到「今日」也会复位 leftover 日历日；日历 / 昨天芯片仍由 `DayBoardList` 自己 `inspectBoard`。侧栏不提供常驻页入口。今日列表把一次性事项和当天重复事项按同一 `Classification.precedes` 混排；工作台进度环、侧栏今日角标和菜单栏「今天还剩」共用 `DayBoardLogic.todayProgress`（含当天重复事项，跳过视为已闭合）。待处理和全部事项的日期、排序与子任务命中在 `AgendaProjection` / `ItemsListing`，不在视图里各写一套。重复事项不写虚假 `dayKey`。总览日统计见 `DashboardProjection`。工作台「隐私与解锁」和「数据与备份」是独立页面，不在设置页里。菜单栏与今日/手记筛选共用同一套规则；浅深色和最小窗口由 WorkspaceRenderingTests 覆盖。
- **`ClipboardPayload`**：剪贴板有文字则只取文字、不挂图；仅图片才挂附件。这条规则只用于「剪贴板加今天」，不用于剪贴板历史。
- **`ClipboardHistoryRules`**：历史的忽略、模糊搜索、置顶字母和条数上限。存储在 `Application Support/areachain-clipboard`，不进入 SwiftData，因此不出现在 JSON 导出或加密备份里。剪贴板历史不跟隐私锁走，锁定手记时仍可查看。文件只存路径，粘贴时写回文件 URL。
- **`SoftDelete`**：软删时间戳；父待办进回收站时子任务与附件共用同一戳，恢复只还原戳相同的项。
- **`ExportDates`**：导出带小数秒，导入兼容旧的整秒 ISO8601。
- **`BoardSearch`**：搜索待办/习惯标题和备注、子任务标题及手记正文；多个 `#标签` 匹配真实关联，待办和习惯支持优先级及 `@时间` 条件。传入的 `BoardFilter` 与关键词取交集，日期范围和提醒是否设置会参与匹配；手记只吃标签，「无标签」表示标签列表为空；日期、提醒、优先级或来源一出现就整组退出。子任务按自身标签匹配，并带父任务跳转标识。私密手记仅返回隐藏标题，不把原文复制进展示对象；习惯命中的 `dayKey` 在逾期筛选下是 `AgendaProjection` 的真实逾期检查日，其余范围仍是从今天起的下一个排定日。逾期筛选时 `hits` 先筛分类/提醒，再对入围习惯只调用一次 `AgendaProjection.overdueRoutines`，不为每个习惯重建闭合索引；结构化 `#标签` 在一次调用内共用规范化名字表，手记命中也走这份表。`hits` 可直接吃已解析的 `BoardSearchQuery`。旧全局搜索删除后，`BoardSearch` 的匹配规则由统一搜索的快照匹配（ContentQuerySnapshotMatching、TodoQueryPageRules）与手记列表共用。手记页列表另走 `listedDiaries`：空查询仍返回全部未删除项，与 `hits` 空查询返回 [] 不同；同一次调用共用 `TagNameIndex`。今日清单按看板日套用日期筛选：当天重复事项不算逾期，昨天未完成的重复事项在逾期筛选下仍保留，即将筛选不显示当天重复事项。查询不写入偏好。菜单栏与工作台今日、手记页共用同一次运行里的 `BoardFilterSession`，待处理和全部事项仍用各自页面筛选，和今日未提交捕获草稿一起记在 `WorkspaceNavigation` 上。顶部统一搜索的结果页替换内容区时保留它们；真正离开待处理或全部事项后，待处理按逾期/即将规则重开，全部事项筛选回到默认。
- **底栏搜索与筛选**：底栏中间是统一搜索的 `MenuBarUnifiedSearchField`（唯一的全局搜索入口；装配失败时为 `UnifiedSearchUnavailableField`）；`MenuBarToolbarState` 只保留搜索焦点、“正在搜索”（`unifiedActive`，由桥接维护）与筛选展示状态。浮层「任务 / 手记」共用底栏入口和 `BoardFilters`。任务与手记各持有一份 `BoardFilter`，手记只使用标签这一维；`DiaryPage` 通过 `Binding` 直接读写这份筛选，不另持一个标签 ID。筛选只作用于浮层列表，不收窄统一搜索结果。菜单栏打开结果经 `recordOpen` 交给工作台。
- **语法输入**：`SyntaxInputContext` 区分任务输入、仅标签输入及对应搜索能力。`SyntaxTextField` / `SyntaxTextEditor` 保留原生组合文本、光标及撤销。触发检测正则编译一次。`SyntaxHighlighter` 对同一 `NSTextStorage` 在文本、字体、默认色和外观未变时不整段 `setAttributes`，文本一变仍从当前正文重新抽 token。外观键取自该 storage 所属文本视图或窗口的 `effectiveAppearance`，没有宿主时才回退 `NSApp`。`SyntaxOverlay` 在菜单栏、工作台和检查器根部消费输入锚点，统一候选和只读属性详情，自动上下避让，不参与正文排版；就近消费避免嵌套宿主重复呈现。`CaptureAttributesButton` 在新增输入栏内预留固定宽度，由原文解析「属性 N」，不新增第二套可编辑状态。浮层保留来源语言和配色，Esc 先关闭浮层，不提前触发失焦保存。
- **快捷操作按钮与捕获对齐**：`CommandReturnButton` 共用任务和手记的符号、悬停/Command 高亮及禁用反馈。手记输入与按钮同行，不另设底部保存行；⌘Return 由焦点原生编辑器处理，不注册一份会抢占搜索或输入法的全局按钮快捷键。保存状态放入固定宽度的前导图标，输入私密标签时图标切换为盾牌反馈，避免挤动输入区。浮层手记输入框与任务捕获框共用 `DaybookInputShell(kind: .composer)`，固定单行 34pt，底层设置 `cell.usesSingleLineMode = !allowsShiftNewline` 保证多行文本粘贴保持单行模式且不撑高布局；长文本横向平滑滚动；右侧独立小窗入口全时段可用（空草稿直接打开空白小窗）。
- **手记行交互与键盘路由**：`DiaryPage` 一次 body 只建一份 `DiaryPageListModel`（`parseQuery`、活条目、标签计数、`listedDiaries`、`DiaryPrivacy.isSensitive`），行和页头/筛选计数复用这一份；空查询不读保险箱，键盘事件会另建一份，不与 body 共享。`DiarySummaryRow` 结合 `DiaryRowPointerRegion` 原生事件监听，单击整行立即选中高亮，双击呼出独立编辑小窗；辅助动作按钮在悬停或选中时淡入显示。`DiaryPage+Keyboard` 监听本窗口按键，打通手记列表的 `↑/↓` 选中切换、`Return/⌘O` 独立窗口打开、`⌘C` 复制（含隐私保护标记）、`Delete/⌘⌫` 移入废纸篓及 `Esc` 清除选中。
- **`ReminderPlanning`**：结合时钟、习惯掩码与待办 `dayKey` 算下一枪通知时刻；`records` 把 catalog 收成可比较的待发送快照。
- **`NotificationScheduler`**：刷新时用刚 persist 的主 context。只拉有提醒的活习惯/待办以及 `dayKey >= today` 的打卡；目录与当前 pending 一致时不取消重排。设置里的测试横幅使用固定标识 `areachain.notification-test`，不进入提醒目录；发出成功后才按原规则刷新提醒排程，未授权或发送失败时不取消已有提醒。`BoardEvents` 在 XCTest 里仍跳过真实排程；定向测试注入 fake，不写系统通知中心。

- **`TagSyntax` / `InputTagResolver`**：共享多标签、引号名称、代码/转义边界及名称归一化。解析和补全没有存储副作用；`ModelChanges.transaction` 将标签创建/恢复与内容保存组成单个本地事务。子任务新增默认空 `tagIDs`，旧库轻量升级和旧 JSON 缺字段都保持兼容；永久删除标签会解除子任务关联。
- **`Catalog`**：标签匹配、附件聚类和标签清单口径的权威入口。`matchingListedRoutines` 列出该标签下全部未删除的重复事项，按当天是否闭合分段，含非今日排定和停用；`openCount` 与未完成段共用这份列表，另加未完成待办和未完成子任务。一次调用里对目标日打卡做 first-wins 闭合集合，待办和子任务只扫一遍；闭合语义与看板 `isRoutineDone` 相同，不是待处理「任一条闭合」。`matchingOpenRoutines` 只保留当天排定且尚未闭合的项，给今日看板口径用，标签清单不要拿它当唯一列表。行上是否允许打卡仍由 `DayBoardLogic.isRoutineDue` 决定。工作台今日在 `TasksPage.showsFilterBar` 下始终挂 `BoardFilterBar` 并提供真实标签选项；菜单栏有 `externalFilter` 时仍用底栏筛选，不画第二条。昨天/即将芯片与今日可见行共用 `Classification.matchesListedRow`，菜单栏带入的日期范围也会作用到芯片。

## 保存、恢复与同步边界

- `ModelChanges` 在保存成功后才通知 UI/系统服务，组合操作延后仓储提交；失败时 `ModelRollback` 回滚并在同一 context 重新 fetch `AreaChainSchema.models` 中的 7 张表，刷新已持有的对象缓存。
- `DiaryEditorSession` 在内存持有正文草稿及编辑基线；显式保存仍走 `SwiftDataDiaryRepository` 与 `ModelChanges.transaction`。外部正文改变时，干净会话跟随更新，脏会话阻止覆盖。卡片通过列表持有的 `DiaryCardDrafts` 复用同一编辑会话，搜索过滤移除卡片不会销毁唯一草稿；锁定前加密封存，解锁后仍需显式显示。失败保留草稿，已删除记录不可被旧窗口保存重建。
- `SnapshotImportState` 在预览及写入前校验重复标识、嵌套子任务、附件归属及最终打卡业务键；不自动清洗现存数据。导入失败只撤销导入，调用前已有编辑先保存。
- `DiaryPrivacy` 统一卡片、搜索、总览及删除提示的安全投影；`AttachmentAccess` 按类型和 UUID 检查拥有者。`DiaryContent` 统一正文加解密，失败不回退明文；锁定时搜索投影没有私密正文。普通 JSON 排除受保护及旧密码遮罩手记和其附件。小窗、卡片和快速输入失焦后遮罩，锁定时不挂载私密编辑器；文件面板回调通过 `PrivacyAccess.withDiary` 重新鉴权并核对记录存活。
- 附件级联按 `ownerKind + ownerID` 执行。永久删除后，`AttachmentCleanup` 按 id predicate 拉待清理行，仅在文件清理成功后移除附件元数据；失败的附件记录留在回收站，下一次操作可以重试。清空回收站先 `emptyListed` 收集活孤儿与墓碑，再删父项再清文件。
- `CalendarSyncCoordinator` 串行合并本地/远端事件；`CalendarSyncEngine` 对比上次本地与远端基线，不盲目先拉后推。基线保存在本机 `areachain-calendar-sync.json`，不改七张表 schema，也不导出到快照。读失败或内存降级时禁写；未知事件保留。冲突把本机和日历的标题、日期、提醒留在结果里供设置页对照，`remote` 为空表示没有可对照事件；不代用户覆盖任一侧，核对一致后重试。跨系统部分提交失败不宣称已同步，旧基线用于幂等恢复。
- `EventKitCalendarClient` 按年分片查询，补查绑定 ID，并在写入前验证事件版本和所属日历。夏令时归一化保存原始本地时刻和实际远端时刻，避免把正常顺延误判为冲突。
- 测试宿主在 `Persistence.makeSession` 的磁盘访问之前切换内存库；端到端系统权限/真实日历验证与单元测试证据分开报告。

### 本地诊断报告

[ProjectSupport](../AreaChain/Domain/ProjectSupport.swift) 为设置版本、用户问题报告与本地诊断提供共同的环境元数据。诊断另取可信启动角色及已观察的存储、日历同步与通知权限类别。报告生成不打开资料库、不触发系统状态查询，待定或缺失值保持未知。原设置支持区保存当前预览文本，显示期间导出这份文本，切换界面语言时重新采样；命令在没有活动预览时按次采样。

[ProjectDiagnosticFiles](../AreaChain/Services/ProjectDiagnosticFiles.swift) 在确认的应用自身沙盒 Application Support 下使用固定诊断目录。目录和文件只因显式导出创建，临时文件同目录独占写入，发布禁止覆盖，返回成功前校验文件身份和内容。查找命令重新核对当前进程最后确认的报告，之后请求访达显示。导出与查找由 [ProjectDiagnosticAction](../AreaChain/Services/Actions/ProjectDiagnosticAction.swift) 使用同一注册入口，外部网关在分派前按动作 ID 拒绝。原问题报告的浏览器导航继续独立。

普通 Core 宿主保留自己的诊断实例。版本沿原白名单，存储只报告当前资料库已挂载的事实，空槽或打开失败保持未知。它不读取旧启动的存储、同步或通知单例状态。已保存报告属于当次运行的宿主，开关库不会自动导出。普通设置预览按挂载和语言保留，旧设置内容失效后重新读取预览。导出与显示要求本次挂载的当前交互窗口，同步采集和取得输出目标后仍会重新核对原操作来源。Core 命令不接收或输出管道值。

## 私密锁、加密与恢复

- `PrivacyVault` 管理单个私密锁、共享会话与认证代次。系统认证和主密码是两条可选解锁路径，不是双重验证。随机 256 位数据密钥只在解锁会话中使用；`VaultKeyAccess` 提供受锁保护的访问，锁定时先通知编辑会话封存草稿，再清除可用密钥。迟到认证必须同时满足代次和当前配置一致，不能重新写回旧配置。
- `VaultCrypto` 使用 CryptoKit AES-GCM，并将记录／附件身份绑定到认证附加数据。主密码路径使用 PBKDF2-HMAC-SHA256（独立 32 字节随机盐，当前 600,000 次）包装同一数据密钥；配置不保存明文密码或数据密钥。
- `SystemVaultKeyStore` 使用本机 Data Protection Keychain 与 `userPresence` 访问控制，系统界面接受 Touch ID 或系统密码，应用不采集系统密码。`PrivacySystemKeyCleanup` 在创建系统条目前持久化待清理 UUID；只有配置提交后才清日志。清理依据成功读取、校验的落盘配置，不删除当前有效条目；删除失败或清日志失败保留可重试状态，不能显示为完全撤销。
- `FileVaultConfigurationStore` 原子保存 `areachain-privacy.json`，以及只含待清理 UUID 的 `.pending-system-keys` 日志，权限为 0600。旧配置 JSON 仍兼容；日志读取失败阻止凭据变更，不把错误当成空列表。已有可用配置仍能正常验证，隐私与解锁页显示待清理状态。
- `DiaryProtection` 将标签规则与记录级保护分开：移除标签不会解除已保存的保护。显式解除保护必须重新验证，且不再命中私密标签。转换需要已验证、未过期的备份；`PrivacyAttachmentBatch` 先写独立文件，再随模型事务切换指针，提交失败删除暂存文件而保留原文件。
- `PrivateBackupFile` 使用独立口令对清单与附件分帧加密，回读核对内容和完整性。读写循环观察任务取消；口令 PBKDF2 每 2048 轮检查取消，取消会丢掉未提交暂存，不替换目标文件。`PrivateBackupService` 恢复时口令只派生一次，再用同一密钥读附件；采用目标私密锁重新加密。备份外仍保留的本地图片若属于将受保护的手记，也纳入同一次暂存与提交。普通 JSON 不能替代加密备份，不能覆盖既有私密记录或解除保护。
- `PrivacyStoreMaintenance` 在加密转换前记录待清理标记，只在冷启动打开 SwiftData 容器前执行 SQLite 历史明文重建，不对仍打开的库做在线 VACUUM。打开失败或 VACUUM 被进度回调中断（任务取消或测试注入）时保留标记，下次冷启动重试；重建成功才删除标记。未完成状态显示在「隐私与解锁」页，可退出以便下次启动完成。自动化用 `sqlite3_progress_handler` 在正在执行的 VACUUM 上返回 `SQLITE_INTERRUPT`，覆盖语句中途中断后的标记保留与重试；取消报 `cancelled` 而不是存储损坏。独立 `sqlite3` 进程的 SIGKILL 覆盖辅助 VACUUM 被杀后合成库仍可读、随后 `finish` 成功；不是杀死日用 AreaChain。不能承诺清除系统快照、外部备份、原始图片或第三方剪贴板历史。
- `PrivateClipboard` 在内存构造正文和全部敏感标记后一次发布，30 秒后仅清理仍属于本次复制的剪贴板内容。闲置锁定默认 5 分钟，可选 1／15 分钟；定时器加入公共运行循环模式，菜单和面板期间仍可检查闲置。锁屏、休眠、退出清除共享解锁状态，应用与窗口失焦仅遮罩。

### 隔离验收与真实启用门禁

隐私自动化测试使用独立测试 Bundle ID、内存或临时目录数据库、合成内容与 `FakeSystemVaultKeys`。`PrivacyMigrationTests` 冻结升级前实体并检验升级、冷启动清理和重开读取；`PrivacyRenderingTests` 检查浅深色布局及锁定后的原生编辑器层级。`PrivacyInteractionTests` 覆盖搜索过滤草稿、选图回调与已删除对象。测试图片可由注入根目录的 `AttachmentStore` 隔离，默认生产目录不变。

```bash
# 名称按本批选择；cm2 对应 PrivacyQA-cm2 与 com.areachain.privacy-qa.cm2。
./scripts/build.sh qa-compile --qa-batch cm2
./scripts/build.sh qa --qa-batch cm2 --only-testing AreaChainTests/AppStartupTests
```

该入口统一传递 [Config/QA.xcconfig](../Config/QA.xcconfig) 与 `AREACHAIN_QA_IDENTIFIER`，在原 `build/.build.lock` 单次最多900秒的同一锁内先 `build-for-testing`、核验精确身份／沙盒／无受限钥匙串权限，再串行 `test-without-building`，结束后重新验包。六项真实钥匙串授权（含 `TEST_RUNNER_` 形式）均清除；不修改个人签名。省略批次时仍为原 PrivacyQA 目录与标识。源码全集前／锁后／执行后核对仍由调用方完成；性能期限、进程身份与测试命中需本批外层记录，不因 build.sh 返回零就推断运行验收。

`AreaChainEntry.main` 在 SwiftUI App/属性包装器构造及持久化之前调用 `AppStartup.requireAllowed()`，所有宿主复用冻结决策。生产、测试QA、交互QA的编译标识、签名Info模式与完整Bundle ID必须一致；任何QA前缀错拼/额外参数不得回退生产。XCTest仍要求marker与实际dyld注入并只建无自动保存内存容器；交互QA不能转入testing，测试host也不能靠flags转交互。交互会话严格校验显式描述/自身QA容器固定Support根、库与身份，既有根/symlink独占创建失败保留原件；拒绝以固定类别退出78，不初始化生产工厂。具体构建/准备步骤见[签名门禁](signing.md#验签门禁)，这不是抗恶意进程注入的认证协议。

默认QA位置由 [InteractiveQASessionLocation](../Packages/AreaChainCore/Sources/LocalData/InteractiveQASessionLocation.swift) 从真实Bundle/Info及Foundation自身容器Application Support推导固定 `AreaChain-QA/Sessions/AreaChain-QA-<UUID>`；descriptor与Store共用 [纯Marker](../Packages/AreaChainCore/Sources/ApplicationCore/InteractiveQASessionMarker.swift)，无任意base/放行bool/env入口或tmp回退。逐段非link/canonical、exclusive UUID、regular单链接≤4096字节marker、完整Bundle/UUID/library/path均核对；非tmp的Store只允许该真实interactive QA根和tasks.sqlite，普通temporaryRoot规则保留。显式temporary只用于既有测试fixture。原tmp会话曾在仍运行时失去根，进程FD路径显示CacheDelete discardedCaches但不证明具体删除原因；正常退出被保护拦后仅精确TERM，属partial诊断，不是normalquit通过。TMPDIR进程probe被Foundation忽略，旧根不迁移/不伪恢复；新稳定根实际create→load→schema8开库及normal重开另留证。

自动化系统探测只查询随机不存在的钥匙串条目，禁止提示和写入；它不是实际创建、读取、撤销的证明。QA 使用 `Config/QA.entitlements`，不继承日用 App Group、日历、iCloud 或受限钥匙串访问组，因此上述命令只适合非钥匙串 PrivacyQA。隔离真实钥匙串须走开发签名注入的 `AreaChain.SystemUnlock.entitlements`。真实启用前应另行确认系统密钥、取消、重启／重编译与签名兼容，再确认真实数据迁移；不得为通过验收改变访问控制或默默改签名／权限。上述命令不安装应用，普通 `build.sh` 仍只构建验签；安装入口另见签名说明。

`SystemVaultIntegrationTests` 是默认跳过的真实钥匙串入口，须同时提供 QA Bundle ID、显式授权标志、随机 UUID 和测试阶段。它使用独立服务名，按创建、读取、主动取消、重编译后读取、清理分阶段运行；取消阶段必须收到用户取消，不能把程序超时计为通过。只持久化测试标识、密钥摘要和初始构建版本，不保存明文测试密钥。普通测试不得开启该入口；临时验收配置运行后关闭授权标志。

工程通过 `Config/Signing.xcconfig` 区分 `local` 和 `development` 模式；默认仍为不绑定账号的 ad-hoc 签名，无受限钥匙串访问组。开发签名由未入库的 `Signing.local.xcconfig` 显式开启，应用标识、Team ID 与访问组必须保持一致。最初的 ad-hoc 真机创建曾返回 `errSecMissingEntitlement (-34018)`；受保护钥匙串需要有效签名及合法授权，不能仅根据不存在条目的只读查询判定可写。

构建工具只生成和静态核验产物，不自动安装、关闭或启动现用应用。Release 核验拒绝调试权限、临时测试权限及测试插件；通过核验仍不等于通过真机运行或 Developer ID 公证发行。正式安装、签名身份切换及真实数据迁移必须单独确认，先在 QA 中验收。配置方法与门禁见[本机构建与系统解锁签名](signing.md)。

原生界面测试共享进程焦点，Scheme 默认串行。`NativeSyntaxUI.prepareFocus` 仅在场景开始时等待实际可见、激活和 key window 状态，等待期间会重复请求激活，最终仍要求 key window，不跳过断言。操作后的焦点断言仍原样执行；测试日志中的前台应用只表明失焦时的状态，不单独证明触发原因。

## 窗口路由与生命周期 (`AppWindows`)

菜单栏入口：`StatusItemController`（`NSStatusItem` + `NSPopover`）。

置顶和取消置顶通过 `WindowPinAction` 操作 `BaseWindow` 当前挂载的唯一 AppKit 窗口。动作核对窗口注册、可置顶能力和当次打开的身份，成功以实际窗口层级为准。日用注册表提供原目标查找，Core 只使用显式装配时冻结的窗口，不访问全局窗口。旧按钮回调持有打开代次，同一原生面板重开时使用新代次。剪贴板历史面板初始层级复用平台入口恢复已保存偏好。

尺寸与居中使用同一 `ManagedWindowTarget`，各自校验 AppKit 结果，不依赖 `supportsPinning`。调整尺寸尊重窗口内容最小值并读取实际内容区，超大自定义尺寸在调用 AppKit 前拒绝。显式居中以当前屏幕的可用矩形为准，只移动窗口原点，缺屏时保持窗口。常规开窗与标题栏双击仍沿原窗口定位入口。

`MenuBarStatus` 复用今日看板规则区分未安排、未完成与已处理完，并保留准确数量。`MenuBarStatusImage` 使用固定 18×18pt 模板图像，在书本内部镂空小点或勾号表达状态，由系统统一着色。状态项固定 24pt 宽，按钮标题始终为空，不绘制任何数量文字；所有正数共用同一个小点图标，完整计数只用于悬停提示与无障碍标签。读失败不覆盖上次有效状态。

1. **工作台 (`openWorkspace`)**：`WorkspaceNavigation.revealTab` 后 `PanelWindowController.workspace.show()`。窗口已存在时只前置，**不**重挂 SwiftUI 树（保留草稿、过滤条、芯片展开等 `@State`）。不传 tab 时打开 Dashboard；显式传入的今日、手记、日历等 tab 不会被 Dashboard 覆盖。切到不同 tab 会复位侧栏标签并清掉**批量多选**；当前内容改变会清空旧任务检查目标并收起检查器，目标页面按实际清单重新登记可检查对象。同一 tab 再调 `revealTab` 会清掉标签过滤（浮层 Return 才能回到「今日」页），同一内容可保留当前检查器选中；带明确检查目标时，在普通导航归位后恢复传入的检查日。离开「灵感手记」tab 会清掉手记滚动高亮。浮层底栏窗口按钮走 `openWorkspace`；`revealWorkspace()` 只前置当前 tab，不切回「今日」页。搜索点习惯/待办走带 `inspecting` 和 `dayKey` 的 `openWorkspace`，手记结果走 `DiaryWindows.open(entry:context:)`；显式「在工作台打开」仍走 `openDiary()`。应用菜单「设置」、⌘, 和浮层「设置」都调用 `openSettings()`，进入工作台设置页。
2. **激活策略**：平时 `.accessory`（无 Dock）；工作台、手记小窗或剪贴板小窗打开后升为 `.regular`。`AppWindows.diaryWindowsProvider` 把全部手记窗口纳入存活窗口集合，`clipboardWindowProvider` 纳入剪贴板小窗，防止关工作台时被当成杂散窗口隐藏；还有可见或最小化窗口时不撤去 Dock。剪贴板小窗失焦不关闭，置顶只改窗口层级。
3. **手记小窗**：`DiaryWindows` 按记录标识复用 `DiaryWindowController`，草稿首次保存后也复用原窗。窗口置顶只设置 `.floating` 层级，不改变记录的 `isPinned`，也不重新激活应用；不自动恢复窗口或未保存正文。关闭窗口使用原生保存确认，应用退出还检查独立窗口和 `BoardComposerSession` 中的手记草稿。

4. **控件预览**：设置的外观区通过 AppWindows.openControlsPreview 把当前语言与外观值传给独立 ControlsPreviewWindowController。首次打开创建本地样例树，再次打开只置前，关闭卸载树并释放窗口引用；不注册偏好监听、不注入 ModelContext。它直接纳入 AppWindows 的合法窗口集合，参与 hideStrayWindows 与激活策略判断。760×640 内容区可缩至680×560；重置只重建样例子树，语言／主题切换保持身份。实现及验收入口见组件目录。

### 多文件有序导入与原资源事实

[FileImportBatchPort](../Packages/AreaChainCore/Sources/ApplicationCore/FileImportBatchPort.swift) 保存冻结观察、读取时间与有序成员的完整Resource创建请求；相对来源路径/stat身份只是可信根内重开校验，不是授权。schema12 引入的 file_import_batches 继续保存 canonical header，file_import_members只作有序/身份/目标索引，完整准入逐字段互核。成功进度直接从原Resource requests/完整receipt投影，不另存易漂移计数。resource_outputs的fileImport purpose确认原stage，同原LocalRequestLedger/IMMEDIATE前后审计发布；前项未成时后项以及直接Resource stage/commit不能绕过，跨kind/request/目标及反向canonical冲突拒绝，Resource发布后的同类型新版本编辑保留。

[ResourceByteStore](../Packages/AreaChainCore/Sources/LocalData/ResourceByteStore.swift) 对冻结批次在blob/sidecar关联之前比完整expected content（digest/0byte/filename/media/capture）；坏首次stage拒后正确源仍可保存，先有不兼容stage时不接纳新batch header。兼容或已确认stage恢复沿受管字节，不重读新source。bytes和SQLite不宣称跨介质原子；partial保已成、停后续，unknown按原完整header/request resolve，正常重开只续未完成。精确a6cf9dd旧11非空合成库拒绝保main/WAL/managed，不真实迁移。

[CoreClipboardFilesReader](../AreaChain/Services/CoreClipboardFilesReader.swift) 只读自身 QA 命名板文件 URL，先核授权根与原 URL 组件，再逐源流式计算摘要并及时关闭。[CoreClipboardFilesSession](../AreaChain/Services/CoreClipboardFilesSession.swift) 从原批次读取进度，只有原请求仍需来源时才重开文件。初始观察可取消，取消不撤销耐久批次。默认导入保持读取顺序，逐文件建立独立资源。清历史丢弃观察和未提交表单，保留正式内容与耐久批次。普通候选用测试描述书提供固定非链接来源子目录并在原普通槽内写入。只装文件来源时没有普通剪贴板观察动作。撤去来源后能发现已有耐久批次，继续已准备成员。成员仍需原文件时停止，并保留已发布资源。成功关闭资料库后退役此前的来源和动作。

#### 显式导入并建集合

schema15 的同一批次头可选保存完整集合创建请求及索引。组合输入一次冻结集合请求、标题、时间和有序关系，成员全部跟随当前或全部固定为各自原导入版本。普通批次继续使用原无集合载荷编码。请求身份和目标对象在同库由原账统一预留，集合 [发布事务](../Packages/AreaChainCore/Sources/LocalData/FileImportCollectionReservation.swift) 重新验证每个原资源创建请求及发布回执；其他写入口也不能提前发布或抢占。只读投影取原集合回执和单独读取的当前集合，不保存第二套进度和回执。

合成工作台沿原剪贴板页提供组合按钮、同一完整指令及「打开批次集合」。未提交的标题、引用方式和输入代次按观察在当前会话保留；确认原集合发布后才消费仍匹配的输入。已耐久批次可用原 ID 恢复，部分成功的资源保持独立并复用。历史回执得到确认后仍读取当前集合，旧名字和墓碑不会覆盖编辑草稿或复活对象。打开动作复用现有集合页。见[组合验收](redesign.md#显式导入并建集合)。
