# AreaChain 重构设计草案

讨论整理更新日期：2026-11-08。各处源码盘点、官方资料及环境核对仍保留其原始取证日期，不因本文更新自动变成新证据。

AreaChain 的目标是覆盖个人内容管理与桌面效率工具的全能工作台：事项与记录并列，收藏和资源拥有独立身份，各功能通过统一调用体系协作，内容通过引用互联。架构从本次重构开始考虑 macOS、iOS、iPadOS 和 watchOS。

本页保存讨论中的目标、方案与未决事项。它不表示全部相关能力已经实现、验证、安装或发布。2026-11-08 用户明确开启完整重构 goal；本轮先实施 CoreContracts 纯值契约与现有门禁接入，后续仍按实际风险核对范围。设计记录不单独授权依赖安装、云端资源创建、真实数据转换或凭据操作。

## 接续入口与当前状态

更新日期：2026-11-29。下一交付目标是可日用的 Mac 工作台。日用入口优先呈现真实内容和常用操作，样例、UUID 和诊断交互留在隔离 QA。接续时先核对当前用户指令、Git 和实际验收证据。

| 项目 | 当前记录 |
|---|---|
| 所处状态 | 整合分支保留图片、正文、集合、持久命令管道和自有窗口关闭的既有实现与隔离证据。普通合成库已接共享标签和五类内容导航。本轮接通事项定义优先级、统一命令、原详情和业务撤销。日用工作台仍使用旧 SwiftData 及其事项、标签消费者，尚未切换。真实屏幕来源的授权与迁移继续按原决策核对。 |
| 已完成的整理 | U01–U14 推荐稿及整体核对已形成；本轮补上共享核心的身份/引用、调用/查询、提交/资源/访问端口、独立预期样例和候选文件责任；纯值身份/引用/版本/结果已有代码与合成测试，其余接口、持久/安全协议和最终选型仍为草案 |
| 决定与未知项 | [已确认方向](#已确认的产品方向)继续沿用；[U01–U14](#未决事项与后续证据)是稳定主题索引，不代表还要重新询问十四组问题，各条分别记录已确认、推荐及待验证内容 |
| 明确要求覆盖 | 2026-11-08 对可见明确要求、已确认表、推荐章节及能力盘点交叉核对，未发现所列需求被整项遗漏；这不是全部运行分支、最终功能映射或不可见历史的覆盖证明 |
| 当前保存位置 | 本草案与能力盘点附录、README/文档索引、AGENTS/技能路由入口，以及现有功能、动作、组件说明的事实澄清；用户已授权将本线程设计基线与本轮实现作为一致结果保存到本地 Git；实际版本以本地 HEAD 核对，尚未推送远端 |
| 源码参照 | 平台候选checkpoint `b93125ab2795ce9d3dd7e9016a18d401da60815e` 保留原c488源/旧实物；图片原提交097e8fc与657c43f由本地merge保留，新组合1455/51ae源及独立integrate-platform-image实物另取证。build/QA库/个人配置不入提交 |
| 验证边界 | 新组合15方法17实例与47方法68实例、两套render共8参数/16状态、两组Input各1及新Support/schema8合成CUA分别通过；包与未变分支实现仅复用原同源证据。真实平台目录/采样未执行，旧失败及TERM/partial均保留 |
| 独立图片分支 | 外树codex/image-processing已提交657c43f且clean，本次保原两image提交并整合其源；旧image build证据留外树，主目录平台旧build保留不覆盖 |
| 图片查看器接续 | 整合基线bd4eed3后，原资源预览增加只读viewport/7统一动作、固定full读取与来源gallery；viewer原profile/depth与editor工作像素已分离。新raw联合37方法63实例、独立Input1及新62943实物/00BE合成CUA完成，详见下文；精确本地保存以Git记录为准。无资源/草稿/schema或真实屏幕权限改动，旧48821未运行 |
| 图片交付接续 | 原预览/编辑唯一面板接9统一交付动作，JPEG显式参数、进程内unknown保护及用户已确认的冲突停止重试；最终限定服务/原生/沙盒合成CUA见[图片交付接续](#图片复制与导出的接续状态)，生产及跨重启交付恢复未完成 |
| 剪贴板接续 | PNG、固定引用、纯文本记录、原格式归档和声明范围的富文本转换已完成限定合成 QA。[多文件默认副本导入](#多文件默认副本导入的接续状态)与[显式导入并建集合](#显式导入并建集合)各有独立入口 |
| HTML/RTF原格式接续 | 从b1a2c59沿原Clipboard页增加显式所选Data归档，包/schema不变；服务15方法33实例、原生8状态/Input1及自身沙盒原件/引用/清历史/正常重开导出字节闭环已验，见[本单元](#剪贴板html与rtf原格式归档的接续状态)。该历史归档单元不转换；默认组合已由后续rich限定接通 |
| 当前整合单元 | [事项重要性与紧急度](#事项重要性与紧急度的接续状态)已取得普通合成库与隔离原生证据 |
| App 测试验收 | [本轮 Xcode 结果核对](#app-测试结果核对)已接原 QA 和普通测试入口。构建与实际测试分别取证 |
| 日用接续边界 | Mac 日用入口切换和对应旧调用清退需各自核验。真实屏幕来源授权及生产资料迁移另行确认 |

| 新功能已实现 | 日用入口已切换 | 旧实现已清退 |
|---|---|---|
| [一次性事项父子归属](#一次性事项父子归属的接续状态) | 待切换。合成工作台可设父、移父、解除归属及打开父子项 | 原日用 SwiftData 层级与入口仍在使用 |
| [自有窗口调整尺寸和居中](#自有窗口调整尺寸和居中)。支持 Core 宿主显式装配 | 原日用尺寸和居中命令已接统一目标与 AppKit 回执 | 移除原动作的首项匹配、工作台兜底及无窗成功分支 |
| [自有窗口置顶](#自有窗口置顶)。Core 命令可由宿主显式装配 | 手记标题栏、剪贴板历史小窗和原统一搜索命令已复用同一动作 | 两个小窗中的重复窗口层级赋值和旧置顶动作已移除 |
| [显式导入并建集合](#显式导入并建集合) | 待切换。合成 QA 可用原剪贴板页、命令和原集合页 | 原日用剪贴板仍在使用 |
| [一次性事项计划与截止](#一次性事项计划区间与截止) | 待切换。合成 Core 工作台命令和列表已实现 | 原事项与日历入口仍在使用 |
| [一次性事项显式计划日查询](#一次性事项显式计划日查询的接续状态) | 待切换。合成工作台按指定日期与时区查看已有一次性执行 | 复用事项页、原请求恢复和原全部列表。引用选择器保留全库候选 |
| [单槽资料库动作与工作台会话](#合成工作台的资料库动作) | 待切换。合成 App 宿主可在同一窗口内明确创建、打开及关闭 | 原日用启动和写入入口仍在使用 |
| [普通本地新库创建及仅重开](#普通本地新库的接续状态) | 待切换。App 只推导普通本地库候选位置 | 原日用库与入口保留 |
| [基础 Core 内容会话共用装配](#core-工作台基础装配和隔离路由)，隔离工作台按已接能力显示页面 | 待切换。当前调用方是显式 QA 和合成搜索测试 | 已替换两处重复基础装配和隔离页的事项兜底。日用旧装配仍在使用 |
| [基础表格序号命令](usage.md#隔离-qa-中的基础表格) | 待切换。合成工作台的事项说明和记录正文共用编号与命令 | 复用原编辑器、统一动作及提交恢复。原 ID 参数继续兼容 |
| [基础表格 CSV 交换](#基础表格-csv-交换的接续状态) | 待切换。合成工作台支持从固定版本资源导入，以及将已保存表格输出到原 Exports | 复用原编辑器、资源读和文件交付。原事项、记录和图片流程继续使用现有入口 |
| [离线收藏正文与图片](#离线链接收藏的接续状态) | 待切换。合成工作台可取回登记内容、停止、核对原请求并冷重开阅读 | 复用收藏页、结构正文、固定资源查看及原请求身份。原日用入口继续使用既有装配 |
| [普通链接收藏](#普通链接收藏的接续状态) | 待切换。普通合成工作台支持创建、编辑、回收、恢复和搜索 | 收藏为新对象。原正文引用、集合与搜索入口继续使用同一套动作和来源对象 |
| [记录归属日查询](#指定归属日的记录查询) | 待切换。合成工作台的灵感手记可按指定日期翻页 | 复用记录页、现有列表和保存恢复；引用选择器继续使用全部记录 |
| [基础本地诊断](#日用本地诊断的接续状态) | 原日用设置支持区和统一搜索源码已接导出、显示；未实际安装或开启真实资料库验收 | 复用原环境报告，问题反馈继续独立；开发工具与旧数据维护保留各自入口 |
| [主题与语言统一动作](#主题与界面语言入口的接续状态) | 日用设置与原命令已共用动作源码，显式隔离 Core 接同一偏好实例；未安装 | 原选择器移除直接写入绑定，Daybook 样式和原生产偏好后端保留 |
| [普通手动混合集合及回收恢复](#手动集合回收与恢复的接续状态)已接 schema17 和显式 QA | 待切换。日用工作台仍使用原 SwiftData、任务、手记、附件和搜索装配 | 复用原集合页和导入流程。日用所依赖的旧存储与入口仍在使用 |

2026-11-14 用户已明确同意后续交互式隔离 QA：仅使用独立 QA 应用身份和显式临时合成资料库；拒绝打开普通或私密真实库，不接钥匙串、云账户或日用数据，不自动安装。事项/记录与当前普通搜索均在下述限定范围实际运行交互 QA，未接生产资料库或完成整体运行验收；包、自动化原生与真实操作证据分别解释。后续不得把普通开发宿主、隐式资料库回退或真实数据当作等价方案。

### 事项重要性与紧急度的接续状态

从 `234ee04` 接续。重要性和紧急度属于事项定义，默认两者都未标记。创建参数、现有事项详情和完整命令共用优先级值。修改以定义修订为准，撤销和重做只恢复本次优先级。快捷录入的当日安排及提醒口径另待确认。

schema27 保留中立默认值的原编码。非默认定义用格式 2，非默认创建和优先级操作用格式 6。实际 schema26 与 schema27 程序分别拒绝带非空 WAL 的不兼容库。两侧主库、WAL、SHM 摘要恒定，18 份旧请求的输入、前像和结果摘要一致。新库确有非默认创建、更新及补偿回执。独立辅助进程的丢回执证据仍属于旧三步命令管道。见 `build/TaskPriorityEvidence/compatibility.json`。

共享包 627 项全部通过。覆盖四组合创建和关库重开、同定义两个执行之间的优先级与正文或状态交错、精确请求回放、跨种类拒绝、CAS 和补偿入口。普通开发 Debug 构建、验签通过。App 原生前台 30 个方法、37 个实例，后台 23 个方法、28 个实例全部通过。覆盖中英文 Return、重要和紧急控件、丢回执保存一次、后输和脏稿保留，以及非默认优先级的事项经过原 OCR 正文追加后保持属性。单独新增的 App 全局 `/undo` 与 `/redo` 通过，核原详情刷新、这次优先级的前后值及正文和执行不变。首轮在历史内部枚举的编译缺项停止，修正后实际复验。见 `build/TaskPriorityEvidence/recovery-gate.json`、`front-summary.json`、`back-summary.json` 和 `history-app-summary.json`。

日用的事项和四象限消费者仍沿旧装配。普通合成库为快捷录入补齐了定义属性，捕获原子提交、真实提醒权限、真实库迁移和日用切换仍另行验证。优先级恢复的丢回执已在 App 同一会话验证，未做优先级整 App 跨进程丢回执或人工视觉验收。

### 共享标签的接续状态

从 `ea7211f` 接续。用户确认事项定义、记录、资源、收藏和集合自身都可以有直接标签。集合成员、父子及引用关系不传播标签。回收保留原关系并停用标签，名称可由新活跃标签使用。恢复撞活跃同规范名称时停止，支持明确改名后再恢复。对象名称或正文不会隐式创建标签或关系。普通搜索按标签自身名称发现标签，成员查询读取真实直接关系。合并、排序、批量清理及日用切换仍在后续范围内。

schema26 的标签和直接关系写入共用原请求及全库业务历史。可以从标签成员打开五类对象的原详情，从详情或对象标签查询打开原标签。返回时重新读取同一标签先前已加载的成员范围。原搜索打开标签时可返回已保存查询。标签效果目前在业务撤销顶端明确停止。事项成员沿原详情的唯一可打开执行资格。颜色、排序、合并、永久清理、旧输入捕获和私密标签尚未迁移，旧日用消费者继续保留。

共享包 622 项全部通过。真实链接的 schema25 与 schema26 双向拒绝有 WAL 的不兼容库。两侧主库、WAL、SHM 摘要恒定，16 份共有请求的输入、前像和结果摘要相同。旧持久三步管道在 schema26 继续通过独立进程核对，包括提交后丢失回执。见 `build/TagDirectoryEvidence/navigation-gate.json` 和 `compatibility-final.json`。

最终普通开发构建与验签通过。自动隔离前台 49 个方法、63 个实例，后台 9 个方法、11 个实例通过。覆盖双语原生标签页、成员点击往返、从文字查询打开并返回、反向清单点击、回收目录切换、五类原详情贴签与导航、集合详情解除关系。服务覆盖已加载分页范围重读、失效显示及关系拒绝、恢复撞名、三类草稿与真实丢回执阻止关闭或重连。原旧 TagSyntax 的 12 个方法、15 个实例在宽回归通过。编译可见性与分支遗漏、嵌入页不可见按钮和测试输入定位问题均保留初轮证据，最终相关范围复验。见 `build/TagDirectoryEvidence/final-navigation.json`、`final-front-summary.json` 和 `final-back-summary.json`。分页范围由 `CoreTagsSessionTests/tagNavigationReturnsToTheOriginalQueryAndRejectsAChangedEdge()` 用真实库每页一项验证两页。默认尺寸超过 50 个成员与标签打开集合时特定的迟回故障未单独注入。标签丢回执是同进程证据。人工视觉、像素滚动位置、真实库迁移及日用启动未验。

### 自有窗口关闭的接续状态

从 `99712b9` 接续。用户确认命令遇到未保存草稿时拒绝并保留输入，由用户先保存或明确放弃。原生关闭按钮保留宿主的保存、放弃和取消交互。现有 `win.close --all` 保留，冻结本次范围内全部打开目标后先整体预检。任一目标草稿未保存、窗口有待处理表单或目标已失效时先全部不关。执行途中产生变化时如实报告已关与未关数量。工作台关窗保留资料库会话，关库和退出继续沿各自流程。仅在隔离合成环境验收。

窗口关闭沿同一动作注册和受管窗口身份。手记、查看器和控件预览走已存在的原生清理。剪贴板沿原关闭与返回来源路径。极速录入通过当前草稿绑定和原生组合字判断阻止命令丢输入。日用旧工作台从原捕获、手记卡和编辑草稿所有者检查资格。Core 工作台另核提交来源，关闭窗口后重新打开仍在同一资料库会话。

普通开发构建和验签通过。隔离后台 21 个方法全部通过，覆盖两窗目标、批量预检、途中部分关闭、外部确认不能越过草稿、旧回调和实际同文新输入。原生收口 5 个方法、6 个实例全部通过，覆盖双语 Return、旧工作台提交来源、手记保存失败与放弃、旧表单回调以及极速录入组合字。首轮附件查看器、控件预览、手记编辑和剪贴板已有接线的原测试通过。该轮测试工具因组合互斥 Spaces 标志触发 AppKit 断言，卡在测试结束回报时只终止了已经核对的隔离宿主。修正后原生收口通过。另一次验证在编译发现控制器赋值缺行，补齐后已真正构建和验收。见 `build/WindowCloseEvidence`。

原搜索用例 `inputPublicationNavigationAndOpenIntent()` 的旧断言在干净的 `99712b9` 隔离基线同样失败。收口修正该测试以检查既有行为：裸 `/` 保留输入焦点和结果，方向键不移动结果，Tab 调用命令补全且不触发新查询。该测试与原 Tab 补全用例均实际通过，产品候选逻辑保持原样。相关输入、隐私清屏与所有权时序均已实测。外部应用回焦、人工视觉及日用启动未实测。见 `baseline-summary.json` 和 `contract-summary.json`。

### 管道持久运行和冷恢复的接续状态

从 `a65b694` 接续。用户确认相对参数沿本次提交上下文。完成事实时间在首次确定目标并耐久准备写入时记录，之后核对或重试沿原时间。运行从最初登记起可发现。未耐久确认的读取可在明确继续后重做，已确认的查询和筛选使用其保存结果。暂停可继续，取消停止剩余步骤。重开只发现运行，等用户明确继续。当前范围是普通合成资料库的三步单次本地写入。

schema25 将原绑定步骤、完整查询快照、事项筛选、原带版本条件请求与实际回执纳入同库有序日志。列表按轻量摘要分页，选中才读完整快照。原生统一输入及工作台菜单可发现运行。关闭资料库或退出应用前必须结束在途工作并确认耐久状态。关闭工作台窗口本身只关闭界面。事项完成、请求回执、业务历史及该次运行标记共用一笔事务。停止结束剩余步骤，已完成效果仍可按原业务历史处理。设计边界见[管道契约](architecture.md#core-命令管道)。

集中门禁执行共享包 616 项，全部通过。新增实库例覆盖查询和筛选的完整性、跨连接停止与旧票据、正文修订冲突、完成标记失败时事务回滚、取消保留请求身份、OCR 准入及账本尾部丢失。自动隔离 QA 前台 24 个方法、30 个实例，后台 19 个方法、27 个实例通过。实际原生 Return 覆盖中英文完成以及列表打开和关闭。App 服务在同一进程关闭资料库、以新连接和新工作台装配后重新发现，显式继续时未重查已保存结果。首轮包失败包括端口丢失可区分的修订冲突和夹具误判 OCR 的错误类别，复验后通过。见 `build/PipelineRunEvidence/final-gate.json`。收口定向复验前台 3 个方法、4 个实例，后台 15 个方法、19 个实例。覆盖旧控制动作及输入、关闭列表后的迟回、读取失败与已确认结果分开的反馈，以及首次耐久准备后撤回处理能力时停止写入。见 `build/PipelineRunEvidence/presentation-app.json`。末轮只调整读取与运行的控制分界，普通开发构建及验签通过，定向服务 6 项全部通过。证实列表读取期间的状态命令不消费输入，另一运行的首读失败也不沿用旧成功。见 `build/PipelineRunEvidence/read-scope-app.json` 和 `read-scope-summary.json`。

schema24 和 schema25 的实际链接程序双向拒绝各自带非空 WAL 的不兼容库，两侧主库、WAL、SHM 摘要不变，16 份共有请求的输入、前像和输出摘要一致。独立辅助进程完成准备、只读发现、明确继续、再核对。另有辅助进程在提交成功后、给调用方回包前退出，新进程只读找回同一请求、原准备时刻和已保存查询标识，事项完成与业务历史各出现一次。见 `build/PipelineRunEvidence/compatibility-final.json`。App 整进程重启及人工视觉未测。多次业务写入、跨服务执行、真实资料迁移与日用启用仍待后续。

### 已保存正文与元数据编辑撤销的接续状态

从 `7887f14` 接续。用户确认补回或重定向的引用须在当前资料库仍可用。删除、回收、失权或固定版本不可用时整次停止。仅缺受管字节且元数据和固定版本有效时保留引用，打开或预览才显示缺失。引用使用原版本选择，保持表格和引用身份。事项恢复该次标题及说明的修改，保留当前完整执行。记录恢复同次标题、归属日和正文，保留创建时间与普通保护状态，修改时间随补偿更新。当前范围为普通合成资料。

共享包 612 项全部通过。覆盖两种顺序下的事项状态与说明交错撤销、关库重开、记录三字段同次恢复、表格删行删列和固定关系回补、反链更新、资源字节缺失、回收目标及最终自固定版本拒绝，以及实际发行修订防重用和旧普通请求失效。原生前台 57 个方法、94 个实例，后台 20 个方法、21 个实例全部通过。中英文原记录页同次保存标题及归属日后都能用原窗口键盘撤销和重做。正式正文命令与原请求结果未知的恢复已测。CSV 和 OCR 测试验证原保存链仍可用，它们实际写入的普通编辑共用同一历史接入。见 `build/DocumentHistoryEvidence/typed-gate.json`、`front-summary.json` 和 `back-summary.json`。

首次验证因缺 `Data` 所需导入未执行测试。第二轮发现重新编码未规范排序的旧 JSON 会把合法当前值误判为损坏，保留包与 App 失败结果。修正后的物理头校验读取解码值，逐项比较修订、字段及完整正文，最终同源回归和普通 Debug 开发验签均通过。schema23 和 schema24 实际链接程序互开非空合成库均返回 `unsupportedStore`，持有 WAL 快照时主库、WAL 和 SHM 摘要前后一致。十四条原请求的输入、前像及输出编码一致，新库实际保存两类编辑补偿。见 `build/DocumentHistoryEvidence/gate.json`、`retry-gate.json` 和 `compatibility-typed.json`。

创建、回收、永久删除及无完整前像的基础修改仍按业务顺序保留。旧事项或记录正文的固定版本读取继续按现有能力判定。真实资料迁移和日用启用仍待后续。

### 事项完成与重开撤销的接续状态

从 `f65da78` 接续。用户确认撤销和重做恢复原有效状态与完成时间，含未知时间。撤销完成可恢复进行中，重做恢复原完成时间。撤销与重做各自记录实际操作时刻及新执行修订，原完成和重开记录全部保留。原完成按钮、直接命令和三步管道共用同库业务历史。首次适配仅限普通一次性执行，不改变定义、正文、计划、截止、提醒或其它执行。

共享包宽范围 607 项全部通过。覆盖完成前的待处理和进行中，重开前的已完成、已跳过和已取消，原有效完成时刻与独立恢复时刻、集合交错撤销、真实重开、子事项保持原状态、跨连接同有效值的新修订拒绝，以及伪造恢复事实或来源不进入公开读取。首轮 App 编译发现 OCR 投影缺恢复分支，未运行其用例。修正后 OCR 的准备校验与 App 核对、重试共用同一资格判定，已提交的恢复请求和未提交的恢复意图皆不能绑定为 OCR 目标。资格收口后共享包定向 6 项通过。见 `build/OccurrenceHistoryEvidence/final-gate.json` 和 `ocr-package.json`。

真实链接的 schema22 与 schema23 程序互开合成资料库均返回 `unsupportedStore`，持有只读 WAL 快照时主库、WAL 和 SHM 摘要一致。八条共用旧请求的输入、前像及输出编码一致，覆盖事项请求格式 1、2、3 和原集合撤销。schema23 样本实际写入 format 4 恢复请求和对应执行事实。见 `build/OccurrenceHistoryEvidence/compatibility-final.json`。

隔离 App 定向原生前台 47 个方法、65 个实例，后台 14 个方法、19 个实例均通过。原任务按钮与当前窗口撤销和重做在中英文均执行，直接完成、重开命令与管道完成都进同一历史。原管道回执未重放查询，同请求核对后保留后来同文和未提交草稿。OCR 资格收口的 8 个方法、13 个实例全过，普通 Debug 开发构建并验签。见同目录 `ocr-app.json`、`ocr-app-summary.json`。真实数据迁移、日用启用及其它业务撤销适配仍待后续。

### Core 业务历史与撤销的接续状态

从 `2ce1099` 接续。用户确认正式内容修改和主动修订进入业务顺序，运行进度、耐久草稿和准备各保自己的记录。已确认效果在同一普通合成库排序。首轮仅集合改名可撤销，包括原集合页保存标题与完整改名命令。同一工作台查看、撤销或重做。其它正式修改可见，轮到无法安全撤销的修改时停止并说明原因。新的业务修改结束重做分支，历史事实保留。

| 写入入口 | 业务历史分类 |
|---|---|
| 事项、记录、资源、收藏、集合及两类归属的原提交账本 | 已改变的正式提交入账。合集创建、成员变更、回收恢复和归属等首轮作为屏障。 |
| 基础事项创建、定义、执行及事项正文写入 | 生效时在原事务登记明确来源。 |
| OCR 新建、识别进度、无文字结果、停止、恢复和绑定目标 | 保留原 OCR 运行记录。主动改字生效时入业务历史。明确落事项或记录沿目标原提交。 |
| 捕获、图片、剪贴板、文件导入与收藏抓取的草稿、准备和暂存 | 保留各自日志。真正发布到记录、资源、集合或离线版本时入历史。离线版本与同事务图片作为一个父效果，即使没有图片也保留该效果。 |

资料库默认使用 `/history`、`/undo` 与 `/redo`，设置动作通过显式 `--scope app` 操作注入的本会话历史。原工作台更多菜单和无文本焦点的 `⌘Z`、`⇧⌘Z` 走同一 Core 动作。文本焦点沿当前编辑器的 AppKit 撤销和重做。业务历史在原窗口内展示并从同库读取。见 [操作和作用域](unified-actions.md#core-业务历史撤销和重做)。

共享包 601 项全部通过，正反类型编译通过。覆盖连续两次改名后多次撤销和重做、真实重开、另一连接写入相同标题的新修订、新业务修改结束重做分支、主动 OCR 修订与自动过程区分、零图和有图离线发布、删去历史尾部后拒绝读取及提交故障的原子回滚。第一轮包测试的一项计数断言沿用旧值，按新增效果与上界后确切的六次修改更新。真实链接的 schema21 与 schema22 双向打开均返回 `unsupportedStore`，持有只读 WAL 快照时主库、WAL 和 SHM 摘要不变，四条原事项请求的输入、前像和结果编码完全一致。schema22 合成库另有实际集合撤销及其原请求关联。见 `build/BusinessHistoryEvidence/final-gate.json` 和 `compatibility-final.json`。

App 宽范围后台 15 个方法、27 个实例通过，覆盖原页保存及命令共有历史、真实重开、按原请求恢复、后输同文、脏草稿和阻止跳过最新不支持的修改。前台首轮有一项 SwiftUI／SwiftData 布局崩溃，保留诊断。改为原工作台窗口内的面板后未再复现。下一轮前台有两项直投窗口事件的文本撤销断言失败，其余 39 个实例通过，其中包含隔离设置作用域。窗口在文本焦点时改由当前 AppKit 编辑器管理器处理原生撤销。末轮普通 Debug 开发构建并验签，定向前台 4 个方法、6 个实例通过，包括英浅常规窗、中文深色最小窗、文本撤销与重做和空栈、非文本业务撤销与重做、旧窗口挂载处理失效及原命令回归。见同目录 `initial-native-crash.json`、`second-front-summary.json`、`second-back-summary.json`、`keys-app.json` 与 `keys-front-summary.json`。

此次撤销范围为普通集合标题。其它正式修改按原顺序记录，撤销适配待后续。工作台更多菜单核对了源码接线，键盘行为沿原生事件验证。系统全局菜单、持久应用设置历史、人工视觉操作、真实资料迁移和日用启用未验证。

### Core 命令管道的接续状态

从 `131ff6c` 接续。在普通合成工作台输入 `/search query "准备讲稿" | search tasks | task complete`，用全库查询、显式类型筛选和原事项完成动作处理唯一匹配事项。当前接入两步只读处理和一次本地业务写入。运行过程中可以查询状态或停止，原写入结果未明时可以沿同一会话核对或重试。停止、核对及重试按钮固定所显示的运行身份。见 [管道契约](architecture.md#core-命令管道)。

共享包 597 项和类型正反编译全过。真实链接的 schema20、schema21 程序互开含已完成事项的合成库，均返回 `unsupportedStore`。持有只读 WAL 快照时，主库、WAL 和 SHM 摘要前后一致。普通创建与完成请求的输入、基线和结果编码保持一致。schema21 样本另有已保存的 format 3 版本守护请求。见 `build/CommandPipelineEvidence/gate.json` 和 `compatibility.json`。

初次 App 测试夹具因抛错调用写进宏而停在编译，修正后九套前台 34 个方法、37 个实例，后台 20 个方法、31 个实例通过。收口回归确认原生按钮核对及重试都复用原请求，并在第二连接已重开事项后核对旧完成回执，列表和未编辑的草稿仍显示当前执行。最终运行身份修订的普通开发 Debug 构建及验签通过，定向原生前台 3 个方法、4 个实例，服务后台 9 个方法、13 个实例全部通过。覆盖双语原生 Return、原生核对和重试，以及上一次运行的控制输入不能停止或恢复新运行。见同目录的 `app.json`、`final-app.json`、`controls-app.json` 及对应结果摘要。

该轮管道运行跟踪和待确认意图仅限本会话。后续持久运行见[管道冷恢复](#管道持久运行和冷恢复的接续状态)，当前业务撤销适配证据见上文。多次业务写入、跨服务执行及日用启用仍待后续。该轮人工视觉验收与真实资料迁移未运行。

### 嵌套手动集合的接续状态

从 `98797e7` 接续。每个集合最多一个父集合，可以移动或移至顶层，同库归属禁止循环。回收父集合时，子集合、其内容和归属保留，仍可从全部集合打开。恢复父集合后原层级可见。归属在原集合页和统一搜索 `/` 命令执行。持久化、原请求回放和分页契约见 [手动集合与请求核对](architecture.md#手动集合与请求核对)。

共享包运行 593 项，失败、跳过与未到达均为零。新归属用例覆盖循环、回收与恢复、旧请求回放、跨连接变更、归属和旧集合请求互斥，以及伪造历史和分页失效。类型正反编译检查通过。实际链接的 schema19 和 schema20 程序互开非空合成库均返回 `unsupportedStore`。持有只读 WAL 快照时，主库、WAL 和 SHM 摘要前后一致，两个版本的原成员索引和三条原请求的编码摘要一致。schema20 正向样例包含一条实际归属边。见 `build/CollectionParentEvidence/package.json` 和 `build/CollectionParentCompatibility/result.json`。

App 定向隔离 QA 的前台轮 38 个方法、50 个实例，后台轮 3 个方法、10 个实例全部通过。原生事件、尺寸与无障碍断言覆盖中英文、浅深色和常规与最小窗口，以及归属按钮、标题草稿保留、新集合会话中的已回收归属历史和事项层级回归。服务测试关闭并重开库后核对恢复的层级。普通 Debug 构建并通过验签。初次集中门禁中的共享包发现阶段因夹具编译失败，修正后单独重跑共享包。两轮 App 的构建输入与最终输入只差该包测试文件。见 `build/CollectionParentEvidence/` 下的 `gate.json`、`front-summary.json`、`back-summary.json` 和 `source-final.txt`。

此次范围为普通合成资料和自动隔离 QA。人工视觉验收、独立交互 QA 手动操作、管道整合、持久撤销、日用启用和真实资料迁移仍待验收。

### 离线链接收藏的接续状态

从 `0be38e8` 接续。普通合成工作台可显式获取登记网页的静态正文和必要图片，留原网址、最终网址、采集时间及缺项。已发布离线版本按提交顺序追加，保手工标题、备注及旧固定引用。现页可停止活动请求，保耐久准备和提交事实。核对和重试按原请求办理，已发布版本可反查其原请求。固定图片沿原资源预览打开并回同一离线版本。全库搜索可找到每个收藏最新已保存正文。见[实现边界](architecture.md#离线收藏正文和固定图片)及[操作示例](usage.md#离线收藏)。

用户已授权实现公开 HTTP(S) 的显式抓取并使用合成输入验证。按锁定的 SwiftNIO 2.100.0 与 NIOSSL 2.32.0 编译真实平台适配器。独立检查实际 checkout 与 workspace 的锁一致，锁定版本的许可证和 NOTICE 随 App 打包。网络测试使用登记响应、注入的 DNS/连接与无网 EmbeddedChannel，验证同名 TLS ClientHello、非空合成证书链实际被本机离线系统信任拒绝、危险报文分帧、非公开地址拒绝和连接取消结算。本轮未发真实业务网络请求，未验证真实套接字拨号及网站覆盖，也未启用 App 网络权限、日用抓取装配、安装或发布。

在 `db0bacb` 后补验双端无网 TLS。双端 NIOSSL 确认协商版本，客户端实际识别对端证书，服务端收到包含原主机名的 HTTP 请求，客户端经过原响应解析器得到精确正文。用同一合成链换错主机时关闭连接，服务端未收到 HTTP 请求。测试临时证书只在当前测试的 SecTrust 对象使用，生产继续使用系统信任。正向证据限测试锚，系统默认根的外部证书链及实际套接字连接仍待验收。补充定向 7 方法、7 实例通过。首次补验因间接 NIO 事件类型测试链接失败，未执行用例，后改用既有 NIOSSL 公开接口取证。补验与末次普通编译唯一输入差异是该测试夹具。见 `build/bookmark-offline-tls-summary.json`、`build/bookmark-offline-tls-qa.log` 与 `build/bookmark-offline-tls-build.log`。

最终共享包门禁执行 585 项且全部通过。实际链接的 schema18 和 schema19 互开合成资料库均返回 `unsupportedStore`。持有只读 WAL 快照时主库、WAL 与 SHM 的摘要前后一致，原收藏创建请求字节保持一致。schema19 的样例含已发布离线版本。见 `build/bookmark-offline-delivery-gate.json` 与 `build/bookmark-offline-delivery-compat.json`。

首次整合轮的包夹具和 App 编译错误均保留原日志，未计为运行。较宽 App 轮前台 54 方法、80 实例中有 2 个原生阅读返回按钮失败，其余 78 个实例通过，后台 12 方法、14 实例通过。修复后受影响前台 14 方法、15 实例和后台 13 方法、16 实例全部通过，覆盖真实普通合成库冷重开、仅表格正文、停止后沿准备清单重新发布、跨收藏丢回执和按版本核对原请求。末次只修原页待核对按钮传入的身份，原生定向 2 方法、3 实例全部通过，实点停止、重试与模拟丢回执后的核对。原生另外检查英浅常规窗、中深最小窗的固定图和明确缺项，点图使用共用资源预览，再回同一离线版本。见 `build/bookmark-offline-app-front.log`、`build/bookmark-offline-delivery-{front,back}-summary.json`、`build/bookmark-offline-commit-native-summary.json` 与 `build/bookmark-offline-native/`。

同源开发 Debug 普通 App 和 Widget 已编译并验签。确认 Apple Development Authority、普通编译身份、包内第三方声明、锁定的实际 checkout 及无出入网授权。末次验证 1785 个编译及脚本输入未漂移。严格 SwiftLint、文档、静态与脚本门禁通过。见 `build/bookmark-offline-commit-build.log` 和 `build/bookmark-offline-commit-development.json`。

### 普通链接收藏的接续状态

从 `ce350cb` 接续。普通合成工作台的同一收藏页支持创建、编辑、查看、回收和恢复。网址按原输入保存，相同网址可有独立收藏。无手工标题时显示主机名。HTTP(S) 验证只做本地语法。中英文完整命令、正文引用、全库自身文字搜索和混合集合使用同一对象。网页读取、离线正文和图片、生产迁移与日用切换另行接续。见[收藏架构](architecture.md#普通链接收藏)及[命令示例](usage.md#普通链接收藏)。

schema18 增加收藏根和请求、集合成员种类。真实新旧链接程序分别创建带提交账本的 17、18 格式合成库，固定只读快照下互开均返回 `unsupportedStore`。主库、WAL 和 SHM 前后摘要一致，已有集合创建请求编码一致。包严格门禁执行 582 例全部通过，含 URL 字面和分隔符反例、改写无变化回执的真实损坏反例、两连接回收恢复、实际搜索和读取。首次全包 17 例暴露受控写审计的表名单未含新表。准入和受控审计复用同一名单后，相关旧回归全部通过。见 `build/bookmark-verification-gate.json` 与 `build/bookmark-verified-schema-compat.json`。

App 业务联合轮前台 69 个方法、108 个实例，后台 7 个方法、9 个实例全部通过。真实普通库测试覆盖重复地址、明确清空字段、原请求迟回和同文重输、引用及集合成员打开同一身份、回收期间拒绝并在恢复后冷重开。正文新增和替换引用在二次目标资格读取后核输入代次，集合改成员同样核对。早期将这一保护扩大到表格，导致两个旧冻结提交实例失败。收窄后两例通过，原表格保留完成提交后只消费原输入的行为。早期 App 两次编译失败分别定位在 Swift 条件表达式与夹具的 throwing 调用，结果未计入执行。见 `build/bookmark-verified-qa-{front,back}.log`。

两种原生窗口均实点回收和恢复，按 Return 保存并核多行备注。查看英文浅色常规窗及中文深色最小窗的截图后，补可见的备注标签。两种窗口的原生文本框均读到本地化无障碍名称，定向 1 个方法、2 个实例通过。末次只移除共用正文动作表达式中的冗余括号，收藏、表格及 CSV 定向 24 个方法、50 个实例全部通过。见 `build/bookmark-commit-qa.log` 和 `build/bookmark-native/`。

普通应用沿独立 local Debug 编译和静态验签，本轮 1764 个源码输入摘要相同，见 `build/bookmark-commit-local.json`。development 缺 App 与 Widget 的匹配描述文件。验证范围是实际本机 macOS 26.6.2 的合成库及隔离 QA。日用应用未安装或切换。

### 基础表格 CSV 交换的接续状态

从 `70a9606` 接续。事项说明和记录正文共用 CSV 字面导入，读取已发布资源固定版本，完整命令沿原提交或显式改草稿。导出以原正文版本与表格块冻结真实来源，在既有 Exports 发布，未知结果继续沿原文件交付请求。合成库保持 schema17，日用尚未切换。见 [格式和处理边界](architecture.md#基础表格-csv-交换)。

共享包 578 项全部通过。首次定向测试发现 Foundation UTF-8 解码会去掉格内开头的字面 BOM，改用 Swift 严格 UTF-8 验证后逐字节往返通过。包内用已移除受管文件的合成资源验证超预算先于字节打开时报错，恰好等于预算的读仍按原入口验内容。分隔、转义、字节与形状边界均有断言。见 `build/document-csv-package-smoke.log` 与 `build/document-csv-verification-gate.json`。

App 终功能轮前台 40 个方法、72 个实例和后台 6 个方法、10 个实例均通过。真实普通合成库验证两类正文、固定资源旧版本、未知请求沿原身份恢复、异步后来的同文和编辑代次、旧窗口取消、外部冲突和旧资源／图片交付。原生验证中文深色最小窗和英文浅色常规窗，原表格页首末格输入、组字保护、夹取、撤销及重做，以及深格定位后返回整对象。256×128 表保存后关闭并重开实际库，以原指令写出 CSV，32,768 格逐字节核对。见 `build/document-csv-verification-{front,back}-summary.json`。

在 Mac16,8（arm64、24 GiB、macOS 26.6.2、Xcode 26.6）的同进程 Debug QA 最小窗口中，早期不分页的 16×8 和 32×8 表分别挂载全部 128、256 个编辑器，约 1.01 和 1.83 秒。终功能轮的 16×8、32×8、1,000×8 和 256×128 各仅挂 48 个编辑器，构建窗口并等焦点和布局约 0.57–0.60 秒，第一格原生输入到同步布局约 54–63 毫秒，挂载阶段进程 RSS 比本样本开始时高约 18–28 MB。计时在导入和打开已保存正文之后，保存、冷重开及导出位于计时以外。数字是本机暖测试宿主样本，尚未建立日用时延或跨系统预算。见 `build/document-csv-probe-data/` 和 `build/document-csv-verification-perf/`。

早期 App 夹具编译因资源构造缺 `try` 未运行。后续把记录重试测试改为使用既有明确对象 ID，并以现项目方法读取原生无障碍布尔属性，保留原请求和组字断言。最后只调整闭包换行以通过严格 SwiftLint，终版 CSV 定向 10 个方法、19 个实例通过。提取并检查两类正文中文浅色最小窗的深格定位截图。普通应用使用同源独立 local Debug 编译和静态验签，development 缺 App 与 Widget 的描述文件。日用应用未安装或切换。见 `build/document-csv-final-qa.log`、`build/document-csv-position-native/`、`build/document-csv-final-local.json`。

### App 测试结果核对

从 `4420c90` 接续。原生计划日选择器漏写参数标签时，Xcode 26.6 返回 0，但结果为 `unknown` 且零方法、零实例。App 测试入口现在保留本轮独有结果并核对实例计数，错误结果以状态 4 拒绝。已知既有失败的归类仍沿原规则。范围、脚本与选择语法见 [App 测试结果](quality-gates.md#app-测试结果)。

完整脚本回归 421 项通过，覆盖缺包、旧包隔离、坏结构、全跳过、混合跳过及原退出码。离线读取既有真实结果，正常的 2 方法 6 实例通过核对，原空跑结果被拒绝。终轮真实隔离 QA 中，XCTest 精确方法执行 1 个实例，Swift Testing 带参数标签的方法执行 2 个实例，均通过。复现原裸方法的负例仍然零例，门禁按预期返回 4，该轮只证明拒绝生效。普通 `test` 接同一入口，脚本夹具覆盖。未重跑业务全量，日用应用和资料库保持现有部署状态。见 `build/xcode-test-result-real-{xctest,swift-testing,zero}.log`、`build/xcode-test-result-first-static.json`。

### 自有窗口调整尺寸和居中

从 `83a1716` 接续。日用尺寸、居中和置顶共用受管窗口的唯一匹配与当前打开代次。尺寸命令将尺寸与目标分别解析，保留原预设与最小尺寸，按真实内容区反馈。居中只变位置，缺屏报失败，原几何保持。Core 通过局部注册表注入当次窗口，工作台、集合、剪贴板和搜索等沿同一键与参数显示命令结果，页面原有业务状态保留。见[命令与目标](unified-actions.md#自有窗口调整尺寸和居中)。

隔离 QA 的窗口/路由/原入口轮 19 项通过。该轮新增集合页两个实例在原固定尺寸夹具的最终布局还原处失败。采用同生产工作台的可调整原生宿主后，英中两例分别在同一窗验收布局稳定后的 1040 × 680 内容尺寸、实际回显和原集合状态，缺屏保留窗口和原命令。更早两处编译失败未执行测试。见 `build/window-geometry-verified-qa-summary.json`、`build/window-geometry-native-qa-summary.json`。

日用置顶和几何额外共用目标值资格。缺值和大小写混合的重复目标均在派发前拒绝，合法文字与序号保留；旧 CLI 参数编码和其他动作的解析结果沿用。最终定向 17 项通过，1786 个输入未漂移，见 `build/window-geometry-shared-target-qa-summary.json`。普通应用在独立本机签名目录完成 Debug 编译和静态沙盒核验，1134 个生产输入未漂移，见 `build/window-geometry-final-local.json`。日用入口已在源码切换，真实日用应用安装及多屏/全屏实操仍待独立验收。

### 自有窗口置顶

从 `370465b` 接续。手记标题栏、剪贴板历史小窗及日用命令复用 `WindowPinAction`。置顶只改该窗口的 AppKit 层级，剪贴板历史小窗重开时按其已有偏好恢复。目标匹配保留原序号、ID、类型和标题选择，必须唯一且已打开。Core 由宿主显式登记其当次打开的窗口，无能力时原工作台不显示该命令。见[窗口架构](architecture.md#窗口路由与生命周期-appwindows)和[动作说明](unified-actions.md#自有窗口置顶)。

隔离 QA 的 13 个窗口、Core 装配及命令回归通过，另外实点真实手记标题栏置顶、取消置顶与同窗重开后再次置顶，1 例通过。既有手记按钮另含中英与浅深四个实测参数。首轮旧夹具只注册未挂载，修正后保留拒绝断言及真实窗口层级。新实装标题栏的早期尝试分别卡在前台焦点、AX 查找；使用既有 QA 前台守护和进程内 AX 展开后，从实际标题栏附件找到按钮并保留坐标与层级断言。验证见 `build/window-pin-final-qa-summary.json`、`build/window-pin-titlebar-qa-tests.json` 和 `build/window-pin-native-verified-summary.json`。

普通应用 Debug 用独立目录、本机临时签名编译和核验，1131 个生产输入未漂移，见 `build/window-pin-local-debug.json`。本次沿用此前开发描述文件缺失的环境记录，个人签名配置未改。本次日用引用已在源码切换，应用未安装。其他应用的置顶以及不同空间或全屏仍待实际验收。

### Core 工作台基础装配和隔离路由

从 `a6ad93e` 接续。显式 QA 与合成搜索夹具共用已打开的内容端口装配，继续使用唯一的输入缓冲、动作注册表和导航。文件、截图、剪贴板以及连接生命周期由 QA 原宿主提供。隔离工作台按当前会话能力显示侧栏与页面，程序化打开缺能力的页签显示不可用。见[装配与隔离边界](architecture.md#原生事项的显式-qa-装配)。

隔离 QA 实际完成搜索与宿主路由 14 个方法、19 个实例。原生场景在英文浅色常规窗、中文深色最小窗验证事项与记录、越界拒绝及缺能力状态。首轮测试所用的无障碍遍历未读到部分 SwiftUI 标识，改用项目既有的原生树读取入口，保留相同页面与禁用断言。普通宿主的最小窗口日历测试另通过 1 例，使用内存数据。普通 Debug 编译与验签通过，轮内 1760 个编译输入未漂移。见 `build/core-workspace-routing-{first-tests,tests,verified,legacy-result}.json`。

本轮重连与关闭按现有调用顺序复核，未重做交互 QA 进程重开或资源、集合、剪贴板的组合实操。

### 一次性事项父子归属的接续状态

从 `8898e2a` 接续。schema16 为定义归属引入库级图修订、同库父边和原请求账本。已完成事项仍可整理归属，并保留该次执行的时间、状态和事实。首轮选择在原事项详情只显示直接父子，子项沿现有列表对象 ID 稳定顺序分页。完成父项仍只改指定执行。重复规则、历史执行从属、整组完成、删除传递与真实日用迁移均待各自单元。见[父子归属架构](architecture.md#一次性事项父子归属)。

共享包严格门禁发现并执行 557 例，全部通过，305 个输入未漂移。覆盖原图修订重用、无变化、间接环、两连接竞争，以及触发器替换合法提交身份后的回滚。48 个事项和 48 次改父的合成实测场景含写入、反复审计和后续分页，共 1.881 秒。该规模没有建立日用性能上限。两份关闭的合成库分别由 schema15 和 schema16 的真实链接程序创建，新旧程序互开均返回 `unsupportedStore`，库文件集合和摘要未变。见 `build/task-parent-package-final.json`、`build/task-parent-compat.json`。

App 基础定向 22 方法、23 实例通过，包含真实普通合成库关闭后由新宿主重开、父完成后子聚合逐值不变、真实重连核对及原请求重试。追加双 `@current` 共用选择快照后的定向 14 方法、15 实例通过，1796 个输入未漂移。原生英文浅色常规窗、中文深色最小窗各一例实点子项打开原事项并读取其父项，保持同一任务页。末次上下文冻结只改绑定，沿用此前同一界面实点证据。首轮包测试有一处测试调用缺 `try`，未执行测试。普通 Debug 另按原锁使用独立目录与本机临时签名，1142 个生产输入无漂移，确认普通应用角色与沙盒。见 `build/task-parent-app-final-services-summary.json`、`build/task-parent-app-binding-summary.json`、`build/task-parent-app-final-native-summary.json` 与 `build/task-parent-local-debug.json`。应用未安装或发布。

### 一次性事项计划区间与截止

从 `eedb403` 接续。合成 Core 工作台的任务创建可附实际开始—结束区间与独立截止，完整的改期命令可单独改动或清除任一字段。列表分别显示计划、截止和相应时区，已有全天及时间点仍可读。提醒和完成事实不随改期修改，日视图、逾期筛选、重复事项和系统投递分开接续。

两个公开 SQLite 事项入口共享按执行追加的历史修订。schema14 与旧 schema13 各自只接受原实现支持的库格式。实际用 `eedb403` 链接产物创建并填充旧库，再用当前实现创建新库并下发时间修改。两方向均在准入报 `unsupportedStore`，这两份已关闭合成库的 main/WAL/SHM 文件集合及摘要前后相同。三条原 format 1 创建、编辑和状态请求字节摘要相同，仅新时间请求采用 format 2。见 `build/task-timing-compat-evidence.json` 和[架构](architecture.md#一次性事项的计划与截止)。

共享包 298 个输入（`f032b56122bca9a1`）未漂移，549 项实际测试全部通过。专项覆盖两类写入混用时的历史修订拒绝、失败回滚、无变化、重放及只改截止保留原计划与完成事实。新请求在 OCR 输出绑定和执行资格处明确拒绝，真实库验证未留下绑定或改变原事项。App 隔离 QA 23 个方法、29 个实例全部通过，1777 个输入未漂移。真实普通合成库命令验收创建、跨日与夏令时、分别清除、关闭与重开；原生分别核对英浅常规窗和中深最小窗的独立时间标签和偏移。更早的四个包用例因原 fixture 未登记执行修订事实失败，修正 fixture 后保留原断言；两次 App 编译失败均未执行用例。见 `build/task-timing-package-commit.json` 与 `build/task-timing-app-final-tests.json`。

默认 development Debug 命令因找不到 App 和 Widget 的匹配开发描述文件未通过。原锁下另以一次性 local 参数在独立目录编译普通应用分支，核对应用编译符号及沙盒临时签名通过，1777 个输入未漂移。个人签名配置未改，应用未安装或启动。见 `build/task-timing-app-final-results.json`、`build/task-timing-local-debug.json`。

### 一次性事项显式计划日查询的接续状态

从 `318ada7` 接续。原事项页用控件或 `/task list --plan-day YYYY-MM-DD --zone Zone` 匹配指定日期的计划。`/task list` 恢复全部，引用选择器沿全部候选查询。全天安排按 CivilDate 包含判定，定时计划按所选时区实际相交的本地日期判定。无计划和只有截止的事项保留在全部列表。该解释只适用于显式一次性执行查询。「今天」的默认范围与时区仍待单独决定。原计划、截止、提醒及 schema17 编码继续沿既有契约。见[架构和时区依据](architecture.md#一次性事项的显式计划日查询)。

共享包实际执行 574 项全部通过。样例含前推公历的第 1 年、1582 年与末日，LA 的 23/25 小时日、São Paulo 午夜前移、Apia 跳日和 Juneau、Kwajalein 历史回拨。两个真实连接、冷重开、同定义多个执行和非一次性端口边界有独立断言。本机另用 Swift 小探针覆盖 tzdata 2026c 的 447 个区与 7 个代表日，共 3129 组时区与日期，逐段核查转移与边界，均通过。该结果限本机系统数据，其他系统与 SDK 仍需验证。

App 前台 32 个方法、36 个实例和后台 2 个方法、6 个实例通过。含真实普通合成库 226 个一次性执行，前 100 个原始结果都不匹配，计划日仍分页返回 125 个匹配结果。热库先读全部页后，指定日首、次页分别约 0.066 秒、0.049 秒。跨库规模、冷库及日用时延仍待取证。覆盖改期移入或移出、过期游标、原未决请求、草稿与其他日期的引用选择。早期严格检查发现存储入口所在文件超行，移出无行为变化的便利初始化器后通过。见 `build/task-plan-day-final-gate.json` 与 `build/task-plan-day-measurement/`。

时间行补验前台 8 个方法、13 个实例和后台 1 个方法、2 个实例通过。真实历史点和区间查回后，英中行均显示对应前推日期及原偏移，同一绝对截止的日期也一致。极端有限时间值显示不可显示，现代夏令时、偏移和最后一天的端点保持可读。原生输入实际按 Return 过滤并用命令清除，覆盖双语、浅深与正常和最小尺寸。见 `build/task-plan-day-21-42-29-summary.json`、`build/task-plan-day-21-42-46-summary.json`。

调整最终英文计数文案后，原生套件 2 个方法、6 个实例通过，导出 4 张窗口截图。先前按方法名尝试未发现用例，未计作通过。普通应用另用独立 local Debug 编译并静态验签，核对 1743 个编译输入未漂移。标准 development 构建缺 App 和 Widget 的描述文件。日用应用仍未安装或切换，本批只操作合成库。见 `build/task-plan-day-delivery-native-summary.json`、`build/task-plan-day-delivery-native/` 和 `build/task-plan-day-delivery-local.json`。

### 合成工作台的资料库动作

从 `af33655` 接续。合成 App 使用真实普通本地库与原工作台，同一窗口按当前会话显示创建、打开或关闭。单槽自动发现唯一的准备或已发布身份；未发布的创建可续，已发布但界面装配失败时用「打开资料库」核对原库。没有 UUID 输入。任务、记录、资源和搜索只连接当前库，关闭失败保留页面、查询、预览及输入。

共享包 296 个输入（`6e608a4f51c2d083`）未漂移，543 项实际测试全部通过，含单槽仅重开不创建、未发布准备可续和多身份拒绝。新 App 服务 4 例通过，覆盖原会话任务、记录及资源重新打开后的身份和字节、按代拒绝旧动作、后来输入保留及刷新失败释放真实库锁。App 首轮因测试目标直接调用传递的 GRDB 泛型符号而链接失败，零例执行。修正后 App 关闭错误由窄调用注入，验证界面及真实普通库锁保留，再执行正常关闭；原生 SQLite BUSY 保锁沿普通库包测试独立取证。共用事项与搜索服务另外 14 个方法、16 个实例通过，后续布局变化未改变这些服务源。见 `build/ordinary-library-workspace-package.json`、`build/ordinary-library-workspace-app-final-tests.json` 和 `build/ordinary-library-workspace-app-verified-results.json`。

原生工作台 2 例最终通过。英文浅色常规窗实际点击创建、验证无来源资源页面、从记录页拒绝因事项脏稿而关闭并显示反馈，再以原输入框 Return 关闭和重开，同一窗口宿主保持。中文深色最小窗核对本地化输入及共享记录页。此前英文窗的成功反馈挤占顶栏导致关闭动作进入更多；去掉成功占位并保留失败反馈后复验。最终 1771 个 App 输入未漂移，普通 Debug 编译和验签通过。见 `build/ordinary-library-workspace-ui-final-results.json`。

日用启动仍使用旧装配，三动作只登记到合成宿主。下一次实际启用要在菜单栏、快捷录入、URL、通知及日历捕获存储上下文前确定同一权威库；Widget 在独立进程使用原 App Group，需要单独建立读写桥接和证据。当前未写跨进程选择标记，未迁移或清退旧日用入口，未启用真实资源来源授权。

### 普通本地新库的接续状态

从 `a7ebceb` 接续。用户授权实现普通本地新库的创建及打开已有新库，并使用合成资料验证。实际创建或切换日用库须另行确认。旧库保持原位，私密和云端接入属于各自单元。显式创建的暂存、就绪发布、仅重开以及原库身份核对见[普通本地新库候选](architecture.md#普通本地新库候选)。

锁定 GRDB 7.12.0 与本机 SQLite 在含特殊字符的合成路径实测可写重开。主文件缺失时 `mode=rw` 拒绝而不创建，权限只读的主文件会被 SQLite 静默降级，入口以实际连接状态拒绝。最终共享包 296 个输入（`89f0a21923a422e7`）未漂移，541 项实际测试全部通过。13 项普通库用例覆盖同一创建身份续建、非法暂存、文件缺失与替换、链接、关闭失败保锁、已提交的真实非空 WAL 冷重开以及损坏 WAL 和当前对象载荷拒绝。两轮早期路径失败保留原结果，修正只规范系统本身的临时目录别名，调用方路径逐级拒绝链接。见 `build/ordinary-local-grdb-no-create.log`、`build/ordinary-local-package-final.json`，以及 [SQLite 连接规范](https://sqlite.org/c3ref/open.html)。

隔离 App 启动测试 5 项实际通过，测试宿主拒绝应用库候选。普通 Debug 编译和静态验签通过，核对应用角色、身份版本和沙盒 entitlement，1765 个编译输入未漂移。实际创建或切换日用库未执行，断电与跨系统版本仍需独立证据。见 `build/ordinary-local-app-results.json`、`build/ordinary-local-app-identity.json`。

### 手动混合集合的接续状态

从多文件默认副本导入提交 `e693dfd` 接续。普通集合按有序关系引用同库事项定义、记录和资源，成员打开沿原页面与预览。资源默认跟随当前版本，也可加入不同固定版本。再次添加相同完整目标返回 noChange，保留原关系 ID、顺序、修订和时间。回收保存集合墓碑、成员与原对象，重放旧创建请求保留历史结果。

显式 QA 工作台通过单一集合页、14 项中英统一动作和自身标题搜索访问集合。当前可核对已耐久的原请求：新进程以请求及调用身份只读读取完整输入、必要基线、输出和提交身份，随后单独读取当前集合。当前状态已更新或已回收时保留该现状。进程内不确定提交用原意图核对或重试；未落盘意图的跨进程恢复仍待实现。分层与旧库边界见[手动集合与请求核对](architecture.md#手动集合与请求核对)。

独立复核后修正空集合移动、先打开后续页对象导致的翻页失败，以及重复使用已发布修订会使过期预期修订再次匹配的问题。最终共享包 292 个输入，摘要 `0458e825bfd8f309`，528 个测试全部通过，包含关库重开后的修订重用拒绝与篡改历史拒绝。App 定向服务验收 16 个方法、25 个实例全部通过，包括空集合完整命令保留输入且不提交、52 个集合的翻页、已知旧页拒绝及新进程只读核对。普通 Debug 编译及静态验签通过。见 `build/collection-resume-package.json`、`build/collection-resume-app-summary.json` 和 `build/collection-resume-app-results.json`。

原生渲染 4 个语言与外观参数、每组正常与最小窗口，输入 2 例，均于前期快照通过。原渲染轮曾因读取标题时写可观察状态导致循环并受控终止，后续标题读取改为纯读取，刷新由会话和视图任务触发。原合成原生会话验证了事项、记录及两版资源的 5 个混合成员、重复加入、回收与正常重开，重开前后 16 个请求和受管字节一致。随后同库两个合成进程分别执行改名和只读核对，改名后请求由 16 增至 18。只读进程核对旧创建、改名、无变化和回收事实后，18 张表逐值一致、请求数不变、原受管字节一致，两进程正常退出。原生证据对应各自快照，复核修正后沿自动化验证。证据见 `build/collection-native-render-fixed-summary.json`、`build/collection-native-input-summary.json`、`build/collection-cua-final-evidence.json` 和 `build/collection-cua-fresh-final-evidence.json`。

嵌套、智能集合和收藏成员仍待实现。显式组合见[导入并建集合](#显式导入并建集合)，恢复见下节。

### 手动集合回收与恢复的接续状态

从 `67a3072` 接续。原集合页可在活动与已回收之间切换、独立翻页，并用行按钮或 `collection restore` 恢复原集合。行按钮冻结所见修订，名称按字面匹配全库墓碑，重名需明确引用。恢复生成新修订，保集合身份、标题、创建时间、成员及顺序。相同当前修订的活动集合可返回无变化。已观察的墓碑由集合页与导入会话分别保留，候选活动快照须在同一次读取中逐值匹配权威头，并经原已提交请求证明恢复跨过指定墓碑。完成旧请求只读核对和刷新当前，未决请求仍用冻结原身份。见[集合架构](architecture.md#手动集合与请求核对)。

共享包 308 个输入未漂移，实际运行 565 项全部通过。恢复后搜索、冷重开、两个真实连接、缺受管字节仍保留固定引用、旧请求编码及错误恢复链均有回归。旧16和新17的真实链接程序互开都返回 `unsupportedStore`。同一只读 WAL 快照在场时，两个方向的主库、WAL、SHM 摘要逐字节一致。首次未固定读快照的复验中，旧16读取新17只改动易失 SHM 索引，主库与 WAL 保持一致。见 `build/collection-restoration-final-gate.json`、`build/collection-restoration-compat.json`、`build/collection-restoration-compat-diagnosis.json`。

App 隔离轮 45 个前台实例与 6 个后台实例通过，晚到回收回执和当前候选拒绝的补验保留旧输出退休与墓碑锚。末次业务和原生联合轮 29 个方法、39 个实例，其中 28 个方法、38 个实例通过。旧活动页输入测试首次创建字段尚未渲染。补用既有原生布局稳定等待后，该套件 2 个方法、3 个实例全过，包含实际点击回收和恢复的英文浅色常规窗、中文深色最小窗。布局补验仅变化原生测试源。普通应用另在独立目录用 local Debug 临时签名完成编译和验签。development 缺 App 与 Widget 的开发描述文件。见 `build/collection-restoration-20-32-34-summary.json`、`build/collection-restoration-20-36-07-summary.json`、`build/collection-restoration-receipts-local.json`。

首版在 arm64 macOS 26.6.2 的热合成库中构造 50 个集合、150 次已提交变化，先打开并读取活动页，再逐个验证 50 个当前头，共 0.648 秒。当前仍是显式普通合成 QA，日用应用和资料库未切换，未迁移真实库。嵌套、永久删除和清空回收仍独立接续。

### 集合恢复证明的批量核验

从 `6f6ca6c` 接续。原集合页及文件导入批次共用批量读取，单项核验沿同一实现。每个非空有效批次在一个只读事务完成全库准入、读取权威头并扫描一次提交历史，同对象的多个已知墓碑共用完整前像链。端口按输入逐项回显完整核验值。候选与当前头或墓碑与已提交链不符、缺项、错序、错误关联及任一拒绝均拦住整页发布。原回收与恢复动作、旧回执处理及 schema17 编码延续既有契约。

同一共享包 Debug 回归在 arm64 macOS 26.6.2 上种入 50 个集合和 150 次已提交变化，先读取活动页预热，再用同一输入比较单项便捷入口和批量入口。此轮耗时从 0.612310 秒降至 0.019092 秒。SQL 跟踪实际记录读事务、全库审计和恢复历史扫描各从 50 次降到 1 次，候选头读取均为 50 次，业务写入均为 0。本次仅测证明阶段，1 万和 10 万规模、冷库和日用时延目标待测。

包 568 项通过。真实第二 WAL 连接在批量读快照建立后提交修改，批量结果仍按该读快照核验。后续读取按新头验证，同连接修改亦在下一读生效。App 定向 34 个方法、43 个实例通过，包含集合和导入批次的错序、缺项、重复和部分拒绝，以及晚回执、原请求、脏稿保全。普通应用用隔离 local Debug 编译和验签，development 缺 App 与 Widget 的开发描述文件。界面结构和动作沿用上一单元，日用工作台和资料库仍待切换。见 `build/collection-restoration-batch-first-gate.json`、`build/collection-restoration-batch-app-summary.json`、`build/collection-restoration-batch-local.json`。

### 显式导入并建集合

从 `0efb20b` 接续。默认多文件仍按原顺序建立独立资源。显式组合从一次读取冻结原批次和集合请求，schema15 在同一批次头保存完整关联；集合只有全部原资源确认发布后才可在原事务中提交。中断保已成资源和待完成批次，继续时复用原请求身份。用同代次重试原组合会续同批次；确认后再次明确导入产生新的独立资源。

原剪贴板页新增内联标题、引用方式及组合按钮，也可用完整命令。成功核对原集合账才消费匹配输入。未提交表单限当前会话，切页保留而不是跨进程恢复。原集合后来改名或回收，恢复仍只读历史回执并投影当前集合。打开沿既有集合页，原资源保持独立。仅合成 QA 受限来源，未切日用。

共享包 299 个输入（`41e657c501d24a095`）未漂移，552 项实际测试全部通过。新专项覆盖部分导入期间拒绝建集合、跨请求和对象预留、重开续原身份、最终事务回滚、改名与回收后重试、无组合编码的原字节。用上一版与当前链接产物互测，新旧程序分别拒绝 schema14 和 schema15，两份关闭的合成库 main/WAL/SHM 文件集合及字节摘要未变。见 `build/import-collection-package-first.json`、`build/import-collection-compat.json`。

隔离 App QA 实际通过 12 项，含原普通导入 7 项、新组合服务 3 项和原生 2 项。普通英文原生测试从同页按钮建立并打开原集合页，中文深色最小窗验证切页标题与模式。App 服务验证移走原合成源后的冷重开、最终未知结果、晚输入保留及拒绝跨页旧活动值覆盖已经观察到的墓碑。仅更正一个测试方法名后，3 项组合服务定向复验通过。独立目录单次 local 普通分支编译及沙盒静态验签通过；既有 development 描述文件缺口未处理。见 `build/import-collection-app-results.json` 和 `build/import-collection-app-lint-final-results.json`。

### 多文件默认副本导入的接续状态

2026-11-15 从 `a6cf9dd9ab38d78596eb3e415c9840ba37d10261` 接续，main 当时为 813d9f5。逐文件独立保存为资源，相同字节共用存储，按本次读取次序冻结成员。该轮的证据覆盖默认导入；显式组合另见[当前合成实现](#显式导入并建集合)。

[FileImportBatchPort](../Packages/AreaChainCore/Sources/ApplicationCore/FileImportBatchPort.swift) 冻结原observation、读取时间、有序member及各项完整LocalResourceRequest、相对源定位/stat身份；路径与fileURL不授予访问。schema12增加file_import_batches/header与member索引，原resource_outputs新增fileImport purpose作耐久stage确认；成功状态只投影原Resource requests/receipt，不另存计数或重复回执。先前项未发布时后项prepare/stage/commit均拒，跨kind/ref/target和反向准入同时守住，已发布资源的正常编辑仍合法。字节先流式完整比对冻结descriptor，再写关联，坏首次stage不毒化原请求；已有不兼容stage拒绑定新header，兼容stage恢复不再读replacement。精确旧11从a6cf9dd完整14表SQL造非空合成库，main/WAL/managed原件只读拒绝保留，不迁移真实库。

App观察只读自身QA命名板的file-url，逐文件有界hash/open/close并核changeCount，不递归或跟链接；根外/remote/目录、原URL组件中的编码分隔符/NUL/dot拒于IO之前，合法literal百分号与中文可重开。每次明确导入从同冻结观察分配新batch/member/object/version/child请求，原request重试才复用原身份。Session逐项先resolve原事实，needsSource才在ResourceSources可信根按原stat身份惰性重开，失败保已成并停后续；unknown保完整原输入，未证header耐久前保护close/clear。初始哈希有可操作cancel-files，取消传播底层Task/FD，不发布本次导入、不清旧观测、不ACK失败观察或后来输入，旧work退前拒新观察；此取消不作用于已耐久batch或已发布资源。

原Clipboard唯一页新增9个中英完整动作，连同原28共37；[FilesPanel](../AreaChain/Features/Clipboard/CoreClipboardFilesPanel.swift) 与原资源预览/固定正文引用复用。完整页先核库、完整input/所有回执、唯一性、UUID顺序与原cursor/next/limit，再替换列表/ACK；跨页已确认完整header不被新版本伪回执替换，fresh/incoming列表撤验证，open重新要求原事实。清历史只丢观测，正常重开从耐久batch发现未完成，未重扫新板或重做已成对象。

实际包首99189/诊断73725为新测试误用其它文件private Source导致0运行，原红JSON保留；仅补本测试有界Source后94490真实511/511绿。stage双向与预留/反向canonical篡改、精确旧11补齐后78453真实516/516全pass0skip（10.305秒），280源02e890e5无漂移；见 `build/clipboard-files-package-owned.json` 及完整-owned-commands。App首61842缺adapter Domain import、77557缺fixture try均编译0运行；98361原Reader8/9绿。50276新URL反例真实红，SDK证实standardizedFileURL重转义会掩盖原encoded separator；先核original组件后67544真实15方法16实例全绿。该轮50276单独pre漏存，仅以首pre唯一try差异的逆重建记账，不冒称完整fresh前像。

最终取消入口同源58264真实17方法21实例全pass0skip：Reader9/10、Session7（完整命令/fixed引用、三项中途失败停后续/已stage源删除后正常重开、lostPrepare、错fullreceipt、坏页和跨页可信缓存、初始hash取消），以及原生render英中×浅深4实例、各正常/最小窗口共8状态。62982 Input2/2真实通过：原页按钮sample/import/fixed打开，hash中停止按钮仍可用/其它读操作禁用、取消保旧观测。见 `build/clipboard-files-service-final-{pre,exit,summary,tests}.json`、`clipboard-files-native-input-*`；截图可见范围与AX断言分开，两代表PNG已view。partial故障是服务实际证据，不称CUA故障注入。

85555同源1757输入interactive编译/身份/签名通过，exe bca9b7e1；新B1AD241B…Support/schema12会话由完整import-files命令发布First中文/Empty/Samebytes三个独立资源（31/0/31B、2blob）。原Record正文固定26CD5F6B…/52773FB4…引用实际打开原中英文字；清历史Files0后normalquit PID35117 exit0/WAL0，同库重开PID35428，完整file-retry原AF89903B…请求不增对象/请求，Empty实际显示ZeroKB，原Record fixed再次打开同31B原文和反链，再normalquit0/WAL0并发CUA summary。16表重开前后逐值等，5requests保持5，原source/受管bytes逐字节保持；见 `build/clipboard-files-cua-baseline.json`、`clipboard-files-cua-final-evidence.json`。正常退出重开不称crash/断电恢复。

限定范围仍只有当前授权ResourceSources内自有合成常规文件及命名板；不general/TCC/真实用户文件、根外/目录递归/跟链接、外链持久授权、密钥/云/安装发布。完整多文件的显式建集合、真实来源授权与生产接入仍未完成，不能拿本次默认批次替代。

最终strictlint首轮仅7处自有排版问题；6文件换行及switch clause分隔布局后无issues，`build/clipboard-files-format-equivalence.json` 保存实际前后文本/逆patch精确重建原SHA，未改字符串或表达式值。516/服务/原生/CUA仍对应原运行快照，不冒称格式后重跑。46102实际exit0：9项final static全pass，含407脚本测试8.262秒/vendor来源/安全/注释/工作流/差异；原锁包build及516方法发现编译通过（测试运行明确skipped），格式后QA测试编译和普通配置build/静态验签均0，全源changed[]。见 `build/clipboard-files-final-static.log`、`clipboard-files-package-format.json`、`clipboard-files-final-builds.json`、`clipboard-files-final-source.json`。最后文档事实编辑另跑workflow/diff，精确39文件依赖清单见 `build/clipboard-files-final-manifest.json`；build/QA库/个人配置不入Git，不push/install/main移动。

### 图片复制与导出的接续状态

2026-11-15 沿 `codex/integrate-image-platform` 完成固定原文件复制/导出、冻结编辑结果复制/导出及固定引用复制的限定QA单元。adapter首个完整单元已保存 `1970b2b`；后续依赖JPEG包契约/编码、交付Session/9统一动作、原资源预览/编辑唯一面板及本文档一起保存为本地Git提交（精确HEAD以Git记录为准），不push/install/main移动。通用剪贴板、任意目录、生产、真实平台scope、跨重启交付恢复及整体重构仍未交付。

包JPEG质量/opaque背景完整编码身份、原journal重放与raw字段关库重开：`build/jpeg-draft-package-tests.json` 实际486/486，源454128dc；接管时核全包摘要仍同，未重复跑。App编码仅从新像素输出，默认PNG保透明、JPEG显式quality 0…1与RGB背景；保新尺寸/sRGB技术字段，不复制源GPS/注释/IPTC/OCR/URL或缩略图。`build/delivery-dependency-identity.json` 精确记录移交6文件与包/Encoder同源核验。PNG切回保JPEG raw但提交仅当前格式；完整命令显式PNG多余参数仍拒。

会话内冻结原UUID/payload/目标，unknown阻正常关闭/重连；探测IO失败/取消仍未知，晚草稿/current/输入不重算旧结果。只有目标实际changeCount、类型、字节、inode或链接变化才conflicted；`delivery abandon`仅明确停止冲突项重试，保原载荷与未知提示、不覆盖新目标、不声称撤销。2026-11-15 用户已明确接受这个交互：原复制/导出结果未确认且目标被改时，显式停止重试，保留原内容和未知提示，停止后允许关闭；这不允许普通unknown或取消探测绕过核对。

失败与中间证据保留：原 `build/delivery-adapter-evidence.json` 为7方法8实例中的命名板 `.changed` 红灯，macOS板级自动PNG/TIFF转换类型不等于item显式多representation，改为唯一item/精确类型/原字节；`delivery-adapter-fix-evidence.json` 11方法12实例过。首服务5832为测试宏编译错误、0运行，保 `delivery-session-exit.json`；78808修后22方法26实例过，48993集中错误映射25方法30实例过。PB成功写后首次不可读必须unknown，81563受影响17方法20实例过。上述各轮只证明各自快照，不能混作最终全源一轮。

真正interactive初次启动exit78，诊断 `build/delivery-runtime-diagnostic.log` 确证从/打开首祖先目录 `openat component=0 errno=1`；诊断构建30397无pre摘要，只作诊断。经独立只读复核后改为祖先O_SEARCH/每层NOFOLLOW/叶目录可sync读FD，保固定根与inode/无覆盖发布、不扩权限。最终 `build/delivery-search-fd-evidence.json` 实际18方法21实例全过/0跳过（Adapter+Session+原生Input），1622文件/806a59ad前后无漂移；覆盖源坏摘要/预算不清板、目标替换/原位等长改写/硬链、chmod临时不可读、PB write真假及nil items/data、未知原载荷重试、探测取消、JPEG→PNG真草稿重开和旧输入保护。未变Action/Encoder分别复用同源48993范围，不重跑全量包。

原生Rendering `build/delivery-native-render-evidence.json` 为1方法4语言/主题参数、每参数两尺寸共8状态，真实通过且两PNG已view；底部JPEG字段由AX断言，不能把顶部截图作底部视觉证明。Input77671原1/1通过；后Files改动再由15680最终18/21中的同一Input重验。程序化输入不是所有真人IME保证。

同源interactive 48260实物code d3a0aacb/dylib以 `build/delivery-interactive-search-build.log` 完整身份/签名为准，源码806a59ad不漂移。新BB277193…Support/schema8会话，63016只default synthetic display1捕一次并明确保存“Delivery QA”，ExportOriginal按钮得到capture.png12575B/SHA4a828f78，与受管原PNG800×450逐字节相等；CopyRef只产既有fixed打开命令。真实滚动既有编辑底部，看见并键入JPEG 0.8/255,255,255，明确crop命令冻结400×225；CopyResult按钮JPEG9116B/SHA1a97fa18与完整export-result命令文件逐字节等。UI改PNG后ExportResult按钮PNG6511B/SHA2bc106cb，处理文件已实际view；编码输出Exif只含新ColorSpace/尺寸技术字段，不宣称EXIF全nil。

63016正常退出0，fresh63592同marker完整命令打开原fixed版本，再正常退出0，CUA completion已发。最终WAL0后immutable只读：1resource/1version/1capture output/1image draft，资源/版本/输出/草稿前后逐值相同，三个Exports字节相同；最终读前后DB SHA e8b85990不变，不将跨重开物理SHA变化说成逐字节整库一致。`build/delivery-cua-evidence.json` 保存实物、PID、旧失败、实际操作、参考文本及字节/元数据/前后核对。未读取general、真实资料、钥匙串/云/TCC/系统截图；交付历史只在进程内，重开面板不伪装已恢复旧交付请求。

最终静态8项通过（含391脚本），严格变更Swift lint通过，28个变更文案键中英/格式参数齐全；见 `build/delivery-final-static.json` 与 `delivery-final-lint.json`。最后仅更新本文证据后另核workflow/diff；Swift与资源自最终有效测试后未变。独立只读复核与精确提交清单以最终交付记录为准，构建/测试/受限沙盒实操不等于生产、安装或发行。

### 剪贴板富文本转换的接续状态

从已提交原格式归档 `4d49a9c1f8656dc9686aa143dcd42728b125e3dc` clean基线接续，main仍保留813d9f5。用户已确认默认原件+可编辑Record+fixed来源引用；同一完整命令在声明支持范围内零loss时自动保存明确接纳事实并发布，不要求额外确认。有loss须精确选择全部具体ID，无选择不发布有损Record；未知语义、编码不明确或预算不足阻断，不能force或自动全降纯文本。

共享结果/提案/接纳契约只用Foundation/CoreContracts/Domain，parser不得注入引用；完整Record请求一次追加fixed原件引用。schema11同库clipboard_conversions保存不可变原观测/source完整descriptor/result/版本/issue/Record请求与一次性接纳事实，复用原私有队列/IMMEDIATE审计/ledger和Record聚合，不造Saga。source还核原clipboard producer完整观测。loss IDs只准ASCII稳定语法，NFC/NFD/Kelvin等价不能伪装精确接纳；rich/plain Record/resource三对跨表target矛盾由原ledger反向准入统一拒绝，Resource同类多version合法。旧10从4d49a9c完整SQL生成非空合成库，main/WAL/受管bytes拒旧保原件，不真实迁移。

54291与28933两轮helper前置因throw/rethrows写法编译失败，0测试执行、原源身份均一致；集中修后75068实际包509/509全过，零失败跳过未到达，272文件源1f7b48b1…前后同，见 `build/clipboard-rich-package-third.json`。新5方法覆盖synthetic手工结构的未接纳/旁路拒绝、loss精确选择/blocking、原请求关库重开/后编辑不降、三对canonical+索引一致矛盾篡改及真实旧10拒准入保原件；synthetic只证明耐久边界，不称实际parser成立。

HTML固定上游SwiftSoup2.14.3/e7f85f4d，因公开API不能枚举完整错误而显式vendor：保原MIT/source hash，仅两处只读诊断/片段跟踪补丁，算法未改，不修改下载缓存或反射；本地manifest只包装library。App Services独占parser，AreaChainCore不增加依赖或平台import。HTML仅内存bytes/string，不WebKit/系统HTML importer/URL重载，不抓取图片或执行script；支持实际测试到的标题、段落、quote、pre/code、列表与基础矩形文字表格，其他按具体loss/blocking处理。诊断达到容量与真正截断分开，不用严格闭合预检缩小合法HTML。

f576377基线RTF先有界token审查，再明确RTF Data decoder；当时支持识别的ansi1252/Unicode控制、段落及实际返回的headerLevel，table/list/textBlocks尚阻断。后续简单结构扩展见下一节；对象/字段/图片/二进制、未知控制词或未证实编码继续blocking，强调/字体/布局等显式列变化。它不是完整RTF无损或全部RTF结构已实现；完整目标保留为后续能力，不以有限支持重定义整体验收。

首App13944实际6方法5pass/1fail：两个synthetic Session真pass，唯一parser结构例将合法implicit混合HTML诊断误作阻断。按DOM/诊断语义窄修不收紧合法HTML；33320仅新增Parser断言keypath/rethrows宏错误、编译0运行。45960真实14方法15实例全过、1731/1ca03a99无漂移；之后parser三个长行只换行，逆向重建SHA精确等原前像，见 `build/clipboard-rich-parser-format-equivalence.json`，不把旧hash称格式后快照。Session随后集中修lost prepare后zero-loss接纳意图、known rejected释放未知保护、accepted不可nil回退、recover成功ACK自身代次/late输入保留等，并加故障对照。

真实动作29174实际16方法17实例全过，1733源无漂移，见 `build/clipboard-rich-integration-first-evidence.json`。包括实际HTML无损完整convert一命令自动accept+Record/fixed来源、有损未选不发/错ID拒绝→精确loss完整命令、真实表格定位/编辑与原请求重开不降；另含parser及Session故障矩阵，不将不同层统计相加冒充一次全量。

原页新增8个rich统一动作，共28个剪贴板核心动作；选择区显示友好双语变化与独立机器ID，不把engine detail展示为实现说明。只读提案预览复用CoreDocumentEditor，未发布block与table cell都禁定位，原消费者默认定位保持；fresh durable accepted选择优先按持久事实勾选。61266 native红为测试用perform对象getter读Bool得到nil，原前像完整保存在integration-pre，未丢弃；改为既有KVC标量桥接、不放宽断言，37595真实四语言/主题参数各正常/最小两尺寸共8状态全过。21529实际Input1/1通过：disabled cell press不触locate，原消费者省略新flag默认导航到正确cell。见 `build/clipboard-rich-native-render-evidence.json`、`clipboard-rich-native-input-evidence.json`；两PNG已view，顶部图不称下方恢复区全可见，AX另证checked/disabled与布局。

78060同源interactive实际0，exe6894c920/dylib509ecbdf经Info/双编译身份/签名核验，仅sandbox/get-task-allow。新94A9498A…Support/schema11会话中，HTML按钮组合先保原件与两项activeContent/image提案，实际Record页0；只选一项Accept仍disabled，全选两精确ID显式接纳后Record1。预览是原文paragraph+fixed来源，不渲染HTML；正式Record打开后加EDITED_RICH_QA并Save，普通搜索1/1，固定HTML原件只显示metadata/不支持预览，不执行来源script或外链。另RTF完整convert命令零loss直接Record2，无第二次确认，真实é/中文及命令样字面两段可编辑。

清历史UI为0，PID6583正常quit/exit0后fresh7073同marker重开，conversions发现原HTML4E72E7C4/59C976C3及RTFD0C6E960/FE27B45D，fresh accepted两个checkbox仍checked+disabled，记录先未核对。Check/完整conversion-retry与RTF原retry只沿原请求，HTML打开仍含后编辑marker，RTF两段未改；再normalquit0并发CUA completion。工具AX stale与一次SCK -3812刷新恢复，只按实际操作事实解释，不作业务失败或App真实截图平台证据。CoreGraphics PDF探测warning保留。

最后immutable只读schema11/WAL0：2原件Resource/2版本/2Record/2Document/2转换提案/2resource outputs/5requests（两归档、两创建、一后编辑），Task/OCR/plain clipboard binding/image draft均0。14表重开前后逐值全等。原HTML312B/SHA779e8d4b…与RTF87B/SHA8244d357…等原归档Data，完整fixed descriptor/producer观测/原创建ledger input均匹配；HTML接纳两ID、RTF接纳[]，当前HTML保留后编辑、原创建结果未覆盖它。最终DB只读前后SHA同，1733消费源无漂移，见 `build/clipboard-rich-cua-final-evidence.json`、`clipboard-rich-cua-baseline.json`。正常退出重开不称强杀/断电恢复。

运行后仅追加vendor两patch hash元数据、门禁/文档以及自有两处格式：RichProposal guard去冗余外括号、schema表名集合换行，表达式结合/字面值不变，精确diff/前后SHA见 `build/clipboard-rich-own-format-equivalence.json`。已有509/1733/CUA均指各自原快照，不冒称格式后重跑；最终受影响编译、vendor质量门禁/脚本反例、static/lint和完整Git清单由最终交付记录核实。

最后82273普通配置/格式后受影响Core编译和签名通过、strict自有Swift lint通过。首final-static仅因固定上游原码行尾空白失败，原 `build/clipboard-rich-final-static.json` 与first原样留存；没有修改vendor字节迎合风格。门禁沿已独立hash验证的精确source名单分别处理tracked literal pathspec与untracked空白，自有/包装/未知或篡改源码不豁免。16个真实git反例与全407脚本通过，mock调度只证明vendor-only必选App/Decoder消费者，不冒称新增App运行。

89238最终static九项全部passed，407脚本实际8.490秒（步骤8.608秒），最后workflow及精确vendor-aware diff通过，见 `build/clipboard-rich-final-static-fixed.json`、`clipboard-rich-final-lint.json`、`clipboard-rich-final-diff.json`。生产编译前后实际App/Core/vendor消费输入无漂移；与旧运行前像的差异只有两处已逆向重建原SHA的等价格式及UPSTREAM增加patchedSHA字段，见 `build/clipboard-rich-final-product-identity.json`，不把旧509/1733/CUA称格式后重跑。最终文档事实后另核workflow/diff与完整manifest，包含vendor原许可证、独立来源信任锚、App/核心/脚本全部依赖，不纳入build/QA库/个人配置。


仅自有QA命名板/普通合成库，不general/TCC/真实数据/密钥云/安装发布；当前HTML支持与有限RTF不是全部富文本支持完成。RTF复杂结构、更多HTML/CSS/嵌入资源映射、RTFD/多文件、完整历史、监听排除、复制/真实贴回及同步仍属于后续整体范围。build/QA库/个人配置不入提交，不push/install/main移动。

### RTF简单列表与矩形表格的接续状态

从 `f576377a3538fea8b7c9ac8d326bc2ff31aa7c64` clean接续，main仍813d9f5；本单元只改App RTF扫描/结构互证、原共享正文marker展示及相关测试/文档，不改核心schema11、持久请求或HTML/vendor。复用原convert/精确loss接纳/原请求恢复，解析器版本升为 `2.appkit-structures`。现有 `listItem.numbered(Int)`能保存起号和逐项编号，不新增核心字段；正文编辑只替换文字，保编号。

原控制词先有界审查，再将单层bullet/decimal的listtable/listoverride、ls/ilvl/start/template/levelnumbers及uc作用域与Data返回textLists互证；listtext只作兼容marker元数据，核原序号，不猜正文前缀并删除。单层span1矩形表以原cellx/cell/row及每段cell位置互证NSTextTableBlock行列/跨度/表身份，保空cell、Unicode和cell内多段。列宽不进入现有文字表模型，明确layout损失并等待精确接纳；已知marker尾缀/对齐/follow/字形差异同样列变化。未知控制词、对象/field、合并/嵌套、未审编号模板或元数据冲突继续阻断，不称完整RTF支持。

语义依据是Microsoft原版[RTF 1.5规范的存档文本](https://www.biblioscape.com/rtf15_spec.htm) List Table/List Levels/List Override/Table Definitions，以及Apple [NSTextList](https://developer.apple.com/documentation/appkit/nstextlist)、[startingItemNumber](https://developer.apple.com/documentation/appkit/nstextlist/startingitemnumber)、[NSTextTableBlock](https://developer.apple.com/documentation/appkit/nstexttableblock)。Microsoft Learn旧1.6入口仍有目录，但header/document子页已重定向首页，不能把失效链接当正文依据；这里不借未知扩展语义放宽扫描。SDK内存往返探针只用于定位，不替代手写原RTF或产品验证。

68298首编译因guard比较表达式歧义exit65、0运行，原log/pre/exit保留；括号明确后34342原13方法14实例全绿。集中审查后26753真实20方法23实例全过，进一步marker尾缀loss与共享a11y修复后77292真实21方法27实例全过0skip，fresh源码无漂移，见 `build/rtf-structure-final-service-native-evidence.json`。含手写原RTF的起号3/4、uc0/2、listtext、矩形空cell/多段/Unicode；真实完整convert在prepare回执丢失后沿原request恢复、widthloss未选不发/精确accept、正式list/table编辑、清历史及关库重开固定原件和后编辑正文不降。新源变化不重新解析旧请求，不重复创建Record。

82042原生四参数均红，25466诊断真实AXStaticText已有3./4./bullet但根identifier覆盖子标识；原共享Editor补contain边界、精确marker ID保留后77292四语言/主题参数各read/edit状态全过。孤立宿主PNG透明底色导致英文正文不易辨，随后只给测试宿主原Daybook page背景；84414真实2方法5实例全过（四marker参数/八状态和原table定位Input），源码无漂移，两PNG实际view确认3./4./bullet与编辑文字可见。见 `build/rtf-structure-native-final-evidence.json`；这不是生产安装或完整多平台证明。

原RichPanel对已审具体detail映射五条双语说明（列宽、编号尾缀、对齐、间距、符号外观），保其他kind原说明，不把engine诊断展示给用户。末段局部group无par由手写原RTF/AppKit属性实证后保存最后文字作用域；37796真实19方法30实例全过，含具体列宽label、未选0Record/Accept禁用、精确选择后发布，以及原HTML普通loss/native消费者。最后只修顶层合法尾空白不得误作第二根，69980受影响解析/真实Store共16方法18实例全过0skip；同一局部group原输入加尾空白后内容全等。见 `build/rtf-structure-loss-label-evidence.json`、`rtf-structure-final-parser-evidence.json`；各轮fresh源码均无漂移，不把不同轮统计相加。

95059旧interactive编译0后未启动，必要消费者文案与末段修复后90716最终同源编译/签名/双QA身份核验过；exe aeabe64b…/dylib 5e6bb6f5…。新DB61042B…自身Support/schema11会话PID22642，原413B手写RTF由其专用命名板明确observe/convert完整命令，表格列宽说明可见，未接纳时Record页0；真实勾选唯一rtf.layout.0、Accept按钮后Record1。正式页3./4.可见，表格2×2保空cell/中文/emoji及A换行B；实际编辑列表和cell并Save确认。固定来源引用打开原413B，Export original按钮得到同字节文件，不执行原RTF或把它作为外部文件打开。清历史确认History0后normalquit0；fresh23007同marker发现原accepted提案，完整conversion-retry沿原UUID/完整request，打开仍是3/4与EDITED_RTF_LIST及A/B/EDITED_RTF_CELL，fixed来源仍413B，再normalquit0并发CUA summary。一次Save AXerror后刷新确认已Saved、未重复提交；CmdQ后AX观察timeout由真实exit0核实，另一次工具inactive刷新恢复，不当业务失败或强杀证明。

最终WAL0后immutable只读：1原件Resource/1Version/1Record/1Document/1Conversion/1resource output/3requests（归档、创建、后编辑），其余Task/OCR/plain binding/draft空；14业务表重开前后逐值相同，完整原Record request字节与ledger一致，原source descriptor与固定引用匹配，后编辑不被重试降回原提案。原Data413B/SHA16369a0f…等受管blob与Exports/clipboard.rtf，最终只读前后DB SHA同，实际App源码相对90716前像无漂移。见 `build/rtf-structure-cua-final-evidence.json`、`rtf-structure-cua-before-reopen.json`。只证明上述普通合成会话的正常退出重开，不称断电/强杀或生产真实库迁移。

最终static九项全部passed，含407脚本实际9.696秒（步骤9.815秒），strict变更Swift lint通过，普通配置build55094编译/验签0、前后源码无漂移；只生成本地候选，不安装或发布。见 `build/rtf-structure-final-static.json`、`rtf-structure-final-lint.json`、`rtf-structure-production-exit.json`。最后只回填本文事实后再核workflow/vendor-aware diff与精确16文件manifest，不把文档变化说成运行源码漂移。

本轮仍限已审单层简单列表模板与一个矩形文字表的组合，未支持自定义/多层编号、合并/嵌套或多个独立表身份；这些输入明确阻断，不以flatten代结构。只自有命名板/合成库，不general/TCC/真实资料、密钥云或外部RTF内容。build/QA库不入提交，不push/install/main移动；精确本地保存以Git记录为准。

### 剪贴板HTML与RTF原格式归档的接续状态

2026-11-15 从纯文本单元 `b1a2c598eccd0b9e8a351c32d879a156c8649962` clean基线接续，仅App扩显式html/rtf原Data归档，复用ClipboardRetentionPort及原Resource请求/版本，包/schema10均未改。原Clipboard页共20统一动作（PNG9/文字8/原格式3）；format必填，不猜表示优先级，不经String重编码。PNG与文本Record原路径保持。

用户已明确确认富文本默认目标为“原件＋可编辑记录，并保留来源引用”；有损转换须列出损失并明确选择，完整命令可表达接受，无需额外强制表单。该默认转换在本历史单元时尚未实现，后续限定接线见[富文本单元](#剪贴板富文本转换的接续状态)；本历史单元只是显式原格式归档，不代替后续转换、多文件、RTFD、全局监听/贴回/同步或生产范围。HTML仅保本次表示bytes，不执行脚本/下载外链，也不声称网页完整离线。

首服务52252真实15方法33参数实例通过/0跳过（新Original4方法7实例及既有PNG/Text回归），1644文件/e1ad8c13前后无漂移；见 `build/clipboard-original-services-evidence.json`。覆盖同item HTML/RTF/PNG/plain各取所选Data、UTF16 BOM/原0xe9/RTF转义、缺/空/预算/读中变板拒、完整命令与fixed正文引用清历史真关库重开、prepare未知/发布失败原request恢复及晚输入保护。未重复包504，不拿未变共享包证据冒作新App已测。

71527首次原生轮因新增Input断言将throwing调用混进&&宏导致测试目标编译失败、0执行，原log/exit保留；提为局部expectedRTF后65562 Rendering真实1方法4语言/主题参数、各正常/最小两尺寸共8状态全过，1645/b7fdd690无漂移，两PNG已view。41515 Input真实1/1通过，实际按钮分别选HTML/RTF、原生字段改名并归档，0自动转换Record；1645/2eca2931无漂移。证据 `build/clipboard-original-render-evidence.json`、`clipboard-original-input-evidence.json`。Swift Testing窄写法指导只补[统一质量说明](quality-gates.md)，不新增检查框架或抹掉编译失败。

57310同源interactive构建/签名/Info/双标记核验过，code9c9d5327/dylibe74e7d0e，1645/2eca2931前后及CUA后无漂移。新5F7161F4…自身Support/schema10会话，marker创建进程按既有入口退出0后，真实92304以--qa-session进入工作台。完整sample-original html命令将HTML/RTF/plain置同item并明确选HTML；HTML按钮归档、同板完整observe-original rtf与retain-original命令归档RTF。自身命名板原Data核HTML312B/SHA779e8d4b（FFFE UTF16 BOM）、RTF87B/SHA8244d357，与两受管blob全等。

明确手动创建“Archive references QA”记录并加两个fixed资源引用，仅作引用载体，不是自动富文本转换；HTML引用打开只metadata不支持预览，无HTML渲染器。完整clear后list真实显示History0、正式原件两行保留。92304正常退出0/WAL0，fresh92786同marker重开引用载体，两fixed源仍精确。HTML原件通过既有Export original按钮导出312B，RTF先显示字面转义源再由完整resource export-original命令导出87B。两导出与各自原命名板Data及managed blob逐字节全等；未外部打开/解析富格式。CUA偶发inactive/一次SCStream观察错误后均先刷新确认实际回执，无重复写入或按超时重启；第二轮正常退出0且completion已发。

最终WAL0后immutable只读：2resources/2versions/2clipboard resource_outputs、1手动Record/1Document/5requests、0clipboard_records；资源/版本/输出/记录/正文/请求前后逐值相同，无重复保留。最终DB读前后SHA8e32dbad…一致，不把跨重开物理SHA变化当逻辑变化。完整实物、PID、源Data、fixed引用、业务行及导出核对见 `build/clipboard-original-cua-evidence.json`，原生附件在 `build/clipboard-original-native-attachments/`。

静态8项实际通过（含391脚本/8.656秒），严格变更lint通过，11个变更文案键中英/格式齐全。普通配置29835仅Debug构建/验签exit0，1645/118e7c23无漂移，产物仍在build/development-DerivedData，不安装/启动；证据 `build/clipboard-original-production-exit.json` 与build log。最终独立只读复核无must，末尾仅补该事实后重核workflow/diff及精确14文件manifest。仅本地Git保存，不push/install/main移动；build/QA资料库/个人配置不入提交，先前5目录清理授权未扩用。

### 剪贴板纯文本正式记录的接续状态

从PNG首链提交 `2c4ab975bcf608c15d010a532e434eac7fc142ce` 接续。原剪贴板页增加显式UTF8文字观测、保留为Record及完整原请求恢复，PNG分支仍用资源，文字不伪装图片。原始bytes/观测UUID和完整LocalRecordRequest耐久保存；正文是单paragraph字面原文，不trim、不按命令/Markdown/日期标签再解析。同观测新的明确保存可独立Record，重试只核原请求。编辑后的当前正文与原source分开，原record.open读当前，旧创建回执不覆盖后来编辑。

包初500绿后的独立复核P1有真实红灯：`build/clipboard-text-reservation-red.json` 实际501仅primitive创建抢占预留对象1fail；集中修复原ledger、primitive/aggregate/resource与两向准备的request/对象预留后，`clipboard-text-reservation.json` 实际503全过。再从真实提交2c4ab97提取完整旧9 SQL，补非空库main/WAL/受管bytes只读拒绝原件保留，最终 `build/clipboard-text-schema9-package.json` 实际504/504、0skip/fail，包源ecc054c43e三次一致，严格依赖/helper/类型正反例通过；schema10不迁移任何真实资料。旧8保留测试不冒称旧9证据。

App2111因测试误用listAggregates及require内throwing read未显式try导致编译0运行，修正后的84082实际服务11方法26实例全过（纯文本5/15加原PNG6/11），1460源前后无漂移，见 `build/clipboard-text-service-evidence.json`。实际覆盖原UTF8空白/空行/CRLF/组合Unicode、完整命令/按钮、新明确独立记录、unknown原request恢复及lateACK、全部prepared/read/outcome/坏页拒绝；真实编辑后retry旧创建、再open当前正文不降，普通搜索、清历史与真关库重开原source/request不变。

原生71941两套render各4语言/主题参数、各正常/最小两尺寸，共16状态通过；34465新Text与原PNG Input各1/1通过，见 `build/clipboard-text-native-render-evidence.json`、`clipboard-text-native-input-evidence.json`，1461源前后无漂移。新Text浅色正常图可见多行/字面Markdown和恢复按钮；深色最小图恢复区在下方，完整身份/按钮由AX另证，不声称顶部图显示全页。markedText、undo/redo和按钮为程序化原生输入，不称所有真人IME已验。

86596及已发起的81910 interactive编译均真实65，完整日志确证LLVM/xcstrings/manifest磁盘满，未到交互，不是代码或测试失败。经用户明确批准原五个旧Intermediates目录后，由指定执行者精确清理并核Products/Logs前后摘要一致，receipt `build/clipboard-text-disk-cleanup.json`；没有其它删除或权限外推。恢复前重核HEAD、1461源和包ecc054c43e完全相同，46913同源interactive成功，exe d3359589/dylib58c9282a经签名/Info/双编译身份核，仅sandbox/get-task-allow。

新F1888A45…Support/schema10会话实际sample-text→Retain as record→原Record编辑器读到中英多行原文、空行及命令/Markdown样文字；显式插入ASCII CUA_EDITED_MARKER_并Save，普通搜索marker为1/1，Clear history后历史0且正式记录保留。PID84507正常退出0/WAL0，fresh84883同marker重开，record-list发现原26EF9AE5 request/08E5BBE2 invocation、默认未核对；Check按钮及完整record-retry核原创建，再record-open仍为含marker的当前正文。两轮normalquit/exit0、CUA completion均完成；一次AX stale刷新索引恢复，不伪称保存失败。实际插入点在png后，未把尝试输入的中文后缀当作已进入正文或真人IME验收。

最后immutable只读schema10/WAL0：1Record/1Document/1clipboard binding/2requests（创建与编辑），Task/Resource/OCR/image draft均0，重开前后八表逐值全等。原source88B/SHA d3b10fc1…与创建paragraph和ledger原input逐字节一致；当前106B只多实际ASCII marker，原首尾空白、四换行和组合e保留。最终DB只读前后SHA一致，1461源无漂移；证据 `build/clipboard-text-cua-final-evidence.json`、`clipboard-text-cua-baseline.json`。正常退出重开不称强杀/断电恢复。

最后static八项通过，实际391脚本8.709秒（步骤8.819秒），变更Swift严格lint通过；生产配置仅构建与签名核验通过，不启动或安装。见 `build/clipboard-text-final-static.json`、`clipboard-text-final-lint.json`、`clipboard-text-final-verification.json`；包ecc054c43e及1461 App/测试源与最终消费前像无漂移。最终事实文档后另跑workflow/diff，精确manifest覆盖包与App整单元，不将旧失败改写为成功。

本单元仍仅自有QA命名板与普通合成库，不general/TCC/真实资料/云/私密/安装发布。HTML/RTF、富格式取舍、多文件、格式选择、完整历史持久化、监听排除、复制/真实贴回与同步仍属于后续完整范围；纯文本首链不替代它们。最终门禁、独立只读复核和精确本地Git清单以本次交付记录为准，build/QA库/个人配置排提交，不push/install/main移动。

### 剪贴板正式保留的接续状态

从已提交图片交付 `b6e5719258f7ea730e60d4d3a125bd464687dbfb` 接续。当前实现首条普通合成链：独立命名板PNG观测→明确正式保留共享资源→已有正文fixed引用→清历史→关库重开继续读取。每次观测UUID不复用旧hash历史身份；同request重试核原header/payload，同观测新的明确保留生成独立资源并共blob。保留与正文引用是两步提交，失败分别反馈。schema9新增clipboard journal purpose与非唯一观测来源列，旧schema8主/WAL/受管bytes只读拒绝保留，不真实迁移。

包首轮490发现/执行全过，补跨purpose预留/错purpose核对、损坏准入、事务abort与COMMIT busy未知恢复后，`build/clipboard-purpose-package.json` 实际495/495、零跳过失败；261受控源c5a5bc3a前后无漂移，helper与类型正反例通过。App首轮70539缺Domain导入导致编译失败、0执行，原1454源前后相同留档；修后11409 `CoreClipboardSessionTests` 实际6方法11参数实例全过，涵盖同观测两资源、固定正文引用/清历史/真关库重开、准备与回执错身份/错内容、坏页不覆盖及未知原请求恢复。`build/clipboard-app-second-evidence.json` 1454前后无漂移；包/服务统计分别解释。

原生91216 render为1方法4语言/主题参数、每参数正常/最小两尺寸，共8状态通过；两PNG已实际查看。17482输入1/1实际通过，程序化markedText、undo/redo及AX保留按钮，不称全部真人IME。见 `build/clipboard-native-render-evidence.json`、`clipboard-native-input-evidence.json`。

新interactive66377实物exe62e4e5be/dylib5ffb7320经签名/Info/双编译身份核验，仅sandbox/get-task-allow；App/测试1454受控源与pre2前后一致。新4A349CFD…Support/schema9会话中，实际Add sample→Retain生成Clipboard retained QA，完整record create创建Clipboard record QA；从原Add reference/Keep selected version选资源并Save，Clear history后UI历史0但正式资源保留。PID71051正常退出0/WAL0，fresh71332同marker重开，从list发现原19DFEB99 request/3699A524 invocation，默认unverified；实际Check/Retry按钮及完整clipboard retry命令核原结果、不重复。再从记录正文引用点击进入原PNG，滚动实际看见CLIPBOARD SAMPLE/剪贴板示例和蓝条、反链1。两轮正常退出0且CUA completion完成；最初后台Popen未保持进程及两次getApp timeout保留为未成功启动，不作交互证据。CoreGraphics PDF探测warning保留。

最后immutable只读schema9/WAL0：1resource/1version/1clipboard output/1record/1document/3requests，Task/OCR/image draft均0；重开前后resources/versions/outputs/record/document/request逐值全等。正文固定目标C0233486…精确指向原资源版本，受管PNG161483B/SHAfc966ee2…与journal观测长度/摘要匹配，字节已直接view，未从历史重建；最终DB读前后SHA一致。证据 `build/clipboard-cua-final-evidence.json`、`clipboard-cua-baseline.json` 与原生附件分别解释。跨重开物理DB摘要是否相同不替代逐值核对，未声称任意格式/系统范围成功。

最终static8项通过（含391脚本回归），变更Swift严格lint通过。运行证据对应pre2源；随后仅FaultPort枚举、MainSplit侧栏调用和InteractiveQA reconnect guard三处空白分行，去空白内容逐字节相同，见 `build/clipboard-format-equivalence.json`，格式化后QA App/测试编译验签与生产配置仅构建均通过，没有重新冒称CUA或495包测试跑在格式化后快照。最终证据索引为 `build/clipboard-final-verification.json`，精确变更清单由本地Git及最终manifest核对；build/QA库/个人签名配置不入提交，不push/install/main移动。最终事实回填后另核workflow/diff，独立只读复核由主对话按最终交付记录核定。

范围保留：当前只取自身QA命名板的可用PNG，不读写general、不TCC、不真实资料/云/私密/安装发行；文本/HTML/RTF/多文件、完整历史持久化、正式提升全格式映射、监听排除/容量、复制与真实贴回、历史同步等完整目标仍后续。图片交付与既有schema8验收是各自历史实物，不能拿新schema9源码套旧成果。

### 独立图片编辑工作台接续状态

外部工作副本 `/Users/as/Ai-Project/worktrees/AreaChain-image-processing` 从纯渲染基线 `097e8fc14d65b7be5bc05d58de79656c1ba5cdde` 接续，本单元扩同App原资源预览的编辑/自动耐久草稿/双保存目标，不合并主工作区未验平台候选。用户已确认默认“保存”为同Resource新版本、current更新/fixed不变，“另存”为独立新对象；默认无损PNG保透明，有损须另选，本轮未实现JPEG。源码保存范围以本地Git记录和精确清单为准，不push/install/merge主候选。主工作区真实屏幕范围仍待答，不枚举或捕屏。

历史image段落所列build产物位于原外树；平台历史产物位于主目录build，不能互称同一轮。当前组合新证据使用独立integrate-platform-image批次，见下节。

### 截图平台候选与图片编辑的本地整合验收

保留平台checkpoint与两份图片提交，逐段合并装配、双buffer hook、双语文案和文档；Package/scripts/Config与657c43f逐字节相同，包481及未变实现按原范围复用。新增CoreCaptureImageIntegrationTests真实临时Store跑mock region→capture输出→fixed PNG→图片新版本/副本→真关库重开原两purpose请求，不重拍。初轮58776仅测试actor计数缺await导致编译0，修为局部await后58561实际15方法17实例通过；96278受影响服务47方法68实例通过。1455文件摘要51ae24226f58eaa5e35cfef4960f67e16f7a95d4098d8a79c561815918e86422各轮前后及CUA后无漂移，不将原两分支结果改称组合全量。

31352两套原生render共2方法8参数、每参数两尺寸共16状态通过；xctestrun全局禁止进程内并行，四张本轮PNG已实际查看。19075与95172两组前台Input串行各1/1通过，markedText为程序化输入。新75337实物code28698298/dyliba4bc9f74经实际签名/Info/最小权限核对，未覆盖旧候选实物。

新B572会话由自身QA Support固定Sessions真实create/load并打开schema8。默认synthetic display1只捕一次，保存后本机Vision识别SYNTHETIC CAPTURE ALPHA；同fixed源五操作预览→缺省PNG保存同Resource新版本→另存独立对象。current实际显示edited.png，--version固定S1实际打开原Alpha图。PID37665正常退出后fresh PID38588从UI发现capture与两image原请求、恢复卡片滚入视野并实际Check/Retry，current未降级；同对象旧输出核对提示草稿衔接需处理，未把提示当作新草稿ACK。最后正常退出与CUA completion均完成。

退出/WAL0后immutable只读DB：schema8、2resources/3versions/3outputs（capture1/image2）/1draft/1OCR/0tasks/0records；重开前后counts/resources/原outputs与载荷全等。最终DB SHA1ec98819aa05e6a74dfb7513073647d6b17dc7233eeb82296f3d4440f73881e0读前后同。受管原PNG800×450/12575B/SHA4a828f78与处理PNG400×700/21958B/SHA00e7c446直接导出逐字节核对并实际view，两输出目标身份独立而共用同blob。证据入口为build/integration-{first-runtime,services,native-rendering,capture-input,image-input}-evidence.json、integration-cua-final-database.json与integration-cua-png/manifest.json。未触platform-sources/own-window/TCC、真实资料或生产，不以mock裁剪证明实际系统坐标；未发布/unknown及marker故障仍按原服务/wrapper范围解释。

组合最终static八项通过，391脚本实际9.596秒（步骤9.725秒）；本次相对checkpoint的69个现存Swift严格lint无输出，合并前813基线后72个变动文案键中英完整，原两分支逐key/value并集合并未丢值。最后文档另核workflow/diff；未重跑不变包481或各分支全部服务。真实三模式截图、JPEG、完整图片查看/导出及生产接入仍未完成，不以该本地整合缩减目标。

### 固定资源图片查看的限定验收

沿原资源预览唯一viewport接7个viewer动作，fit/actual/zoom/pan/查看旋转/前后图不修改Resource或ImageEditDraft。full升级只用已显示fixedRef，SHA有界读取、预算和EXIF header与编辑共用；viewer保ImageIO原CGImage/profile/位深，用视口EXIF矩阵投影后叠加查看变换，editor另外进入原sRGB8 raster。1:1一归一pixel对应一backing pixel；无来源上下文不猜首图，资源/搜索gallery冻结有序refs、代次与原cursor/pageSize，不加大限额。

旧18834为测试nan类型歧义编译0；52789首32方法48实例与29491 dirty隔离4方法通过仅各原快照。29491/74935 native颜色red证明cache为ColorLCD而colorAt标Generic RGB；显式嵌入profile解释48/64精确，绿有8bit显示profile往返量化。后仅QA host指定sRGB并强断实际cache为sRGB、按其真实profile解释，exactRGBA/alpha断言未放宽。91856实际P3/16bit marker正样本证明旧viewer额外转sRGB8，真red保留；分开raw查看与编辑后9354严格37方法63实例全过，含EXIF8真实managed TIFF视口投影/再查看旋转、P3/16bit位深profile、全图3000像素、101资源/50搜索分页、旧读取/按钮与dirty草稿body不变。68061前台输入1/1另过，1466文件摘要43c586fbfd4b3499894606b69412a778de5155323d68d8c329edbd735c1c6040各轮前后一致。程序化markedText不是真人IME。见build/viewer-raw-evidence.json、viewer-raw-input-evidence.json；本轮两host PNG已view，不混旧图。

新62943实物code97e25881/dylib7345fd82经实际Info/双编译标记/签名/最小两权限复核；旧48821未启动，不套新raw源。新00BE Support/schema8会话只default synthetic display1/2各捕一次保存两资源，normalquit后fresh从真实列表进入gallery。按钮actual100%/zoom200%、完整zoom命令400%、canvas拖动/焦点R/F、Right下一张与Previous按钮回退实际可达；搜索Viewer为2/2结果，完整viewer next/pan沿原query，关闭回原query/结果。

为直接对比fixed/current，另有明确fixture设置：把同库自建display2受管PNG复制到显式ResourceSources，通过resource update更新Alpha当前版本一次；这不是查看动作。再normalquit取仅查看前基线，fresh current为alpha-current.png37KB/1600×900/fit80%，完整--version固定S1仍capture.png13KB/800×450/fit160%、actual100%原图可见。两display合成文字原本都为ALPHA，依据实际尺寸/digest而非假称不同文字。三PID48725/48801/49032正常退出与三次completion；WAL0后immutable只读最终2resources/3versions/2capture outputs/0image_drafts/OCR/tasks/records。最后仅查看阶段schema/counts及resources/versions/outputs/drafts逐值与fixture后基线一致，managed两digest/原字节不改；DB物理SHA跨重开不同，不归因或声称整库字节等价，最终只读前后SHA5040c41f6470c407868e87741177c0997a7380f09b60a447a66bbf237481f6ac相同。见build/viewer-cua-evidence.json、viewer-cua-final-database.json。

未触真实platform/截图/系统剪贴板/TCC；无任意ICC/HDR屏幕外观、生产、性能或其它OS保证。gallery失效/晚读/dirty编辑器及超2048全像素由服务/native范围补证，不称GUI故障注入或全部交互组合已验。复制/导出、完整生产接入与其余重构目标继续保留，未安装或推送。

本单元最终static八项通过，391脚本实际8.273秒（步骤8.387秒），22个变更Swift严格lint通过，16个新增文案键中英及格式参数齐全；最后文档后另核workflow/diff。包481与未变分支范围仅按原源证据复用，未再次跑全量。精确清单不含build/QA资料库/个人配置，main引用与外树保持原位。

### 固定图片编辑工作台的限定验收

schema8用resource_outputs统一capture/imageEdit两purpose与原resource ledger，不增加business kind；完整prepared与outputRef索引保唯一来源/plan，image_drafts独立存未render输入/基线/历史/raw字段/命令。stamp含明确previousSavepoint(gen+ops)，不排序UUID。旧7/更早及缺前像prepared拒绝保原件。包29中间轮、前像全量477及QA位置后481/481分开解释；最终255源/f1e15d3d/helperf1486ab7同源，不替代App。纯renderer097e8fc的25/12旧像素实例仅对未变实现复用。

App严格初保存44127为9方法10实例；marker crash/lateB显式adopt/外部R3/真第二连接CAS/crossDraft/错误marker/旧回执不降17829为14方法22实例；marker实际已存丢回复且晚C的9772为11方法17实例，原candidate只读settle后保C续写。最终声明head/逐字符控制命令/owner close/原Task/共享Session联合69558实际18方法22实例，1445输入摘要 `5bbc4007ca9e1543362346d9b67e4d8eb6ca02f85254c2b08efad6db965e5e80` 前后一致，见 `build/image-edit-restore-prefix-evidence.json`。原生渲染4参数各两尺寸、键盘1分别实过；host PNG只编辑顶部，程序化markedText不是真人IME。后续仅控制输入/QA位置改变时以未变UI/renderer SHA映射复用，真实CUA另核新行为，不称旧native全源重跑。

最终CUA新code d8478f98/f321592c、稳定5F会话实际默认自身QA Support根create→load→schema8开库，normalquit/reopen未render草稿/RAW参数。有效“/image rotate”仅存原文；fresh逐键restore首Return后ops仍1，明确Return才2，Undo回1，再crop/redact/text/arrow完成五操作。默认save同对象新版本，current实际开edited.png，fixed S1经真实--version开原红绿蓝图；copy新对象且origin指S1。fresh controllers发现两原journal卡片并scroll可见，copy原行check一次/retry两次后正常退出。最终immutable只读DB/WAL0/SHA `f1f96f96face903e49968c4bb16d7d7ad8f91f3ccadeaa16ff0635c95ffd6b9c` 读前后同，2resources/3versions/1draft/2outputs/0tasks/0records，原input/payload及计数不变。受管原PNG320×160/1321B/SHA2100aa7a未改；处理PNG120×240/4845B/SHA881baf57已直接view；两个目标对象/版本独立而同digest复用底层blob，来源/五ops/png/方向/字体/renderer事实实存，命令样文字未创建Task/Record。证据 `build/image-edit-cua-final-evidence.json`、`build/image-edit-valid-command-restored.json` 与 `build/image-edit-cua-original.png`、`-output.png`；CUA视口观察不混作host附件。

失败历史保留：Encoder整EXIF全nil错误断言改真实GPS/UserComment/描述/IPTC正样本与技术字段白名单；6523缺有效pre只作诊断，不事后补。cache/fresh-wrapper、88640 marker、close初fixture前提错误及校正真red、foreign族与80119逐键恢复red均另存。8DB tmp根运行中消失且FD路径落CacheDelete discardedCaches，只支持被移走/删除，不证明具体原因；保护拒normalquit后精确TERM属partial。TMPDIR被Foundation忽略；旧重复helper路径red不编造原因，最终descriptor/Store共用LocalData规则，普通tmp限制未放宽，无任意base/bool/tmp回退、不迁移旧根。旧5F typedrestore把自身前缀存回的partial保留；修后只正常输入更新有效原文再验，未SQL修数据凑通过。

最终静态8项passed，脚本391例实际重跑8.843秒（步骤8.962秒），60个变更Swift严格lint通过，见 `build/image-edit-final-static.json` 与 `build/image-edit-final-swiftlint.json`；最后文档后另核workflow/diff，精确清单排build/QA库/个人配置，不重跑未变包481或全部服务。

UI未注入unknown/未发布故障，真实store/wrapper与native prepared按钮证据分别覆盖；无生产、真实资料/权限、主候选真实屏幕、JPEG/任意色彩HDR、性能、其它OS或断电保证，整体重构仍未完成。

### CoreContracts 基线证据

2026-11-08 CoreContracts 基线最终代码检查：`python3 -B scripts/quality_gate.py --profile swift --format json` 汇总 `passed`，脚本回归 344 例通过；包实际发现 20 例、逐例执行 20 例、跳过 0、失败 0、未到达 0。有效编译夹具退出 0，身份/修订/调用身份三个错型夹具均退出 1，并取得类型不匹配诊断。SwiftLint、工作流、差异、安全及注释检查通过；没有适用 Shell 改动，语法检查 skipped。

环境为 macOS 26.6.2 / arm64、Xcode 26.6（17F113）、Swift 6.3.3、macOS SDK 26.5。包测试沿同一个 `build/.build.lock` 串行；申请前、锁后、运行后源码一致。摘要范围是包内全部非生成文件（含 manifest、测试与编译夹具），以及 `quality_gate.py`、`swift_package_gate.py`、`swift_test_scope.py`、`check_workflow.py` 和 `.swiftlint.yml`，共 17 个文件；逐文件 SHA256 后，将排序的 `相对路径:摘要` 用换行连接再做 SHA256，本轮为 `c5123627f0986171ce3315e9b50bc37ce864e09427f2da8a16d7e43326cb941c`。这与其他算法的源码摘要分别解释，不互相替代。

本地证据产物为 `build/areachain-core-quality.json`（命令、发现 ID、逐例终态、文件摘要）及 `build/areachain-core-workflow.json`；产物不进入 Git。App 未接入包，未构建或启动 App；iOS/watchOS SDK 编译、设备运行、存储事务、安全/同步/恢复及性能尚未验证。首轮独立复核指出包加 Widget 混合改动遗漏 App 构建，现已补齐工程同步组、扩展全部资源和实际构建配置消费者，并通过 17 例门禁定向及 344 例脚本回归；混合 Widget 路径以模拟调度反例验证，没有修改或执行真实 Widget。本次修复后的二次独立只读复核已通过，Widget 分流阻断关闭；源码与文档按用户授权保存到本地 Git，不推送远端。完整重构 goal 尚未完成。

### 事项与计划 Domain 基线证据

本轮从 `9d3d41fcea283e8b02ada48fa1e7a8ec9ed906a8` 干净工作区接续。新增 Domain library target 仅依赖 CoreContracts，测试仍使用 AreaChainCoreTests/XCTest。实际内容为稳定事项/一次执行身份、当前执行的开始/完成/重开/跳过/取消及事实记录、改期不变身份、独立民事日期/时刻区间与截止/绝对提醒、混合不适用目标拒绝、冻结快照与去重；未新增 ApplicationCore、数据库、授权运行时或 App 集成。

`python3 -B scripts/quality_gate.py --profile swift --format json` 汇总 passed：真实发现 54 例、逐例执行 54、跳过 0、失败 0、未到达 0。新增 Domain 套件实际执行数为 Occurrence 14、Planning 9、TargetSelection 11，共 34；原 CoreContracts 20 例全部重跑。原有效编译夹具退出 0，三个身份/修订/调用错型夹具退出 1 且诊断符合预期。工作流、SwiftLint、差异、安全和注释检查通过；无 Shell 改动，Shell 语法检查 skipped。检查器定向 124 例及完整脚本 346 例通过。

源码身份算法沿用上节：包全部非生成文件加五个相关门禁/配置文件，共 27 文件；申请锁前、锁后、运行后一致，摘要 `fcbe8463b1ce8258a04fe966d71045e2ddaed02531e7994a020e092994fdb97e`。本轮证据为 `build/areachain-domain-quality.json`、`build/areachain-domain-script-tests.log` 与 `build/areachain-domain-workflow.json`，不覆盖上节 CoreContracts 基线产物，均不提交 Git。

该基线证据只覆盖当时的纯规则。彼时父子/集合图管理、整组执行、重复规则与稳定槽位生成、相对提醒及真实排程、计划已过/截止逾期查询、统计/连击、持久请求去重、仓储/事务、安全/同步、平台设备及完整用户入口仍未实现或未验证；App 现有行为未改，不能用这些纯值测试宣称已迁移。独立只读复核已通过，无必修问题：复核者持原锁另行重跑 54 个 XCTest、14 项 workflow、124 个检查器测试及差异检查，并以 25 个状态转换、25 个过期修订和 78 个公历日期合成探针核对独立预期；27 文件源码摘要一致。这些额外探针仍不证明真实图、App、存储或安全/同步。本轮按用户授权保存到本地 Git，不推送远端；完整重构 goal 保持未完成。

### 层级与整组完成 Domain 证据

从 `5fb671539ec89913d19a173d7b418f056bf747a8` 接续，新增 `TaskHierarchy`、`OccurrenceHierarchy` 与 `GroupCompletionPlan`。定义归属与历史执行成员独立，各自验证同库、单父、无环及闭合端点；整组范围冻结根执行及活后代，unknown/incomplete 覆盖拒绝，应用时重新核对成员版本、结构和完整基线。变更复用 `TaskOccurrence.applying`，已完成不重复记录，跳过/取消逐项 retained；候选计算失败不返回部分成功。只有调用方声明的闭合快照获得验证，未证明来源完整性或访问资格。

`python3 -B scripts/quality_gate.py --profile swift --format json` 实际汇总 passed：发现并逐例执行 79 例，跳过 0、失败 0、未到达 0。新增 TaskHierarchy 7、OccurrenceHierarchy 7、GroupCompletion 11，共 25 例；原 54 例全部重跑。合成场景覆盖 1500 节点深链/宽树、模板调整后的历史成员独立、根与后代/组外保持、全终态无变化、过期基线与精确编辑范围；这不建立性能预算。有效编译夹具退出 0，身份/修订/调用错型三个夹具退出 1 且诊断符合预期；脚本回归 346 例通过，工作流、差异、SwiftLint、安全及注释检查 passed，无 Shell 改动，语法检查 skipped。

包全部非生成文件加五个既有门禁/配置文件共 33 文件，申请前、原锁取得后及运行后摘要一致：`69f69fdc01613b37acb0a750d5d946ef49d544eab23d449e9b2dcb80e02eaea2`，算法沿用上节。本轮产物 `build/areachain-hierarchy-quality.json` 与 `build/areachain-hierarchy-workflow.json` 不提交，不覆盖旧基线。独立 medium 只读复核已通过，无必修问题：复核者亲读实现与 25 个新增测试、门禁证据，沿原锁独立重跑新增 25 例、14 项工作流及差异检查均通过，33 文件摘要一致；原 54 例、346 脚本及编译夹具核对同一源码的已有实际证据。后续可补首次整组完成后重新冻结得到 noChange、旧计划返回 staleTarget 的组合回归；该非阻断建议未作为本轮已执行测试。源码与文档按用户授权保存到本地 Git，不推送远端。

尚未实现持久整组事务、撤销/后续冲突回退、来源完整性证明、授权运行时、重复槽位生成、统计、存储/安全/同步或 App 接入。旧 `SwiftDataTaskRepository.completeTodo` 仍级联子项；共享包新增规则未改变现有 App，未构建/启动 App，未做原生、iOS/watchOS SDK、设备、真实数据或系统验收。完整重构 goal 尚未完成。

### ApplicationCore 结构化准备证据

从 `032d2011a0abdce6051d78746b4c90c9a3f5cf8a` 干净工作区接续，新增仅依赖 CoreContracts/Domain 的 ApplicationCore target。当前只有单项/整组完成两项类型化动作声明、有限登记、输入草稿、纯领域预览和基线重核；真实调用 Domain 的选择、整组冻结和单项完成规则。显式目标不退回当前项，allKnown/allMatching 必须覆盖快照全部已知成员，allMatching 另需完整覆盖。候选修订/事实时间是输入业务值，资料库绑定与 coverage 均不是访问授权；准备结果不是服务管理句柄或已接纳/已提交事实。

命令与按钮的两种不同输入形状只在测试夹具映射为同一草稿，用以核对正常/失败结果等价；生产入口适配和文本词法/CLI 尚未实现。没有 submit、接纳身份、耐久去重、授权/确认/认证、持久提交、系统副作用或 App 接入；这些结构化测试不证明 U08 全部动作或完整命令已可用。

首轮 `python3 -B scripts/quality_gate.py --profile swift --format json` 汇总 passed：真实发现/逐例执行 106 例，跳过 0、失败 0、未到达 0；新增 Preparation 8、Adapter 3、PreparationFailure 11、Revalidation 5，共 27，旧 79 全部重跑。有效编译夹具退出 0，身份/修订/调用错型三个夹具退出 1 且诊断符合预期；检查器定向 125、完整脚本回归 347 例通过。工作流、差异、SwiftLint、安全及注释检查 passed；无 Shell 改动，语法检查 skipped。首轮仅因新增 Swift 文件末空行出现 SwiftLint warning，修正后已完整重跑，不把首轮警告写成通过。

现有门禁只最小扩展 ApplicationCore 显式导入白名单为 Foundation/CoreContracts/Domain，并加入合法依赖、平台/存储适配拒绝及下层反向依赖反例；新目录未扫描的缺陷先由失败测试复现。发现、实际执行、类型夹具、原锁和摘要机制原样复用。首轮 42 文件（包全部非生成文件加五个既有门禁/配置文件）申请前、锁后和运行后源码一致，摘要 `3282ae104e0672accefe5643edf0f8f53ecb71b37db48109802b884d3c5153ee`，算法沿用前文。产物 `build/areachain-application-quality.json`、`build/areachain-application-workflow.json`、`build/areachain-application-workflow-tests.log` 不提交。首轮独立只读复核不通过：完整快照中同一一次性事项有两个执行时，定义候选仅携带一个执行仍可绕过歧义，普通和整组准备均受影响；修复需以绑定快照核对定义候选的执行完整性与一致性，覆盖未知或不完整时不能推断唯一，显式执行目标保留合法路径。现已修正并补上 `ApplicationDefinitionBindingTests` 10 例：普通/整组都以绑定快照中的完整事项执行集合判断歧义，不完整/未知覆盖不能证明定义唯一，再核候选身份与完整基线，候选缺项不静默补入；同时保留显式执行在多实例/普通部分覆盖中的合法路径。整改后同一唯一门禁重新 passed，实际发现/逐例执行 116 例（新增共 37，旧 79 重跑），跳过/失败/未到达均 0，脚本 347、类型 1 正 3 反、SwiftLint 与适用静态检查均通过；43 文件三次源码摘要一致为 `cdc0ece875ae0c74757642a8e26f0455585afa33c1bb4267a5861b633763215a`。上述质量产物已更新为整改后结果，首轮数值仅保留历史事实；二次独立只读复核已通过，定义候选截断必修关闭，无新增必修：复核者沿原锁独立重跑 ApplicationCore 37 例全部通过，另以真实模块探针核对普通/整组原始截断反例拒绝且显式执行合法，43 文件摘要一致，14 项工作流及差异检查通过。源码与文档按用户授权保存到本地 Git，不推送远端；未构建或启动 App，未进行设备、真实系统/数据或安全运行时验收；完整重构 goal 尚未完成。

### 公共命令解析的当前边界

本轮从 `b01faf21d0dc091e5866f16f4d9e3237851398d6` 接续，ApplicationCore 公共词法/语法树、声明驱动参数绑定与文本准备入口已实现并通过适用门禁及独立复核。它只连接 `task complete` / `事项 完成`、`task complete-group` / `事项 整组完成` 两个动作的已有纯领域准备；不是旧 App 96 动作的迁移结果，也不新增业务提交或系统副作用。

| 当前限定语法 | 处理边界 |
|---|---|
| 普通文字、单独 `/` | 普通文字原样返回搜索输入；单独 `/` 返回由两动作声明派生的帮助，未注册 `/help` |
| 命令路径与参数 | 精确匹配声明路径；目标可为位置参数或 `--target 值` / `--target=值`；普通完成支持多目标和 `--scope explicit/all-known/all-matching`，整组只允许单目标；`--version` 校验动作版本 |
| 选项与字面值 | 未知选项、重复单值、缺值及非法类型拒绝；`--` 结束选项识别；单双引号和空串保留，双引号仅支持已列明的反斜杠/引号/换行/回车/制表转义，未知转义或未闭合引号拒绝 |
| 目标 | `occ:<库UUID>/<事项UUID>/<执行UUID>`、`id:<库UUID>/<事项UUID>`、精确名称及声明目标位置的未引号 `@current` / `@selected`；宿主提供读快照/上下文，仍经已有 Domain 唯一性、完整性与基线检查，不回退到首项/当前日 |
| 管道与符号 | 引号外 `|` 形成完整多步骤语法并预检所有注册、参数与端口；当前完成输出为预览，不能绑定为下一步执行目标，且没有管道运行器；`>` 和分号明确不支持，引号内符号及 `//` 保持数据，不重新解析执行 |

语法树保留原文、引号片段及 Unicode 标量偏移/长度；原生光标范围转换、补全接受/提交、IME、草稿与焦点等真实 App 交互尚未接入或验证。未实现相对日期、其他动作的类型绑定、授权/确认、接纳/提交/持久恢复、真实权限可见性和系统效果。现有门禁直接覆盖本轮包文件，未改脚本或新增平行检查入口。

最终 `python3 -B scripts/quality_gate.py --profile swift --format json` 汇总 passed：实际发现/逐例执行 144 例，跳过/失败/未到达均 0；新增 Syntax 7、Binding 8、TextCommandPreparation 13，共 28，旧 116 全部重跑。覆盖引号/转义/空串/Unicode 范围、声明冲突/未知及重复参数、两动作文本→领域预览、上下文截断定义拒绝、全部管道步骤预检及多目标展开错误定位；1000 次重复字面输入仅为有界正确性样例，不建立性能预算。有效编译夹具退出 0，三个身份/修订/调用错型夹具退出 1 且诊断符合预期；脚本回归 347 例通过，工作流、差异、SwiftLint、安全及注释检查 passed，Shell 无改动 skipped。首轮 142 例执行通过但有一处行长 warning；换行并补真实 token 错误位置回归后完整重跑；随后自查补齐通用布尔声明的空格显式 true/false 与省值/位置参数边界，再次完整重跑获得本节最终证据。

包全部非生成文件加五个既有门禁/配置文件共 54 文件，申请前、原锁取得后及运行后摘要一致：`3b73490c3e093191bde74188ae520acaabcaba3bdb43fd5471433b370b010427`，算法沿用前文。产物 `build/areachain-command-quality.json` 与 `build/areachain-command-workflow.json` 不提交，不覆盖旧准备基线产物。独立 medium 只读复核已通过，无必修：复核者沿原锁重跑新增 28 例全部通过，另以真实模块完成 14 组字面值往返及 2 组 Unicode 错误位置探针，54 文件源码摘要一致，14 项工作流、差异及未跟踪空白检查通过，未修改仓库。源码与文档按授权保存到本地 Git，不推送远端；未构建/启动 App，未做原生、设备、真实系统或用户数据验收，完整重构 goal 尚未完成。

### 临时 SQLite/GRDB 持久候选证据

从 `2fb84052d683fd2ff5010038618dcb2e760cf6d9` 干净工作区接续。独立包新增 LocalData、ApplicationCore 值端口及 Domain 快照恢复校验；编码保存当前状态、时间与事实，不用重放命令读取对象。GRDB exact 7.12.0，官方 URL、MIT LICENSE、锁定修订与真实干净 checkout 已核对，见[技术候选与验证标准](#技术候选与验证标准)。仅接受系统临时子目录，App/真实库/钥匙串/云均未接入；单项本地事务不是统一动作运行时、整组提交、耐久请求去重、Outbox 或同步协议。

首轮 `python3 -B scripts/quality_gate.py --profile swift --format json` 汇总 passed：发现/逐例执行 169 例，跳过/失败/未到达均 0；新增 Snapshot 6、Lifecycle 6、Failure 7、Location 4、Concurrency 2，共 25，旧 144 全部重跑。真实临时磁盘覆盖关闭重开、所有时间形状与 Unicode/确切亚秒、完整事实快照校验、定义/执行 CAS、重复身份/外键、插入及更新 trigger abort 回滚、坏记录/非有限时间、关闭连接、路径逃逸/他库/未知 schema 拒绝、同进程两个独立连接竞争与真实 busy。没有以 memory fake 代替上述磁盘场景；未验证多进程宿主、断电/SIGKILL、真实迁移、资源文件原子性或长期性能。

原写连接实际查询 SQLite 3.51.0、foreign_keys=1、journal_mode=wal、synchronous=2（FULL）、busy_timeout=3000，publicStatementArguments=false；完整 compile_options 保留在质量产物。最终测试二进制 `otool -L` 链接 `/usr/lib/libsqlite3.dylib`，未启用 GRDB 的 SPI_BUILDER 或 SQLITE_ENABLE_PREUPDATE_HOOK 环境便利开关。中途 167 例实测有一处配置失败：GRDB 的 WAL 初始化把 prepareDatabase 中 FULL 改成 NORMAL；原锁单例日志确证 synchronous=1，修为 WAL 初始化后非事务设置 FULL，保留断言重跑。另修正私有时间 codec 直接存 ReferenceDate 秒，避免 epoch 加减损失亚秒精度，并补非有限损坏拒绝。

门禁新增 LocalData 导入白名单与下层反向/GRDB 泄漏反例；缺少冻结 resolved 的反例先失败后修正。首次依赖解析已沿原锁/隔离 scratch 完成，最终所有 SwiftPM 阶段实际带 `--force-resolved-versions`；`Package.resolved` 与 manifest/Domain/端口/LocalData/测试/编译夹具纳入源码身份。检查器定向 126、包门禁定向 20、完整脚本 351 例通过；1 正 3 反类型编译符合，工作流、差异、SwiftLint、安全及注释检查 passed，Shell 无改动 skipped。首轮 69 文件申请前、锁后及运行后摘要一致：`f124ff7ed297053765b00f06cc8cb23854b29490b08c0696c15d63633b7b0b96`。依赖 checkout 不在该源码摘要内，另核固定修订/干净状态/许可证；生成物不提交。

本轮证据为 `build/areachain-localdata-quality.json`、`build/areachain-localdata-workflow.json`、`build/areachain-localdata-package-gate-tests.log`、`build/areachain-localdata-workflow-tests.log` 与诊断 `build/areachain-localdata-pragma-diagnostic.log`，均不提交。首轮独立只读复核不通过：外部连接关闭 FK 后删除父定义，foreign_key_check 已报告孤儿执行，但候选仍可重开、读取和修改该执行。现已整改：已有库只读核对 foreign_key_check，读执行在同一 read 事务验证 scope 与可解码父定义，缺失定义仍有执行时拒绝；所有写事务前后核对 scope/FK。坏库不补父、不修补/删除/替换原件。新增 TaskStoreIntegrityTests 5 例覆盖重开/active 外部孤儿、scope 外部删除、FK 合法但父 payload 损坏、写连接 FK-off 与 trigger 删父的事务后检回滚。整改后同一唯一门禁重新 passed：174 例实际发现/执行（新增共 30，旧 144 重跑），跳过/失败/未到达均 0，脚本 351、1 正 3 反编译及适用静态/SwiftLint 检查均通过；70 文件三次摘要一致 `c7672bc5f95c66e1d5f85b85f0458df8ba2066b0cf34c11f923dfd8c4617cd10`。上述质量产物已更新为整改结果，169 及旧摘要仅为历史事实。事务前后全库 FK 扫描存在潜在规模成本，尚未取得 1 万/10 万条性能证据；二次独立只读复核已通过，无新增必修，孤儿关系缺口关闭：复核者沿原锁和严格 resolved 独立重跑相关 30 例全部通过，真实磁盘探针核对 active 读取/修改及重开拒绝原始孤儿反例，原 payload/字节保留；70 文件摘要一致，14 项工作流、差异及空白检查通过。源码与文档按用户授权保存到本地 Git，不推送远端；首轮结果仅作为整改历史。下面 U02 已知缺陷门槛仍未关闭，不能因本轮临时库通过而冻结生产候选；完整重构 goal 尚未完成。

### macOS 跨进程与 SIGKILL 候选证据

从 `d7b1956fdecc33137c0b764244c770af15af73c7` 干净工作区接续，仅新增 macOS 主机条件的 TaskStoreProcessProbe 与 XCTest 夹具/四场景；四个共享库不依赖 helper，也未 vendor GRDB/SQLite 或更换系统库。原锁和 strict resolved 下显式预构建 helper，固定同一 scratch 定位并记录 SHA256/链接；测试仅启动自己的 Process，以 JSON/PID/阶段握手控制独立进程，超时只清理其自身进程，不按名称终止或从 PATH/旧目录回退。

最终唯一门禁 `python3 -B scripts/quality_gate.py --profile swift --format json` passed：178 例实际发现/逐例执行，跳过/失败/未到达均 0，新增进程 4 例、旧 174 全部重跑。已实际覆盖两个独立 PID 在 ready 后同时 CAS、独立进程持事务锁使已准备写者返回 busy、收到已提交回执后自 SIGKILL、真实 SQL 更新但事务未提交时自 SIGKILL；检查 uncaughtSignal/SIGKILL、直接重开后的快照/事实，以及 integrity_check/FK。事务内探针的原始 SQL 更新不是完整业务提交。测试前依次等待连接 ready，不覆盖连接初始化自身的并发协调；进程终止不等于设备断电、崩溃全恢复、多设备或移动平台验收。

首轮四个新场景因 Foundation read(upToCount:) 在开放 stdin 握手下等待而失败，原锁日志和 EOF 前后管道实验定位后，改为 poll 后单次 Darwin.read，保留原 deadline/输入上限。随后 busy 场景暴露初始化阶段即拒绝，通过明确 ready 后的事务竞争时序修正测试，不放宽 20ms 争用等待或产品行为。又一轮 XCTest 汇总零失败却逐例缺少一个终态，门禁仍失败；长引擎日志改 stderr 后完整重跑，保留严格逐例校验。现有 package-tests 结果新增 executionOutput 保存完整实际输出，避免末尾摘要丢失引擎/错误诊断；未建立第二执行入口。

主测试与 helper 实际查询并逐项比对 SQLite 3.51.0、source_id `2025-06-12 13:14:41 f0ca7bba1c5e232e5d279fad6338121ab55af0c8c68c84cdfb18ba5114dcaapl` 与 compile_options；这些是各自诊断查询连接的引擎身份，不冒称探针原始事务连接配置。完整值在质量产物 executionOutput，旧写连接 pragma 断言仍重跑。两二进制 otool 均链接 `/usr/lib/libsqlite3.dylib`；helper SHA256 为 `0c8e9b44a3f0f64a92ecbe85c721a284789817ba7c9c1ca9ce99fc0e70065614`，XCTest 二进制为 `12872d77051f0c023b7e063e9c5673ec4c8fe7cb3e9f52b179da15d67c2e2937`。版本/source_id/一次进程测试仍不能证明 Apple 回补 WAL-reset，生产门槛及 Core Data 同条件对照未关闭，见 U02。

包门禁定向 25、检查器定向 127、完整脚本 357 例通过；类型编译 1 正 3 反符合，SwiftLint/工作流/安全/注释/差异通过，Shell 无改动 skipped。74 文件申请前、原锁取得后及运行后摘要一致：`04defe5aeecd1a3e114e73c2e6dba00d62e1129af2077fac1e22140cc2346db2`。证据为 `build/areachain-process-quality.json`、`build/areachain-process-workflow.json`、`build/areachain-process-package-gate-tests.log`、`build/areachain-process-workflow-tests.log` 及 `build/areachain-process-diagnostic.log`、`build/areachain-process-input-diagnostic.json`、`build/areachain-process-busy-phase-1.log`，均不提交。独立 medium 只读复核已通过，无必修：复核者沿原锁重构建/定位 helper 后独立运行 4 例全部通过，helper/host SHA256 与链接一致，6 组引擎诊断等值，74 文件摘要一致，检查器 127、包门禁 25、工作流 14 及差异检查通过。后续可补 CAS/busy 预期事件后的正常退出原因/码断言，该非阻断建议不是本轮已执行测试。源码与文档按授权保存到本地 Git，不推送远端；没有 App、真实用户库、账号、安全或云写入，完整重构 goal 尚未完成。

### Core Data 临时候选与共同契约证据

从 `14e2a3900ad23a92a04ad221020e10e0f0466e72` 干净工作区接续，新增 CoreDataCandidate 的临时 NSSQLiteStoreType 实现，复用 TaskPersistencePort/Domain 快照。原 StoredTaskValues/StoredTiming 逐字节原样移动到非产品 TaskStoreCoding，仅加 package 薄门面供两候选调用；LocalData 只有 import/编码调用替换，Port/Domain 公开语义与依赖锁未变。真实证据环境为 macOS 26.6.2（25G83）、Xcode 26.6（17F113）、Swift 6.3.3 / arm64；其它 SDK、设备和系统版本未验证。

最终唯一门禁 `python3 -B scripts/quality_gate.py --profile swift --format json` passed：194 例实际发现/逐例执行，跳过/失败/未到达均 0；新增共同契约 7（每例遍历 GRDB/Core Data）及 CoreDataCandidate 9，共 16，旧 178 含 GRDB ProcessProbe 4 场景全部重跑。共同独立输入/预期覆盖生命周期/关闭重开、各时间形状/确切亚秒/Unicode、定义变更不重写执行历史、版本与重复/跨库/缺失/noChange、关闭后拒绝、其它引擎/资料库不重绑及真实并发 CAS。共同语料只覆盖当前有限 Port，不代表完整 U02 或产品功能等价。

| 维度 | GRDB 候选已取得证据 | Core Data 候选已取得证据与缺口 |
|---|---|---|
| 值与持久编码 | 原 174 基线及共同语料回归，显式 SQL 与共用 codec | 同 Port/codec/独立预期，真实 SQLite-backed 关闭重开；上下文与 ORM 不出端口 |
| 原子失败与约束 | SQL trigger abort、唯一/FK、损坏关系与事务回滚 | 真实 mandatory payload save 失败回滚、native 唯一约束/deny 删除与无父记录验证；不同注入机制，不伪称同一 SQL/FK 证据 |
| 并发 | 两连接 CAS/busy、两个进程及 SIGKILL 基线回归 | 独立 context/协调器 CAS；两 PSC 的 context 保存前读同基线，第二次原生 save 冲突；没有 Core Data 跨进程/SIGKILL 证据 |
| 准入与原件 | 自有 schema/scope/FK 校验 | 真正只读 PSC 准入、模型/LibraryID metadata，拒绝另一引擎及未知文件；比较 GRDB 声明 schema 全部行、userVersion、主文件/WAL 字节，并重开原引擎，不解析 Core Data 私有表 |
| 引擎与配置 | 原写连接 pragma、host/helper version/source_id/options/链接证据 | 公开 store.type/options 与独立只读连接的 journal 观察；独立连接值不代表 Core Data 私有句柄 pragma/版本/补丁，系统 WAL 问题仍待核 |
| 维护与性能 | 显式 schema/SQL/版本条件与错误映射需要维护 | 程序化 model、NSManagedObject 验证、context/PSC、原生错误映射及只读准入同样需维护；两方均未完成相同 1 万/10 万规模性能/恢复测量，不推导速度或成本优势 |

首轮 192 例有一项跨引擎保留场景失败：原生独立 metadata 函数即使传 readonly，仍在外来 GRDB 库的 WAL 创建三个元表。日志与原表诊断定位后，改为真正只读、禁止迁移的 PSC.add 准入，保留数据/字节及可重开断言。原生框架还报告 uniqueness + mandatory inverse + deny 组合不受支持，改为 engine inverse optional、CandidateRecord 原生验证及仓储强制业务父关系，保留唯一与 deny 规则。最终完整输出已人工核对不再有模型不受支持错误；仍有 19 行原生 error 对应 3 个预期外来/坏文件拒绝场景（Cocoa 257/259），不写成“无任何日志错误”。

门禁仅新增 CoreDataCandidate/TaskStoreCoding 窄导入与反向/ORM/Process 泄漏反例，没有修改执行器。检查器定向 129、完整脚本 359 例通过；类型编译 1 正 3 反、SwiftLint、工作流、安全、注释和差异通过，Shell 无改动 skipped。82 文件申请前、原锁取得后及运行后摘要一致：`eadaf5983383c41c4556ce16c07dfe0ef4afba7531fe01f38eec152e2dd4aafc`；移动后的两个 codec 摘要分别为 `06c2b9b215f4670f84219fac1de168c73f5c32f1b575bf55be97b071d7069269`、`1b2121f5f183199ecf85b403a7ef026ec7ebac29c071f5167f01e15f9ce270f8`，与原文件相同。

证据 `build/areachain-coredata-quality.json`（含完整 executionOutput）、`build/areachain-coredata-workflow.json`、`build/areachain-coredata-workflow-tests.log`、`build/areachain-coredata-file-diagnostic.log` 与 `build/areachain-coredata-admission-diagnostic.log` 均不提交。独立 medium 只读复核已通过，无必修：复核者沿原锁、严格 resolved 独立运行共同契约 7 例和原生 9 例均通过，检查器 129、工作流 14 及差异检查通过；82 文件摘要一致，两 codec 移动前后逐字节相同，19 行原生错误对应 3 个预期拒绝场景，无模型不受支持错误。源码与文档按授权保存到本地 Git，不推送远端；没有 App、CloudKit、生产迁移或真实用户库操作。Core Data 对照已开始取得有限证据，完整共同故障/恢复、跨进程及规模成本仍未闭环，不以测试数量或包 passed 宣称 GRDB/Core Data 最终选定，完整 goal 尚未完成。

### 共享正文、文字表格与引用纯规则证据

从 `51392eba717bd4a9240a549f5ee84d6c700c3307` 干净工作区接续，新增 Domain 的 ContentDocument/ContentBlock、DocumentTable/DocumentTableEdits、DocumentEdits/DocumentIdentityUse 与 DocumentCopy。记录和事项说明使用同一 ContentDocument，复用既有 CoreContracts 身份、BodyLocation、RelationRef 与 current/fixed 选择，未改包配置、CoreContracts、存储实现或门禁脚本。owner.kind 是输入描述，不证明真实对象存在、类型或访问资格。

当前只有平铺段落/标题/引用文本/列表/普通勾选项/代码文字、块级对象/资源引用与基础文字表格。表格至少1×1，删除至零须删除整个表格块；行列ID在该表格块内唯一，两表可以使用相同局部符号。单元格增改按稳定 row/column ID，插入列的值按 RowID 绑定，不靠数组位置；文字、换行、空串、公式样内容均为数据，文字相等按 UTF-8 字面值，组合/分解 Unicode 不静默归一。cell 内嵌引用、公式/合并单元格/复杂排版未实现。

批编辑核对 owner/ContentRevision 后只返回完整合法新值；中途非法/过期/未知位置不返回半份结果，也不重新定位邻行。net noChange 保留原修订，实际变化需新修订。块、行列与出现关系的同批删后重用拒绝；这只是该批已观察身份的防重用，不是跨修订墓碑或全局创建资格。移动保持身份；整正文复制要求新 owner/修订、完整且无源scope身份重用的显式映射，返回 object/block/每cell 的完整 BodyLocation 对照，按表格块独立映射局部行列。复制只新建结构及出现关系，保留引用目标对象及 current/fixed 版本，不复制资源字节；新 owner/ID 在持久层未存在仍需外层验证。

首轮唯一门禁 `python3 -B scripts/quality_gate.py --profile swift --format json` passed：224 例实际发现/逐例执行，跳过/失败/未到达均 0；新增 ContentDocument 9、Editing 6、Table 9、Copy 6，共 30，旧 194 含两存储候选及 GRDB ProcessProbe 4 例全部回归。独立预期覆盖同模型两用途、所有文本 kind/cell 的字面/Unicode、多次同源出现与 current/fixed、跨库/错 source/重复身份拒绝、稳定插删/移动与旧位置失效、晚失败批/过期/noChange、最小表格/局部scope以及复制缺失/多余/碰撞映射和源值保持。删除引用块只返回本次出现关系 delta，不删除或重建源对象；没有资源可读性或清理资格证明。

脚本 359 例通过，类型编译 1 正 3 反符合，SwiftLint/工作流/差异/安全/注释通过；Shell 无改动 skipped。早期 197 例仅为基础模型编译反馈，switch 排版 warning 已修后完整重跑。最终 Core Data 原生输出未再出现 unsupported model，既有预期拒绝文件场景继续回归。首轮 94 文件申请前、原锁取得后及运行后摘要一致：`1452d62c1cabfb75669cc7c9a1b59bd4181e980c655a78ab3107b1abfe7ceb41`。证据 `build/areachain-document-quality.json` 与 `build/areachain-document-workflow.json` 不提交；最终文档编辑后已再次核对源码一致，14 项工作流及差异/未跟踪空白检查通过。

首轮独立只读复核不通过：DocumentEdit.replaceText、DocumentTableEdit.setCell/insertColumn 仍用合成 Equatable，组合/分解 Unicode 编辑载荷可能相等，但 applying 结果按 UTF-8 字面值不等；不是当前 applying 丢字，而是公开值契约不一致。现已限定整改：两个编辑 enum 显式覆盖全部 case，直接文字及 RowID 字典值均走统一 DocumentText UTF-8 比较，键集合必须相同，字典插入顺序不影响相等；insert/row/外层 table 传递既有字面相等规则，没有移除 Equatable。新增 DocumentEditEqualityTests 7 例，修复前原锁 red 实际执行 7 例出现 10 个断言失败（`build/areachain-document-equality-red.log`），修复后同一唯一门禁重新 passed：231 例实际发现/执行（新增共 37，旧 194 重跑），失败/跳过/未到达均 0，脚本 359、类型 1 正 3 反、SwiftLint 与适用静态全部通过。95 文件三次摘要一致 `bb4fa900d1dd48fb18310329ec418e2c49a35b9ef327ffe8700cffca9a55b073`；质量产物已更新为整改结果，224 及旧摘要仅保留历史。最终文档后源码与工作流再次核对。二次独立只读复核已通过，无新增必修，Unicode 编辑值问题关闭：复核者沿原锁重跑正文 37 例全部通过，真实 probe 验证原三条文字路径误等已消除、外层 table 相等传递及精确重复 noChange 正常；修复前 red 日志的 7 例/10 个断言已核实，95 文件摘要一致，工作流 14、差异及空白检查通过。源码与文档按授权保存到本地 Git，不推送远端。未实现跨正文移动/拆分/合并、未知格式保留或转换、Markdown/CSV/TSV、编辑器/统一命令入口、持久化/授权/保护传播、冲突材料耐久保留或 U04 同步合并；纯值 CAS 拒绝过期不等于已解决并发合并。本轮没有 App/真实数据/系统操作，既有存储 WAL 补丁来源、生产选型、规模/恢复等未决项继续保留，完整 goal 尚未完成。

### 共享正文临时持久化与 schema 2 证据

从 `953e09eff8c58ef628e14ed2f0810147791693f3` 干净工作区接续，新增同一 DocumentPersistencePort 的 create/read/applyDocument 与 TaskStoreCoding 私有正文 codec；两临时候选保存完整块、基础文字表格、出现关系 source 和 current/fixed selector，apply 仍调用既有 Domain 批规则，没有复制第二套业务编辑或正文编码规则。正文 codec 私有 format 1 与数据库 schema 2 分开，不升级为 Markdown/CSV、同步或备份格式；目前只存当前 head，不保存完整版本历史。

schema 2 仅新建临时库，私有 ObjectRoot 只注册当前实现的 task/record，约束资料库+ObjectID 唯一身份，不是授权/权限模型或完整 Record 元数据。createTask 的 root/task/occurrence 同事务或 save，record 正文的 root/doc 同事务或 save；taskDescription 必须归属既有 Task/同根，不可用 record owner 冒充任务。已有有效 Task/root 但尚无说明合法 nil；record 根无正文、task 根无 Task、正文无根、存储 root/实体/payload 或 canonical UUID owner 索引不一致，读/改/重开拒绝，不自动补父、修补或清空。record/task 双向顺序及并发冲突不会让同一 ObjectID 同时取得两种身份；引用目标没有资源仓储，保存 selector 不证明存在、可读、已正式保留或可无限读取固定历史。

首轮唯一门禁 `python3 -B scripts/quality_gate.py --profile swift --format json` passed：250 例实际发现/逐例执行，失败/跳过/未到达均 0。新增 Persistence 4、Integrity 4、Failure 4、Concurrency 5、Schema 2，共 19，旧 231 含两后端原契约、正文纯规则及 Task ProcessProbe 4 场景全部回归；旧任务进程故障证据不转移为正文跨进程/SIGKILL 已验证。共同独立 rich body 含 14 块，覆盖所有文字/list/code kind、语言 nil/空串、两表相同局部行列ID、Unicode/组合字符/换行/NUL/命令和公式样文字、同源多处出现及 current/fixed。真实关闭重开、CAS/noChange/晚非法批、两连接/PSC 正文竞争、任务值保持、损坏不空和双向 owner.kind 均有实际证据。

GRDB 的 trigger abort 与 Core Data 的 mandatory payload/native constraint 分别验证真实失败：record/task 创建失败不遗留 root，随后同 ID 合法创建可成功，更新失败保留完整载荷与修订。canonical 坏索引反例覆盖 root 两字符串键指同一逻辑 UUID、Doc owner 索引不能让 taskDescription 伪装成合法缺失；不扩写旧 Occurrence ID 规则。真实 V1 SQLite（三表）与 Core Data（三实体）合成库均含 task/occurrence/live WAL；两个新候选都只读拒绝，主文件/WAL 字节与旧逻辑值保持，SQLite 原连接继续按 V1 读值，Core Data 关闭后可用旧模型只读重开。未迁移、重建或替换旧候选文件，不触现有 App 或真实用户库。

中途 248 例仅跨 kind 并发 loser 分类失败，一赢家/一失败已满足但不能把 corrupt/unavailable 加入允许列表。原锁诊断证实健康并发存量根与本 context 的 pending 根被当作损坏；限定修为恰一 inserted + 一未修改 persisted，且验证存量 scope/实体/payload/身份健康后才报告 stale，其余损坏仍拒绝，新增 pending + 真实缺 Task 的损坏反例。分实体受管类与显式 @NSManaged 属性/关系声明消除了 ObjectRoot 动态访问器警告；最终完整输出 dynamic accessor warning=0，unsupported model 未复现。没有泛用 hasChanges/count>1 放行；对已实现对象空间的根键、关联和正文扫描/解码存在规模成本，1 万/10 万性能尚未测量。

脚本 359 例、类型编译 1 正 3 反、helper 预构建/路径与 SwiftLint、工作流、安全、注释、差异检查通过，Shell 无改动 skipped；没有修改 gate/checker/manifest/Domain 或依赖版本。首轮111 文件申请前、原锁取得后及运行后摘要一致：`bd1448abf163a17ff6b3c5d236706eff138a4e0048884a19cea9558687986270`。完整原生输出中预期拒绝文件日志按场景核对，不把原生 error 文本机械当通过或失败；动态/模型不受支持问题已核对关闭。

证据 `build/areachain-document-store-quality.json`、`build/areachain-document-store-workflow.json` 以及 `build/areachain-document-collision-diagnostic.log`、`build/areachain-document-collision-repeat-1.log`、`build/areachain-document-root-race-red.log` 不提交。首轮独立只读复核不通过：本 context 有 pending record root/doc、另一 PSC 已提交同 ID 的健康 record 时，record 分支先调用 documentRecord，数量为2即抛 corruptRecord，绕过健康 root 冲突分类；真实双 PSC probe 已确认胜者正文健康。已限定整改为先统一 ObjectRoot/Task/Document 的 owner 创建冲突检查，冲突错误穿透值层；只有恰一 inserted + 一未修改 persisted 的同身份候选，才以独立 pinned 只读 context 核真实存量 scope/关联/owner payload 后报告 stale。仅传 objectID，不重入 operation 锁或持新 SQL 事务，真实坏存量仍 corrupt。新增 CoreDataCreationConflictTests 7 例覆盖 record/record、task/task、跨kind双向和3类坏存量；原锁 red 7例仅record/record失败1，green 7/7通过（`build/areachain-document-owner-conflicts-red.log`、`build/areachain-document-owner-conflicts-green.log`）。完整唯一门禁重新 passed：257实际发现/执行（新共26，旧231全回归），失败/跳过/未到达均0，脚本359/类型1正3反/SwiftLint/helper全过；完整输出dynamic accessor warning=0。113文件三次摘要 `500fa06f0ccd82aa945de049b7f93b5a129a25ff419f3bbc750e4cffdd75e4de`，最终文档后重新核对；质量产物已更新，250及旧摘要仅保留历史。二次独立只读复核已通过，无新增必修，record/record问题关闭：复核者沿原锁独立运行正文持久/冲突26例全部通过，原双PSC probe现返回staleRevision且胜者正文保留；新增7例的red1失败/green0失败已核实，113文件摘要一致，工作流14、差异及空白检查通过。源码与文档按授权保存到本地 Git，不推送远端。编辑器、统一命令、格式导入导出、完整记录/资源仓储、保护传播、授权/同步/Outbox、正文历史与生产迁移未接入。存储 WAL 补丁来源、生产选型、规模/断电恢复等未决项继续保留，完整 goal 尚未完成。

### 显式 Debug 存储探索证据

从 `74452bac432bb4ee5c9a0e7fe5028a29715beaac` 干净工作区接续。唯一门禁新增 opt-in `--storage-experiment-scale 10|100|1000`，默认不运行长实验；沿原锁/strict resolved 先验证功能和预构建现有 TaskStoreProcessProbe，再启动每engine/scale的自建子进程。结构化stdin、逐阶段JSONL、stderr/request/manifest均在build；180s是每子进程硬限，超时只kill该Popen、communicate/reap后才清理临时根，30s是同步调用返回后的软预算。2GiB根大小/卷保留8GiB是实验安全限，不是产品容量或SLA。

本轮只做Debug有限探索：固定index生成、参数seed7341不是PRNG；稳定对象数N为一半Task定义/一半record，每对象一正文，Task另有一次执行。每doc6块/1表/2行2列/4cell/2引用，真实seed API调用数=tasks+docs；正文有1/8/64KiB级长尾、中英/Unicode/字面符号，不含真实资源字节、私密/回收/历史/收藏。payloadBytes是整批生成编码输入量，不是超时后已落盘字节。全部逐条调用真实Port，没有bulk或撤销全库校验；seed累计wall还含事件/预算检查，不是单次API纯吞吐。

| 请求稳定对象数 | GRDB真实Port种库累计wall | Core Data真实Port种库累计wall | 该档结果 |
|---|---:|---:|---|
| 10 | 0.01684s | 0.08205s | 两者完成所有既定阶段 |
| 100 | 1.22635s | 6.25123s | 两者完成所有既定阶段 |
| 1000 | 128.40271s，1000/1000 | 最后完整522/1000为179.62868s | GRDB完整；Core Data在180.015s监督器硬限退出-9并回收，后续样本未到达，整体warning |

完整档记录生成/编码、初次新库构造、逐条种库、任务/执行/正文读、changed/noChange/stale、第二连接构造、双写CAS含核对、关闭后重开。读/changed/noChange/stale/reopen各5原始样本；构造与一次双写各1样本。reopen只计构造器，不含随后读取核对，OS页缓存未清理/不称系统冷启动；changed只测固定短正文目标，背景库含长尾。子进程峰值RSS含生成器和测试装配，不是App内存，5样本不推导尾延迟/产品SLA或后端赢家。Core Data1000最后记录tasks261/record261/doc522/API783，下一操作在途不确定，不声称整个请求原子或该档完成。

实核设备Mac16,8、Apple M4 Pro、24GiB、12物理/12逻辑核，无序列号；macOS26.6.2(25G83)、Xcode26.6(17F113)、SDK26.5、Swift6.3.3、Python3.9.6，helper为Debug。各manifest记录公开硬件、源码、架构/OS和原始阶段；电源/热状态未捕获，不清系统缓存。默认功能门禁 `build/areachain-storage-default-quality.json` passed：261实际执行，失败/跳过/未到达0，旧257与4新journal用例回归，未出现storage-experiment阶段；脚本367、类型1正3反、SwiftLint/helper/静态均通过。监督器7、包接线26、工作流检查器129定向通过，包含真实超时kill/reap、日志保留/清理顺序、默认不测/前置失败阻断、部分/非有限样本不得假绿。

journal仅有限兼容实证：两候选默认仍WAL；GRDB显式临时DELETE/FULL验证真实Port/CAS/坏库/rollback及错模式重开拒绝。Core Data DELETE仅internal负向实验，原生日志显示pinned query-generation连接报NSSQLiteErrorDomain14，健康创建误分类corrupt而非WAL契约stale，不能以建库/PRAGMA成功称兼容，也未改pinned算法放行。非WAL避开一个机制不等于整体数据安全，Core Data私有写连接/引擎补丁仍未知。

采样时10/100/1000及默认功能报告绑定同一119文件摘要 `3d64b59693ba65ced8dcf6dabea291d32586215b3003e0ecf218233e973c7465`（包内非生成文件和现6个gate/config源码）；原始samples分别在build/storage-experiments/02834e54-6a29-4b53-975f-c277387f69ab、8bc009b1-71fe-4dc6-a325-17428492a7ff、02cd0304-04b1-4cbf-af3e-bde64bdb4498。完整报告为build/areachain-storage-experiment-quality.json、-100-quality.json、-1000-quality.json；1000保留warning不改绿。修前严格DELETE诊断 `build/areachain-storage-delete-compatibility.log` 是历史拒绝证据，不虚称修前源码与最终相同；最终负向用例/功能/timeout才绑定上述最终源。所有产物不提交。首轮独立复核不通过：CoreData preflight仅核model/metadata，按请求模式写入打开，内部DELETE库关闭后公开default WAL可成功并把原件改成WAL；监督器三档记录本身无必修，1000 warning可信。已窄修：CoreDataCandidate新增SDK SQLite3只读观察（READONLY|NOMUTEX、db_readonly核真、无CREATE/无赋值PRAGMA，finalize/close及时），任何CoreData写打开前比对持久mode；不引GRDB、不读私有表、不推断CoreData内部版本。新增3例双向错模式、live WAL/主WAL及公开模型逻辑保持、原模式重开；修前red有7个失败断言、修后green3/3过，日志build/areachain-coredata-journal-admission-{red,green}.log。修后默认报告build/areachain-journal-admission-quality.json与短10报告build/areachain-journal-admission-smoke-quality.json均passed：264实际执行/0失败跳过未到达、脚本368、类型/SwiftLint/helper通过，两engine10完整。新121文件源摘要 `41e37af8f17f68fa8ac65fca64083043549b5a49ae2b4aab74b64a458d1489dd`，smoke原始artifact为build/storage-experiments/ac7a63ce-c34c-45e5-8bc9-f3570c7f64f1。

证据影响已逐文件核对：相对旧采样源只新增模式观察/3例、改CoreData现有库构造器及窄guard；监督器、生成器、Port/扫描与GRDB测量代码未变。新增只读准入改变CoreData重开路径，旧10/100/1000全部仍是旧3d64源的历史测量，不能标作修后时间基线；未自动重跑长档。新默认功能与短10确认修后机制/行为，1万/10万/Release未执行/未验证，生产目标未完成。二次独立只读复核已通过，无新增必修，CoreData错模式问题关闭：复核者沿原锁运行journal/准入7例全部通过，原DELETE→public WAL probe被拒绝，主文件/WAL、模式及公开模型数据保持，原mode可重开；121文件摘要一致，检查器130、工作流14及差异检查通过，短10原始完整与默认不跑长实验已核。源码/规则文档按授权保存到本地Git，不推送远端。

1万/10万、Release、bulk未执行/未验证，生产选型未完成。后续只评审可证明的扫描优化：根/FK/正文全量验证与外部变化边界、canonical定点查询、同context只读索引复用、revision/generation约束的不可变codec缓存；必须保留active坏根/坏payload、大小写别名、独立PSC CAS与4方向创建反例，不能用永久isHealthy绕校验。本轮不实施这些优化，不改默认或真实库/账号/安全/云，完整goal保持未完成。

### 单次验证父查询优化证据

从 `c115a1f9e56309cd541875b492f20dae7e6433ce` 干净工作区接续，生产源码仅改 LocalData.TaskStoreSchema.validateDocuments：同一SQLite事务pass用单条LEFT JOIN按library+ObjectID且限定taskDescription取父，保留每Doc解码/元数据、父payload/revision、全库pre/post/FK/canonical审计；缺父不drop、record合法无父、重复JOIN结果拒绝。没有跨操作缓存/健康标志，也没有CoreData/codec/模式/Port/Domain/语料/预算/计时或runner改动。

4个真实数据/trace反例覆盖父SELECT从6/JOIN0变0/JOIN1、坏父payload/revision、缺本库父但外库同UUID、重复父view放大不能取首项。red日志 `build/areachain-validation-join-red.log` 有2个计数断言失败，green4/4通过。默认唯一门禁 `build/areachain-validation-join-quality.json` passed：268例逐例执行，失败/跳过/未到达0（原264全部回归，含坏库/并发/Process4/模式准入）；脚本368、类型1正3反、SwiftLint/helper/适用静态通过，Shell无改动skipped。

| 稳定对象N | GRDB真实Port种库wall | Core Data真实Port种库wall | 结果 |
|---|---:|---:|---|
| 10 | 0.016229s | 0.082727s | 两者完整 |
| 100 | 1.120581s | 6.174309s | 两者完整 |
| 1000 | 117.020797s，1000/1000 | 最后完整527/1000为179.711995s | GRDB完整；CoreData自建PID65593在180.014618s硬限kill/reap，后续未到达，整体warning |

所有阶段原始样本/输入/硬件/计数保留在 `build/storage-experiments/e4cc97cf-4ce4-41e4-b22f-dd88a53cc62b`、`9ef06e9f-f19b-48f5-9b01-02dedbd40fef`、`ac3b2c10-153d-45f2-b1ad-454ff18dbd93`，报告 `build/areachain-validation-join-10-quality.json`、`-100-quality.json`、`-1000-quality.json`；同Debug/index数据、5样本和180hard/30soft/2GiB/8GiB，仍无bulk。脚本记录两个临时根均在reap后清理。122源码三次摘要一致 `f771ae826cc405f422e2544073882378d45d8791461308fd70dd6e7b0b9deaef`；旧3d64三档、41e37准入修后10smoke保持原历史，不伪称同源。特别是CoreData旧采样还少一次只读模式准入，重开计时不可无条件直接比较。

查询数减少是确定的机制证据，单轮wall/5样本不是产品SLA或最终后端排名；CoreData没有实施本轮优化，其波动不归因于JOIN。全库扫描/解码成本仍在，1万/10万/Release未执行/未验证，历史CoreData1000预算warning不抹除。独立只读复核已通过，无必修：复核者沿原锁重跑新4例通过，核对JOIN保record/缺父、同库/ID、逐payload/revision及重复结果拒绝，原全库审计不变；122文件摘要一致，默认/三档原始证据对应、工作流14及差异检查通过。源码与文档按授权本地提交，不推送远端；产物不提交，不操作真实库/账号/系统，不关闭WAL/生产选型或性能门槛。

### GRDB临时候选受控写审计实验

从 `7b98150a34d0c513fd52f497c726701bf2b40e11` 接续，仅LocalData调整写审计与入口组织，原两个写helper文件归并到私有ownedQueue所在文件；Port/schema/Domain/默认WAL、CoreData、共用codec、实验语料/计时/预算与runner不变。资格来自封闭连接固定SQL：IMMEDIATE事务内比较同连接data_version/total_changes及完整schema/config，匹配既有审计记录才省完整前审计；首次/变化先full，固定SQL行数和目标后验满足才省完整后审计。事务内stamp在COMMIT成功后仍处queue串行块封存；失败/rollback/关闭清除。借出测试queue能触达native句柄，故永久失去资格；unknown main对象或main/temp trigger完整前后回退，unknown TEMP表/视图和ATTACH拒绝不清理。读不封存，仍做原canonical验证并拒未知namespace。total_changes不覆盖native blob写，不是任意写覆盖/安全授权证明；任意文件/VFS/进程内native注入不在封闭连接证明范围。

新增17例：ControlledWriteAudit7、WriteAuditMechanism5、WriteAuditFallback5。真实native blob不改变total_changes但借出后拒坏payload；外部非目标坏正文、main/temp trigger修改非目标、配置/未知schema、旧read snapshot、提交后外部commit、duplicate/真实DELETE提交busy、重开/关闭、TEMP/ATTACH均有反例。40次受控写只有1次Port内full前审计；controlledPostChecks只数事务内后验，不能称已提交次数，构造/重开验证实际工作另计。初候选272中1个dv断言失败保留 `build/areachain-write-audit-mechanism-quality.json`；定向诊断/no-op probe区分UPDATE调用与实际页提交，最终使用确切异字节提交验证dv，未放宽断言。定向机制/最终日志保留 `build/areachain-audit-dv-diagnostic.log`、`build/areachain-controlled-write-final-diagnostic.log`。

最终默认 `build/areachain-controlled-write-quality.json` passed：285发现/执行、失败/跳过/未到达0，旧268含坏库/并发/Process4/模式准入全部回归；脚本368、1正3反类型、lint/helper及适用静态通过。124源码三次摘要一致 `68b444dc7ed0ca68531c38f30ad9aca9f12cb510ce316d5f1a7267fb43666926`，范围含manifest/resolved、全部包源码/tests/helper与现有门禁源；产物不提交。同源三档报告 `build/areachain-controlled-write-10-quality.json`、`-100-quality.json`、`-1000-quality.json` 与默认同一124源摘要；raw分别为 `build/storage-experiments/fae7c758-3bc6-423b-9fd7-ba5c58b72548`、`02f3b470-19e7-41ab-9a44-05ef75b11fb3`、`d503b276-2758-4219-988c-c3b07d70ace4`。仍为Mac16,8/M4 Pro/24GiB/12核、macOS26.6.2、Debug，同index语料/5样本/180hard/30soft/2GiB/8GiB，无bulk；电源/热状态未采集，不称真正冷磁盘。

| 稳定对象N | GRDB真实Port种库wall | Core Data真实Port种库wall | 结果 |
|---|---:|---:|---|
| 10 | 0.011880s | 0.077505s | 两者完整 |
| 100 | 0.116943s | 6.240982s | 两者完整 |
| 1000 | 1.205993s，1000/1000 | 最后完整529/1000为179.831918s | GRDB完整；CoreData自建PID76273在180.014905s硬限exit -9/reap，后续未到达，整体warning |

1000档GRDB changed/noChange/reopen五样本中位数分别0.000749750/0.000626167/0.155496334s，peak RSS60850176字节；构造/重开仍实际完整验证，不能把仅Port内审计计数当所有工作量。两个临时根均在reap后清理。相对上节JOIN源f771，观察到本次GRDB受控路径种库wall变化，但单轮/5样本不证明稳定加速、产品SLA或最终后端排名；CoreData源码未改，不将其波动归因于本优化。更旧CoreData采样少只读mode准入的差异仍按历史保留，不混同新重开基线。原CoreData1000预算warning不抹除；1万/10万/Release未执行/未验证，WAL系统补丁、生产选型及恢复等门槛未关闭。独立关键路径只读复核已通过，无必修：复核者沿原锁重跑新增17例全部通过，核对BEGIN IMMEDIATE、事务内stamp及COMMIT后仅封存旧dv、借出永久失格、异常/关闭清空、五类操作及noChange、trigger与namespace反例；124源摘要一致，默认285与三档原始产物/helper对应，workflow14及差异检查通过。本单元按授权仅本地提交，不推送；复核不表示整体数据安全或生产定稿，完整goal仍未完成。

### Release与大档存储实验取证

从 `b9018a1b8a2fb49d49698c622dca33cbacc40f0e` 接续，沿唯一门禁增加共享包debug/release、engine/journal/scale显式选择，默认仍Debug且不跑长实验；不改变App构建/QA/发行策略。Release贯穿helper构建、测试发现/执行、模块定位与类型夹具，发现后记录实际helper身份并在测试/实验后复核；保留初始build SHA以解释SwiftPM test list的实际重链接。当前Release构建描述含-O/全模块优化/-enable-testing（`build/areachain-explicit-busy-release-build-settings.json`），属于测试构建。没有新runner、bulk、默认journal/Port/Domain或生产存储改动。

探针改为两遍逐index生成，canonical JSON指纹只证明两遍输入语义身份，实际编码字节另计；每项/样本Foundation临时对象池及时释放，种库完整wall含再生成与对应drain，扣除再生成的数字仅是附加估计。旧源a77的Release1000/WAL峰RSS114475008B（raw `build/storage-experiments/ddec7e43-08be-4869-804c-52979cd8c6ba`），池修2fa同输入/4922255bytes/067a079d…指纹下峰34881536B（`b4e3a928-2df6-4890-be1b-eca7d1a7dfc3`）；这是受限实测，不推导无泄漏或10万内存上界。

旧实验忽略顶层请求busyMilliseconds=3000而实际沿Store默认200。真实ownedQueue只读标量快照确认A/B为200/WAL或DELETE/FULL2/FKtrue；旧1万两mode均在CAS得到saved1/busy1，strict failed且未到reopen，raw `7a4ed1e7-25ba-4b11-a45f-0a5850a095ac`、`cdc7ff64-b4c8-4668-8817-49c64e8dd4eb`保留历史。现明确新GRDB explicitRequest3000V1 profile，所有open含second/reopen绑定原请求并核实际值，业务默认200不变；CoreData标notApplicable，不声称消费或观察该设置。failed结果保PID/请求身份/phase/count/闭合category并exit2，supervisor按failed聚合且不能被后引擎passed覆盖；聚合反例先red后修（`build/areachain-failed-terminal-aggregation-red.log`），没有放宽strict stale guard或外层预算。

最终131源码三次摘要一致 `e14acf30185403c5b56d6fdeca437fc19a0ce118fd069035d5b6ee85ef41ad74`，含manifest/resolved、全部包源码/测试/helper/类型夹具及门禁源码。默认Debug与实际Release均298发现/执行、失败/跳过/未到达0（旧285+Protocol5/ConnectionSettings2/Configuration6）；脚本384、类型1正3反、lint/helper/静态通过。`build/areachain-explicit-busy-debug-quality.json`、`-release-quality.json`记录默认功能；`-debug-10-quality.json`、`-release-10-quality.json`的两引擎短10完整，raw `89db5ec3-99db-4c8f-b575-059cc67265a2`、`202ff4bc-de8e-4c08-a724-44da9d45e167`。实际helper SHA在list后/执行前记录，执行与实验后稳定，初始SHA另存；编译/全功能门禁时间不混入子进程种库wall。

| Release GRDB规模/模式 | 真实Port种库完整wall | 整档结果 |
|---|---:|---|
| 10000/WAL，A/B实际3000 | 9.276685125s，10000/10000 | passed；CAS saved1/stale1，五次reopen完成 |
| 10000/DELETE，A/B实际3000 | 21.489752500s，10000/10000 | passed；CAS saved1/stale1，五次reopen完成 |
| 100000/WAL，A/B实际3000 | 80.691112875s，100000/100000 | failed/casBusy，saved1/busy1；reopen未到达，exit2/147.111278792s |
| 100000/DELETE，A实际3000/B未到 | 124.849891209s，100000/100000 | warning/hardDeadline；停在secondConnectionConstructor且未记录完成，CAS/reopen未到达，180.019297500s自建PID13490 kill/exit-9/reap |

四档报告前缀为 `build/areachain-explicit-busy-release-grdb-`，后缀分别 `wal-10000-quality.json`、`delete-10000-quality.json`、`wal-100000-quality.json`、`delete-100000-quality.json`；raw按同序为 `build/storage-experiments/4afbec8c-6072-47e6-913a-c963ee7f26db`、`5016af39-7101-47d9-9165-ffa408e042e2`、`23efe3b8-3451-45d1-afdb-81a08643cd8b`、`c2a90736-14e5-4cdf-9ec4-b1e3b0429576`，含完整JSONL/请求/stderr/manifest。每N个稳定对象有N正文、N/2事项/执行及N/2记录根、6N块、N表/4N单元/2N引用和1.5N实际seed API调用；1万两mode输入49247525bytes/5453d44e…指纹相同，10万两mode输入492725225bytes/e693c2fe…指纹相同，两遍实际种库身份核对通过。

环境为Mac16,8/M4 Pro/24GiB/12核、macOS26.6.2，工具链/实际配置/链接/helper SHA、余盘与thermal命令输出逐组留存；pmset未提供已记录的thermal/performance/CPU power状态，不推断恒定热/电源条件。5样本、真实Port逐条种库、180hard/30soft/2GiB根/保留8GiB均未改变，无bulk，OS缓存未清空。完整1万峰RSS分别115032064/114966528B；两个10万最后资源检查报告118194176/114311168B，不冒称失败或硬杀时的最终峰。所有临时根均在reap后清理。10万完整工作负载目标未通过，实验硬限不是产品容量或SLA；CoreData大档未执行，旧CoreData1000 warning保留。系统SQLite3.51.0的Apple补丁、WAL、跨模式/跨进程恢复、断电耐久及生产选型门槛未关闭。独立只读复核已通过，无必修：复核者沿原锁在Debug/Release各重跑新增13例全部通过，supervisor17/package31/checker131/workflow14通过；131源摘要一致，八份报告/helper/raw/两遍指纹及实际-O/全模块优化/-enable-testing对应已核。配置绑定、失效、failed聚合与流式记录可信；复核不改变10万未达标结论。本单元按授权仅本地提交，不推送、不纳产物；完整goal仍未完成。

### 构造审计与写入前拒绝的资格复用

从 `4493d4676e0ca2eaba979283b1f4242cb1e42afe` 接续，仅修改 LocalData 的 TemporaryTaskStore/WriteAuditState 与包内测试。writer 构造器在自己的 IMMEDIATE 事务完成原有 prepare/完整验证，捕获事务内 stamp，COMMIT 成功后封存；已有库的独立只读准入仍实际验证，不借用其 data_version。审计计数分别记录只读准入、writer 初始验证和后续 Port 全审计，不能把 Port 计数为0说成构造器没有扫描。默认 WAL、业务 busy200、schema、Port/Domain、CoreData、codec、语料、计时、runner与预算均未改。

定义替换、执行应用及正文应用仅在私有标记的 DML 前 missing/stale 拒绝处，且前后 stamp 完全一致、连接仍符合封闭资格时允许空事务 COMMIT；成功后保留资格并向调用者抛回原语义错误。COMMIT 失败优先抛真实错误并失效；SQL 后同错误码、Domain 错误、借出连接、未知对象/配置、trigger、关闭及外部提交仍走原有校验/失效规则。SQLAuditTrace 只在内部显式测试注入时记录有界语句，不启用公开参数展开或默认产品日志。

新增 ValidatedRejectionAudit3、Boundary6、Close1、Trace1，共11例；覆盖三入口的原错误及状态保留、外部坏非目标正文、借出永久失格、SQL后拒绝回滚、未知对象/配置、Domain错误、BEGIN等待中关闭，以及只读准入/writer各实际扫描一次而连续stale不重复全图查询。Debug 与 Release 报告为 `build/areachain-audit-reuse-debug-quality.json`、`-release-quality.json`，两者309发现/执行、失败/跳过/未到达0，脚本384、类型1正3反、lint/helper及适用静态通过。135源码三次摘要均为 `4a13825d54c9b5e33af33c8449122a650546af4260245c83ac7426e06ff4f905`，包含全部包源码/测试/锁文件及门禁源码；下列四档与其同源，helper身份及运行前后源码核对通过，产物不提交。

| Release GRDB规模/模式 | 真实Port种库完整wall | 整档结果 |
|---|---:|---|
| 10000/WAL | 8.232554708s，10000/10000 | passed；CAS saved1/stale1，重开5/5 |
| 10000/DELETE | 11.485493375s，10000/10000 | passed；CAS saved1/stale1，重开5/5 |
| 100000/WAL | 89.023869083s，100000/100000 | warning/hardDeadline；CAS saved1/stale1，重开仅3/5，第4次在途；180.017181750s，PID14229 exit-9/reap |
| 100000/DELETE | 124.872917708s，100000/100000 | warning/hardDeadline；第二连接与CAS完成，saved1/stale1；重开0/5，第1次在途；180.022947000s，PID16788 exit-9/reap |

四档报告前缀为 `build/areachain-audit-reuse-release-grdb-`，后缀依次为 `wal-10000-quality.json`、`delete-10000-quality.json`、`wal-100000-quality.json`、`delete-100000-quality.json`；raw依次为 `build/storage-experiments/4cda8697-17f5-4fa7-8786-d761c31e713e`、`09cc8c21-6c32-44b0-acb7-10760a8335eb`、`7921f739-7af1-4eb3-b329-0aab5d0ec533`、`6e8c261c-9dd4-4f1d-a735-1c8822664d98`，保留request/JSONL/stderr/manifest，四个临时根均在reap后清理。命令沿同一入口，例如 `python3 -B scripts/quality_gate.py --profile swift --package-configuration release --storage-experiment-scale 100000 --storage-experiment-engine grdb --storage-experiment-journal delete --format json`；未增加重试、bulk或放宽参数。

环境仍为 Mac16,8/M4 Pro/24GiB/12核、macOS26.6.2、Xcode26.6/Swift6.3.3，Release测试构建而非发行App；各档保留工具链/helper/链接记录。沿用 explicitRequest3000V1，A/B实际busy3000、FULL2/FKtrue及请求模式均已核对；同index两遍语料、1万49247525bytes/5453d44e…和10万492725225bytes/e693c2fe…身份一致；每N对象仍有N正文、N/2事项/执行和N/2记录根、6N块、N表/4N单元/2N引用及1.5N seed API。180hard/30soft/2GiB根/保留8GiB未改，OS缓存未清空，pmset没有提供已记录的热/电源状态。完整1万峰RSS为114098176/114753536B；两个10万末条资源观测为836042752/834617344B，来自在途重开前记录，不称被杀时最终峰或独立App内存。

独立代码关键路径只读复核通过，无阻断问题，逐135源SHA与报告对应已核实；复核仍保留限制：trace专测没有覆盖带正文写入的语句路径，空COMMIT的物理IO失败未注入，COMMIT附近关闭的全部调度及main/TEMP trigger下DML前stale未逐点专测，现有代码与回滚证据不能冒称这些运行分支全部验收。旧10万WAL casBusy/DELETE硬限、CoreData1000 warning及旧测量均保留；本轮10万完整工作负载仍未通过，不选定生产后端或关闭系统SQLite补丁、WAL/跨模式恢复、断电耐久、安全与同步门槛。App/真实资料库/钥匙串/云均未接入，不安装、不推送、不发布，完整goal尚未完成。

### 事项聚合与本地请求结果证据

2026-11-14 从 `e1133a2b201b3d692042dbbe5ac0629e8bffd0ba` 接续。新增 ApplicationCore 的 `TaskAggregatePersistencePort`、聚合值与窄领域准备，LocalData 实现一致详情、每页独立一致的有界 keyset 列表（1…200）、一次性事项定义/明确执行/初始说明的原子创建、标题与正文双 CAS 原子编辑及单执行完成/重开。正文继续用 ContentDocument/DocumentEdit，状态继续用 TaskOccurrence.applying；旧 Task/Document Port 的独立写语义与 CoreData 实现没有被冒充为聚合事务。

`LocalTaskRequest` 使用既有 CommitRequestRef/CommitOutcome，同一库内请求输入、必要基线、结果与业务状态在同一 IMMEDIATE 事务保存。请求输入确定性编码并按 UTF-8 字面绑定；公开聚合/标题编辑相等性也区分组合字符形式。同身份同输入返回原 committed/noChange 结果，目标后来变更也不重做；错载荷拒绝，COMMIT 阶段不能确定结果时返回 indeterminate，沿原身份 resolve，不另造成功或普通失败。历史记录按原基线重新核对领域结果，而非重放到当前对象。请求载荷含合成正文，仅限临时库，不作为普通日志或生产保护格式。

GRDB 仅新建 schema3，新增 task_requests 表及其完整准入/审计；旧 schema2 只读拒绝并保留原件，不做迁移。CoreData 仍为原 schema2，只支持旧 Task/Document Port，未实现新聚合端口。聚合提交完整前后审计，不借用旧单对象固定行数快速资格；ownedQueue/audit 保持 private，公开入口位于同文件扩展（432行），借出 queue 仍永久失去受控资格。具体边界与复用入口见[架构](architecture.md#事项聚合与本地请求结果)、[组件目录](component-catalog.md#共享纯值契约与包验证)。

本轮沿 `quality_gate.py` 既有 `swift_package_gate.run_checks` 委派执行包阶段，使用原 build/.build.lock、同 build/AreaChainCore、strict resolved、Debug；未新增执行器，也未据此宣称整次 App 混合门禁通过。真实发现/逐例执行328例，失败/跳过/未到达0，新增 Lifecycle5、Failure6、Concurrency3、Integrity5 共19例；旧309全部回归，类型1正3反与 helper执行前后身份通过。148文件源码三次摘要一致为 `734e8bcf835618f1fcecdd8f2b93ad575d4d20a8212da0321750dfe5697276b3`，范围取报告 sourceFiles（全部包非生成文件和六个门禁/配置来源）；137个 Swift 源文件的包静态扫描是另一范围，SwiftLint、安全与注释检查均通过。产物 `build/areachain-task-aggregate-package.json` 及同名前缀 stdout/stderr、`build/areachain-task-aggregate-static.json` 不进入 Git。前两轮测试编译失败均为0执行，整改后上述最终证据才有效。

新增实际场景覆盖两连接同请求仅一次提交、独立请求竞争双 CAS、定义或正文单边过期、正文/结果写入失败整组回滚、错库/错载荷/坏历史拒绝、旧格式保留、noChange 后目标变化仍返回原结果、连接关闭重开及反馈丢失后 resolve。独立最终只读复核通过，无必修，148源摘要与报告对应。连接重开不等于进程崩溃，DELETE 模式 COMMIT busy 不等于物理 I/O 故障；分页尚未专测另一连接在页内/页间变化，跨页不承诺冻结。新聚合操作尚无独立 SIGKILL/断电、Release/规模、生产授权/加密、Outbox、同步或多平台证据；旧探针/实验不能转作这些新路径的证明。App/工程/交互式QA 接入仍在独立未提交单元中，未完成运行验收；本包及相关文档按授权作为当前本地提交单元保存，实际身份以 HEAD 核对；不安装、不推送、不发布。

目标解析器公开适配与原生链路保留为同一未提交单元：仅公开既有 CommandTargetResolver 的类型、init/resolve，算法不改；返回候选仍须 FrozenOccurrenceSelection.freeze、真实来源覆盖与动作单目标校验，再交真实提交入口，不是授权。普通 import 的4例及 Valid 跨模块编译夹具覆盖 quoted/context/occ:/id:区分、错库不回退及候选后续校验。沿既有包阶段实际332发现/执行、失败/跳过/未到达0，类型1正3反/helper通过；149源三次SHA为 `88ba193f3286012f9369bb64f4ae16ce5cacf6735a63acda135b3d72870fb33c`，产物 `build/areachain-public-target-package.json` 及同前缀stdout/stderr，138个Swift源的静态检查通过（`build/areachain-public-target-static.json`）。这不证明原生四项修复或交互验收已通过，公开适配独立复核另行核对，产物不提交。

### 显式交互QA事项链路与原生验收

2026-11-14 从 `161dfb80fd991b2846b1ba3d31b040fe2a3ec6f7` 接续，现有“全部事项”接真实临时聚合端口；按钮与中英文完整命令共用 CoreTaskAction/Session，请求原身份、每事项草稿与双CAS基线集中保留，恢复只清对应已提交输入，正常退出保护唯一草稿。公共 parser/binder/目标 resolver 保留引号和上下文/引用语义，不把保留前缀错绑为标题。该历史基线当时只含一次性事项创建、已加载列表/编辑、普通完成/重开及核对/同请求重试，正文仅空/单段；后续结构正文与记录原生证据见[当前单元](#记录与事项共用正文的原生验收)。不是96动作、持久整组或生产存储替换。

构建身份、签名Info模式与QA标识分清生产、XCTest、交互三分支；交互产物仅 sandbox/get-task-allow，测试host精确Xcode例外不能转入交互。显式描述在QA进程实际系统临时目录独占创建；错拼/额外参数、错库/路径/模式、既存根与symlink均拒绝，不回退日用依赖。普通构建受既有个人development profiles缺失阻断，未修改签名、申请权限或安装；独立QA构建与最终身份核验实际通过。技术入口见[架构](architecture.md#原生事项的显式-qa-装配)、[签名说明](signing.md#验签门禁)。

包公开适配332例沿原锁通过（149源SHA `88ba193f3286012f9369bb64f4ae16ce5cacf6735a63acda135b3d72870fb33c`）；`CoreTaskSessionTests`9例与启动两套8例实际17/17 passed，0fail/skip，覆盖切对象/拒绝后的草稿、完整命令编辑另一对象、保留前缀/错库、反馈丢失resolve与同请求retry、后续UTF8输入及正常退出保护。产物为 `build/areachain-task-command-draft-qa.log` 与对应 xcresult；初轮测试编译/宏诊断保留，不能以旧0执行当通过。

原生补验 `CoreTaskNativeRenderingTests`4参数实例各查正常/最小尺寸（8状态），限本宿主标题子树/按钮角色核中英文、边界与主题；`CoreTaskNativeInputTests`末轮2/2 passed，验证真实新页标题Return/正文⌘Return的程序化markedText防提交、稳定后单次明确原生替换的undo恢复插入前正文及绑定、redo新文、最后一次保存。源码没有生产undo分组改动；`areachain-task-native-input-undo/transaction/grouped-qa.log`三份更强自动分组预期失败保留，末轮 `-insertion-qa.log`不证明整段IME自动分组或真人输入。渲染最终日志 `build/areachain-task-native-rendering-scoped-qa.log`；两张真实同Root测试宿主PNG已导出并实际查看，索引为 `build/native-task-evidence/rendering/manifest.json`，不冒充CUA截图导出。

真实CUA在同一合成描述实际按钮新建、双字段编辑/⌘Return、中英多行粘贴回读、普通完成→命令重开、命令新建及A/B切换保留草稿。自建SQLite PID37632仅锁该临时库，busy失败时原文/原请求保留，精确rollback/close后exit0；核对未记录→重试成功，仅一条新事项。另分别操作连接关闭重开、⌘W窗口关闭再开（PID37211仍存活），未提交命令⌘Q有可恢复反馈；清空后正常退出37211，以原描述启动39171并回读三事项，之后39171亦正常退出。描述与日志见 `build/areachain-interactive-session.json` 及同前缀日志，资料库保留；未强杀、不碰日用数据。

环境为Mac16,8/M4 Pro/24GiB、macOS26.6.2、Xcode26.6/Swift6.3.3。实际交互运行前后1314个Git可见相关源SHA一致，随后仅新增/修改验证测试与文档；390脚本及适用静态已过，唯一既有未改 ContentQueryParser.swift:14 长行warning保留，最终差异/静态以本单元收尾证据核对。真人IME、强杀/断电、三代系统、生产profiles/真实库/安全同步恢复、生产升级与整体验收仍未通过；不安装、不推送、不发布。

2026-11-14 用户明确“先做完，后续再优化”：继续完成完整功能与互联，不追加可选视觉或交互打磨；数据丢失、误操作及功能不可用仍必须修复和验证。该前单元的跨页命令限制已由下节解除，普通搜索与完整功能范围仍另行推进，不删除完整命令或整组要求。

### 跨分页命令的权威目标查询

本单元从 `719af12d970ece7d00b394002b29ba989d4306f1` 接续，包实现与App定向适配均已实际验证。ApplicationCore 的 TaskTargetLookup/CommandTargetSelection 与共用 classify 保留既有 quoted/ref/context 语义；聚合 Port 新增必需 readTarget，返回真实聚合及修订。LocalData 同一 read 事务完成准入、显式定位或全库名称歧义判定、定义执行唯一性及聚合组装；复用既有解码和 String==，不改 schema3/索引/private队列或降准入，不把逐页数据当完整快照，也不静默选首项。编辑继续原定义/正文双 CAS，状态只依赖原执行 CAS；CoreData 不支持此聚合端口，不回退 UI 列表。具体入口见[架构](architecture.md#事项聚合与本地请求结果)与[组件目录](component-catalog.md#共享纯值契约与包验证)。

沿既有 swift_package_gate.run_checks、原 build/.build.lock、同 scratch/strict resolved、Debug 实际345发现/逐例执行，失败/跳过/未到达0；新增 Lookup9/Concurrency4 共13例，覆盖第201个未加载目标、跨页同名、0/多执行、Unicode规范等价/大小写、quoted/context/ref、错库/坏记录、两个WAL连接在读取中改标题正文或插同名仍单快照，以及随后CAS拒绝/无关字段不扩大状态依赖。公开Valid及3错型、helper前后身份通过，154源三次SHA一致为 `d6b43ea30f576aa446aa1cea914ee586acd180efcef9ffb40a5135cfe512f5e9`；报告 `build/areachain-authoritative-target-package.json` 及同前缀stdout/stderr保留完整命令/逐例结果/源列表。包strict SwiftLint、本次8个Swift源的安全/注释/差异检查通过，见 `build/areachain-authoritative-target-static.json`，不把8文件扫描与154文件身份范围混用。包侧独立最终复核通过，无剩余必修；未重跑性能/Release/真实库或安全同步，不给全单元提前通过，产物不提交。

App绑定与execute直接携权威snapshot，不再从UI items找目标；上下文先Domain freeze/作用域/单目标校验，definition候选由后端核全部执行，返回执行身份仍须等于冻结身份，不把旧A静默换成新B。按钮editor继续旧草稿双CAS基线，原请求retry不重查/重造输入。

`CoreTaskAuthoritativeCommandTests`8新例与`CoreTaskSessionTests`9例实际17/17 passed、0fail/skip。仅加载201项的首100，完整命令仍按名称/occ:/id:编辑、完成、重开排序第101/201项；还覆盖跨页同名、上下文库/基数/同身份新版本、定义隐藏多执行、真实移除A后唯一B与混合候选拒绝、权威读后编辑CAS、状态不增定义/正文CAS、旧草稿与原请求恢复。产物为`build/areachain-authoritative-app-fixture-qa.log`及`Test-AreaChain-2026.11.14_13-51-09-+0800.xcresult`。首轮43081测试错误调用不存在的拆分Port方法导致编译失败、0执行，修为真实createTask产生合法编码行后才取得最终结果；原记录保留。

App/包关键路径最终独立复核通过，无剩余代码必修。本单元不改布局/焦点/签名或schema，未机械重复旧截图、输入、脚本及CUA；按影响补静态/文档与最终源核对。普通搜索索引、持久整组、循环/富正文UI、生产授权/存储/同步、Release和大规模新路径证据仍未取得。不安装、不推送、不发布，完整goal仍未完成。

### 记录聚合与共用正文包证据

从 `ee66cdd3d47b769504a957b0eedba21123146409` 接续。Domain新增RecordMetadata（可空独立标题、必有CivilDate、创建/修改Instant及保护意图），正文继续ContentDocument/DocumentEdit；摘要只展示，日期/时间在准备入口冻结，noChange/重放保留修改时刻，创建时刻不可编辑，默认列表不改为修改时间排序。RecordPersistencePort提供原子创建/元数据正文双CAS编辑、同读事务列表详情/权威目标及请求恢复；schema4在一个IMMEDIATE事务写根/metadata/body/结果，task与record共用requests，PK library/invocation/request不含kind，跨kind commit/resolve均明确mismatch。旧GRDB DocumentPort record创建/修改一律metadataRequired，不猜元数据；真实schema3合成库只读拒绝保留主/WAL/逻辑内容，不迁真库。CoreData保留原2旧正文对照，不实现Record/聚合/ObjectDoc新端口。

共用正文保稳定BlockID、表格行列及出现关系；replaceReference显式换目标保原RelationID/source，定位与反链沿既有对象+current/fixed语义。readLocation的块/格参数只作显式导航，不暗造持久目标位置字段；fixed旧版本不可得则拒绝，缺位置不跳邻块，backlinks只计当前documents而非requests历史。普通合成范围同时拒绝private旧值/提议，Record/ObjectDoc读也拒私密，不造授权、钥匙或已经加密的声明。包提交时App共用编辑器/记录链路尚在独立单元中；后续原生证据见下节。本页已确认的同对象脏草稿策略不等于存储层草稿锁。

最终沿既有包run_checks、原build/.build.lock、同scratch/strict resolved执行365例，失败/跳过/未到达0；新增RecordAggregate5、IdentityAndFailure6、DocumentObject3、RecordConcurrency3、RecordResultVerification3，共20例。覆盖创建/结构及元数据往返、同请求恢复、noChange时刻、双CAS、全局跨kind竞争/错类型resolve、写入各点回滚、schema3保留、private拒绝、当前反链/版本定位，以及Probe实际回执错误。175源三次SHA为 `93f6b0794e5bf72647dfe6f72a6fa693a1f08043836a068ec83415b473212335`，类型1正3反/helper核身份通过，报告 `build/areachain-record-receipt-package.json` 及同前缀stdout/stderr。Probe must先有定向14例通过（新3反例及原协议/配置），见 `build/areachain-record-probe-guard-targeted.json`；实际request、完整snapshot与changed/noChange均核对后才复用等价Domain结果，create也核真实输出，未新增Domain构造权限或产品API。独立最终只读复核通过，无剩余must；strict SwiftLint、本次53个Swift源的安全/注释/差异检查通过，见 `build/areachain-record-receipt-static.json`；最终文档workflow14通过，见 `build/areachain-record-doc-workflow.json`，不混淆53扫描与175身份范围。

首轮362例实际6失败（9断言，2unexpected）保留于 `build/areachain-record-package-first.json`，原因为旧record fixture已转聚合而不再测试原controlledWrite与测试helper吞throw；修为真实TaskDescription旧写路径及正确throw传播，不降低计数/准入、不删断言，独立复核已核。修后362源d156报告保留历史；Probe后来发现忽略真实回执的must，修复后以上93f6/365才是当前最终包证据。Record未知结果仅真实注入DELETE COMMIT busy并resolve；旧unknown-config测试只证明旧controlledWrite回退，不能当新Record物理/配置故障已验。Probe显式迁移元数据/冻结提议，CoreData只保旧文档路径；本单元未跑新规模/Release/完整性能实验，不转移旧性能或两候选等价结论，也不覆盖安全恢复/多平台/App全链缺口。产物不提交，不安装、不推送、不发布。

### 记录与事项共用正文的原生验收

从包提交 `4d9974c24ee49d00737fe9b8d75d39bee71bd497` 接续。现有“全部事项”和“灵感手记”在同一显式QA装配中分别消费Task/Record聚合，复用CoreDocumentEditorSession/Operations/Editor/TableEditor，没有第二正文模型或单段副本。块、移动、基础表格行列/格及对象引用使用稳定身份与Domain DocumentEdit；42个QA动作由同一registry/声明供按钮、完整中英命令、帮助和准备式补全使用，不是96项生产动作迁移。记录标题可空、归属日必有，今日/时刻在prepare冻结，私密明确不支持。

同对象dirty拒正文/争同字段编辑命令，先保存或明确放弃；其它对象、读取导航与事项状态不挡。未知创建可按本机原pending身份核对/重试，不先要求对象落库；卡片从冻结请求投影标题/日及可得文字摘要。同文重输用输入代次区分，旧ACK不清新意图；creator待定只保一个编辑owner。正文ACK核完整冻结submission与Domain重算文档，保后续尾部及undo/redo。current/fixed、精确块/格与当前反链共用只读端口，固定旧版不可得不回退最新，定义多执行不选首项。

表格、行、列显示从 1 开始的编号，表格编号只计表格块。原编辑动作支持同份正文快照中用序号定位，存储仍以稳定 ID 和正文修订校验提交；未知回执按原请求恢复。显式 `--draft` 在草稿当前顺序内定位。用法见[基础表格](usage.md#隔离-qa-中的基础表格)。

序号命令初版隔离 QA 前台 51 方法、67 实例，后台渲染 1 方法、4 实例，均无失败或跳过。两种正文在普通合成库内通过改格、行列增删移动、关闭重开、旧 ID 兼容、冲突与同请求重试；原生搜索框 Return 直接写入第 2 张表格。原生编号检查涵盖双宿主、中英、浅深色与正常/最小窗共 16 状态。初版报告为 `build/table-indices-final-front-summary.json`、`build/table-indices-final-render-summary.json`，执行前后 1720 份构建输入的清单摘要均为 `a13ebb44b1917c7b8f5688e695a724a9225f625613ad368a43c10cd2cf522a16`。

独立复核发现，已保存的请求丢回执、外部重排之后，历史回执可能使干净编辑器恢复旧顺序。补修沿原身份确认请求及其草稿前缀，包括 noChange，再读取权威当前正文以同步干净编辑器。仍有本地修改的草稿继续使用原基线。当前读取失败时保留已确认的保存结果并显示刷新失败。

补修的定向验证覆盖 62 方法、85 个不同实例。恢复、草稿、时序与普通合成资料库等七个套件共 76 实例，含表格命令 28 实例及实际加载的双语失败反馈。另一套权威事项命令首次有三个旧合成夹具报 `.corruptRecord`，独立基线 `6968882` 复现同三例。夹具补齐执行修订登记后，原套件 9 例全过，生产校验与原断言保留。见 `build/table-recovery-confirmed-summary.json`、`build/table-recovery-baseline-authoritative-summary.json`、`build/table-recovery-fixture-summary.json`。两次修复构建的 1720 份输入仅该测试夹具不同。普通 development 缺应用和扩展描述文件；独立 local Debug 同源应用分支编译验签通过，见 `build/table-recovery-local-debug.json`。

| 证据 | 实际范围 |
|---|---|
| 包基线 | 365实际通过、175源93f6与类型/helper沿上节保持，未重复或借旧结果声称新App通过 |
| 共用草稿前置 | CoreDocumentEditorSessionTests8方法/12参数实例实际通过，完整ACK/尾部撤销/空批3项review缺口关闭；之后该会话/测试源码未改 |
| 原生服务联合 | `build/areachain-record-workspace-joint-result.json`：38方法/42实际实例，0fail/skip。是下述ACK修复前的联合源；初轮2012/22657为编译失败0执行，87717有1个旧Task策略期望失败，日志均保留。旧测试先固定A脏稿拒绝/无写入，再用B验证原请求重试，不删旧CAS目的 |
| CUA后修复 | 真实命令已保存Table但clean editor未刷新，原失败留在 `build/areachain-record-cua-observed-failure.json`。修后32923四服务Suite34方法/36实例实际通过、0fail/skip；包含双owner即时/真实noChange回执、晚到dirty保同pointer/旧CAS、A pending不留下B孤儿submission、执行B明确open读B。见 `build/areachain-record-ack-refresh-targeted-result.json`，不把前42当后修全源结果 |
| 原生布局/输入 | `areachain-record-current-list-rendering-result.json`：4语言/主题参数实例，每例查task/record与正常/最小窗，共16状态；输入报告同前缀 `-input-result.json` 为task/record两实例，程序化markedText期间⌘Return不提交、单次明确插入undo/redo与绑定同步、各一次保存。这两份在上述6源修复之前，不声称后修整套重跑；共享控件/视觉未变，后修另有服务与CUA。两张真实宿主PNG导出于 `build/native-record-evidence/current-list/manifest.json`，均已实际view_image，不冒充CUA本地截图 |
| 静态与脚本 | `build/areachain-record-native-static-final.json`：37 changed Swift严格lint、安全/注释/差异/性能契约及workflow14通过，1411输入执行前后61d7摘要一致；之后仅本次文档更新，App源未再变。35个脚本/Config/lint输入与旧390证据逐字节一致，独立静态阶段复用旧390；随后默认静态文档门禁自身又实际执行390例并通过（8.857秒）。旧stable/workflow-observed失败与既有未改全仓长行warning保留，最终文档门禁另核 |

最新interactive产物（88996）验明独立身份/模式、签名及仅sandbox/get-task-allow；1277实际App/测试/产品依赖在构建后与CUA后无漂移，见 `build/areachain-record-ack-refresh-interactive-identity.json`、`build/areachain-record-native-cua.json`。包Tests/Probe不作App依赖混入该范围，另由包175源/365覆盖；无改门禁缩范围。所有构建/测试沿原锁串行。

CUA沿原schema4显式合成会话5E237A21执行：打开clean editor后用完整命令新增“Fresh record ACK 71209”/“Fresh task ACK 71209”，未重开就即时出现，preview/返回仍一致；Record格文字经按钮增行列成3×3、UI及draft-save保存，dirty覆盖命令拒绝而输入保留，读取/返回未丢稿。Task↔Record引用与各1条当前反链可真实定位；fixed保存后改目标，点击明确不可用且不跳新头，改回current可读新正文。窗口关闭/恢复仍同PID；显式task reconnect后同库权威回读通过；71209正常退出，再以同描述重启72307，正文/格/结构/引用均保留，最终正常退出。另实测UI title-only记录：非法日期失败保输入且未新增，清日期按今日创建后列表2条。CUA两部分均按工具completion_summary收尾，未强杀或换库绕过原触发。

尚未访问的引用在重启后可暂显示 `↗`，点击按真实身份定位，命名显示后续优化；普通搜索仅当前已加载列表。真人IME、整段IME自动undo分组、强杀/断电、三代OS、生产profiles/真实普通或私密库、密钥/云/安装、完整事项/整组与整体验收仍未通过。当前是本机合成QA链路，不是生产替换；包、早期原生、后修与CUA证据分别保留，不推送、不安装、不发布。后续继续完整功能与互联，不追加可选视觉打磨。

### 指定归属日的记录查询

原记录页和 `record list --day YYYY-MM-DD` 共用显式日期查询，省略日期恢复全部。按持久元数据的 CivilDate 精确比较。日期筛选以同库完整范围开始，沿创建时刻和对象 ID 分页，引用选择器独立继续使用全部记录。失效的日期游标要求刷新，切换范围保已打开编辑器、未保存输入和原请求。查询能定位域模型中合法的历史日期；原保存和事项日期输入校验继续沿既有规则。用法见[按归属日查看记录](usage.md#隔离-qa-中按归属日查看记录)。

共享包 559 实际用例、编译类型反例、源码摘要 e665df64 均通过。App 隔离 QA 前台 41 方法、65 实例，后台渲染 1 方法、4 实例，均无失败或跳过。前台包含正常浅色与最小深色下的中英文日期输入 Return、实际异日引用按钮和命令恢复全部。原数据层、分页、恢复及两种空态有真实普通合成库回归。见 `build/record-day-gate-first.json` 的包阶段、`build/record-day-final-front-summary.json`、`build/record-day-final-render-summary.json` 和 `build/record-day-attachments/manifest.json`。首轮 App 的旧帮助计数断言在新增动作后失败，更新后通过。常规 development 签名仍缺应用和扩展描述文件；同应用源码的独立 local Debug 编译验签通过，见 `build/record-day-local-debug.json`。

前后台与 local Debug 的 1723 份输入摘要为 `4cbab5685e443b5144537de368b84201a7f023062392ebe672fba64bcd8a55b3`。后来仅增加 `CoreRecordWorkspaceTests` 的刷新和更多 `scope` 帮助断言，同套件重跑 12 方法、14 实例全过。终版清单摘要 `28a1d66b500884fcc7fc311d32301e863b823c9fcd6096a7066e4c56e20ded83`，见 `build/record-day-final-help-summary.json`。

一次 macOS 26.6.2 arm64 隔离 Debug 观察中，库有 226 条合成记录，125 条归属日匹配，全部记录首 100 条均为异日。已读一次全部记录首屏后，从提交日期命令到发布首 100 条约 43.37 毫秒，加载余 25 条约 29.46 毫秒。时长包括既有全库准入审计和同步应用层处理，未建立日用性能预算。

### 当前资料库搜索包证据

从 `4659cd7b47b2e5124c00e6168c1c9194304b81f4` 干净基线接续。ContentSearchPort在临时GRDB同一次read事务完成原准入与当前库Task definition/Record自身文字扫描，按ObjectRef合并标题/块/表格命中；不读某次执行、不展开引用目标或引用环、不搜原始JSON。标题与正文携各自真实修订，合法无说明任务的正文版本/打开位置为nil，不写库补正文或伪造版本。快照已物化，cursor绑定library/原始query/locale/snapshot ID；打开在新权威读中核版本及原位置，失效重查不跳邻块。匹配固定query locale并忽略case/diacritic，保留全半角差异；不宣称跨OS完全等价旧localizedStandardContains。详见[架构](architecture.md#当前资料库自身文字搜索)。

本单元精确13包路径：ApplicationCore 的 ContentSearchContracts.swift/ContentSearchMatching.swift；LocalData 的 ContentSearchReads.swift/TemporaryTaskStore.swift/TaskStoreSchema.swift/RecordStoreValidation.swift/LocalRequestLedger.swift/TaskStoreErrorMapping.swift；AreaChainCoreTests 的 ContentSearchExamples.swift/ContentSearchTests.swift/ContentSearchValidityTests.swift/ContentSearchConcurrencyTests.swift 及 CompileFixtures/Valid.swift.fixture。完整路径与逐SHA保存在 `build/areachain-content-search-static.json`。无schema/FTS/索引变化，不写根/正文/requests/标签，ownedQueue/audit仍private；普通临时合成范围拒错库、坏记录及private，CoreData2不实现新端口。

既有run_checks沿原build/.build.lock、同scratch、strict resolved、Debug实际发现/执行377，失败/跳过/未到达0；新Search5/Validity5/Concurrency2共12方法，覆盖201未加载对象、metadata-only、多执行一个对象、表格/多块位置、中文英文/Unicode、引用环不展开、两WAL连接读中变化与页间冻结、错query/snapshot/scope、版本位置失效、预算/取消及损坏/私密拒绝。Valid1正3反及helper身份通过，182源三次SHA为 `eb42b72df38b89728d09580a3778f228e8afdbac2e3456f715146fdc65917287`，报告 `build/areachain-content-search-package.json` 及同前缀stdout/stderr保留逐例与完整源清单。定向修后12/12见 `build/areachain-content-search-targeted-fixed.json`；strict SwiftLint/安全/注释见上述static，workflow见 `build/areachain-content-search-doc-workflow.stdout.log`，差异检查通过。包侧最终独立只读复核无剩余must，App前置修复与原生证据在后续小节独立解释。

首次定向12实执11过1失败保留于 `build/areachain-content-search-targeted.json`；定位单例保留 `build/areachain-content-search-matching-diagnostic.json`，未覆盖原red。Foundation诊断 `build/areachain-content-search-locale-diagnostic.json` 确认系统/query同为en_CN：“ＡＢＣ”查“abc”，旧API=false，含widthInsensitive显式选项=true，去该选项=false；修产品误扩匹配并保留旧语料对照，而非删断言。预算达到为partial、取消为cancelled，均不冒充完整空结果；协作取消覆盖逐行准入/对象/块格/结束边界，不能硬中断单次SQL或单文档解码，预算不绕准入。没有搜索性能/规模预算、FTS、资源/收藏或跨OS验收；包取证时App仍在修前置must；后续原生证据单列下节，不把包通过替代App验收。未安装或发布。

### 当前资料库搜索的原生验收

同一QA工作台新增CoreSearchSession/CoreSearchAction及一个嵌入原内容槽的ResultsView，没有独立搜索窗口、旧tab过滤叠加或第二匹配规则。Port同步读取在detached worker，120ms输入合并；新输入/清空/命令/换scope失效旧job。UI渲染时冻结context/snapshot与明确位置，旧q1回调不取消q2，同当前快照的新无效open才取消旧open。UI next/open/clear不能消费其它新命令；完整search控制与content.close只按自己的原文+代次恢复查询。原页草稿、旧CAS及pending不被检索重置。

| 证据 | 实际范围 |
|---|---|
| 包 | 上节377/182源eb42与类型/helper保持，本App阶段未重复跑包；13包路径与App共同收尾 |
| 服务与渲染 | 47830见 `build/areachain-content-search-native-grouped-result.json`：13方法/20实例，0fail/skip（Session7方法9实例、Action5方法7实例、渲染1方法4参数）。渲染每例两尺寸且查结果/metadata-only，共16状态；全库标题不暗示旧页过滤，无正文Task不造Doc/执行 |
| 输入 | 20440见 `build/areachain-content-search-native-input-result.json`：1实例通过，真实搜索框程序化markedText Return不执行创建，普通文字查询Task+Record，随后完整record命令走原动作链。不是人为真实IME证明 |
| 深定位后修 | 原CUA在8段后表格首次打开仍scroll=0，失败见 `build/areachain-content-search-cua-location-observed-failure.json`。改为只读选中位置的局部原生锚，几何/extent就绪且真实visibleRect满足才完成；frame与converted目标rect去重，无固定sleep/timer或全窗口scroll猜测。46968见 `build/areachain-content-search-location-current-result.json`：task/record两实例通过，先无定位证明12×6末格在外、卸载后首次打开验真实内外clip与两轴offset；滚离不回拉，新明确导航可再显露，返回保query |
| 身份与静态 | 前20+1为1288源，定位修后为1290源，两轮分别前后无漂移，不混称同次全量。最新interactive18995经独立ID/Info/签名及仅sandbox/get-task-allow核验，见 `build/areachain-content-search-location-interactive-identity.json`；后修静态1436源e18a47摘要前后一致，workflow14/33 changed Swift严格lint/security/comment/diff/performance通过，见 `build/areachain-content-search-location-static-final.json`。35脚本/Config/lint输入与既有390逐SHA相同，明确复用、未重跑；后续仅最终文档更新 |

服务用真实临时Store与受控晚到屏障覆盖201未加载对象、202对象冻结分页/多位置合并/主WAL只读、只自身文字、scope/query/cursor拒绝、打开前版本变化、partial空/取消/错误、旧q1按钮不取消或重绑q2、A→无效B及有效B先返、其它新/待定命令输入不被UI消费、旧页dirty及原请求ACK保留。94137首编译仅诊断0执行；48504首轮14/15通过，唯一失败为测试把合法0预算误期望failed；改0→partial/负数→failed且补有效A→B，69408 Session9实际通过，不改产品迎合。80997/81989原生4参数AX定位失败保留，实际PNG确认画面/分支正确，contain分组后保留原本地化断言通过；94927嵌套require宏编译失败0执行也保留，拆测试局部值后重跑。2张结果宿主PNG与2张深格PNG已实际view_image，索引分别 `build/native-search-evidence/grouped-rendering/manifest.json` 与 `build/native-search-evidence/deep-location/manifest.json`，不冒充CUA本地截图导出。

真实CUA沿原schema4显式合成会话5E237A21，85626正常退出后以修后产物启动89121，未重建库。两旧tab都查当前Task+Record；71209返回两对象并合并Record格/quote为两位置，引用目标标题只命中目标不扩来源，无匹配查询反馈明确。DeepSearch一对象11位置；唯一cell命中首次打开即由0到0.2628并完整可见，手动滚离停在0，新导航再次显露；按钮及完整content.close回原query/结果，完整search query/open/cancel/clear可达。原页DRAFT经过query/open/clear仍在且阻止CmdQ，明确放弃本轮合成draft后正常退出，已存三记录不删。准备完夹具后普通查询/预览期间主库及WAL字节hash相同，见 `build/areachain-content-search-cua-readonly.json`；最终综合 `build/areachain-content-search-cua.json` 记录1290源无漂移、正常退出与两次completion_summary。延迟竞态、预算错误、stale等以真实服务/包测试为证，不宣称都在CUA手动注入。

该搜索单元当时仅普通合成Task+Record自身文字与当前正文；资源随后另验见下节，收藏、私密解密、FTS/完整查询语言、搜索性能/规模预算与跨OS仍未交付，不借“全库”扩大支持类型。真人IME、强杀/断电、生产profiles/真实库/密钥/云/安装发布及完整重构仍未验收；不推送、不安装。后续按上文资源独立对象/字节复用决定继续完整功能，不追加可选视觉打磨。

### 普通合成资源包证据

从 `3bdda53519a9f2d3e687b8b444a3d7021187cdf1` 干净基线接续，ResourceMetadata/ResourceContentVersion/ResourcePersistencePort复用稳定对象/内容版本/关系及全局请求。用户已确认同字节重复导入仍独立ObjectRef、底层blob复用，只有明确引用已有资源才共用对象；名称备注不自动合并。schema5原子登记resource元数据、不可变版本、根及请求结果；stage的标准SHA-256分块字节/受控地址/请求关联及file-dir sync在DB登记前，stage不是发布或权限。旧schema4及更早格式先只读拒绝，保留原库/WAL/目录，不迁移真库或先初始化bytes目录。详细当前契约见[架构](architecture.md#普通合成资源与受管字节)。

64MiB仅Data入口/内联读取预算，流式来源与受管读取按1MiB增量处理，实际用64MiB+1字节合成源证明仍能导入、版本读取/引用与搜索；不是65MiB或产品总大小上限。ResourceRead.bytes=nil仅表示已完成实际校验但超内联能力，不是空文件。普通源冻结由宿主维持真实来源身份/状态，包的hash不能证明来源授权或同长度文件未变。current/fixed读确切资源版本，metadata/body类型分离，不以ContentDocument冒充文件；只搜自身名称/备注，不展开引用或声称PDF/OCR全文。

既有run_checks沿原build/.build.lock、同scratch/strict resolved、Debug实际398发现/执行，失败/跳过/未到达0；21新增为Persistence5、Boundary5、Concurrency5、Stream2、RequestBoundary3、History1。覆盖stage不发布、同bytes独立对象共blob、各DB登记点回滚并保bytes、全局跨kind/错UTF8载荷、noChange/重放、current/fixed、解除一处引用、缺损局部不可用、实际两连接竞争、DELETE COMMIT indeterminate/resolve/retry、连接重开找回结果、旧schema4非空原件及已有目录保留、路径/sidecar符号链接、超inline分块与截断，以及已提交旧版本元数据删除/篡改拒准入。200源三次SHA为 `a17e9c529eb08eeaa835a4e61810da27f0a3144af31266e66b5031da2bda2f98`，Valid1正3反及helper前后身份通过，见 `build/areachain-resource-package-first.json` 与同前缀stdout/stderr；21定向见 `build/areachain-resource-final-targeted.json`。独立最终包复核无剩余must。当前27包+AGENTS/checker/反例共30路径的逐SHA及strict lint/安全/注释/diff见 `build/areachain-resource-package-static.json`；仅确切ResourceByteStore.swift获CryptoKit/Darwin许可，同名嵌套或其它文件均拒绝。完整scripts本轮实际391过，见 `build/areachain-resource-scripts.stderr.log`，没有沿用旧390冒称新规则通过；workflow14当前证据见 `build/areachain-resource-workflow-current.json`，最终文档证据另随本单元清单核对。

三轮真实运行red均保留：`build/areachain-resource-targeted-second.json` 实10例8失败，Foundation FileHandle无法打开目录同步；`build/areachain-resource-targeted-stream.json` 实17例15失败，严格URL对象比较误拒目录标记，修为规范path比较且保留root/parent/symlink门禁；`build/areachain-resource-history-before.json` 实1方法4断言失败，旧版本DB行丢失/篡改仍被接纳，修为资源历史baseline/output与版本行逐值核对。另首次 `resource-targeted-first.json` 为测试括号错误、编译0执行，均未覆盖原报告。DB元数据/历史损坏拒完整准入，与单个blob缺损的逐资源不可用严格分开；后者不阻断无关Task/Record。未登记字节保留供恢复，无零引用自动删除。

该包单元已独立保存于 `33b044c`；当时App/原生测试仍是独立dirty单元，后续限定全链见[资源原生验收](#普通合成资源的原生验收)，不倒填包提交时的证据。父回收没有真实Core API，本轮没有编假流程；无自动清理/永久删除、真人文件批量导入/迁移、私密/密钥/云、安全或完整性能实验，CoreData2不支持Resource。真实并发限同机两连接，连接重开与DELETE COMMIT busy不能称进程崩溃或断电。保留截图/OCR/网络抓取及收藏后续接同资源能力的完整目标；不安装、不推送、不发布。

### 普通合成资源的原生验收

2026-11-14 从资源包基线 `33b044c` 接续，仅在同一原生App的显式QA装配实现资源链，生产仍走旧路径。原MainSplit唯一资源页、13个统一动作、共享命令buffer与ResourcePersistencePort直接相连；不以旧AttachmentStore或假ContentDocument替代资源。来源只在该描述根下ResourceSources固定FD/拒链接/分块读取，64MiB仅inline预算。图片、PDF指定页栅格和有界文本，与unsupported/verified metadata-only分别显示；fixed只固定真实字节版本，不承诺历史元数据快照。契约见[资源装配](architecture.md#资源的显式qa装配)。

最终服务handle39439沿原锁及resource-session独立QA身份运行CoreResourceSessionTests、CoreResourceWorkspaceTests与既有CoreRecordWorkspaceTests/CoreSearchActionTests/CoreSearchSessionTests，实际48方法/59实例，失败0、跳过0，见 `build/resource-workspace-intent-service-evidence.json`。覆盖同步begin冻结后异步finish、完整Action调用后同Actor不yield修改name/notes/source仍只提交旧输入并保尾编辑、双invoke拒重复；真实import/update/current-fixed、双消费者引用/移除不删、名称备注搜索、来源/foreign拒绝及恢复。最新意图按发起顺序：旧search B读在途后显式resource或直接doc A后发，A获发布；资源A先发、search/doc B后发，A晚到不覆盖B。正文/metadata两类旧B、相反方向及旧searchSource/PDF presentation ID拒绝均有屏障反例。

最新源原生两轮串行：handle2223实际4渲染参数（中英文×浅深色，每例正常/最小窗口及PNG预览、资源header AX断言）；handle72916实际1输入例（marked text防⌘Return提交，隔离准备历史后单次insert/undo/redo与真保存），均退出0且无失败跳过。证据为 `build/resource-native-final-rendering-evidence.json`、`build/resource-native-final-input-evidence.json`；`build/resource-native-final-attachments` 两张宿主PNG已查看，这是测试宿主而非真实CUA截图/真人IME。

handle94412交互构建退出0，实际身份 `com.areachain.privacy-qa.interactive`/interactive，仅sandbox/get-task-allow，实物SHA与签名核对见 `build/resource-interactive-final-identity.json`。CUA仅在22D83B49-C52F-4127-B0D7-90F318B894A8显式临时会话、自己生成的PNG/PDF/txt/bin操作：PDF搜索→翻页→按钮关闭及完整page/close命令均保同query/结果；更新current为文本后fixed仍为旧PNG；双Task/Record反链2、反链→正文引用→当前资源、备注搜索1/1均观察。dirty拒另一import且保原命令；自生成来源变化令保存失败/count仍2，可abandon并保草稿，重新选择后真Saved/count3，binary明确unsupported。正常⌘Q后同库同产物重开，current/fixed、反链2、PDF页和恢复资源仍可读；最后再⌘Q，重开进程退出0/无匹配会话PID，已发completion_summary。事实见 `build/resource-interactive-final-evidence.json`；inline查看了真实蓝PNG/橙PDF栅格，来源与宿主PNG分开。一次CoreGraphics PDF探测warning保留在日志，不宣称全部输入无警告。

1391个App/测试/资源/构建输入在服务、两轮原生及交互前后逐SHA一致，摘要 `98e855d05da87be2828a776b0a43549aee1b120b4abd684bb8168e4e16e08aee`，见 `build/resource-workspace-intent-input.json`；算法为排序 `path:sha256(bytes)` 换行连接且无尾换行后SHA256。非构建静态见 `build/areachain-resource-app-intent-static.json`：最新2源增量与同源既有21 Swift、37双语文案/13动态动作键，workflow14/diff/strict lint/security/comment/performance通过。200包源a17e/398仍同源复用；35脚本输入/391在该intent-static阶段复用，最终docs-static `build/resource-app-docs-final-quality.json` 实际执行unittest discover共391例、8.016秒全部通过（门禁步骤8.119秒），不沿用复用措辞。必要docs编辑后另核workflow/diff和精确提交清单，不纳已提交包、build/截图/临时库或个人配置。

失败历史不覆盖：99169新DaybookTextEditor参数不符、59778新测试reference参数/非public CommandWord误用均编译失败；25821实4/5，最后误用Doc专用端口读资源而失败，改为真实readContentObject.resource断言；77243服务5/5及渲染4参数过，撤销测试把组合与后插入并在同undo组而失败，按既有独立输入序列修后另验。96610旧22方法/25实例虽全过，却误把B先发/A后发写成B应胜；该错误期待及68120旧57不作最终意图证明。独立复核纠正后最终59实过、无剩余当前服务must。前7格式失败报告保留，修后静态另证；普通生产build仍缺本机app/widget profiles，QA通过不覆盖。

未覆盖：metadata列表/目标查询仍同步；unknown/indeterminate仅真实store加受控回复故障wrapper，未在真实无故障注入App确定诱发；延迟竞态靠服务屏障而非真人UI时序。AppKit组合文本不是真人IME；未验App重启恢复pending、强杀/断电、性能/规模、多OS、生产真实库/密钥/云或发行。资源OCR、截图捕获、PDF全文/收藏、父回收、清理/永久删除和持久业务撤销未接；没有永久删除、安装、推送或发布。398/391、59、4+1与CUA各层分别解释，不称完整重构完成。

### 普通合成OCR结果包证据

从 `21ecf30391a0fe012664712a2ad1c54f631009a0` 接续。Domain固定有序资源版本/页、方向区域及engine/语言/识别与栅格配置，保存实际尺寸、置信/位置、engineSequence与可得readingOrder；原observations和人工editedText分开。ApplicationCore窄端口/纯准备、LocalData schema6在原同一私有连接保存ocr_jobs与全局请求结果，不建正式内容对象、不导Vision/AppKit或通用流程引擎。current资源后变不改绑源，逐页失败保前页/明确resume，noText不是失败；当前完整契约见[架构](architecture.md#普通合成ocr作业与固定版本读取)。

openResourceVersion同FD完整hash后提供每次≤1MiB offset读取，起终inode/size/mtime/ctime/EOF核对，不退原路径/无限Data；实际64MiB+1字节仍可读取，64MiB只是inline预算。fixed/legacy blob/stage侧车/sync非阻塞no-follow打开并核FD类型，FIFO明确拒绝；句柄不是生产授权。listOCRJobs只按指定fixed source发现、同源多页一job、每页一致，不称跨版本历史聚合。旧schema5非空库/WAL/既有目录只读拒绝保留，CoreData2不支持。

bindings不可覆盖地保存完整目标请求及OCR源修订，后修订仍可继续、明确新输出追加新身份；旧unknown先resolve原payload，不用新文字重算已发请求。已确认的单Record分来源页/fixed引用只做完整请求准备，append只返回共享DocumentEdit，不覆盖原正文/表格；识别与bind都不自动写目标。目标日期/标题/时刻由准备输入冻结，块/关系ID一次准备后随原请求保存。页号仅在结果/标题，现有RelationRef仍只有对象/版本，不称PDF页锚。

既有run_checks沿原build/.build.lock、同scratch/strict resolved/Debug实际424发现/执行，失败/跳过/未到达0；26新增为OCRPreparation5、OCRPersistence3、OCRRecordPreparation3、OCRFailure5、OCRConcurrency4、ResourceVersionReader3、ResourceReaderFIFO3。实际涵盖空成功/页失败保前页、顺序/config/attempt拒绝、人修订/旧bindings、新明确输出、一Record/append不覆盖、原target丢回执核对不重复追加、DB回滚/损坏、全局错kind/错UTF8、两连接CAS/单请求、DELETE COMMIT indeterminate/resolve、schema5原件、同长篡改/大fixed读取及FIFO。220源三次SHA为 `866afdb70a1e2bebfb3348b3f01235189dd133322bda28e83fed5b0eef585550`，Valid1正3反及helper最终 `c6107e37bf038052c2991082f8d8cb885516313cbedb71c4ba4e2119ac053d69` 前后/磁盘一致，见 `build/areachain-ocr-package-first.json` 与同前缀stdout/stderr；26定向见 `build/areachain-ocr-targeted-current.json`，28包路径及strict lint/安全/注释/diff见 `build/areachain-ocr-package-static.json`。独立最终包复核无剩余must；workflow14见 `build/areachain-ocr-workflow-current.json`，最终文档另核。本次未改脚本/Config、未重跑391，不写成新增脚本测试通过。

旧 `build/areachain-ocr-reader-fifo-before.json` 实1方法失败：无writer FIFO卡在阻塞open，prompt超时后仅本测试救援writer解除并join，1.259秒正常退出，不靠900秒外层timeout或当pass；修后3入口FIFO实际passed。旧 `build/areachain-ocr-complete-targeted.json`（20922）为新增测试3处try缺失、编译0执行，修后26才是完整新增回归；较早14通过仅其当时源，不套最终220源。连接重开与DELETE busy不称进程崩溃/断电。

该包提交时OCR App62263实际19实例仅中间轮；后续限定本机链见[OCR原生验收](#普通合成ocr的原生验收)，不倒填成包已验证Vision质量、原生输入或真实串联。仅普通合成来源，无网络识别、私密转换、真人文件权限、云/密钥、生产迁移、性能/大规模或跨OS验收。截图/clipboard、OCR普通全文索引、自动串联及完整流程继续后续接同契约；不安装、不推送、不发布。

### 普通合成OCR的原生验收

2026-11-15 从包基线 `5fa7342` 接续，仅在同App显式合成QA贯通真实Vision→持久结果/修订→明确Task/Record→原请求恢复；原Resource预览中18动作/两个结果面板，不另建App/页面，不自动把文字当命令或新建对象。本机实际query支持accurate/revision3的zh-Hans/en-US，简中、英文及混合自生成图、扫描型两页PDF分别识别。原confidence/归一左下位置/engineSequence与配置/来源版本保留，不伪造阅读顺序；整图/EXIF归一实现不冒充区域/额外旋转、多帧或专业表格支持，见[装配](architecture.md#ocr的显式qa装配)。

严格服务44983实际59方法/73实例全过、零跳过失败，覆盖adapter/session/outputs/recovery及受typed clean ACK影响的原Task/Record/DocumentEditor消费者；1350前置输入 `ec204e3beb79de8dedcba3e1e863106c73dd276ac6e905ff935c3a714b5f67a1` 前后无变化，见 `build/ocr-service-union-evidence.json`。包括回baseline新输入代次、真实外连接页/仅job修订旧CAS、明确rejected且job缺失出口、source/More来源隔离、未知resume冻结投影、bind已存/未存unknown时target0、完整原payload后修不重算、unknown未核对先关库后fresh Store/Session/Outputs从source发现恢复且不重复、双owner clean/lateDirty及历史receipt读当前R2不降、请求UUID跨Invocation拒歧义。平台SHA绑定/精确Int/像素与rowBytes溢出先拒反例亦保留。

真正4096²未压缩TIFF编码及入库均67,113,170 bytes，超64MiB时ResourceRead.bytes=nil；固定受管随机读取仍真实识别LARGE FIXED RESOURCE，像素4096²，非2048预览降采样。实际附件 `build/ocr-native-first-attachments/94597B3A-2BA3-4823-83B0-DD4C258BFFD8.json` 保存bytes/digest/fixed来源/页/真实配置；88857 adapter10方法/12实例实过。这不是性能或任意大小OCR承诺；当前300DPI/24MP/12000边能力不足明确budget，不静默降质或整文件Data/原路径fallback。

CUA原9FE304A7-E109-4F03-B39D-E26E85A4FE13会话最初发现：点PDF2只切文字却仍看Alpha。保留partial且正常退出94048（exit0/completion），53886两真实导航反例实2失败后窄修完整OCRInputPage/fixed/page与visibleSource、previewID/selection generation、独立job-read viewGeneration和success/error/close待揭示门禁。修后98460导航6+受影响Session10/Recovery3共18方法/19实例全过；1352前置 `b77cfe5b120484e8d7c0b19db7729ddac3c77cf02e33bd89def07cc7d6c886a9` 前后无变化，见 `build/ocr-navigation-green-evidence.json`。实际read+visual PDF2/count2、首explicit2/open、旧成功/错误、完成回调已读未揭示close、源不可用不留旧图/回current及OCR数据不变均触达；此后未重旧73，按未变实现范围复用。

当前源原生2235四语言主题参数（每例正常/最小尺寸与持久binding unverified/完整身份/恢复按钮）及单独69093输入1例均实过，1352/b77c前后/current无漂移，见 `build/ocr-navigation-native-rendering-evidence.json`、`build/ocr-navigation-native-input-evidence.json`。markedText防提交、独立原生insert/undo/redo/明确修订保存为程序化AppKit，不称真人IME；原生宿主PNG已实际查看，flat AX dump只证四命名AXGroup/子按钮可达，不声明具体四层parent链。

新interactive20413实物校验见 `build/ocr-navigation-interactive-identity.json`：exe `a84634f523e13f96b19adbde287e3332b916c752d14f5b935cb8b728ca9ea019` /debug dylib `e9fa1483ac237069817ded9603811f1fe1d196856d66924afba2b4e89c2a5237`，QA/interactive/仅sandbox+get-task-allow。真实CUA在原9FE同库（不换库避错）重选PDF2，正确显示Two page PDF/Page2of2及第二页中文栅格；完整命令修正第三结果，原OCR保留；显式new-record只建Combined OCR QA一条，三源页heading/三fixed引用、修正文中/task仍纯数据，点击Alpha引用打开原图。normal quit96176 exit0后同库重开91214，从来源结果列表发现原job/binding，默认未核对、原Invocation/Request/sourceRevision不变；实际按钮Check/Retry确认原结果不重复。最后normal quit/exit0、精确会话无PID/completion完成。退出后只读实证schema6：resources2/jobs1/records1/tasks0/occurrences0；binding1、payload SHA `0d9b1a8cdc41220540e77f97f9c3a3128cdf532cfea0952e2fe75e5c5f0ee2b2` 与原target ledger/记录吻合，1352/b77c后验0变化，见 `build/ocr-final-cua-evidence.json`。CUA截图inline实际看，与本地宿主PNG分开；CoreGraphics PDF探测warning保留。

中间red不改写：20828嵌套throwing宏、27444误RequestID类型均编译0；27212中间26通过但没有完整前置source清单，不当最终严格证据。88857/22671四渲染参数均缺AX子树，但实际PNG面板已显示；按逻辑分区暴露真实contain组/保子按钮后29968中间4过，未伪补其缺的前置identity。64087额外诊断表达式类型检查超时0执行，撤回额外诊断后13744严格4过/70892输入1过；页导航后又按影响重2235/69093，不混源拼总数。上述73、19、12、4+1/CUA各层不相加冒充一次全量。

限制：仅明确临时普通合成来源，不接真实库/屏幕、网络识别、私密转换、钥匙串/云/生产迁移或安装发布；CoreData无OCR，跨OS/任意语料质量/性能/强杀断电未验。真实unknown/延迟竞态靠real-store受控port wrapper/屏障而非CUA故障注入；本轮没有新故障面板。fixed引用仅版本无PDF页锚，页号在正文标题。当前fixed-source发现不等于跨版本历史聚合，OCR作业不进普通全文索引；截图/clipboard/自动串联、专业表格/阅读顺序/翻译总结仍后续。包424/220源及helper按已提交单元同源复用；最终App docs/static `build/ocr-app-final-quality.json` 全过，实际又运行391脚本（8.596秒）通过；随后仅事实回填再核workflow/diff，不写成重跑424。

### 固定图片顺序渲染的独立验证

2026-11-15 在 `/Users/as/Ai-Project/worktrees/AreaChain-image-processing`、分支 `codex/image-processing` 上从 `813d9f58ece84c39e325e0007d39dc3fef0e907a` 实施独立渲染基础；主工作区未提交的真实平台代码、build和候选没有带入或修改。本单元只实现固定原图→有序裁剪/90度旋转/文字/箭头/实色遮挡→明确内存像素输出，定义及输入/输出事实见[架构](architecture.md#固定图片顺序渲染基础)。操作坐标以EXIF归一后的当前canvas为准，sRGB8预乘RGBA为明确工作像素；没有选择保存默认、另存身份或文件编码格式，也没有修改schema7。

纯值首次4例在 `59573` 实过；独立复核发现Int.max转Double边界向上舍入后，改为ceil坐标经Int(exactly:)再比整数边界，保最大可表示合法内点、不加产品尺寸上限，`7372` 重验5/5。完整包 `39016` 实际发现/执行442、失败/跳过0；helper及1正3反类型编译通过，233输入三次同源 `63110ea618173cf8aa83ef66b80531b76b94235c90afb342ace5dfad56f762c9`，执行helper `48735ac8eea1a551ff0d58352d5ef2761924a21163e57198137a1600abe333b1` 保持。均仅此worktree的 `build/image-edits-domain-first.*`、`image-edits-domain-boundary.*` 和 `image-edits-package.json`，不复用主候选报告。

后台QA `67171` 实际16方法/25实例全部通过、0fail/skip：Renderer4方法/11实例含非对称2×3原图EXIF八方向全像素金值、裁剪/旋转顺序和四转恢复、3000×1不降预览尺寸、错固定版/尺寸/预算拒绝；Integration2方法以真实临时ResourcePort输入两2051×4 PNG，遮区原内容/alpha不同仍得相同opaque输出，外区、源fixed字节/current/版本保持；命令样式文字仅绘制、操作顺序影响输出且不新建Task/Record。受影响OCR Adapter10方法/12实例也通过，包括超inline受管读取/原路径和current变化仍用旧fixed、错误映射、真实本机中英Vision。1390消费输入 `4d9dbf1ec69215503fad18b48a719cc91f431c794ece1b0a31396612dff83fe9` 前后零漂移；实际QA身份为 `com.areachain.privacy-qa.image-render` / testing，前台守护关闭，只有临时合成资料，无真实屏幕或权限动作。

终态后只补文字/箭头位置与可读性附件，`85266` 运行Renderer5方法/12实例全过；1390输入 `b96b61a2be6008c4b5bb1320aaf662217292421ecb0f4a32323e3e5b9b888fcd` 前后零漂移，生产renderer与首轮同源。导出并实际查看 `build/image-render-visual-attachments/A428F6DE-1782-4BB2-9557-E561414C830A.png`，中英文字正向可读、声明位置及蓝箭头向右；像素断言还核目标行/镜像行/尖端/界外，字体事实为Menlo-Regular和PingFangSC-Regular。PNG只是合成测试附件，不是产品输出格式决定。QA stdout/stderr、xcsummary/xctests和附件manifest分别在 `build/image-render-first-*`、`image-render-visual-*` 留存；原有测试未用变量/弃用API与Xcode包依赖扫描warning保留，不能据此宣称跨OS字体/色彩等价。

此为独立分支的纯渲染单元。尚未接工作台统一图片动作、可交互编辑/撤销会话、渲染请求耐久恢复、保存新版本/另存发布、原文件/渲染结果导出；没有默认保存语义、PNG/JPEG质量/透明度策略、专业色彩/HDR/多帧、性能或真资料/私密/系统权限验收。U10已有保存/另存推荐继续按明确产品决定推进，不能将本单元合成输出当用户已确认的发布策略。

### 普通合成捕获成果包证据

从 `05756b71e09c9a381fc6f2dcf1f9fdac08eab779` 干净基线接续。ResourceContentVersion可空capture保存模式、capturedAt、像素尺寸、piece来源数值事实/坐标空间/变换/clip、原sourceScale及output密度；不存窗口正文/标题、SC对象或授权句柄。相同bytes可不同来源/对象，元数据随版本及canonical请求绑定，不塞notes或假称SHA证明来源权限。共享pieces不实现拼接/排除策略，实际一图规则与采样事实由平台适配产生；包仅校验有效事实，见[架构](architecture.md#捕获成果的耐久准备与发布)。

CapturedImportPort首次采纳已捕bytes，受管stage验证/sync后再schema7 captured_imports耐久保存完整input/LocalResourceRequest，只有两者确认才prepared；prepare COMMIT未知明确indeterminate。已有journal同header重入只核原bytes，Poison/新B均零read，不称比较或保存新B；retake新ref/version。publish/resolve不接捕获器，走原resource ledger/payload，global kind及完整payload在IMMEDIATE内重查；未知只核对/重放原成果，不重拍。publication nil只是该read无回执，不等bytes-ready；published缺blob仍原receipt，open/prepare单列缺损，不改报未发布。旧schema6非空main/WAL及已有目录只读拒绝保留，不迁移、不先初始化；新表/codec进完整准入/受控资格，CoreData2不支持。

原run_checks、原build/.build.lock、同scratch/strict resolved/Debug实际437发现/执行，失败/跳过/未到达0；13新增为Lifecycle2、Failure5、Concurrency3、CaptureProvenance3。覆盖prepare→关库重开→原bytes发布一对象、Poison/新source忽略、header拒变、journal/发布回滚、receipt与缺bytes分离、同kind错payload/跨kind、read-stage竞争、A/B firstwinner/发布一次、prepare DELETE COMMIT busy未知、schema6原件、不同来源同blob、finite几何及两页ref不同/全集/next。A/B并发未固定双方先通过初read，不声称穷尽所有stage交错或错误分类；旧格式比main/WAL及目录不含SHM字节。231源三次SHA为 `58014da10401ffa84b44380e2e6b99d5518f1bdedbe6fc3e1c5ccd48a255eb43`，Valid1正3反/helper最终 `12a1fd6bb28f16a26b928804530d0eded0e8793f058f9fbde318227a9475e07a` 前后/磁盘同；报告 `build/areachain-capture-package-final.json` 及同前缀stdout/stderr。20路径及逐SHA、strict lint/安全/注释/diff见 `build/areachain-capture-package-manifest-final.json`，最终包独立复核无剩余must；workflow见 `build/areachain-capture-workflow-final.json`，最终docs另核。此次未改脚本/Config，不称重跑391。

较早436/231源cfd8报告保历史，不能套角溢出修后源。`build/areachain-capture-geometry-before.json` 实1方法1失败：finite系数仍把source角映射成infinity；最小四角finite guard后定向3/3及最终437通过，允许合法clipped bbox超canvas。`build/areachain-capture-discovery-first.json`（23319）因guard第二条件缺try编译0执行，修后生命周期2/2、边界10/10分别留原产物。连接重开及DELETE busy不是进程崩溃/断电证明。

包fixture为文本opaque bytes配image/png元数据，仅证明字节/请求/事实编码链，不证明真实PNG尺寸或映射与像素一致。App88364真实1600×800合成文字PNG→journal重开→发布/fixed预览/Vision，7方法9实例通过，但其1364/4d08源在后续包格式/Domain guard前；App20357几何3方法/1365/c9a8消费新Domain4ef18。两轮均为中间证据，不合并为截图动作/UI/SCK已验收。包没有调用真实屏幕/权限、钥匙串/云/真实来源；性能、图像质量、跨OS、强杀断电及完整串联仍未验。不安装、不推送、不发布。

### 截图资源的原生验收

本单元接续捕获包基线 `9f9f496`，复用原Resource/OCR、同registry/buffer、唯一资源页与CapturedImportPort，不复用AttachmentStore冒充对象或另建App。11个capture动作/双语文案和完整命令直接可达；一次捕获后冻结原PNG/metadata/request，保存未知仅原journal核对/重放。明确prepare拒绝或提交前失败保像素且可弃，unknown保护；原journal发现/分页与旧More代次拒绝，不靠运行时captures恢复。合成region按最高源密度一图/透明空隙/每屏原scale，超预算拒绝，不放大称原生细节；真实平台目前只有interactive登记自有opaque窗，普通testing拒绝。

证据分层保留，不加成同次全量：88364合成PNG桥7方法9实例与20357几何3仍按包节旧快照；99676真实服务/命令7方法21实例（201 journal、known/unknown准备、原request/close出口、坏region token）见 `build/capture-recovery-evidence.json`。后续2118候选/Session9方法11实例；最新81666有限矩形诊断/原factory fake/登记拒绝/opaque-none共8方法12实例通过，见 `build/capture-stable-window-corrected-evidence.json`，1380源8499b681前后0差。之后仅装配调用拆行等价，interactive9915及最后CUA消费1380源 `467717c12ddb559534ebd34b449950934163dafed05e6a6e67bdc5737202cc47`，见 `build/capture-stable-interactive-input.json`；旧检查不冒称重跑。

恢复面板render四个语言/主题组合参数各查正常/最小窗口、完整原Ref/核对与重试按钮，22465及17721中相应四参数实际通过；宿主PNG已导出查看，不冒称CUA导出。36819独立输入1/1，同1379/0b961源：程序化markedText防提交、稳定后单次insert/undo/redo绑定与明确真保存，不是真人IME。后续变化只有QA阶段诊断、候选无动画/显示完成及装配拆行，无新输入或面板行为；最后26个App Swift变更strict lint通过。最终必要static见 `build/capture-app-final-static.json`：workflow/diff/performance/security/comment/shell通过，脚本实际391例/8.983秒（步骤9.095秒），未重跑包437；26 App Swift strict lint另见 `build/capture-app-corrected-lint.log`。最后docs事实回填后再核workflow/diff与精确清单。

真实CUA只用新schema7/B6917704显式合成库：完整region/save命令发布一张3240×900 PNG（69,314字节），fixed预览看Alpha/Beta及gap；明确OCR返回两行，明确一Record含源页标题/文字/fixedRef，再显式Task引用同资源，反链2。normal quit/reopen后从原journal完整ref核对实开原资源，见 `build/capture-first-cua-evidence.json`。不得把这些自绘来源当真实显示器或跨屏捕获。

最后受控候选仅显式 `capture own-window` 一次：新建640×360全白opaque自绘窗/红蓝角标/固定两行字，currentProcess唯一登记PID/bundle/windowID/代次且前后严格SC frame；不全局枚举/权限请求/回退。实际PNG1280×720、42,479字节、SHA `b1bff81d2f744ca6589246ba15c5ee4e3d46ae08843faa79344789789267ba84` 已直接view；来源window ID378360、sourceScale2/2、outputScale2及identity变换与像素相符，固定预览和明确Vision返回两行标记。normal quit PID58868消失/工具completion后，immutable/WAL0只读DB实schema7、2resources/2versions/2journals/2OCRjobs/1record/1task/1occurrence，读前后SHA相同，owned cleanup直接记录closed=true/finish1；见 `build/capture-stable-cua-evidence.json` 与 `build/capture-stable-interactive-identity.json`，QA interactive/验签/仅sandbox+get-task-allow。没有额外重拍或自动目标写入。

失败不覆盖：86757新输入参数错、68733 CGFloat.infinity重载歧义均编译0执行；46335/55032像素红因读LCD profile为sRGB，17721又把sRGB bitmap的generic NSColor做二次转换，最后先核实际bitmap sRGB再按同profile读原分量，阈值未放宽。17721 fake同步NSCondition阻塞MainActor，sample定位后只TERM自有QA53258/INT本runner53242，exit75，6方法9实例过/另2失败，不称整轮绿；Detached屏障/defer释放且忽略cancel的晚到launch在2118实过finish1/provider0。两次live失败分别generic未知与诊断targetLookup/platformFrameChanged，均未ACK/无新journal、正常明确清空失败命令再退出；后者直接cleanup true1。仅自绘窗设none/layout-display后单次成功，仍不宣称动画是已证根因。旧报告、sample、输入清单及run.log全部保留。

限制：真实display/region/任意本软件或他窗、TCC/生产权限、其它OS、真实资料/私密/云、性能、真人IME、进程崩溃/断电及完整截图目标尚未完成。未知/竞态依服务故障wrapper与屏障，不称真人App中实际注入；单窗成功不证明一般截图质量。CoreGraphics PDF探测warning仍保留。未安装、推送、发布或永久删除。

### 三模式平台候选（尚未真实执行）

此为 `813d9f5` 后主目录保留的候选checkpoint单元（本地整合分支 `codex/integrate-image-platform`，精确提交以Git记录为准）：新增CoreSCKCaptureDirectory/CoreSCKPlatformCaptureProvider及mock测试；Target/Session/Workspace/统一capture动作/原资源页Panel/InteractiveQA装配、clipped Compositor、MainSplit专用control host及相关测试/双语资源已在checkpoint保存。该候选单元无共享包/schema改动，后续图片整合引入schema8。`capture platform-sources` 才显式load，display/window/region须带 `--source platform` 才走真实候选，省略仍synthetic；未知source拒绝不fallback。初始化零IO，真实backend仅interactive双flag+Info/完整ID，普通testing在preflight前拒绝；mock不受此门禁影响。既有TCC不足即停止，不request/开设置，尚未实际读取系统目录或捕屏。

每屏crop传完整surface事实、global-top-left logical captureBounds及真实ceil栅格，不先拍全屏再裁；一次nativeScale换回原屏pixel sourceRect，最高密度一canvas/透明gap，配置明确不保aspect以免letterbox与契约冲突。window独立冻结SC identityFrame、filter原captureContentRect/nativeScale及ceil像素，pre/post都核；不能从outerframe反算原scale。window helper以contentSize×原scale一次得精确native pixel span，source/output域局部0..span、sourcePixelsTopLeft/identity，canvas ceil、精确clip及fractional尾透明；非零raw origin不假解成outerframe偏移。原own-window候选未改，不重解释旧版本。

工作台专用NSView probe在makeCoordinator同步声明pending，只改ignored登记存储；每实例固定UUID，window解析的callback冻结实例/事件代次，nil移旧绑定回pending、dismantle只结束自身。已声明未绑定拒platform，纯headless无control可执行mock；不扫描NSApp所有窗。实际控制ID同步冻结进request，display/region排这些ID，明确选中的window只豁免该ID；UI标记当前控制窗，旧snapshot/旧回调不重解释。

验证按原锁和实际输入分层：90306早轮28方法35实例通过；control72674与43793真实可见host不settle仍建work，修专用probe后48814的7方法10实例通过，含原红/remount/旧window+nil回调及稳定native4。80638新region/name共享autocomplete使SwiftUI图循环，sample后仅结束自有QA66757/本runner66743、exit75留档；两个输入各自state后89849 1/1，保双非空name/region、marked/undo/redo和2×3真dispatch。26584四渲染参数/各两尺寸及新control标记有本轮PNG与manifest，旧48814图不冒作新图。

78794/d640候选曾通过构建，但window `frame100/content80/scale2` 会错存1.6/100，已撤回；62299新增反例真实13方法12pass/1fail，14735方法筛选0发现另档。修typed事实/helper后57854的3fail是两个CGColor fixture原输入已为DeviceRGB [255,38,0] 与一个混型数值比较；10819同一input/output/profile与raw四色方向采样确认，产品颜色/几何未据此改。fixture改确定RGBA bytes，原exact纯红/tail断言不弱化；82425四例通过，数值附件保17位80、hex4054000000000000、原mixed与统一Double Bool都true，不据此断旧失败的工具链根因。

最新4213同源32方法47实例全部Passed（Window3/Platform16及原clip/action/readiness/native组合），源1388摘要 `c4889e35be6ba52a7e92f2704f78aa07d219a8c35eb4bc1161dad16f81388f38` 前后无漂移，见 `build/capture-platform-window-final-evidence.json`、`build/capture-window-exact-pixel-input.json`。27162只构建active interactive分支：实物exe e09d34c7/dylib bf5fa4cc、独立QA身份、签名与仅sandbox/get-task-allow，见 `build/capture-platform-window-interactive-build-evidence.json` 和 `-identity.json`；当前没有实际QA会话进程。旧native输入/早轮结果不混称本次全量，包437未重跑。

候选checkpoint保持原19处改动及c488产品输入逐SHA一致；11063补当前CoreCapturePlatformInputTests实际1/1通过，新1418/14052962前后相同。比旧1388仅collector补3个CI YAML、1个个人Signing配置SHA、3 shell、8 Python、15脚本测试，无新增产品源；个人配置只核hash且排commit，旧47不改称新全集。17个变更Swift strictlint及10个新增双语键/格式通过，最终static8项passed，391脚本实际8.619秒；最后docs另核workflow/diff。原27162 interactive实物路径未被普通testing覆盖，后续整合使用独立batch，旧binary/报告/库不复制或覆盖。此checkpoint没有真实platform读取/采样，不是完整三模式验收。

并行图片编辑在外部worktree `/Users/as/Ai-Project/worktrees/AreaChain-image-processing` 从已提交纯渲染 `097e8fc14d65b7be5bc05d58de79656c1ba5cdde` 接续；包作者负责 schema8 输出/草稿契约，工作台作者负责 App 编辑/保存/文档，当前证据与未完成项仅见该树本页“独立图片编辑工作台接续状态”。用户已确认保存为同 Resource 新版本、另存为新对象，默认无损 PNG 保留透明，有损须明确选择；仅新增真实屏幕范围仍待答。外树不改本主目录/Sources/build；native焦点仍串行协调。

当前用户新增scope尚未答复，禁止实际platform-sources/目录枚举/TCC/显示器/区域或普通window捕获；代码与新binary待答冻结，未经新核不得改后套用。批准后也仅确切目标的有限操作，无后台监听/其它目标自动写、失败停不循环；真实origin/非对称marker/分数采样与排除控制的证明仍须该限定实际验收，mock不可替代。已有自绘own-window成功不缩减三模式总目标；生产/其它OS/性能仍未完成。

### 恢复上下文的方法

1. 从 [项目规则](../AGENTS.md)和[技能路由](../skill-routing.md)进入本节，再读[已确认方向](#已确认的产品方向)、[协作约定](#主对话与子代理协作)、[未决事项](#未决事项与后续证据)及本次任务相关章节。
2. 检查工作区、已暂存和未暂存差异，包括未跟踪文件；核对正在进行的任务及文件责任。主对话负责核对活跃子代理，接手者不能自行假定其他工作已经停止。
3. 对照当前代码和证据，区分已确认、方案、待验证、待决定，以及已实现、已验证、未运行。发现记录过期，先修正事实，再继续依赖它的工作。
4. 接续任务明确目标、允许修改范围、前置契约、完成证据和下一步；子代理仍按约定使用独立上下文与必要材料，不要求重新阅读全部聊天。
5. 若需要改变已确认决定，记录原因及受影响的契约，由主对话协调；不能在局部实现中静默缩减范围或替换产品规则。

### 持续更新与交接

每次重要决定形成、任务结果集成、工作转交或长时间中断前，主对话调度执行子代理就地更新本页的当前状态及相关正文，并依据交接作结果决策。不要等到上下文不足才补记录，也不创建平行的总计划文件。

交接至少保留：当前目标和决定、实际修改及文件责任、已完成与未完成内容、验证命令及结果对应的源码和环境、阻塞或待核验问题、下一步。未提交文件必须列入交接；换工作副本时不能只依靠提交号恢复尚未提交的设计。

U01–U14 得出结论后，就地更新对应条目的结论、依据与状态，并同步受影响的设计正文。用户确认的产品取舍、代理推荐和技术实验结果分别记载；不存在“讨论过就默认批准”的状态转换。

本草案定案后，稳定规则转入已有权威文档或技能时同步调整本页链接与状态，避免多份规范竞争。用户已明确授权每次完成的工作做本地 Git 提交；最终检查与独立复核后按明确文件集合提交。推送、安装和发布仍未授权；本地文件保存不等于已提交或已发布。

## 阅读范围与决策状态

| 分类 | 含义 |
|---|---|
| 已确认方向 | 用户明确提出、选择或认可的产品目标，后续设计应满足 |
| 设计方案 | 为实现目标提出的架构与行为草案，具体接口和细则仍需收敛 |
| 待验证 | 需要技术实验、平台运行或安全复核才能形成结论 |
| 待决定 | 范围、策略或指标尚未明确，不能自行写成已定规格 |

以上是设计决策的分类，不替代现行质量门禁中的完成状态。

现行协作与操作边界仍由 [AGENTS.md](../AGENTS.md)、[技能路由](../skill-routing.md)、[质量门禁](quality-gates.md) 和 [签名文档](signing.md) 管理。本页不是新的执行器，也不另设一套开发流程。

当前功能与实现说明继续查阅 [产品与功能](features.md)、[使用说明](usage.md)、[架构与目录](architecture.md)、[统一动作设计](unified-actions.md) 和 [组件目录](component-catalog.md)。本页与现行实现的差异属于重构目标；实施时应明确变更范围，再同步相应权威来源，不能把目标提前写成现状。

当前已从文档整理进入共享纯值契约与门禁实施，相关项目规则、技能和检查脚本同步更新；App 代码、Xcode 工程和个人配置未修改。设计推演、资料检索和概念预览均不替代运行证据。

## 已确认的产品方向

| 方向 | 约束 |
|---|---|
| 全能工作台 | 范围覆盖内容、捕获处理、桌面工具和操作组合，不能只按待办工具设计 |
| 完整讨论与整体交付 | 已确认范围需要完整设计、完整重构和整体验收；内部依赖与持续验证顺序不能成为拆小交付、缩减范围或擅自后置功能的理由 |
| 全功能统一调用 | 软件的用户可操作功能应能从统一入口调用；命令、按钮、菜单、快捷键和流程使用同一功能契约 |
| 完整命令直接操作 | 参数和条件具备时执行并原处反馈；普通业务操作不强制转到另一张输入表单 |
| 公共能力集中维护 | 同一规则、组件和功能有唯一维护来源；基类、协议与组合按职责采用 |
| 视觉先统一 | 先沿用现有 Daybook 风格，落实公共来源；视觉重绘后置，概念对比图不作为新风格定稿 |
| 内容互联 | 事项与记录并列且可互相引用；截图等资源可以独立存在，被多个位置引用 |
| 混合与嵌套集合 | 手动集合可嵌套，事项、记录、收藏和资源可混合加入；同一对象可在多个集合出现且共用原内容，智能集合保存查询并动态展示 |
| 基础表格 | 记录正文纳入可编辑基础表格，支持行列增删、单元格文字和常用导入导出；公式计算、合并单元格和复杂排版不默认纳入本次范围 |
| 普通完成与整组完成 | 普通完成只修改当前事项，子事项保持原状；另提供明确的整组完成操作，按钮、命令和批量遵循同一规则 |
| 真实计划区间 | 支持计划开始—结束区间，日历、甘特和命令使用同一份安排；截止时间、提醒与实际完成时间单独表达 |
| 计划与截止状态 | 区分计划已过与截止逾期；只有超过明确截止才叫逾期，无截止不虚构截止，二者都可进入待处理视图 |
| 补做与连击 | 补做可以恢复连续完成的连击；实际迟完成事实保留，准时率单独计算，不因恢复连击而提高 |
| 搜索与命令模式 | 普通文字搜索，以 / 进入命令模式；补全或选中候选只准备调用，明确提交才执行。2026-11-14 已确认后续搜索仅匹配对象自身标题/正文，不因直接引用目标的标题使来源命中，关联内容通过backlinks查看；当前普通Task/Record范围已据此实现，包与原生边界见[搜索包证据](#当前资料库搜索包证据)及[原生验收](#当前资料库搜索的原生验收) |
| 流程设备离线 | 指定执行设备离线时默认等待原设备恢复或由用户手动接力，切换前核对已完成步骤，不自动换端重复执行 |
| 流程失败默认行为 | 保留已成功步骤的成果，停止后续步骤并等待处理；修复后继续未完成部分，撤销另行明确发起且受实际可恢复范围约束 |
| 业务撤销与重做 | 遇到不能安全撤销的修改时停止并说明原因，不自动跨过该修改。撤销后新的业务修改结束原重做分支，历史事实仍保留 |
| 截图与图片工具范围 | 区域、窗口、全屏截图，裁剪、旋转、文字箭头标注、实色遮挡及 OCR 纳入设计；录屏和专业修图不默认纳入这份范围 |
| OCR 输入与语言范围 | 支持多张图片和多页 PDF，优先验收简体中文、英文及混合文本；实际平台、格式和识别质量需验证 |
| 收藏离线范围 | 可显式保存正文及必要图片供离线阅读，保留原链接与抓取时间；完整交互网页和网站镜像不默认纳入本次范围 |
| 开发与日用隔离 | 开发/隔离 QA 与日用应用使用独立身份并存，数据和偏好分别隔离；源码、业务规则和公共组件仍共用一份 |
| 日用诊断与开发工具 | 日用保留基础本地诊断及用户主动导出的脱敏报告；故障注入、测试重置和样例管理仅在开发/QA 开放 |
| 多平台 | 共享核心加各平台原生应用；Mac 优先完成，其他平台接续产品化，共享边界从一开始验证 |
| 同一逻辑数据 | 各设备使用相同对象身份，拥有本地副本，离线可操作，后台自动同步 |
| 同步账户模式 | 优先同一 Apple 账户的 iCloud，不另建 AreaChain 账号；可以先本地使用，启用同步后自动同步，离线或暂时未登录不取消已有本地操作能力 |
| 新设备加入 | 已有可信设备确认，或使用独立恢复材料；单纯登录同一 Apple 账户不自动取得资料库解密资格 |
| 恢复校验门槛 | 正式启用跨端同步前完成恢复材料校验；未完成时仍可本地使用，明确标示恢复保障尚未就绪 |
| 并发文字冲突 | 同段内容无法可靠自动合并时保留双方版本，标记冲突并由用户选择或合并，不按最后更新时间静默覆盖 |
| 回收与离线编辑 | 一端移入回收站、另一端离线修改时，默认保持回收状态并保留修改供检查或显式恢复，不自动回到活动列表 |
| 回收站默认保留 | 默认保留到用户主动清空；空间不足时提示并提供清理，自动到期删除须明确开启 |
| 备份恢复默认方式 | 先恢复到独立资料库检查，再决定取回当前库的内容与方式；不默认直接覆盖当前资料库或接通同步 |
| 验收数据档位 | 按日常约 1 万条内容、压力约 10 万条内容设计验收，另覆盖图片、历史版本和剪贴板规模；测试档位不是产品数量上限 |
| 独立备份恢复点目标 | 初始目标为最近可恢复独立副本不超过 24 小时；需已启用备份、目的地可用且应用具备运行条件，超时明确提示保障已过期，不把目标当已取得的保证 |
| 全部业务内容端到端加密 | 云端存储与传输密文；普通内容和私密内容有不同的本机访问门槛 |
| 私密对象独立解锁 | 普通与私密内容并存，保护覆盖事项、记录、收藏和资源，各设备独立解锁 |
| 剪贴板默认同步范围 | 默认同步明确保留、收藏或被正式引用的条目；完整历史同步可选开启 |
| 可扩展多语言 | 中英文是起点，架构与文案维护方式支持后续扩展 |
| 旧开发内容无保留约束 | 不以兼容旧开发数据、复用旧组件为设计前提；这不授权清除真实数据或他人的工作区改动 |
| 旧系统兼容 | 支持最新正式主版本加前两代实际发布主版本，按各平台发布序列核对；具体补丁、硬件组合与功能可用条件需要验证 |
| 完整工程闭环 | 产品、架构、实现、测试、文档、Skills、复核、交付与维护共同重设计 |
| 交付受众 | 完整重构先面向自己的设备和明确邀请的测试者，公开发行另作决定；不因此缩减功能或验收标准 |
| 独立 Mac 更新默认行为 | 默认提示新版本，由用户选择安装；普通兼容版本自动安装只能作为明确开启的选项，不据此接管商店/TestFlight 的系统更新策略 |
| 主对话统筹与子代理协作 | 当前对话继续统筹调度与结果决策，不另开项目聊天；阅读、修改、测试及证据回填交执行子代理，执行与独立只读复核子代理均采用 gpt-6.1-sol 与 high 推理强度；不改变主模型或全局配置；最终相关验证后保留独立关键路径复核 |

“唯一”指同一职责有唯一来源，不要求所有逻辑放入一个类，也不要求所有窗口共用同一份临时状态。“唯一页面”指同一功能有权威内容定义和路由；不同平台与宿主可以复用内容并分别布局。

系统授权、受保护输入及平台要求的选择过程，需要作为执行条件明确表达，不能因命令入口而绕过。

## 功能范围与平台职责

下表是功能域层面的范围草案。现有注册动作、页面和额外操作入口已形成[静态盘点及去向建议](redesign-inventory.md)，其中保留、调整、合并或替代的映射仍需随核心契约定稿；清单存在不代表迁移完成或运行覆盖通过。

| 功能域 | 目标范围 | 推荐与待定/待验证状态 |
|---|---|---|
| 事项 | 一次性事项、重复执行、子事项、安排、提醒、状态与批量操作 | U06/U07 已形成父子、执行、时间和统计推荐；接口定稿及行为证据待补 |
| 记录 | 结构化正文、基础表格、对象引用、编辑会话、版本与保护 | 基础表格范围已确认；各端编辑、转换格式与长文/表格合并仍需规格与证据 |
| 收藏 | 链接保存、检索、分类、引用和信息获取状态 | 正文与必要图片离线保存已确认；提取/缺项、资源绑定及安全呈现需验证 |
| 资源与关系 | 图片、截图、文件、来源、版本、引用、回收和恢复 | U05/U06 已形成保留与清理推荐；格式、容量及跨端清理协议需验证 |
| 组织与视图 | 标签、混合/嵌套手动集合、智能查询、清单、日历、四象限、安排、总览 | 混合成员与嵌套已确认；集合查询范围及平台呈现按共同契约定稿 |
| 剪贴板 | 捕获、历史、格式选择、保留、检索、复制与贴回 | 正式提升及同步/保留规则已明确；平台采集、排除及容量证据待补 |
| 截图与图片 | 区域/窗口/全屏捕获、统一查看与引用、裁剪旋转、文字箭头标注、实色遮挡及贴图 | 具体平台捕获条件、像素与坐标契约、版本与导出结果、可行性及质量验证 |
| OCR 与文本处理 | 多图/多页 PDF 识别、确定性整理、来源追踪和结果传递 | 简体中文/英文/混合文本为已确认验收范围；引擎质量、页级恢复及处理动作规格待验证 |
| 窗口与快捷操作 | 自有浮窗、窗口控制、全局入口和快捷键 | 外部应用窗口持续置顶的实际可行性 |
| 查询与命令 | 内容查找、功能发现、补全、对象选择、执行与反馈 | U08 已形成模式、语法及结果推荐；词表、绑定和实际交互证据待补 |
| 流程 | 临时串联、保存复用、参数与结果绑定、进度及恢复 | U09 已形成条件、遍历、触发和接力推荐；动作/平台支持映射及持久运行协议待验证 |
| 数据与系统集成 | 导入导出、外部生成计划导入、备份、通知、日历和适用系统入口 | 数据交换规格、系统日历范围、各类宿主接入 |
| 设置与维护 | 多语言、偏好、权限状态、帮助、诊断、版本与恢复 | 支持版本、发行渠道与维护策略 |
| Debug 与开发工具 | 构建标识、开发环境、隔离 QA、组件与布局预览、脱敏诊断及受控故障模拟 | 各模式职责、全数据面隔离、允许操作与正式版本边界 |

截图、剪贴板、OCR 与窗口工具可以独立使用，并通过共享对象和动作契约与内容体系连接。外部应用窗口置顶是已确认需求，必须先验证是否能稳定满足“原窗口保持置顶且不干扰其他窗口输入”的目标；不能以不同效果冒充完成。

平台职责建议如下，具体支持清单仍待验证：

| 平台 | 产品职责 |
|---|---|
| macOS | 完整内容工作台、桌面工具、流程编辑执行及数据安全管理 |
| iPhone | 独立的核心内容操作、随手捕获、收藏、图片处理、事项执行和适用流程 |
| iPad | 复用移动端基础，提供适合大屏的阅读、编辑、整理与规划 |
| Apple Watch | 独立保有必要数据，优先快捷查询、事项处理、提醒和短记录；复杂能力的本机或接力范围明确声明 |

各平台不必具有完全相同的系统能力。功能声明应表达平台、最低版本、权限、宿主、前后台条件、离线条件、输入格式与可用替代方式。数据同步不自动授予跨设备执行权限。

### 兼容目标与平台能力矩阵

用户已选择“最新正式主版本加前两代实际发布主版本”。按 2026-11-07 查阅的 [Apple 正式发布记录](https://support.apple.com/en-us/100100)，当前政策映射如下；这是重构支持目标，不是已通过验收的版本矩阵。

| 平台 | 本次对应的三个主版本 | 支持目标的最低主版本 |
|---|---|---|
| macOS | 27、26、15 | 15 |
| iOS | 27、26、18 | 18 |
| iPadOS | 27、26、18 | 18 |
| watchOS | 27、26、11 | 11 |

不能用版本号减一推导发布世代，也不承诺这些主版本的每个初始补丁和所有硬件组合已可用。建议每个正式产品版本冻结实际支持的补丁、硬件及功能清单；系统发布新主版本时先验证并更新支持说明，不让旧安装在没有产品升级时突然失去数据访问能力。Intel/Apple silicon、设备性能、配对手机条件和实际验收设备仍待 U01/U11/U12 明确。

当前仓库仍为 macOS App、测试与 Widget，本单元已将[工程](../AreaChain.xcodeproj/project.pbxproj)部署下限统一为15，并给App/测试链接本地共享包产品，未新增移动端 target；[README](../README.md#构建与运行)同步工具链要求。本机仍为macOS26.6.2/SDK26.5，没有15运行或27 SDK编译证据；工程下限与最新正式版加前两代的支持目标不等于各版本已验收。

各端共享对象、关系、动作、查询和运行语义，平台适配返回实际可用能力。建议矩阵如下，除现有 macOS 静态盘点外均需相应平台验证：

| 能力 | macOS 目标 | iPhone / iPad 目标 | Apple Watch 目标 |
|---|---|---|---|
| 事项、记录、收藏与查询 | 完整本机操作、多窗口与批量 | 本机核心操作及适合设备的编辑，iPad 适配大屏 | 快速查询、事项处理、短记录、查看已有结果；复杂编辑范围明确声明 |
| 截图与来源接收 | 区域、窗口、显示器捕获及文件/剪贴板输入 | 系统截图分享或导入；新系统的受控捕获作为候选，按版本声明 | 接收或查看可用资源、明确接力，不承诺通用跨应用捕获 |
| 图片处理和 OCR | 本机处理及统一资源查看器 | 本机图片处理与 OCR 候选，依格式、语言、系统和设备验证 | 优先查看已同步结果或显式接力；本机 OCR 未承诺 |
| 剪贴板 | 本机监听历史、复制及受权限约束的贴回 | 显式粘贴/导入和已保留内容使用；后台全局监听、跨应用贴回需独立能力证明 | 不按桌面全局剪贴板模型设计，声明本机或接力入口 |
| 自有窗口与贴图 | 自有浮窗、置顶、关闭、尺寸、位置 | 按系统场景/多窗口适配；与桌面浮动层不作等价承诺 | 符合本机呈现方式，不模拟桌面窗口层级 |
| 外部原窗口置顶 | 已确认目标，公开实现路径及运行效果尚未确认 | 不从 Mac 目标推导手机/平板具备同类窗口控制 | 不承诺该桌面能力 |
| 流程、通知、系统集成 | 前后台和权限条件分别声明 | 本地执行、受限后台、需交互或接力分别声明 | 在实际系统预算内执行支持动作或明确接力，不能保证任意定时流程准点运行 |

截至本次官方文档，[ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit)及其 [iOS 捕获示例](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios)已描述 iOS/iPadOS 27 的系统来源选择路径；该示例要求 iOS 27，不能推广到目标内的 26/18。旧端的系统截图后分享/导入应作为明确能力，新捕获路径另行验证，不能以导入成功冒充直接捕获成功。

[VNRecognizeTextRequest](https://developer.apple.com/documentation/vision/vnrecognizetextrequest)文档列出 Mac、iPhone/iPad 等平台，未列 watchOS；本方案不承诺手表本机 OCR。[UIPasteControl](https://developer.apple.com/documentation/uikit/uipastecontrol)体现移动端显式粘贴入口及授权差异，不能据桌面轮询方案推导移动端具备相同后台监听能力。

系统来源选择、粘贴和认证所需交互属于声明的平台条件，自研宿主和公共组件负责组合与反馈；不能为统一外观伪造系统授权语义。由平台手势产生的访问条件与普通命令参数分开，命令入口如需系统许可应准确表达。

每项功能声明最低系统、硬件条件、前后台、权限、输入格式、离线条件和接力路径。共用核心不复制平台限制，也不以统一界面掩盖能力差异；缺少能力返回明确原因。最低版本分支、数据格式兼容和弱网离线操作都需要实际验证，不能只检查最新系统能编译。

## 目标架构与公共契约

### 共享核心与平台宿主

采用共享产品核心加原生平台应用的方向，每个客户端保持模块化单体。共享的是源代码、契约与业务规则，各设备分别持有运行状态、本地数据和缓存。

下列名称与拆分粒度均为设计方案，不表示仓库中已经存在对应包或目录：

| 编译模块草案 | 主要职责 | 依赖方向 |
|---|---|---|
| CoreContracts | 身份、引用、调用、结果、错误与平台能力等公共契约 | 保持小而稳定 |
| Domain | 事项、记录、收藏、资源、关系及保护规则 | 依赖公共契约 |
| ApplicationCore | 动作登记执行、查询协调、流程编排与跨模块用例 | 依赖领域与公共接口 |
| LocalData | 仓储、事务、资源文件、变更记录和恢复 | 实现 ApplicationCore 声明的数据端口，使用领域与共享值，不反向装配应用运行时 |
| SyncCore | 同步状态、版本比较、冲突协调和删除传播 | 使用领域规则与应用端口，具体实现由平台入口装配 |
| DesignSystem | 视觉令牌、公共控件、布局与交互基座 | 使用必要基础契约与 UI 框架 |
| SharedPresentation | 可复用内容展示、展示模型与编辑会话 | 使用应用能力和设计组件 |

平台应用负责启动、生命周期及依赖装配；截图、窗口、权限、传输等具体实现放在适当的平台适配部分。能共用的实现继续共用。先建立有收益的编译边界，不机械地为每个按钮或动作建包。

业务模块不依赖具体页面、窗口或平台实现。项目模块依赖由编译边界约束，禁止特定系统框架导入等规则仍需静态检查。目录层次本身不能证明隔离。

### 接入与派生

模块按需提供对象类型、动作、查询、展示与平台实现。小功能可以只在已有模块中增加动作，不必提供全部接入项。

每项功能的一份权威定义包含：稳定身份与文案键、输入输出、执行条件、变化与副作用、错误与恢复语义。长任务、数据写入、系统能力和界面分别补充适用约束。

命令目录、参数补全、对象适用操作、流程步骤列表和基础帮助从声明派生。复杂布局、场景说明和行为测试仍需专门设计。登记成功不等于功能实现或验收成功。

共同生命周期适合基类；跨平台能力适合协议与适配器；界面差异优先通过组合、语义角色和统一规格表达。公共规则不能通过页面回调或重载被削弱。内部辅助函数不必全部包装成命令。

### 状态所有权

| 状态 | 所有者与边界 |
|---|---|
| 业务对象及关系 | 领域规则和统一仓储管理，本地持久化并同步 |
| 共享定义与通用偏好 | 对应服务管理，明确可同步字段 |
| 设备状态 | 本机权限、能力、快捷键与缓存策略分别管理 |
| 窗口与页面状态 | 对应宿主持有选择、焦点、滚动和置顶等状态 |
| 编辑状态 | 编辑会话持有输入与基准版本，需要恢复的草稿可靠保存 |
| 动作与流程运行 | 每次执行独立持有目标、进度、步骤和结果 |
| 同步过程 | 本机同步服务持有进度、待处理变化、重试与冲突 |
| 派生数据 | 索引、统计、缩略图从权威数据生成，可失效与重建 |

“已保存但待同步”是正式业务数据，不是未提交草稿。多窗口编辑时保留各自输入，提交前检查基准变化。异步任务固定目标，切换页面不改变执行对象；发布结果前重新核对访问和版本条件。

### 模块通信

需要结果时通过公开能力明确调用；读取走只读查询；成功提交后通知真实消费者刷新。流程显式连接步骤，同步通过受控合并写入，不重放原命令。

本机业务操作与远端合并汇入统一校验、事务和发布边界。变更通知有订阅范围，通常只携带必要身份与版本，不成为敏感正文广播或隐藏业务写入链。

事项引用记录，不要求两模块互相读取内部可变模型。双方使用公共身份、关系与查询契约。具体依赖由平台应用装配，不从某个全局窗口猜测调用目标。

### 共享核心接口草案

本节把前述职责落为可审查的值对象、端口和独立样例；其中 CoreContracts 与 Domain 基础纯值/纯规则子集已进入代码，其余仍为推荐接口草案，不是已实现的数据库表或密码协议。下列签名用 Swift 风格表达形状，省略实现与底层编码，尚未编译验证。普通命令、按钮和平台入口使用同一应用门面；领域规则、运行时授权及具体存储各有唯一责任。

#### 契约归属与依赖方向

CoreContracts 只放跨域需要的身份、引用、版本标记和基本结果描述；Domain 定义内容、查询、合法修改与不变量；ApplicationCore 声明动作、运行协调及其需要的数据/访问/资源端口。LocalData、SyncCore 和平台/保护适配实现或使用这些端口，由应用入口装配，ApplicationCore 不反向依赖其具体实现。端口属于使用方，避免为了给仓储传授权句柄而让 Domain 依赖安全运行时。

CoreContracts/Domain 不引入 SwiftUI、AppKit、SwiftData、CloudKit 或具体数据库/网络客户端。ApplicationCore 的公共契约也不暴露原生窗口、钥匙串或数据库对象；原生宿主与设计系统仍在对应层。协议放在哪里、调用是否合法与数据真正受保护是不同证据，类型声明本身不构成安全隔离。

| 概念 | 最小字段或职责 | 不允许混用的含义 |
|---|---|---|
| LibraryID / ObjectID | 资料库与对象的不透明身份，由类型区分；底层生成和编码规则另定 | 标题、URL、本机路径、内容哈希不作业务对象身份 |
| ObjectRef | library、object；类型通过已登记对象种类及读取验证 | 跨库同名或同 ID 不自动改绑，引用存在不授予访问 |
| ContentVersionRef | object、contentRevision；跟随当前与固定版本是显式选择 | 业务修订、密钥封装代次、CloudKit tag 和本机观察游标分别处理 |
| OccurrenceRef | 事项定义及一次执行的稳定身份 | 日期、今天、数组位置不替代执行身份 |
| BodyLocation | 正文所属对象/块及必要表格行列定位 | 表格行列删除不是整条记录移入回收站；位置移动不改绑下一行 |
| RelationRef | 关系身份、源及使用位置、目标与版本选择 | 一个对象被两个位置引用是两条关系，不能复制源对象来代替 |
| ExpectedState | 创建要求身份尚未存在；修改要求相应业务修订/依赖条件仍成立 | 不提供普通 force 参数绕过版本、永久删除屏障或权限 |
| InvocationID | 一次明确调用的身份，重试/继续沿用，重新运行另建 | 草稿、候选准备和界面刷新不产生新的业务调用 |
| CommitRequestID / CommitID | 前者标识本次逻辑原子组的提交请求，后者指向已耐久提交事实；同一调用可有明确的多个组 | 请求重试与新的用户意图不同，不能只用动作名或全文哈希去重 |
| ChangeID / EffectID | 稳定业务变化与外部效果的核对身份，粒度由相应协议确定 | 本机通知次数、历史列表行及上传重封装不能制造第二次业务发生 |

所有持久键和运行时引用都在已冻结环境中解析。ObjectRef 中的资料库字段是请求定位，不让调用者借此改接另一个环境或后端；绑定不符时拒绝或要求明确切换，不能查不到就到其它库兜底。原生窗口另使用绑定设备、宿主及窗口生命周期的本机引用，不塞进持久对象图，也不以窗口标题识别可操作目标。

ExpectedState 最小实现可按完整对象修订检查；若某动作要只检查相关字段/结构的修订，须声明依赖并证明整体领域规则仍成立。无关变化是否可继续由这份声明决定，不由页面跳过检查；创建身份曾被永久删除也不等于尚未存在。

#### 意图、准备与唯一调用门面

每个动作只有一份 ActionSpec，声明稳定身份/契约版本、专属 Input/Output、参数与端口映射、目标类型/基数、前置条件、效果及恢复语义。字段键与文案键分开，解析、补全、按钮及流程从同一声明构造类型化输入；不把所有业务参数变成任意字符串字典。

推荐的应用门面形状如下；ActionClient 实例已经由可信宿主绑定环境、资料库及访问/平台服务，普通参数不传入可改写的 ActionContext。

~~~swift
protocol ActionSpec {
    associatedtype Input
    associatedtype Output
    static var definition: ActionDefinition { get }
}

protocol ActionClient {
    func prepare<A: ActionSpec>(_ draft: IntentDraft<A>) async -> Preparation<A>
    func submit<A: ActionSpec>(
        _ prepared: PreparedRef<A>, intent: SubmissionIntent
    ) async -> Submission<A.Output>
    func status<Output>(_ handle: InvocationRef<Output>) async -> InvocationView<Output>
    func resume<Output>(_ handle: InvocationRef<Output>) async -> ResumeResult
    func cancel<Output>(_ handle: InvocationRef<Output>) async -> CancellationResult
}
~~~

| 值或结果 | 推荐内容与边界 |
|---|---|
| IntentDraft<A> | 动作专属参数及明确目标选择意图；可携来源提示，但提示不作为可信来源。正文、OCR、网页和参数插值始终是数据 |
| Preparation<A> | 已绑定计划及可见预览，或缺字段、目标歧义、待条件、拒绝；适用性与覆盖不足分开，不产生业务写入 |
| PreparedRef<A> | 指向服务管理的准备结果，绑定动作/版本、规范化逻辑输入、冻结目标及来源范围、必要基准、时间解释和预计效果 |
| SubmissionIntent | 本次明确执行意图；不包含 isUnlocked、isConfirmed、环境切换或最高权限枚举等授权事实 |
| Submission<Output> | 已接纳并给出调用引用，或尚未接纳及可见原因；接纳不等于业务已完成 |
| InvocationView<Output> | 当前工作状态、实际提交/外部效果及允许读取的类型化输出投影；消息由它派生，后续步骤不解析消息文字 |
| ResumeResult / CancellationResult | 真实可恢复范围或取消请求状态，已发生效果不被取消抹掉；结果未知先核对 |

prepare 只进行允许范围内的读取、绑定与校验，不保存业务、不弹认证、不申请系统权限、不操作剪贴板/日历。需要系统选择、解锁或确认时描述条件；只有明确提交或专门的条件满足动作才能进入相应交互。普通参数齐全且无需额外交互的动作可在同一入口连续准备和提交，用户不必再点一次“准备”，也不进入普通业务表单。

PreparedRef 不是授权凭据。服务端的规范化输入和目标不由调用者修改；计划过期、必要基线/范围变化或访问失效时重新准备，不静默更换对象、补入新命中项或沿用不匹配的确认。相对时间准备时解析为可说明的具体值，提交沿该计划冻结；动作声明的时间条件已过期则返回 stalePlan，不在后台把“明天”换成另一日。

首次明确提交建立可恢复的接纳关联与 InvocationID。同一准备结果的重复提交/网络重发应找到同一次接纳结果；新的明确重新运行使用新计划与调用身份。崩溃后需能核对已接纳/已提交事实，不能仅靠进程内按钮防抖。持久关联的编码及保护留实现验证，恢复查询同样需要当前访问条件。

BaseAction 的共同生命周期由应用运行时统一掌握：读取可信上下文、校验与绑定、取得适用访问/确认、执行前重核、提交/效果登记、结果投影。业务实现提供专属规则和类型化计划/受控步骤，不重载或跳过公共授权、提交事实和结果保护。UI 只调用门面，不能通过自行调用业务回调另走一条写入路径；注册表的必要类型擦除留在内部，不将 Any 字典传给页面或领域层。

#### 查询、分页与选择快照

推荐 QueryClient 同样绑定当前环境与访问服务，返回不可变的领域投影，不返回活的持久化实体。输入定义查询范围、类型、条件、排序、投影、明确时间上下文和读取预算；预算不是扩权方式。

~~~swift
protocol QueryClient {
    func open(_ request: QueryRequest) async -> QueryOpenResult
    func page(_ session: QuerySessionRef, cursor: PageCursor?) async -> QueryPageResult
    func freeze(_ selection: SelectionIntent) async -> SelectionResult
    func read(_ request: ObjectReadRequest) async -> ObjectReadResult
    func observe(_ request: ObservationRequest) -> ObservationFeed
}
~~~

| 契约 | 推荐输出与检查 |
|---|---|
| QuerySessionRef | 查询、排序/时间解释、空间、可见范围与一致性模式的绑定；固定快照或实时视图明确，不静默在翻页间切换 |
| QueryPage | 允许显示的命中及修订、快照身份、下一页游标、覆盖说明；本页为空不自动等于完整无结果 |
| Coverage | 所声明可访问范围是否完整、已知但未展示、尚需读取及可继续原因；保护/冲突/历史限制不能伪装成增加预算即可解决 |
| PageCursor | 绑定查询/快照及访问范围的不透明续页位置；失效返回需要重读，不跨库、跨新查询或锁定代次复用 |
| SelectionIntent | 明确引用、可见项、全部已知项或完整匹配；来源会话/版本及集合是否包含子集合的范围一起表达 |
| FrozenTargets | 稳定目标与必要修订、选择来源、覆盖、去重和适用性结果；执行不再读取界面当前选择 |
| ObservationFeed | 提交后的必要身份/修订及失效提示，游标过旧或访问变化时返回需重建；不是原命令或敏感正文广播 |

“当前可访问范围完整”不表示获准查询所有私密对象，也不泄露不可见成员数量。请求的全范围无法核对时明确覆盖不足/待条件，不能用首屏或已知项冒充全库。计数、错误差异和候选与正文使用相同的访问投影。

查询会话可以保留一致性材料，但输出时仍需当前访问条件；锁定后不继续发送缓存明文，也不将锁定解释成资料库已空。观察者丢失消息可重新读取，不能把进程内通知作为耐久变化与效果的唯一依据。

QueryClient 是宿主使用的门面；其内部数据适配端口属于 ApplicationCore，LocalData 按已经绑定的请求和当前访问能力提供领域投影。推荐最小形状如下，避免 QueryClient 为方便页面而直接交出持久化实体：

~~~swift
protocol QueryPort {
    func open(_ request: BoundQueryRequest, access: LocalAccessHandle) async -> QueryOpenResult
    func page(_ request: BoundPageRequest, access: LocalAccessHandle) async -> QueryPageResult
    func read(_ request: BoundObjectRead, access: LocalAccessHandle) async -> ObjectReadResult
    func observe(_ request: BoundObservation, access: LocalAccessHandle) -> ObservationFeed
}
~~~

Bound 请求由门面解析并绑定真实会话；读取和出站投影时仍复核访问。选择冻结属于应用协调，不能直接信任 UI 自报“这些是全部匹配”。端口实现不得返回 ModelContext、NSManagedObject、SwiftData/GRDB/CKRecord 实体、原生图像或窗口句柄；敏感值也不默认提供含正文的日志/调试描述。

#### 提交端口与真实效果回执

ApplicationCore 的提交端口接受由领域规则生成的类型化 MutationPlan。计划列出对象/关系/正文操作、版本或不存在条件、资源准备引用及声明的本地原子范围；禁止通用 setField 修改信任、密钥、环境或保护管理字段。导入数据也须经相应领域用例验证，不能解码一个提交计划就直接执行。

~~~swift
protocol CommitPort {
    func commit(_ request: CommitRequest, permit: CommitPermit) async -> CommitOutcome
    func resolve(_ requestID: CommitRequestID, access: LocalAccessHandle) async -> CommitStatusView
}
~~~

CommitRequest 绑定所属调用/步骤、请求身份、语义版本、规范化逻辑输入与计划。相同请求身份只能对应相同逻辑意图；身份作用域包含冻结环境与资料库，不以相同正文去重所有用户操作。输入绑定需保留字面内容含义，敏感原文不落普通去重日志；摘要、认证绑定和加密形式由 U03 共同审查。

| CommitOutcome | 意义 |
|---|---|
| committed(receipt) | 声明的本地原子组与必要请求结果/传播依据已耐久保存；回执含 CommitID、实际变更/新身份/修订和原子范围 |
| alreadyCommitted(receipt) | 同一请求及同一逻辑输入已提交，返回原事实；不再次修改或生成事件 |
| noChange(receipt) | 目标已是所需状态，记录可核对的结果而不改完成事实或制造业务变更 |
| rejected(reason) | 能确认本次未提交，给出受访问范围限制的版本、范围、输入或条件原因 |
| indeterminate(requestID) | 目前不能确认是否提交，先按身份核对；不能作为普通失败自动重放 |

查到旧回执不代表获得其正文访问权限，返回前仍按当前条件投影。重试既有已提交请求时，不再以原来的 ExpectedState 对当前对象重新执行业务；原请求身份却携带不同逻辑输入时返回 requestIdentityMismatch，不覆盖旧记录或伪报第二次成功。请求身份不是授权，失权者不能借去重查询探测受保护结果。

noChange 的请求结果同样需要可恢复的记录。目标后来被其他调用修改时，重发原请求仍返回原来的 noChange 及回执，不重新施加旧意图，也不伪造为产生过业务变更的 alreadyCommitted。用户确需再做一次应创建新的明确调用；无变化结果的保留/去重依据沿 U04/U05 核对。

同一本地原子组包含业务对象、关系、修订与必要请求/待传播/效果依据，或由验证过的等价机制恢复；执行计划不接受任意数据库事务闭包去调用网络、系统选择、剪贴板或日历。具体 outbox、持久日志和存储结构未选定，不能用协议签名证明它们已可靠实现。

业务提交、索引/界面发布和系统效果分别回执。提交后发布失败保留 committed，后续恢复通过观察或重读完成；通知/日历等效果使用独立 EffectIntent/EffectReceipt，表达未开始、待条件、已被系统接受、已核对完成、失败或结果未知。调用最终状态结合动作声明的完成条件判断，但必须同时保留已提交事实及未完成效果，不能用一个 succeeded 布尔掩盖部分结果。

#### 资源准备与正式引用

~~~swift
protocol ResourcePort {
    func stage(_ request: ResourceStageRequest, access: LocalAccessHandle) async -> StageResult
    func inspect(_ reference: ContentVersionRef, access: LocalAccessHandle) async -> ResourceAvailability
    func open(_ reference: ContentVersionRef, access: LocalAccessHandle) async -> ResourceReadResult
}
~~~

ResourceStageRequest 使用已有资源版本或由宿主合法解析的 SourceHandle，包含本次操作、格式/字节预算与适用保护意图；文件路径、剪贴板和系统选择结果先经各自适配器解析，不能让任意路径字符串直接成为可信资源。SourceHandle、原生文件访问资格和读流保留在运行时边界，不进入普通同步对象或流程参数。

保护意图是请求，不是允许降低保护的资格。服务结合来源及派生规则决定实际保护，普通参数不能将私密来源的暂存/输出改成普通内容；显式降级继续走 U03 专用管理用例及其授权。

暂存区分已接收、已验证、达到可提交条件、已正式发布与孤立待清理。StagedResourceRef 绑定环境、资料库、操作及受控字节状态，不是正式 ResourceRef，也不允许仅凭 token 宣称字节耐久。提交服务复核资格后在同一业务组建立资源元数据及关系；数据库和文件的实际恢复状态机另行证明，不声称二者天然原子。

提交失败时保留可恢复暂存或按其归属清理，不能删除其他引用/操作持有的相同物理字节。引用已有 R:v1 不重新导入 R；新关系有自己的身份。已知合法远端版本可以先建立正式引用并显示未下载，暂存未完成却不能伪装成远端已有可取版本。

ResourceAvailability 区分本机可读、准备中、未下载/获取中、锁定、损坏、缺失、回收或所需版本已不可取得。资源元数据、可读字节与授权分别判断；输入源失效、处理取消和待上传唯一字节均不能被普通缓存清理误删。

#### 本机访问能力与失效边界

运行时上下文拆为意图、宿主捕获、访问能力和效果事实。HostSessionHandle、LocalAccessHandle、CommitPermit、SourceHandle 及确认依据只由受控装配/认证/平台适配建立，不作为 Codable 业务参数或可跨端重放的授权。即使某个标识可以落盘，标识本身也不能重新获得能力。

~~~swift
protocol AccessPort {
    func evaluate(_ request: AccessRequest, host: HostSessionHandle) async -> AccessDecision
    func revalidate(_ handle: LocalAccessHandle, for operation: BoundOperation) async -> AccessDecision
    func project(_ receipt: ReceiptRef, for host: HostSessionHandle) async -> ReceiptProjection
}
~~~

能力至少绑定环境/资料库、宿主或执行责任、允许操作及目标、必要保护/授权代次与有效范围。确认依据绑定具体计划/参数/范围，普通 --confirm 只表达意图。原生认证结果、文件选择访问句柄和实际系统权限在平台适配器处理，外部请求自报来源不升级为可信来源。

构造器可见性、Sendable 或 UUID 不能证明能力无法伪造；真实约束来自可信服务图、运行时登记、权限/代次验证和使用点检查。CoreContracts 不持有这些运行时对象或原始钥匙，Domain 不读取某个全局窗口的 isUnlocked。

准备时检查不足以授权迟到写入。提交服务和访问失效在受控提交边界确定先后：失效先成立时不提交；已合法提交后才失效时保留事实，但后续输出/步骤重新检查。不能“先检查、await 后无条件写入”。具体跨进程协调和原子边界须验证，不能靠调用两次函数声称安全。

长任务的回执不直接携旧明文回调到当前页面。调用者按当前访问取得 ReceiptProjection/Output；锁定、账户/环境切换或目标失效后，不能写新空间、重新解锁或显示旧敏感输出。已提交内容不因后来取消/失权改报为从未发生；恢复或重试先核对事实，再执行允许的剩余部分。跨端只传受保护意图、数据和回执，接收端重新取得本机资格及 U09 执行责任。

#### 独立输入与预期样例

以下身份和修订均为合成符号，代表性字段明确即可；不是实际资料或已执行测试。预期由本节及产品规则给出，后续实现使用独立断言检查值、状态和禁止效果。

| 输入与事件顺序 | 预期结果 | 禁止效果 |
|---|---|---|
| R:v1 已正式存在；N=n3、T=t4。请求 Q 在同一本地原子组为 N/T 各添加一条指向 R:v1 的关系，然后重发完全相同 Q | 首次生成两条稳定关系与一个提交事实；重发返回相同回执及既有修订，R 仍是同一资源 | 不再导入图片，不生成第二个 R 或重复关系，不复制 N/T，不重发业务事件 |
| Q 已提交“给 N 引用 R”，又以同 Q 请求“给 T 引用 S” | requestIdentityMismatch，第二次不执行，保留原回执；错误输出遵守可见范围 | 不覆盖去重记录，不拿原回执冒充新意图成功 |
| O 已完成于 v5，Q 请求完成 O 得到 noChange 回执 r0；另一调用将 O 重开为 v6，随后重发 Q | 返回原 noChange/r0，O 保持 v6 的重开状态；新完成意图须另建调用 | 不因目标后来变化就重新应用 Q，不新增完成事实/事件，不把无变化回执改报为业务已写入 |
| Q 的业务和请求依据已经耐久提交，随后发布/索引更新失败 | CommitOutcome 保持 committed；发布待处理可重读或续观察，恢复不重做业务 | 不报告未保存、不撤回已提交数据、不要求用户再次创建 |
| N 内表格 b0 的 row7/col2 有文字；甲删 row7，乙离线将该单元格改为多行内容 | 保留删除及编辑候选、基线和来源，形成结构冲突；记录 N 本身仍按原对象生命周期存在，争议结构不能伪报普通无冲突结果 | 不丢乙文字，不写入下一行，不因编辑自动复活整行，不机械转为对象回收站恢复 |
| 完整集合 K={一次性事项 T、记录 N、资源 R}，请求完成整个选择；T 可解析为唯一执行 O | 默认 prepare 返回不适用类型问题，整次未执行。用户明确按事项筛选或选择动作支持的仅适用范围后，新计划冻结 {O}，排除原因可见；只完成 O，子事项保持原状 | 不静默忽略 N/R，不把它们转成事项，不将拒绝访问混成不适用；覆盖不足不能冒称完整集合 |
| 命令和按钮在相同合成基线、目标 O、完成意图和冻结时间下独立调用 | 两条入口产生等价领域效果/状态、完成事实和独立系统效果回执；调用 ID 可以不同。重试测试则使用同一个调用/提交身份 | 不按翻译文字判断等价，不让按钮绕过版本/访问检查，不多完成子项或另造执行 |
| 固定查询会话 s 取得首页后有新对象插入/删除，随后私密锁定 | 保持声明快照语义或明确失效需重读；锁定后不返回未获准内容，旧 cursor 不推进新查询 | 不偷偷换快照造成漏项/重复，不把锁定写成空资料库或完整无结果 |
| 环境 A/资料库 X/访问代次 7 启动私密 OCR，完成前锁定并切到 B | 旧结果不能写 X 的失效目标或 B，不显示旧正文/标题；只保留策略允许的受保护待处理依据 | 不重新解锁，不向当前焦点追加，不将输出降为普通内容 |
| 业务提交 c1 成功后取消/失权，后续系统步骤尚未开始或结果未知 | c1 保持已提交，停止未获准后续工作，输出按当前访问受限；未知系统效果先核对，恢复只处理允许剩余范围 | 不虚报全部回滚，不以取消或缺回显重做已成功效果 |
| 操作 Q 的资源字节达到准备条件，但业务提交明确失败；重试相同 Q | 暂存保持明确归属，按 Q/准备状态核对后正式提交一次；若中断后结果不明先 resolve | 不把暂存冒充正式引用，不清掉另一操作/对象持有字节，不无限遗留无归属文件 |

混合集合默认不静默筛除不适用成员，是完整目标范围与错误语义的推荐具体化；“仅适用成员”必须由动作声明并由用户明确选择，不是全局自动跳过策略。重复事项若没有明确 Occurrence，仍返回目标歧义；上例使用一次性事项的唯一执行不能推广成总是选今天。

表格冲突的可见处理应能选择候选或明确合并，并绑定所解决版本；行删除属于正文结构变化，不能从对象回收优先规则推导应把整条记录移入回收站。候选未解决时其他不依赖该结构的内容可按契约继续，不能把临时预览当权威赢家。

#### 建议代码落点与文件责任

建议先以单个 Packages/AreaChainCore 组织 CoreContracts、Domain、ApplicationCore 三个相互有向依赖的目标，后续具体存储/同步适配在职责验证后接入；当前已创建 CoreContracts、Domain、ApplicationCore、两个临时存储候选、共用编码与测试 target；聚合端口及 GRDB 本地请求结果已验证，平台原生接入另行推进。应用继续是各平台原生宿主，不因共享包而改成服务端或 Web。以下列出最小接口交接的候选路径，不要求为每个 ID 或动作单独建文件，也不预先新增所有实现。

| 候选路径，均相对仓库 | 唯一责任 | 本次接口交接要证明什么 |
|---|---|---|
| Packages/AreaChainCore/Package.swift | 工程装配负责人 | 依赖方向、平台/工具链和测试发现；不在未核实 SDK 时声称各端可编译 |
| Packages/AreaChainCore/Sources/CoreContracts/Identity.swift；References.swift；Outcomes.swift | 公共契约负责人 | 强类型身份/引用与基本结果描述，排除平台/数据库/权限运行时依赖 |
| Packages/AreaChainCore/Sources/Domain/TaskDefinition.swift；TaskOccurrence.swift；OccurrenceTransitions.swift；TaskPlanning.swift；TaskTargetSelection.swift；DomainValidation.swift | 本轮领域负责人 | 当前实现稳定事项/执行、独立时间值、状态转换及冻结选择；只使用 CoreContracts/Foundation |
| Packages/AreaChainCore/Sources/Domain/TaskHierarchy.swift；OccurrenceHierarchy.swift；GroupCompletion.swift | 本轮领域负责人 | 定义与执行层级分离；同库单父无环；冻结根及活后代、拒绝不完整覆盖、逐项保留终态，复用单项完成规则；不接持久提交或 App |
| Packages/AreaChainCore/Sources/Domain/ContentContracts.swift；MutationContracts.swift；QueryContracts.swift | 领域契约负责人 | 代表性对象/表格/关系值、合法修改和查询含义；不从当前 SwiftData 模型复制持久化实体作为接口 |
| Packages/AreaChainCore/Sources/ApplicationCore/ActionContracts.swift；CompletionInputs.swift；CompletionPlans.swift；CompletionPreparer.swift | 统一调用负责人 | 既有单项/整组完成的类型化声明、草稿和领域预览及独立文本解析；本行不是新聚合端口的提交入口，完整动作运行时/真实授权尚未实现 |
| Packages/AreaChainCore/Sources/ApplicationCore/TaskAggregatePersistencePort.swift；TaskAggregatePreparation.swift；Packages/AreaChainCore/Sources/LocalData/TaskAggregateCommit.swift；TaskAggregateReads.swift；TaskAggregateWrites.swift；TaskRequestRecord.swift；Packages/AreaChainCore/Sources/TaskStoreCoding/TaskAggregateCoding.swift；StoredDocumentEdits.swift | 事项聚合负责人 | 已实现临时 GRDB 一致读、原子聚合与本地请求结果，328例及独立复核通过；不冒称 CoreData、新整组提交、App或生产安全运行时已接入 |
| Packages/AreaChainCore/Sources/ApplicationCore/RuntimeContext.swift；Ports.swift | 运行时与端口负责人 | 本机能力、访问/提交/资源/查询端口及失效边界；不会因声明 handle 就宣称真实授权安全 |
| Packages/AreaChainCore/Tests/AreaChainCoreTests/ContractExamples.swift | 独立预期与夹具负责人 | 固定上表输入、预期和禁止效果；不导入被测实现来生成正确答案 |
| 同一测试目录的 IdentityContractTests.swift、InvocationContractTests.swift、CommitAndQueryContractTests.swift、ResourceContractTests.swift | 对应实现责任人，交集由主对话协调 | 适用值规则和 fake 契约用例实际发现/执行，明确未覆盖磁盘/安全/真实系统 |
| scripts/quality_gate.py、scripts/swift_test_scope.py、scripts/check_workflow.py 及各自 scripts/tests 测试 | 现有门禁负责人 | 新包路径、实际测试到达和依赖检查纳入唯一入口；不能沿旧路径匹配后把零测试当通过 |
| AreaChain.xcodeproj/project.pbxproj、AreaChain/App 下实际启动装配文件、相关文档/三个项目技能 | 主对话指定的单一集成负责人 | 只有接入步骤明确后改动，保持现状/目标与运行环境一致，不为添加普通文件机械改工程 |

表中同一行后续短文件名属于该行首个目录。实际派发前将选中的路径逐个展开、核对存在性/他人改动并指定具体负责人；当前聚合单元已实现并验证 Packages 窄端口与临时GRDB；App/QA接入及运行边界见本页各单元实际证据，高风险系统边界不扩大。新路径是否适合由共享编译与工程实验验证，若调整则就地更新本表，不维持两套平行核心。

允许开始相应实现后，公共身份和独立样例先成为共同输入，领域值与应用端口据此协作；实际数据、安全与平台适配按后文验证依赖进入。实现者负责本职责测试，最终相关编辑后由主对话调度验证并交不同责任的代理只读复核；接口草案通过审阅不等于这些代码已经实现。

#### 最短实施交接

- 当前单元：capture provenance/journal包20路径/437例/231源58014da1已验证，精确包+必要docs独立收尾，见[捕获包证据](#普通合成捕获成果包证据)；App PNG桥与几何仅中间轮，排除其dirty，不追加视觉优化。
- 后续范围：完成真实截图来源/选择/一次捕获→独立Resource→明确引用/OCR原生链，不以journal恢复重拍。跨屏一图/各屏scale、隐藏控制UI且明确目标保留按已确认规则；权限另核，clipboard/自动串联及完整事项互联仍保留。
- 验收：声明真实编译、相关用例实际执行且无跳过，报告发现/执行/失败/未到达数；事项链路检查成功、重复请求、过期修订、事务失败与结果保留，普通完成只改当前执行、整组保持冻结范围与闭合校验，不伪造部分成功。
- 原生边界：交互式隔离QA已有[明确授权与限制](#接续入口与当前状态)，本机限定证据已取得，整体缺口仍保留；只用独立身份和显式临时合成资料库，不接日用数据/钥匙串/云、不自动安装，真实界面结果另行取证。
- 收尾：最终源码适用门禁后由未参与实现者独立只读复核关键路径；有必修则整改、重验并复核，结果就地回填后按授权精确本地提交。长实验warning、旧失败及未验证能力不能被局部通过覆盖。
- 整体交付：继续满足[完整重构条件](#整体交付的完成条件)，当前包测试和临时库证据不证明生产选型、App接入、安全/同步/恢复、多平台或完整范围已交付。

#### 现状参照与仍待证明的部分

[BaseActionContract.swift](../AreaChain/Domain/BaseActionContract.swift) 的 ActionContext 在第 276 行附近可编码且含可写的解锁/确认/权限状态；[ExternalActionGateway.swift](../AreaChain/Services/ExternalActionGateway.swift) 第 200 行起还会补确认并对缺失上下文默认解锁。新契约将意图与运行时资格分开，本轮未修改这些实现，也未据静态阅读作可利用性结论。

[TaskRepositoryProtocol.swift](../AreaChain/Domain/Protocols/TaskRepositoryProtocol.swift) 当前返回 TodoItem 并暴露 ModelContext；[ModelChanges.swift](../AreaChain/Services/ModelChanges.swift) 第 134 行起保留提交前 pending、嵌套边界及先提交后发布，第 180 行起将发布失败单列。应保留这些可观察保护，新增值端口与耐久请求/效果依据；现有机制不证明新提交接口已成立。

[ContentQueryPaginationStatus.swift](../AreaChain/Domain/ContentQueryPaginationStatus.swift) 第 17 行起区分已展示/已知和完整性，[ContentQueryBrowse.swift](../AreaChain/Domain/ContentQueryBrowse.swift) 第 75 行起校验来源版本并区分可见/已知全选，[ContentQueryReadSession.swift](../AreaChain/Services/ContentQueryReadSession.swift) 第 457 行起核对本机 lease/epoch/保护状态。它们提供当前语义参照，不是持久查询游标或跨设备授权。

仍待验证的内容包括身份/修订编码、动作注册类型擦除、计划与请求耐久关联、因果/删除粒度、权限与提交的并发边界、资源准备状态机、消息/密文格式、跨进程及平台能力。文件责任和伪签名已经具体化，不把待证明的实现藏进一个“通用基类已解决”的结论。

## 对象 内容与生命周期方案

本节是 U06 的具体推荐契约，覆盖 U13 盘点中的消费者；不是现有模型，也不冻结存储、同步或加密实现。用户已确认普通完成只修改当前事项、整组完成另有明确操作，以及支持真实计划开始—结束区间。其余规则按推荐稿继续评审，不能据文档推定实现或运行验证已完成。

### 对象与引用

建议采用以下共同概念。英文名称仅用于设计说明，不是已创建的 Swift 类型或最终数据库表。

| 概念 | 权威内容 | 应分开的状态 |
|---|---|---|
| Task（事项定义） | 标题、说明、组织关系、执行规则及生效范围、父子定义 | 某次完成、窗口选择 |
| Occurrence（一次执行） | 所属事项、稳定执行身份、适用规则与成员版本、本次安排、状态及事实时间 | 用当前日期当身份、用当前模板改写历史 |
| Note（记录） | 结构化正文、归属日期、版本及组织关系 | 编辑器临时草稿、窗口位置 |
| Bookmark（链接收藏） | 地址、用户标题、备注与获取状态；摘录和离线快照关联资源 | 把 URL 当身份、抓取失败当空内容成功 |
| Resource（资源） | 独立身份、元数据、内容版本及主动保留意图 | 本机路径、缓存及下载进度 |
| Relation（关系） | 源、目标、类型、出现位置及必要版本条件 | 将所有关系解释成父子或删除级联 |
| Tag / Collection（组织对象） | 标签身份；手动集合成员与顺序，或智能集合查询 | 复制成员正文、替代源对象保护 |
| Workflow（流程定义） | 版本化步骤、输入输出、连接与运行策略，可被发现和引用 | 触发配置、每次运行状态与步骤尝试 |

可独立寻址的持久对象共用数据空间、稳定身份、类型、版本、生命周期和保护信息；业务字段由具体类型负责。共同约定不要求万能实体、共同持久化父类或可变单例。执行、关系和块各有适合的身份范围，不必都成为顶层用户内容。

对象引用绑定数据空间和对象身份；标题、URL、数组位置、本机路径只用于属性或发现。改名、改期、重排和保护变化不换身份，独立复制产生新身份；相同字节或名称不自动合并用户对象。具体身份生成及同步合并算法留 U02/U04 验证。

2026-11-14 用户确认下一资源方向：重复导入同字节仍创建独立资源对象，底层字节可复用；只有明确引用已有资源才共用对象身份，不自动合并名称或备注。此为已定语义，不计作此前搜索单元实现；当前资源包边界见[资源包证据](#普通合成资源包证据)，App全链仍待验。

关系至少包含源对象、源块或字段、目标对象、关系类型、跟随或固定版本方式及自身身份。同一资源在同一记录出现两次，是两个使用位置；改名和移动块不能按名称重新绑定。正文与出现位置关系在同一业务提交中维护，反向引用与计数从同一来源派生。

普通关联和正文引用可以成环，展示按有限展开规则处理；事项父子与执行从属须单父、无环，改父、导入、恢复和同步合并遵循同一约束。默认引用在同一资料库内，跨资料库连接或转移另定协议，不能依赖本机路径。

### 生命周期与资源版本

推荐明确四个不同操作：解除某一引用、对象进入回收站、永久删除逻辑对象、物理清理文件。父对象回收保留恢复所需关系，不级联删除共享资源；资源自身回收时，引用显示受权限约束的回收状态，恢复后重新可用。

主动保留、活引用、回收内容、所需历史版本、编辑草稿、未完成操作和离线设备条件共同决定清理资格。没有引用不等于用户不要了；分类与恢复推荐见[历史版本、备份与资源保留](#历史版本备份与资源保留)，具体预算及跨端清理证明仍待验证，不能只按本机零引用清文件。

修改携带基准版本；撤销和恢复产生新的变更，不倒退全库版本。资源身份、内容版本与设备缓存分开：默认引用跟随当前内容，明确固定的引用保存版本需求，不能静默替换为最新内容，也不承诺无限历史保留。独立副本有新身份，底层字节复用不能强制联动改名、保护或删除。

OCR、裁剪等处理记录实际输入资源及版本、处理定义和输出身份。源更新后旧结果标明其依据，不冒充最新结果；再次处理不覆盖人工修订，迟到结果提交前重查目标、版本及访问条件。

资源可用性区分可读取、尚未下载、进行中、失败或损坏、锁定或无权访问、已回收、无法再取得的版本。缺字节不等于删除：允许保存合法引用，依赖字节的操作明确等待或不可执行。清缓存不改变逻辑资源，空图不代表读取成功。

正式保留外部文件须区分导入资料库与保持外部链接；路径不是文件副本。剪贴板条目被正式保留或引用时，先取得稳定耐久的内容或资源，再提交正式关系；失败不能留下声称已保存的引用，重复请求不能意外生成多份。历史清理不影响正式内容，文本、图片、富格式和外部文件分别说明保留结果。

资源自己的标签、集合归属独立维护；按引用者标签筛选是另一种派生视图。移除一处引用不删除资源自身分类。

普通内容可引用受保护对象，但标题、缩略图、反链计数、搜索、通知和导出均服从目标访问条件。复制、OCR 等派生正文保留来源保护要求；引用不授予解密权限，也不把私密明文缓存进普通正文。具体保护传播和密钥协议继续由 U03 收敛。

### 记录正文与编辑

推荐结构化正文支持段落、标题、列表、普通勾选清单、引用或代码文本，以及资源、事项、记录、收藏的引用单元。用户已确认纳入基础可编辑表格：行列增删、单元格文字及常用导入导出；公式计算、合并单元格和复杂排版不默认纳入本次范围。普通清单勾选不自动创建事项；升级为事项或插入事项引用有明确操作。图片标注属于已确认的共享图片工具，正文引用其资源与版本，不再作为未决正文功能或另建绘图实现。

单元拥有文档内稳定 BlockID。移动保持身份，复制产生新身份；拆分、合并、跨文档移动保存必要来源映射。原块消失时引用显示可解释状态，不转指邻块。遇到不能编辑的单元，保持无损内容或阻止有损提交，不能静默丢弃。

纯文本、Markdown 是输入输出方式；无法完整表达结构和关系时说明转换结果。完整备份保留身份、结构、版本、关系及必要字节，缺失资源不能被原机缓存掩盖。BlockID 帮助定位变化，但不证明并发自动合并；同块冲突与算法留 U04。

事项说明与记录正文复用结构、编辑及引用能力。编辑会话持有草稿、基准版本、暂存资源和待提交关系；正文与关系结果一致。保存失败保留唯一草稿，外部更新、锁定或删除不覆盖未提交输入。本地保存、同步及系统副作用分别回执。

2026-11-14 用户已确认本机会话策略：同一对象已有未保存草稿时，拒绝本次完整正文编辑命令并保留草稿，先保存或明确放弃；保存/放弃本身不被这道门槛阻挡，不同对象命令、读取和导航不受全局阻塞。该策略正在接入，不代表已通过运行验收；不能据正文脏草稿阻止无关的单执行状态操作，涉及同一元数据字段的编辑仍须沿显式保存与基线核对。

基础表格的推荐契约如下，具体表示仍随共享正文接口定稿：

- 表格、行列与单元格具有稳定定位，调整位置不靠数组下标改绑内容；复制产生相应新身份。单元格文字保留多语言和换行，不执行导入的公式或脚本。
- 新建、增删行列、更新单元格和导入导出复用同一正文修改能力，命令可完整表达目标与值；原生编辑器是另一种操作方式，不是命令执行前必须填写的页面。
- 推荐支持 CSV/TSV 的基础文字表格及 Markdown 基础表格转换；格式不能承载的换行、结构或样式须明确转换结果，超出支持范围时保留来源或拒绝有损提交。完整结构、身份与版本由资料库格式和备份承载，不能依靠纯文本交换格式恢复全部关系。
- 行列删除与并发单元格编辑、同时移动及不同位置的修改沿 U04 判断；保存候选与结构约束，不以整张表最后写入覆盖另一方文字。历史、草稿、保护和恢复与其他正文单元使用同一来源。

验收需包含插入/删除行列后定位不串位、中英文多行内容往返、命令与编辑器效果等价、未知复杂表格不被静默截断，以及删除行列撞离线编辑时保留可处理的候选。基础表格可编辑不代表 OCR 能可靠重建专业表格结构。

| 用户意图 | 推荐身份与关系结果 |
|---|---|
| 插入引用 | 新建出现关系；不复制源对象或资源字节，默认跟随当前内容 |
| 独立复制记录 | 新记录和块身份；正文独立，资源默认仍共享引用，需要独立资源时明确选择；保护要求保留 |
| 从片段新建记录 | 默认复制并保留来源；“移到新记录并留下引用”是独立操作，不暗中搬走原文 |
| 从记录创建事项 | 保留源记录，创建新事项及来源关系；标题为可编辑摘要，详情默认引用源记录；来源关系不代表字段双向同步 |
| 一次性与重复事项互转 | 保持事项身份，改变未来规则，保留历史和既有执行；与复制或记录转事项不同 |

### 事项定义与每次执行

事项定义描述做什么及如何安排，执行实例描述具体哪一次、何时安排和实际结果。新建一次性事项先有一次执行，重复事项可以有多次；停止重复不抹去既有执行。未来执行按规则推导并在需要时持久化，不无限预生成；同一逻辑执行跨设备解析为同一身份，不能用可变计划日期、标题或列表位置作为唯一身份。

完成、跳过、改期、提醒及撤销作用于明确执行。聚合行可以呈现多个逾期次数，但它不是一次执行，普通完成不能默认清掉全部逾期。批量固定执行集合与相关版本，切页、跨午夜或修改规则不改变目标。

| 状态层次 | 推荐语义 |
|---|---|
| 事项定义 | 启用、暂停、结束，控制未来规则，不代替既有执行结果 |
| 一次执行 | 待处理、进行中、完成、取消；可跳过的执行另有跳过状态 |
| 对象生命周期 | 正常、回收和经过明确协议的永久删除，不等同完成或取消 |
| 派生展示 | 逾期、即将、进度、统计和连续执行表现，依据规则与事实计算 |

完成、取消和跳过不能合并为一个完成布尔值；计划和事实时间分开，修改当前规则不重写历史。

推荐支持多层子事项，每个真正子事项单父且无环；归属定义与本次执行的父子关系分开。子执行默认跟随父执行节奏，独立周期事项使用关联连接，避免同一执行由两个周期产生。允许显式调整本次子项安排并保留例外；父改期不覆盖已有子项例外，超出父计划区间须有明确反馈。深度及展示预算由 U11 验证，不承诺无限层级。

用户已确认：普通完成只改变当前事项，子事项保持原状；整组完成另有明确操作。建议父项重开也不重开子项、子项全完成不自动改父项，界面表达父状态和子项进度的差异。默认按直接子项算进度，整组另可展示叶项统计，避免层级重复计权。

整组完成的候选范围明确包含目标执行本身及其活后代，并在开始时固定。已完成项不重复修改，跳过或取消项不悄悄改为完成；撤销只针对本次实际变更并检查后续冲突。单项与批量共用完成规则，不因入口不同产生隐藏级联。

执行关联适用规则和子项成员版本。周一完成 A/B，周二模板删 B 加 C，回看周一不能变为 A/C。模板修改默认影响明确生效点之后的新执行；已开始、完成或单独调整的执行保留事实，更新既有未开始执行须有明确范围。

单次改期保持身份：周一执行改到周二，与周二原有执行仍是两次。暂停区间不生成新应执行项，暂停前未关闭实例保留；恢复不补造历史完成或跳过，结束规则也不自动取消已有执行。连击、补做、跳过、取消和热力图口径在 U07 统一。

一次性转重复保留 Task 身份、既有执行与引用，新增未来规则并明确生效点。重复转一次性停止未来生成、保留历史；已有多次未完成执行时，须显式选择继续保留或取消哪些实例，不能悄悄合成今天一条。缺少范围时返回需补充目标。

### 现状差异与验收样例

以下是业务调整，不能称为单纯等价重构：

| 当前源码事实 | 推荐调整与影响 |
|---|---|
| 一次性父完成级联子项；重复父完成、重开及子项反推又不同。见 [SwiftDataTaskRepository.swift](../AreaChain/Services/Repositories/SwiftDataTaskRepository.swift) 第 125 行、[SwiftDataRoutineRepository.swift](../AreaChain/Services/Repositories/SwiftDataRoutineRepository.swift) 第 233、284 行 | 普通完成按已确认范围执行，统一整组、重开及单项批量规则 |
| 恢复重复事项补写暂停期 skipped/done，执行成员依赖当前模板。见 SwiftDataRoutineRepository.swift 第 132 行、[Models.swift](../AreaChain/Domain/Models.swift) 第 122、130 行 | 保存生效规则、暂停区间和历史成员，统计从真实事实推导 |
| 互转新建 UUID、软删原对象，子项也换身份。见 [ItemConversionService.swift](../AreaChain/Services/ItemConversionService.swift) 第 5、56、86 行 | 同一事项变更未来规则，历史及多个遗留执行明确处置 |
| 图片按哈希聚合，文本附件按名称取首个匹配。见 [AttachmentPoolStore.swift](../AreaChain/Services/AttachmentPoolStore.swift) 第 153、198、250 行、[InputAttachmentResolver.swift](../AreaChain/Services/Repositories/InputAttachmentResolver.swift) 第 63、81 行 | 逻辑资源与字节复用分离，稳定目标及出现位置取代名字绑定 |
| 手记是字符串，但已有基线、冲突及失败保留草稿。见 Models.swift 第 310 行、[DiaryEditorSession.swift](../AreaChain/Features/Diary/DiaryEditorSession.swift) 第 228、279、317、371 行 | 保留编辑承诺，扩展块、关系、暂存资源的一致提交，合并另行验证 |
| 甘特拉伸写展示存储，实际改期另走变更。见 [GanttPage.swift](../AreaChain/Features/Gantt/GanttPage.swift) 第 443、472 行 | 按已确认目标建立真实计划区间；旧展示跨度不等于新业务时间 |

下表是后续实现的合成验收规格，本轮没有执行这些场景：

| 场景 | 应观察到的结果 |
|---|---|
| 截图同时用于记录与事项，再移除事项引用 | 记录仍引用同一资源，没有复制或误删源 |
| 同资源出现两次、改名、移动块 | 出现关系稳定，不重新按名字匹配 |
| 图片更新后读取旧 OCR | 标明输入版本及陈旧状态，不覆盖人工修订 |
| 回收被引用对象后恢复 | 引用表达受权限约束的回收状态，恢复重新连接 |
| 正式引用剪贴板图片后清理历史 | 正式资源仍可读，提升失败不虚报保存 |
| 私密资源被普通内容引用或处理 | 锁定时不泄露敏感正文、图像、元数据或反链信息，派生保护保留 |
| 周一执行移到已有执行的周二 | 两个执行身份和结果独立，提醒、撤销不串目标 |
| 修改子项模板再回看旧执行 | 旧成员及执行事实保持，新模板影响范围明确 |
| 暂停恢复且此前有逾期执行 | 旧执行可继续处理，暂停期不造完成或跳过 |
| 待处理父执行及其子项执行整组完成后撤销 | 范围包含父执行本身和活后代，按相同资格规则完成；仅回退本次实际修改，不改动原已完成或跳过、取消的项 |
| 多次未完成执行转一次性 | 明确实例处置，身份及历史不静默丢失 |
| 并发编辑、缺资源或关系提交失败 | 不覆盖唯一草稿，不把部分成功报告为全部成功 |

### 时间与提醒

本节是 U07 推荐稿。真实计划区间、区分计划已过与截止逾期、补做可以恢复连续完成而不改变准时事实，均已有用户确认。其余细则继续作为推荐；业务规则、平台约束和未验证项分开，不把日历标准或 API 默认值直接当作产品决定。

#### 时间值与计划区间

| 时间概念 | 推荐契约 |
|---|---|
| 原始执行槽位 | 记录重复规则生成的哪一次机会及来源版本，身份不随改期改变 |
| 当前计划 | 未安排、仅日期的全天区间，或带明确时区解释的时刻区间；单日安排是简化表达 |
| 截止 | 独立的仅日期截止或绝对时刻截止，可缺省；不从提醒或计划结束自动生成 |
| 提醒 | 明确的绝对时刻，或相对某个计划/截止锚点的规则；可有多个，不能以对象 ID 混同不同执行 |
| 执行事实 | 实际开始、完成、重开等发生时间，另保留记录或更正时间及来源；改期不改事实 |
| 统计上下文 | 明确日历、统计时区、时间范围、执行集合、层级、计划基准版本与观察时刻 |

内部区间推荐采用含开始、不含结束的表示。用户输入“7 日到 9 日”时，全天区间覆盖 7、8、9 日，内部结束日期为 10 日；按民事日期加一天，不用固定 24 小时替代。时刻区间要求结束晚于开始，只有一个时刻的安排须明确为时间点，不能暗补 30 分钟。未安排不等于今天全天。

仅日期保持民事日期含义，界面语言变化不改变它；涉及“当天结束”的判断必须带明确归属时区。默认定时安排绑定创建时明确的安排时区，其他设备可换算显示并注明原时区。跟随当地时间是显式模式，需要确定有效时区的更新来源；各设备不能分别漂移共享执行，来源与责任推荐见[跨设备责任与副作用](#跨设备责任与副作用)，具体协调协议仍待验证。

按已确认方向区分“计划已过”和“逾期”：未关闭执行超过计划结束，显示计划已过；只有超过明确截止才判定截止逾期。无截止不虚构截止，二者都可进入待处理查询。只有计划开始点而无结束时，不推断计划已经结束。日期截止在所属时区次日开始进入逾期；时刻截止在明确时刻之后进入逾期。相应准时判断分别使用次日界限之前、或不晚于时刻截止。

事实时间未知时保留未知，导入和补记不能伪造为服务器时间、同步时间或计划日期。更正实际完成时间是明确操作，记录更正来源，不能通过普通改期暗中调整准时表现。

#### 改期、重复和时间异常

移动整个计划与拉伸区间是不同操作。推荐日历按日期拖移保持当地钟点及民事跨度；明确“延后若干小时”按经过时长解释，保持时刻区间的经过时长。甘特拉伸只调整选定端点。单次改期不改执行身份，撞到另一执行的日期也保留两次。

相对计划锚点的提醒随对应锚点更新；独立绝对提醒与独立截止默认保持原值。若需要连截止一起移动，动作显式表达范围。子项保留单独调整的例外；整体移动子项是明确的集合操作，不能以窗口拖动隐式覆盖所有子安排。

按日历重复与按固定经过时长重复分别表达，例如“每天当地 9 点”不等于每隔 24 小时。规则包含明确日历、时区、起点、生效范围、结束条件及例外策略；具体支持的周期表达由完整功能范围确认，不能凭底层库支持推定全部可用。

修改一次执行只创建该次例外；修改本次及以后按原始执行序列确定边界，不按已被改动的当前日期重新归属。旧规则、暂停区间、已开始/完成执行及手动例外保留来源；应用到既有未开始执行必须明确范围和影响，不能用当前星期掩码重算全部历史。

暂停阻止暂停区间的新应执行项，保留此前未关闭实例；恢复不补造完成或跳过。取消一次执行、暂停系列、结束未来规则和回收对象分别处理。规则本身没有生成的机会不进入排定分母，也不记为用户跳过。

日期与时钟异常推荐如下；策略须写入规则并在创建时可解释，不在运行到异常日时临时猜测：

| 情况 | 推荐结果 |
|---|---|
| 明确输入不存在的单次日期或时刻 | 在当前输入环境说明问题与可选解释，不静默改成另一日 |
| 每月固定 31 日或每年 2 月 29 日遇到不存在日期 | 该规则不生成本次；“月末”是另一种明确规则，不自动把 31 日改成月末 |
| 重复墙钟时间遇到夏令时缺失时刻 | 推荐顺延到当日下一有效时刻并保留原意；若整日不存在，明确无本次，不跨日补造 |
| 夏令时造成同一墙钟时间出现两次 | 默认只产生第一次对应的一次执行；需要两次须明确规则，不因钟表回拨重复创建 |
| 民事日期偏移与小时偏移跨夏令时 | 分别按日历或经过时长计算，不互相替代，显示实际落点 |
| 时区规则变化或不同设备规则数据不一致 | 不重写历史瞬间；未来解释差异显式核对，不能各端悄悄认定不同执行 |

平台和交换边界另行验证：[Apple Calendar](https://developer.apple.com/documentation/foundation/calendar/nextdate%28after%3Amatching%3Amatchingpolicy%3Arepeatedtimepolicy%3Adirection%3A%29)提供匹配与重复时刻策略；[RFC 5545](https://www.rfc-editor.org/rfc/rfc5545.html#section-3.3.10)对无效重复日期和不存在时刻有跳过规则。因此应用内顺延策略不能直接宣称与外部 RRULE 等价，导入导出须转换为明确例外或说明无法无损表达。实现还需按支持系统验证，资料存在不代表兼容已通过。

#### 处理进度、完成率与活动

所有入口读取同一执行事实和冲突解析结果，再按明确指标计算；同一执行不能在今日列表用第一条、在待处理用任意闭合、在图表用跳过优先分别解释。未解决冲突及查询覆盖不足单列，不以零条或全部完成代替。

| 指标 | 推荐口径 |
|---|---|
| 当前列表处理进度 | 对本次明确集合 P，已完成 C、已跳过 S、已取消 X 均属已处理；进度为 (C+S+X)/P，分项可见 |
| 计划完成率 | 同一计划基准集合中 C/P；跳过和取消不计完成，也不静默从原计划分母移除 |
| 截止准时率 | 以同一截止基准版本中已到评价时刻的执行为候选；已知可比较集合 Q 中按截止有效完成的数量 A，展示 A/Q；未知集合 U 单列，未到评价时刻者暂不纳入 |
| 有效完成活动 | 默认按有效 completedAt 和选定统计时区归日，跨日补做计到实际完成日 |
| 计划履行视图 | 按保存的计划槽位与基准展示完成情况；补做可更新履行结果，不声称当日发生完成事件 |
| 活跃天数与连击 | 活跃天数按实际完成日去重；连击按明确的执行机会序列，不能混称连续自然日 |

P 为零时显示无适用数据，不显示 100%。当前清单可随用户安排更新，指标必须表明它是当前清单；历史计划报告使用有版本的基准，修改规则、取消、回收或改期不能静默粉饰过去分母。修订计划和原计划可分别查看，不能混用分子分母。永久删除导致证据不足时明确覆盖缺口；不为稳定图表秘密保留被要求删除的敏感正文，保留策略留 U05。

截止准时率的推荐集合明确如下：先从同一计划报告的截止基准版本选出候选 E。时刻截止须早于观察时刻；日期截止须在所属时区的次日已经开始。尚未达到这一评价条件的执行，即使提前完成、跳过或取消，也暂不加入该指标，仍可出现在处理进度中。更换计划或截止基准要明确显示为另一报告视角。

E 中状态冲突未解决、或已完成但完成时间无法判断的执行归入 U；其余为 Q。Q 中有效完成且不晚于时刻截止、或早于日期截止次日边界的归入 A。迟完成、到期仍未完成、跳过、取消均留在 Q，贡献为零；完成后已重开者按当前未完成计零，其历史完成事件仍保留。日后补做超过相同截止边界，Q 不变且 A 不增加，因此恢复连击不会提高该基准的准时率。

若有 U，只能明确展示“已知可比较部分 A/Q，另有 U 未知”，不能把它标为总体准时率；Q 为零不显示百分比。无法确认候选集合覆盖完整时，不输出全库准时率。例：6 个已到期执行中，按时、迟完成、仍未完成、跳过、取消各 1 个，另 1 个已完成但时间未知，则已知部分为 1/5，另有 1 个未知；按时的那项重开后已知部分为 0/5，历史完成事实不被抹去。

默认总览按顶层执行计量，子项进度单列直接子项；叶项工作量使用明确的另一种计量范围，不把父子孙混合累加。跨日区间可出现在多天，但同一统计集合内按执行身份去重；同日两次独立执行仍分别计数。事项数量与待执行次数分别表达。

完成后重开会移除该执行当前有效完成量，再次完成以新的有效完成事实计一次；真实活动历史仍保留完成、重开等事件，不把反复切换统计成额外工作量。历史准时结论关联当时使用的截止版本，完成后改截止不默认洗掉迟到记录；明确更正另行留痕。

#### 连击、补做和取消

推荐将连击定位为连续完成的执行机会数，准时表现另算。完成加一次，明确跳过或取消可连接前后机会但不增加次数；只有跳过/取消不产生正连击。非排定和暂停区间不制造机会，也不制造完成。

尚未到评价边界的未完成实例不立即记失败，也不能当成完成跨过它增加已确认连击。默认评价边界优先采用该次明确截止，其次计划结束；纯日期安排到所属时区次日开始。只有开始点且没有可证明评价边界时显示待评价，不用提醒时刻或任意默认时长判断。未来机会不预支当前连击。

已过评价边界仍未完成形成缺口；按用户已确认的口径，后续明确补做可以修复连续完成序列，但实际完成时间和原迟完成事实保留，准时率不会因恢复连击而提高。若另提供按时连击，应作为不同指标明确命名，不覆盖这里的连续完成口径。

单次改期仍是原槽位，不能与目标日机会合并或重排其身份；评价边界的修订需可追溯。连续片段计算、当前/最佳连击及未决片段显示应有独立样例，不能用某个视图的计数覆盖所有指标。

#### 提醒定义、投递和系统回执

共享提醒定义保存关联执行、绝对或相对时间语义、启停、版本、接收目标及保护要求；设备本地维护权限、排程标识、排程版本和失败状态。通知动作携带稳定执行身份，昨天的通知跨午夜点击仍处理昨天那次，不能改成回调当天。

推荐默认指定接收设备，允许显式设备集合；多设备投递不是自动开启的副作用。手机和手表的实际路由或镜像需平台核验。定义已同步不等于另一设备已排程；离线状态、后台未刷新和系统交付缺少证据时保持未知，不承诺全局恰好一次。

稍后提醒默认仅改变当前设备这次投递，不改计划、截止或系列规则；“所有接收设备稍后”是另一个明确操作。取消本次提醒、关闭横幅、完成执行分别处理。已完成或回收实例的迟到操作不复活提醒；取消与系统触发有竞态，回执不能声称绝不再显示。

推荐恢复运行时将错过的待处理提醒合并为一条摘要供查看，不逐条轰炸历史通知；用户可明确要求重新提醒。排程失败不能仅因写了补发标记就永久停止重试。排程窗口、容量、后台补充和重试预算留 U01/U11 实测，不凭桌面行为推断手机或手表。

回执区分定义已保存、此设备请求被系统接受、被拒绝、取消请求已提交、实际投递未知和已收到用户交互。[Apple User Notifications](https://developer.apple.com/documentation/usernotifications)明确不保证通知一定送达，系统接受排程不能被产品文案写成用户已看到。私密通知不携带敏感标题、正文、图片或可推断私密内容的摘要。

#### 系统日历映射

推荐系统日历事件映射真实计划开始—结束；截止仍属于独立业务字段，相对提醒变为受支持的告警映射。只有提醒、没有计划时不自动伪造一段日程。远端拖动映射为计划修改，不再隐式改提醒时刻；允许回写的标题、区间等字段明确列出，无法映射的字段报告差异。

全天区间在交换层使用明确日期及结束边界；[RFC 5545 的事件定义](https://www.rfc-editor.org/rfc/rfc5545.html#section-3.6.1)采用不含结束的区间。不能据标准推断所有 EventKit 版本的全天编码相同，实际往返仍需平台案例。

保留专属日历范围、三方基线比较、双方冲突保留、远端删除仅解绑、未知事件不自动清除，以及部分写入可核对重试的原则。关闭同步不默认删除已发布内容。系统日历投影是用户明确配置的外部内容，不属于资料库端到端加密承诺；私密内容默认不向外发布，发送字段及条件由 U03 一并核对。

同一云日历可能被多端连接，必须有连接身份、目标日历、执行映射及发布责任，不能每端独立创建重复事件，也不能假定本机 eventIdentifier 全局稳定。跨设备协调、接管及重试机制留 U02/U04；不因映射方案存在就宣称外部写入一致性已成立。

#### 当前实现差异与验收样例

| 当前事实与源码 | 新契约影响 |
|---|---|
| [DayBoardLogic.swift](../AreaChain/Domain/DayBoardLogic.swift) 第 263 行把跳过计入今日闭合；[DashboardModels.swift](../AreaChain/Domain/DashboardModels.swift) 第 13 行只用真正完成作完成率分子 | 保留指标区别并正确命名，不能统一成一个含混百分比 |
| [DashboardProjection.swift](../AreaChain/Domain/DashboardProjection.swift) 第 120、147、299 行按安排日和当前规则投影；[HabitStreakLogic.swift](../AreaChain/Domain/HabitStreakLogic.swift) 第 286 行按日状态推进 | 保存规则及计划基准，增加真实发生时间，补做和时区切换不伪造过去活动 |
| [AgendaProjection.swift](../AreaChain/Domain/AgendaProjection.swift) 第 137、157 行按安排日判逾期；[AgendaOpenDays.swift](../AreaChain/Domain/AgendaOpenDays.swift) 有扫描范围上限 | 分开计划已过与截止逾期，区分聚合行数和执行次数，覆盖不足显式表达 |
| [DayKey.swift](../AreaChain/Domain/DayKey.swift) 第 70 行用 nextTime/first 解释本机墙钟；[ReminderPlanning.swift](../AreaChain/Domain/ReminderPlanning.swift) 第 115 行起主要按对象标识提醒 | 显式日历时区和异常策略，提醒绑定执行、定义版本与接收设备 |
| [NotificationScheduler.swift](../AreaChain/Services/NotificationScheduler.swift) 第 258 行无补发日期时回退今天，第 61 行测试通知结果依据系统排程请求 | 旧通知不串实例，保存、排程、交付、用户交互分别回执 |
| [CalendarEventPolicy.swift](../AreaChain/Domain/CalendarEventPolicy.swift) 第 32 行把远端开始映射提醒；[EventKitCalendarClient.swift](../AreaChain/Services/EventKitCalendarClient.swift) 第 92 行起用提醒生成事件 | 真实计划、截止和提醒各自映射，不能把旧 30 分钟默认事件当真实计划区间 |

以下仅是后续验收规格，本轮未运行：

| 场景 | 推荐预期 |
|---|---|
| 两次执行全部跳过 | 处理 2/2、完成 0/2、有效完成活动 0；分项清楚 |
| 6 个到期执行含按时、迟完成、未完成、跳过、取消及完成时间未知各 1 个 | 已知准时部分为 1/5，另有 1 个未知，不声称总体为 20%；按时项重开后变为已知部分 0/5 |
| 周一机会周三补做 | 原计划履行更新，完成活动在周三；连击按选择口径修复，准时事实不变 |
| 计划周一至周三，截止周五 | 周四计划已过但未截止逾期；无截止时不虚构逾期 |
| 日期区间 7 日至 9 日 | 显示三天，交换结束边界为 10 日；跨日显示不重复计数 |
| 改规则、改期、取消或回收后回看历史 | 原基准与事实可解释，当前清单与历史报告不混算 |
| 父执行完成、两个子执行未完成 | 顶层完成 1，子进度 0/2，不能显示三项全完成 |
| 同一完成瞬间在不同时区查看 | 活动归日遵循所选统计时区，执行身份及原槽位不变 |
| 不存在日期、缺失时刻和重复时刻 | 按保存策略生成或不生成，说明实际解释，不制造重复身份 |
| 昨夜通知今早点完成或稍后 | 始终作用原执行，已关闭实例不复活，稍后不改系列 |
| 保存成功但失权或排程失败 | 内容仍已保存，提醒状态明确失败/待重试，不虚报送达 |
| 离线设备尚未接收完成/取消 | 显示远端未核对，不承诺绝无重复通知 |
| 多端连接同一日历且部分写入失败 | 识别同一映射，核对并重试，不重放业务完成或盲目新建 |

## 组织 查询与命令方案

资料库保存对象；标签描述属性；手动集合保存成员关系与排列；智能集合保存查询；引用连接对象；视图按特定方式呈现同一数据。

标签使用统一身份与目录，用户名称不随界面语言翻译。标签和集合不能绕过源对象保护；按标签或集合施加保护，应作为明确规则设计。删除标签或集合默认解除相应组织关系，不删除成员对象。

新增内容可以暂时不分类。保留、收藏标记、列表置顶与窗口置顶分别定义。混合类型视图明确呈现范围，不把记录创建时间解释成任务计划时间。

### 集合层级与混合成员

用户已确认手动集合可嵌套，并允许事项、记录、收藏和资源混合加入；同一对象可出现在多个集合中而共用原内容。智能集合保存查询条件并动态展示结果，不复制成员正文，也不因为手动拖入就悄悄改写源对象使其满足查询。

隔离 QA 已接通事项、记录、资源和收藏的直接成员，以及集合回收恢复。嵌套范围和验收见[嵌套手动集合](#嵌套手动集合的接续状态)。智能查询仍属设计目标。

推荐将集合自身的导航层级与内容成员关系分开：集合层级单父、无环，内容成员可以多对多；嵌套不复制整个子集合。智能集合可以作为明确的查询入口组织在导航中，但其结果不因外层手动集合而变成一份可独立编辑的成员快照。集合身份与成员关系均进入统一版本、保护和同步规则。

本集合直接成员与包含子集合内容是不同查询范围。推荐默认展示直接成员，包含子集合是明确视图/查询选项；命令与页面使用同一范围，结果按对象身份去重。进入批量动作后冻结目标，不能因为对象同时出现在两个子集合就执行两次。混合成员只提供相应类型真正支持的操作，不把记录/资源日期当事项安排。

添加成员、解除成员、移动集合、改变顺序、保存/修改智能查询和查看范围均接统一能力。删除集合默认解除其组织关系，不删除真实成员对象；子集合归属的处理必须在相应操作中明确，不能为了移除导航项而无声清掉成员或子集合。查询结果的标题、计数、预览、导出和批量资格仍受源对象访问与回收状态约束。

验收应覆盖同一资源多集合引用、嵌套循环被拒绝、包含子集合时去重、查询变化与已冻结批量目标分离、集合删除不删除内容，以及私密成员不可通过集合计数泄露。

### 查询与目标

普通搜索、命令查询、智能集合和流程查询使用同一查询模型，表达数据空间、范围、类型、文字、属性、排序、结果范围和解释上下文。

建议默认查找当前资料库中可访问、未回收的正式内容，不叠加页面遗留筛选。回收站、临时剪贴板历史及特定集合应有明确范围。查询不创建标签、不写数据，也不自动把返回内容当动作执行。

多个普通条件默认同时满足，任意匹配显式表达。不适用、互斥或未知条件应说明，不能静默忽略。同一对象的多个使用位置不自动变成多份对象结果；内容相同也不自动合并独立对象。

名称用于发现，执行使用稳定引用。重名需消除歧义；显式目标不能被页面选择替换；当前对象来自本次捕获的上下文。全局窗口操作在唤起界面前确定目标，避免作用于命令框自身。

分页显示不改变逻辑匹配范围。批量执行应有明确目标集合、数据版本和完整性说明；本机覆盖不足时不能伪称全资料库完整结果。操作开始后不静默加入新增命中项，目标变化应复核。

智能集合保存查询条件，手动集合保存明确对象关系。动态日期可以在查询时重新解释，但进入一次操作后冻结上下文。保存查询不能留下无归属的当前页面。

私密数据的命中、计数、排序与预览使用相同可见性规则，不能先按受保护正文匹配再只遮住展示。

### 命令表达与共同调用契约

本节是 U08 推荐稿。普通文字搜索、以 / 进入命令、补全或选中候选只准备调用、明确提交才执行，已获用户确认。下列命名、参数和语法示例属于目标方案，不表示当前程序已经支持；最终动作清单从同一声明派生，不另手写一套运行时命令表。

#### 所有入口使用同一能力

| 层次 | 唯一职责 |
|---|---|
| 动作定义 | 稳定身份与契约版本、名称和别名、类型化输入输出、默认值和约束、平台条件、效果及恢复能力 |
| 入口适配 | 命令文本、按钮、菜单、快捷键、Widget、通知或流程构造同一种调用；不自行保存业务或制造授权 |
| 调用准备 | 校验可见范围、参数、目标、时间上下文及效果范围，生成可解释的本次执行意图 |
| 执行边界 | 按可信环境装配业务/平台能力，重查条件，提交实际变更并报告结果 |
| 展示与后续步骤 | 从结构化结果生成本地化反馈、帮助、历史或下一步输入，不靠解析回显文字推断成功 |

能力可以是查询、业务变更、视图操作或平台操作；共享定义不要求窗口动作持有业务数据库，也不要求简单动作模拟长任务。资料库对象、执行实例、设备和窗口是不同引用类型。跨平台不能执行的能力报告不可用，不以虚假成功维持相同菜单。

按钮回调可准备参数、维护编辑会话或向统一入口发出调用；真正产生业务效果时走共同执行边界。校验和保存规则不再分别藏在菜单、CLI、批量和 Widget 中。命令模式是共同能力的入口，不能通过再调用某个页面按钮来代替领域用例。

定义的字段按需声明：

| 声明内容 | 需要区分的含义 |
|---|---|
| 身份及版本 | 名称可翻译，动作身份与保存的契约版本稳定；未知版本不可静默按最新含义执行 |
| 参数 | 类型、必填、可空、单值或集合、默认值来源、清空语义、互斥及依赖 |
| 候选与约束 | 补全建议不一定是封闭枚举；today/tomorrow 等候选不能排除合法日期 |
| 输入输出 | 对象/执行/窗口引用、引用集合、文字、资源、识别结果等明确类型；数量和可空性可检查 |
| 条件 | 资料库及访问范围、平台和系统版本、宿主、权限、解锁、前后台、离线与资源可用性 |
| 效果 | 只读、持久变更、窗口状态、系统副作用及破坏性范围，不能只靠动作名称推断 |
| 生命周期 | 同步或长任务、能否取消、重试、撤销，以及适用的结果和恢复限制 |

#### 搜索、准备与提交

普通文字始终按搜索处理，允许同时发现内容和动作，但动作候选只能预填明确命令，不直接写数据。以 / 进入命令模式；单独 / 显示可用能力和帮助。目标中的回收站或剪贴板范围也表达为明确查询动作或查询参数，不保留“同一个 / 有时命令、有时隐式另走业务”的分叉。

完整参数和执行条件具备时，Return 或明确“执行”操作提交并原处反馈。选中补全候选时 Return 先接受候选，不能同一次按键又执行；IME 组合输入优先确认文字，不触发业务。缺参、语法错误和目标歧义在当前输入环境处理，保留原文及已填内容，不弹普通业务表单。

长正文仍在同一输入入口展开编辑。推荐单行 Return 提交、Shift+Return 插入换行；展开多行后 Return 换行、Command+Return 明确提交，并显示当前快捷键提示。粘贴多行不会拆成多条自动执行的命令，原始输入缓冲保留字符；引号外换行属于语法空白，作为正文的换行必须保存在字面正文参数或明确的数据绑定中，不能自动压成空格。补全和程序插入需保留光标、选区及原生撤销。

Esc 优先关闭候选或取消未提交确认；运行中的取消是单独意图，不能把关闭输入框当作任务已经停止。成功后可清理已提交输入，失败保留草稿；已运行长任务仍可按调用身份查看状态，不能因为输入框换了内容就失去执行对象。

原生文件选择、系统授权和受保护凭据输入作为明确条件反馈，可从命令入口触发，但不把密码、恢复材料当普通参数或命令历史保存。完整命令不依赖普通业务表单，并不取消这些已约定的安全与平台条件。

#### 语法与字面内容

推荐保留稳定英文主命令及可本地化别名，按领域和操作组织，例如 task add；最终词表由完整动作映射确定。发现可以模糊匹配，执行必须解析为确定的动作身份；模糊候选第一项不是默认执行目标。名称和参数名的规范化规则不随界面语言漂移，用户正文和对象名称不被统一转成小写。

| 表达 | 推荐语义 |
|---|---|
| /领域 操作 | 明确进入一个可校验的能力调用，后续步骤可以省略首个 / |
| 位置参数 | 仅按该动作声明绑定，通常用于主内容；不按偶然的 token 数猜字段 |
| --参数 值 或 --参数=值 | 两种等价绑定方式；未声明参数报错，不自动当布尔 true |
| 布尔、单值与多值 | 仅声明的布尔参数可省略值；重复单值、互相冲突的值报错；多值按声明收集 |
| -- | 结束当前步骤的选项识别，后续作为声明的位置参数；不关闭引号和步骤运算符规则 |
| 双引号字符串 | 保留空格及空串，支持明确列出的 \\、\"、\n、\r、\t 转义；未知转义或未闭合引号报错 |
| 单引号字符串 | 内容原样保留，不作展开或反斜杠转义；需要单引号字符时可用双引号形式 |
| 清空字段 | 与未提供参数不同，使用声明的 clear 操作或空值标记；空字符串不是所有类型通用的清空指令 |

推荐用引号之外的 | 连接类型化步骤，原 > 不作为新流水线符号。正文包含这些字符时使用字面字符串或结构化参数绑定。// 不再全局抢占“备注分隔符”，正文、URL、代码和引号里的符号必须保真；专门快捷捕获字段可显式声明标签/时间等业务解析，普通标题与正文不套 NLP。

以下仅是新语法示意，不能作为当前程序操作说明：

    /task add "买牛奶" --plan tomorrow --tag "生活"
    /find --type task --text "买牛奶" | task complete
    /image ocr --target @current | record append --target id:<record-id>
    /window pin --target @current

示例中的正文型输入端口和 OCR 文字提取须由定义声明，不能靠运行时猜测。输入解析、错误定位、补全和帮助消费同一语法树及参数声明；保留字面值、位置和光标范围，不用另一套按空格切分的补全解析器。

这是一套应用调用语言，不提供 shell 展开、环境变量替换、重定向、任意系统命令或脚本执行。OCR、网页、剪贴板、对象标题与后续步骤输出始终是数据，即使内容像命令也不重新解析。若用户明确把一段文字作为命令编辑，仍需经过准备和提交，不能通过普通插值把数据升级为代码。

#### 参数、目标和上下文

调用在明确提交后获得独立身份，持有动作身份/版本、解析后的参数、目标引用、必要基准版本、来源和冻结的时间上下文。命令草稿与运行状态分开，重试沿原调用恢复，重新执行才建立新调用。来源、设备、资料库、访问会话和运行环境由可信宿主注入；普通参数不能宣称已解锁、已获系统权限或切换到另一环境后端。

目标选择推荐如下：

| 目标来源 | 处理规则 |
|---|---|
| 明确对象或执行 ID | 按类型和访问范围解析；不存在、已回收或不适用时明确返回，不回退到焦点或最新对象 |
| 明确名称/查询 | 在获准可见范围内消歧；单目标动作多匹配时原处选择，不取第一项 |
| @current / @selected | 仅在支持上下文引用的参数中解析；提交准备时捕获，切页不改变目标；普通文字参数中同样字符仍是数据 |
| 上一步结果 | 按声明端口和类型绑定，保留对象身份、集合范围及保护属性 |
| 按钮或通知上下文 | 适配器直接传稳定引用；旧通知仍携带原执行身份，不按点击时的当天重算 |
| 缺少目标 | 返回需要目标；UI 可准备选择但不能在无声明情况下代用当前页、首项或最新对象 |

带引号的名称属于字面名称，不作为上下文标记；按类型声明允许名称发现，但最终调用保存稳定引用。集合动作明确作用完整匹配集合、选中集合还是某页结果，不能把分页第一屏冒充全体。单值输出、集合输出、空集合和覆盖不足分别校验。

事项定义与具体执行不得混用。一次性事项可按唯一有效执行解析，重复事项在多次候选时必须选择具体执行或明确集合。窗口引用属于指定设备和窗口生命周期；唤起命令框前捕获待操作窗口，执行前复核，不能把刚出现的命令框当原目标。

相对日期在一次调用中按 U07 的明确时区和观察时间解释并冻结。“都移到明天”与“各自顺延一天”是不同意图；不能用首项日期作整个集合的隐式基准。计划、截止、提醒和事实时间是不同类型，未知值、不适用与未提供参数不得混淆。

新增内容未给安排时不凭空等同今天；若某入口提供当前日，应作为声明的上下文默认值可解释地传入。动作默认值、用户显式参数和流水线绑定的优先规则由定义规定；同一单值参数收到互相冲突的来源时提示冲突，不静默覆盖。

#### 校验、授权与确认

推荐先检查可信环境和可访问范围，再解析类型化参数、目标及业务约束；在获准可见内容内消歧并冻结范围，随后取得与该范围对应的确认。执行前重查必要版本、权限和资源状态，不能确认一个标题后重新按名字选到另一个对象。

错误详情遵循同一可见范围；对无权访问的调用者，不通过“不存在、已回收或匹配了多少条”的区别探测受保护对象，也不在确认或候选中泄露其标题。能够给出具体原因的范围由访问契约明确。

普通可逆操作不加业务表单或多余确认；需确认的操作在当前入口显示具体目标、数量及后果。确认绑定动作、参数、目标集合、必要版本、环境和范围。编辑参数、扩大集合或发生影响后果的变化时旧确认失效；不因用户按过一次 Return 永久放行。

确认不等于授权。类似 --confirm 的参数只表达本次提交意图；是否满足确认要求由可信入口、实际范围和策略判断，不能作为通用绕过位。非交互调用只有既有有效授权及确认依据覆盖当前范围时才能继续，否则返回等待条件或拒绝；网关不能自动补造已确认或已解锁状态。

解锁动作的前置条件必须允许锁定状态下发起认证，但实际受保护操作仍在成功解锁之后执行。调试与预览能力由可信启动环境限定，普通命令参数不能把生产环境伪装为测试环境。密钥、凭据、确认凭据格式和撤销机制继续由 U03/U14 验证。

#### 结果、流水线与恢复

运行状态与最终效果分开，具体动作只使用适用状态：

| 状态或结果 | 必须表达的事实 |
|---|---|
| 需要输入、目标或条件 | 尚未具备执行条件，列出缺项；不能报业务成功 |
| 等待、运行中、取消已请求 | 调用仍有生命周期，发起异步工作不等于完成 |
| 已完成 | 返回类型化数据及实际效果回执；本地提交、系统操作和同步分别说明 |
| 无变化 | 目标已经是所需状态，不重复更新完成事实或制造撤销记录 |
| 查询空结果 | 查询成功但没有命中；不同于读取失败、无权限或未下载 |
| 未执行或失败 | 稳定原因类别、本地化说明、可恢复条件；如已有副作用，必须同时列出 |
| 部分完成或已取消 | 哪些效果已提交、哪些未执行或失败，剩余工作是否可恢复 |
| 外部结果未知 | 需要核对，不能假定失败后盲目重放或换设备执行 |

用户消息和变更摘要仅用于展示，后续步骤消费明确的数据端口、引用及保护属性。识别无文字与识别失败分开；保存成功但提醒失败不能合成“完全成功”或“什么也没保存”。

流水线在首次副作用前检查全部语法、静态类型、基数、参数约束及可提前判断的条件；明显第二步类型错误不能先执行第一步写入。依赖实际输出的条件在该步再次核验，静态预检不等于后续目标和权限已全部授权。

输入端口只有唯一声明的合法映射时可自动绑定；例如识别结果中的文字转记录追加正文，必须是明确适配，其他来源与保护信息保留。无转换、多个候选端口或集合对单值不匹配时提示，不把对象序列化成字符串凑合传递。

默认步骤成功后才继续；失败、取消或未知结果停止后续副作用，先前已提交效果明确保留。多个系统操作不承诺全链路原子回滚；本地单事务可以按声明整体提交。需要部分结果继续、集合遍历、补偿或跨设备接力的流程策略由 U09 明确，不能靠一句管道文本隐式决定。

重试针对同一次调用可恢复部分，已成功效果不得重复产生；不具备幂等或核对能力时明确不可自动重试。重新执行是新调用。取消仅停止可停止的剩余工作，撤销针对原调用实际变更并检查当前版本；并发新编辑、不可逆副作用和缺失撤销材料均应明确处理，不因历史里有一行就声称可撤销。

参数、数据输出、错误、历史和撤销材料遵循内容保护；普通诊断仅保存必要类别和调用身份，不保存敏感正文、口令或完整外部响应。草稿不因失败、锁定或系统选择取消而无声丢失，保存与恢复的具体保护方式仍由 U03/U05 收敛。

#### 命令现状差异与验收样例

| 当前源码事实 | 新契约要求 |
|---|---|
| [ActionCLIParser.swift](../AreaChain/Domain/ActionCLIParser.swift) 第 108、159 行的 > 仅形成一个动作的 targetQuery，竖线没有流水线含义 | 类型化多步骤是新增能力，不把现有查询文本绑定当成已支持流程 |
| 同文件第 194、221、272 行在引号处理之外切备注并对位置参数做 NLP；未闭合引号和空串缺少独立错误语义 | 统一词法、保留字面文本和空值，捕获解析必须声明，正文符号不被吞掉 |
| 同文件第 234 行重复选项覆盖，补全第 317 行另按空白解析 | 单值重复和布尔冲突报错，执行与补全消费同一语法树 |
| [ActionRegistry.swift](../AreaChain/Services/ActionRegistry.swift) 第 148、193 行在各 perform 最终解析目标前检查确认，参数约束不集中 | 完整绑定目标和参数后按范围确认，执行前再核验，补全建议与封闭枚举区分 |
| [BaseAction.swift](../AreaChain/Services/BaseAction.swift) 第 31、54、187 行主要为同步输出、消息和 diff | 结构化输出与运行生命周期独立，长任务、无变化、部分和未知结果可表达 |
| [DaybookActionButton.swift](../AreaChain/Theme/DaybookActionButton.swift) 第 129 行优先显式回调 | 业务消费者都构造共同调用，不能由按钮 ID 推断执行已统一 |
| [UnifiedSearchCLIBridge.swift](../AreaChain/Features/Search/UnifiedSearchCLIBridge.swift) 第 460 行动作候选点击可执行；[UnifiedSearchInputState.swift](../AreaChain/Theme/UnifiedSearchInputState.swift) 第 175、192 行已有 IME 保护 | 候选改为只准备，保留组合文本和候选接受优先级，完整命令再明确提交 |
| [ExternalActionGateway.swift](../AreaChain/Services/ExternalActionGateway.swift) 第 200 行起自行补确认并有缺失上下文默认解锁 | 外部调用复用可信事实与范围确认，不让输入字符串制造授权 |

以下是后续验收规格，本轮未执行：

| 场景 | 应观察到的结果 |
|---|---|
| 普通文字恰好等于动作名 | 只搜索或发现；候选准备命令，未提交不产生业务效果 |
| 中文输入法 Return、候选 Return | 先确认文字或候选，同一次按键不再次执行 |
| 引号正文含命令、管道、备注符、URL、反斜杠及空串 | 字面内容保真，错误转义或未闭合引号在原处提示 |
| 重复单值参数或相互矛盾布尔值 | 执行前报错，无最后一个覆盖或 flags 残留放行 |
| 显式目标不存在、两个同名对象、空选择 | 未执行或原处消歧，不回退到首项/最新对象 |
| 多行粘贴及长正文输入 | 不自动提交、不拆成多个命令、不丢换行，仍在同一输入宿主 |
| OCR 返回看似删除命令的文本 | 作为文字传递，绝不重新解析执行 |
| 流水线第二步静态类型不匹配 | 第一项写入也不开始；修正后按同一声明再校验 |
| 第一步已提交，第二步运行时失权或失败 | 报告已提交与未完成部分，不虚报全回滚或重复执行第一步 |
| 确认后目标集合、版本或参数发生变化 | 复核影响，旧确认不覆盖新增后果 |
| 批量明天、各自顺延、午夜旧通知、窗口焦点变化 | 各按冻结的时间和稳定目标执行，不随当前页面改变 |
| 异步解锁失败、保存后提醒失败、外部超时 | 等待、部分或未知状态准确，草稿保留且重试不盲目重放 |

## 执行 工具与流程方案

### 批量 取消 重试与撤销

执行前明确目标身份、必要版本、修改范围、子项展开和失败策略。同一事务内修改默认整体提交；系统副作用和较长流程分别报告真实结果；独立批处理是否继续必须事先声明。

本地保存、系统排程和跨端同步分别判断成功。无目标应报告未执行，目标已是所需状态可报告无需修改，不能重复改写完成事实。前置读取失败不得伪装为空集合。

取消停止可停止的剩余工作；重试针对同一次执行的失败或未完成部分；重新执行创建新的运行；撤销针对原操作实际产生的变化。结果未知的外部操作先核对，不盲目换设备重做。

撤销产生新变化并核对当前版本，不覆盖其他设备后来的修改。撤销创建内容时检查新增引用；不可逆或部分可撤销的效果要说明。输入撤销归编辑会话，业务撤销归历史与执行体系，私密撤销材料同样受保护。

用户已确认遇到不能安全撤销的业务修改时停止并说明原因，不自动跳过。撤销后发生新的业务修改时，原分支不再提供重做，其中已发生的操作及结果仍保存在历史中。

### 工具边界

本节是 U10 推荐契约。用户已确认区域、窗口、全屏截图，裁剪、旋转、文字箭头标注、实色遮挡及 OCR 的设计范围；录屏和专业修图不默认纳入。剪贴板、图片查看、收藏、窗口和文本处理继续通过 U06 对象/资源关系、U08 共同调用及 U09 流程组合接入；各端能力按前文矩阵分别核验。

#### 共同输入、输出与能力声明

| 契约 | 推荐内容 |
|---|---|
| 输入来源 | 明确资源及版本、文件选择结果、本次剪贴板观测或指定设备/窗口/显示器；不靠以后变化的当前选择恢复输入 |
| 图像解释 | 实际像素尺寸、格式、方向、色彩及坐标空间；区域与视图点坐标的变换可核对 |
| 处理参数 | 类型化的区域、变换、语言、输出格式及目标关系，具有默认值来源与适用限制 |
| 输出 | 新资源/内容版本、文字或布局结果、来源关系与实际效果回执；展示消息不是后续输入 |
| 状态 | 用户取消、无目标、目标消失、无文字、权限失效、格式不支持、处理失败与成功分别表达 |
| 保护与环境 | 处理开始及结果提交时重查访问、目标版本与运行环境，派生结果保留保护要求 |
| 外部输出 | 复制到系统剪贴板、导出文件、写相册或发给其他应用均是明确动作，不随查看自动发生 |

工具登记支持的格式、区域能力、语言、平台版本、硬件和前后台条件；未支持的输入不能默默截取一页、丢弃透明度或用空白结果报成功。质量与性能数字关联合成样本、像素规模、语言、冷/热状态与设备，基线由 U11 建立。

#### 截图与来源选择

2026-11-15 用户确认：跨屏区域输出一张合成图，保留相对位置及各屏缩放信息；默认隐藏本软件控制面板、选区边框和工具条，但用户明确选中的本软件目标窗口保留。统一最高源密度为当前工程处理选择，必须记录source/output尺度与重采样事实，不把低密度插值称原生新细节；此决定不单独授权真实屏幕/系统权限操作。

捕获模式明确区分目标显示器全屏、指定窗口、指定区域。Mac 多显示器及跨屏区域需说明坐标空间、缩放和组合规则，不能把 SwiftUI 点直接当像素，也不能选区后静默退回主屏。输出保存实际来源、捕获时间、尺寸与变换依据，元数据遵循最小必要和内容保护。

参数足够且权限/来源条件满足时可由命令直接捕获；需要区域选择或平台系统来源选择时，在该选择过程中返回结果。取消不生成空资源。目标窗口消失或选择过期时报告未执行，不改拍另一窗口；命令入口出现前捕获的目标须在执行时复核。

截图先成为独立资源，再通过明确关系用于事项或记录；保留当前“截图附到事项”的快捷语义，但由同一捕获与引用能力组合完成。命令浮层、选区工具条是否排除应有确定规则，不能误把控制界面截入，也不能默认排除用户明确要求捕获的应用内容。

新移动系统的来源选择和旧系统的截图分享/导入分别声明。捕获样例中包含录屏、音频或相机不等于本项目需要启用全部能力；选择满足已确认截图范围的最小平台路径，额外条件要先说明并验证。受系统保护或不允许捕获的内容不通过隐藏路径绕开。

#### 图片查看、编辑与导出

保留前后图浏览、缩放、平移、旋转查看、复制图片、复制引用和另存；所有入口复用同一资源查看能力。查看变换属于当前会话，不能因旋转查看就暗改所有引用者。

| 明确操作 | 推荐结果 |
|---|---|
| 查看缩放/平移/旋转 | 只改当前查看状态，不更改源资源或输出分辨率 |
| 保存裁剪、旋转、标注或遮挡编辑 | 同一 ResourceID 产生新内容版本，保留原版本条件；跟随当前版的引用更新，固定版本引用不被偷换 |
| 另存为独立资源 | 创建新的资源身份并记录来源，不强制与原资源联动 |
| 复制或导出原文件 | 明确取得所选版本的原始字节；无法提供时报告，不能用 PNG 转码冒充 |
| 复制或导出渲染结果 | 应用明确指定的编辑，报告实际格式、尺寸、透明度及必要转换，不隐式更新资料库资源 |
| 复制引用 | 返回稳定对象/版本或可分享引用，显示名称不是长期绑定身份 |

保存共享资源的新版本前，说明会影响跟随当前版本的引用；局部只想调整某一展示位置时，使用引用处的显示配置或独立副本，不能通过改名或哈希去重意外合并用户对象。

静态图处理需覆盖已确认裁剪、旋转、文字、箭头和实色遮挡。PNG/JPEG 等实际输出格式及原文件保留分别声明；导入 HEIC、GIF、TIFF、WebP 的可解码性不证明支持其动画、多帧、色彩或元数据无损编辑。选取某帧/页面须明确，不静默把多帧内容当完整静态输出。

实色遮挡的“处理结果”必须在最终输出像素中完成，不能只放一层可移除盖板；同时核对导出包中的原图、缩略图、OCR、隐藏图层及元数据是否带出遮挡内容。原资源及历史版本仍可能保留，遮挡导出不等于从资料库永久删除原始内容，也不自动降低来源的私密保护级别。

#### OCR 与文本处理

用户已确认 OCR 支持多张图片和多页 PDF，优先验收简体中文、英文及混合文本。批次固定输入对象/版本、顺序和明确页码范围；PDF 获取页图、已有文字层提取和图像 OCR 的实际处理方式分别标明，不能把提取文字层当作扫描识别质量已通过，也不承诺所有平台都具备相同本机处理能力。

OCR 输入固定资源版本、页或图、方向、整图或区域、语言及精度模式；输出识别文字、实际可提供的位置/阅读顺序、来源版本、处理配置与状态。统一资源坐标、页面方向与识别坐标的转换需验证，不能只凭屏幕上框的位置写入错误区域。

默认优先端侧识别，简体中文、英文及其混合文本为重点验证语料；界面支持某语言不代表 OCR 一定支持该语言。按 [Vision 的语言能力查询](https://developer.apple.com/documentation/vision/vnrecognizetextrequest)核对具体引擎及版本，语言不支持时说明，不悄悄换成另一语言后声称已满足。识别准确率、版面顺序和小字/旋转等能力都需样本证据，不能保证无错；其他语种按实际能力声明及独立样例验证。

“识别文字”只取得结果；“识别到记录/事项/剪贴板”是同一 OCR 能力连接明确写入目标。结果可以人工修正、复制、追加、新建或用于流程；无文字是有效空结果，错误不是空白成功。源图修改后旧结果保留来源版本，重新识别不覆盖人工修改。

2026-11-14 用户确认：多图/多页结果明确“新建记录”时默认创建一条记录，按来源和页码分段，并保留fixed来源引用；识别本身不自动新建或追加。新事项标题必须显式给出；追加核旧目标CAS，同对象脏稿按既有规则拒绝覆盖。结果写入unknown时先resolve原冻结target request，不重复追加，也不用后续人工修订重算已发请求；后续修订只影响新的明确输出操作。

文本整理通过独立的确定性动作组合，每步说明输入输出与是否丢信息；原文保留策略由用户动作决定，不把识别文本自动当命令、链接访问或系统操作。

多图/多页结果按输入和页分别保留状态，失败与无文字分开。沿 U09 默认保留已成功结果并停止等待，明确恢复只处理未完成部分；再次识别与继续原次处理分别有身份，不重复向目标追加。推荐按有界批次处理，取消、缺页、损坏、受保护 PDF 和内存/像素预算均有准确结果；不能静默只取首页或将部分成功显示为全文件成功。

确定性文本处理的推荐基础集合为首尾空白清理、去空行、换行规范、指定分隔符拆分/连接、字面替换、明确比较规则下的排序/去重及链接候选提取。规则和大小写/空白比较方式作为输入声明，输出沿来源保护并可进入流程；只有明确写回操作才修改目标，链接提取不自动访问网络。具体动作词表由这份能力集合派生，不另起每个页面的私有解析器。

翻译、生成式总结、专业表格还原、完整文档分析等是独立能力声明，不因存在 OCR 就宣称已具备。扩展必须继续接统一动作和保护契约，外部服务调用不能默认获得原始截图或正文。

#### 剪贴板与正式内容

2026-11-15 用户已确认富文本默认同时保存原格式原件与可编辑记录，并在记录保留来源引用。无法保留样式/结构时必须明确列损失让用户选择，未选择不发布有损转换；完整命令可明确接受损失，不强加额外输入表单。该决定不表示转换已实现。

2026-11-15 用户已确认默认逐文件建立独立资源、保留本次读取顺序，并另设显式「导入并建集合」。当前合成实现和来源边界见[显式导入并建集合](#显式导入并建集合)。

保留现有本机采集、暂停、跳过下一次、格式选择、过滤/检索、固定、复制、纯文本贴回和来源排除能力；不同平台按实际可用条件接入，不能将 Mac 轮询原样承诺给移动端。

一次条目代表当次捕获内容，不绑定以后变化的系统剪贴板。文字、HTML/RTF、图片和文件 URL 的保存与回写分别声明；只记录文件路径不等于拥有文件副本。固定历史条目不自动成为通用链接收藏或永久资源。

正式保留或在事项/记录中引用时，使用统一提升能力形成稳定内容与资源关系，再允许历史清理。默认同步明确保留、收藏或正式引用的条目；完整历史同步是独立选择，接收同步内容不自动改写本机系统剪贴板。

复制原内容、纯文本复制、贴回前台和保存到资料库是不同效果。没有文字时的纯文本操作明确不可用或无文本，不静默改为复制图片。贴回须核对本机权限与原目标；已安排按键不代表对方应用已接收，结果未知时不能盲目重复粘贴。

#### 链接收藏与离线资料

用户已确认可显式保存正文及必要图片供离线阅读，保留原链接与抓取时间；完整交互网页和网站镜像不默认纳入本次范围。

保存链接先生成稳定 Bookmark 对象，支持用户标题、备注、标签/集合、引用和查询，离线也可保存。获取网页标题、图标、摘要、正文摘录或离线快照是另一步骤；抓取失败不撤销已保存链接，也不虚报已取得完整离线内容。

推荐默认仅保存链接与用户提供信息，元信息抓取可显式开启；正文摘录和离线快照由明确动作选择。分别保留原始 URL、最终跳转 URL、抓取时刻、来源及结果版本；用户改过的标题和记录不被新抓取自动覆盖。同 URL 不强制合并对象，合并有明确用户意图。

网页摘录和快照进入资源与关系体系，说明包含的文字、图片和缺失部分；不承诺动态网站的全部功能离线可用。抓取不默认借用其他浏览器的登录态；特殊网络地址、认证及外部访问条件由明确输入和权限决定，不借收藏操作扩大访问范围。含敏感参数的地址及正文不进入普通诊断日志。

推荐离线结果为可阅读正文、必要图片资源及来源说明的固定版本。抓取范围、提取结果和缺失图片逐项明确，页面需要登录、脚本渲染或无法完整取得时标示受限/部分结果，不伪造全文。离线查看不为补齐内容而偷偷加载远端图片或执行网页脚本；后续打开外链、补取或刷新仍是明确动作，不递归镜像整个网站。

正文和图片按资源清单与关系绑定，重新抓取产生可追溯的新版本，不覆盖用户批注或已有人工修订。离线快照不能以“以后还可以重新抓取”为由当作随时可删缓存；其字节、固定引用、历史、保护及备份纳入 U03/U05。验收需在断网且无原浏览器缓存时检查所声明范围，缺资源明确显示，并检查新抓取与旧引用/批注不会串位。

网页返回内容始终是数据，不获得命令或流程权限。打开外部链接、复制地址、刷新信息、生成摘录和保存快照各有实际结果；文件路径与网页 URL 不混成同一资源获取能力。

#### 自有窗口、贴图与外部原窗口置顶

自有窗口操作继续共用窗口宿主契约：打开、关闭、置顶/取消、尺寸、位置和目标生命周期明确。置顶需声明 Spaces 与全屏行为，不能由设置一次浮动层级推断所有桌面场景一致。列表置顶、资源主动保留和窗口置顶不是同一状态；关闭贴图窗口不删除资源，多个窗口不共用滚动、缩放或草稿。

外部应用原窗口持续置顶是已确认目标，需保留原窗口交互，并允许正常操作其他窗口。当前公开实现路径尚未确认；自有浮窗、截图镜像、反复抬前和事件转发分别是不同效果，不计为该需求完成。

[NSWindow.level](https://developer.apple.com/documentation/appkit/nswindow/level-swift.property)说明对窗口实例设置层级，[NSApplication.windows](https://developer.apple.com/documentation/appkit/nsapplication/windows)提供本应用的窗口对象；二者不能证明可按外部 PID/窗口 ID 修改任意其他进程原窗口层级。辅助功能获准或某对象支持可写属性，也不等于获得持续层级控制。

本次已读取 [AXRaise 官方页面](https://developer.apple.com/documentation/applicationservices/axactionconstants_h/miscellaneous_defines)的搜索索引说明，但实时正文抓取未成功；本机 SDK 26.5 的 AXActionConstants.h 只确认该常量声明。该证据支持进一步查证，不能作为外部持续置顶已可行的保证，更不能推出所有技术方案绝对不可能。

候选实现须说明实际作用对象、持续保持方式及为何不干扰输入，随后使用两个合成测试应用核验：其它窗口连续输入/中文组合输入、快捷键与拖放，Spaces/全屏/多显示器，最小化恢复、关闭重建、应用重启与窗口身份复用，以及授权撤销和目标无响应。各支持 macOS 主版本分别取证；不能由单机一次 Raise 推广成任意应用保证。

私有窗口服务器调用、进程注入或要求目标应用协作属于另外的技术及分发条件，本轮未选择，也不能用来提前承诺完成。若最终可行性证据不能满足原目标，需明确回到产品范围讨论，不自行替换效果或静默删项。

#### 工具现状差异与验收样例

| 当前源码事实 | 新契约要求 |
|---|---|
| [ScreenCapture.swift](../AreaChain/Services/ScreenCapture.swift) 第 7–34 行只选一个显示器、转 PNG 返回 Data | 区域/窗口模式、稳定来源、尺寸坐标和实际状态是新增契约；当前不证明 Retina 或多屏区域精度 |
| [AttachmentPicker.swift](../AreaChain/Features/Attachments/AttachmentPicker.swift) 第 162 行截图附到 owner，文件与粘贴在第 16、56 行有不同字节路径 | 保留快捷附图，统一独立资源及关系；原文件与转码输入分别表达 |
| [AttachmentImageViewerWindow.swift](../AreaChain/Features/Attachments/AttachmentImageViewerWindow.swift) 第 129 行仅更新旋转状态，143/164 行重读原图转 PNG | 明确查看、保存新版本、复制原图和导出渲染结果，不把当前查看旋转当持久编辑 |
| 同文件第 148、175 行未用复制/写入失败决定反馈 | U08 结果以实际副作用为准，失败保留可恢复输入 |
| [AttachmentPoolStore.swift](../AreaChain/Services/AttachmentPoolStore.swift) 按哈希复用且无内容版本模型 | 字节去重与逻辑身份、版本、引用影响分开 |
| [ClipboardHistoryMonitor.swift](../AreaChain/Services/ClipboardHistoryMonitor.swift) 第 55、97、129 行保留部分格式、路径及特定回写优先级 | 不宣称任意格式完整归档，纯文本语义与文件提升明确 |
| U13 限定源码检索未发现独立 OCR、收藏或外部原窗口持续置顶实现 | 保留为新能力及待验证目标，不以相似图标、系统书签或现有浮窗代替 |

以下是后续验收规格，本轮没有实际捕获、处理图片或操作其他应用：

| 场景 | 应观察到的结果 |
|---|---|
| 双屏比例不同、负坐标与跨屏区域 | 捕获对象、像素、裁剪边界及元数据一致，不截错屏 |
| 选区取消、目标窗口移动/关闭、权限撤销 | 明确取消或不可执行，不静默切换目标或创建空资源 |
| 旋转查看后复制原图、保存编辑及导出结果 | 三类效果分别符合声明，共享引用只在正式版本更新后变化 |
| 私密图片遮挡后导出 | 输出像素及附带内容不泄露遮挡部分，来源保护不被自动解除 |
| GIF 多帧、透明图、方向及色彩信息、失效文件路径 | 转换范围和失败明确，不用 PNG 成功掩盖丢帧或缺文件 |
| OCR 无文字、不支持语言、区域/方向改变及人工修订 | 状态与来源正确，不覆盖修订，不将文本执行为命令 |
| 同一截图被事项、记录和剪贴板正式引用 | 共用资源身份，清理历史或关闭窗口不误删源 |
| 离线收藏、抓取失败、跳转及网页变更 | 链接保存独立成立，获取状态准确，用户整理内容不被覆盖 |
| 外部原窗口置顶时操作其他窗口 | 原窗口持续可用且其它输入不被抢走，镜像或定时抬前不能冒充 |
| 低版本系统或手表缺少本机能力 | 返回明确支持条件或接力选择，不显示虚假执行成功 |

### 流程定义与运行

本节讨论 AreaChain 内用户保存和运行的一串软件操作，是 U09 推荐稿。用户已确认两个默认行为：指定设备离线时等待或手动接力；中途失败保留已成功成果、停止后续步骤，修复后继续未完成部分。其余能力范围和细则为整体设计推荐，技术协议与运行证据尚未成立。

#### 完整能力范围与共同定义

推荐在同一完整方案中纳入临时串联、保存复用、参数绑定、条件分支、集合遍历、等待、有限重试、受控并行、定时和事件触发、暂停恢复及跨设备接力，不擅自将其中某类排到另一轮缩水交付。每个能力需有明确平台条件和验收证据；平台无法满足的行为应重新讨论承诺，不以未验证的替代效果充数。

流程由已登记动作和有界控制节点组成。流程自身也具有稳定身份，可以查找、引用、命名和从统一入口运行；不另引入可执行任意 shell 或脚本的隐式权限。文本与可选图形编辑使用同一份结构定义，运行完整命令不强制打开流程编辑页。

定义、触发和运行分开：

| 责任 | 保存内容与边界 |
|---|---|
| 流程定义版本 | 稳定 FlowID、不可变修订、输入输出、步骤及动作契约版本、连接、控制节点、执行与恢复策略 |
| 触发配置 | 独立身份与修订、所用流程版本、启停、来源或时间规则、参数映射、允许环境和执行设备 |
| 运行实例 | RunID、固定定义修订、实际输入及来源、初始目标和时间上下文、协调责任、分支选择、遍历成员与状态 |
| 步骤实例及尝试 | 稳定步骤身份；遍历项和子流程有稳定实例身份；每次尝试另记，不与新运行混用 |
| 实际效果回执 | 本次共同调用、已提交效果、输出或受保护引用、失败及未知结果、核对/重试/撤销条件 |

运行信息是受保护业务记录，不能用可裁剪的展示历史、撤销闭包或 UI 会话代替。恢复所必需的定义快照、输入及回执应在承诺可恢复前可靠保存；缺少材料时明确不可恢复，不从旧回显猜出正文或重新执行全部步骤。

#### 创建、保存、修改与生命周期

临时串联也形成一份本次运行快照，复用同一执行器。保存为流程产生可复用定义，不自动运行或启用触发；导入和同步定义也不自动获得本机权限或启动执行。

手动运行默认选择最新有效的已保存修订并立即固定；自动触发绑定明确修订。编辑保存形成新修订，不暗改已开始实例或自动扩大已启用触发的能力范围。切换自动触发版本时重新检查参数、目标、效果与授权范围，不能因名字相同沿用不适用的旧确认。

参数可来自调用输入、常量、固定对象/资源引用、上一步类型化输出、明确时间表达式或一个显式查询步骤。窗口、当前选择、前台应用及尚未持久保存的剪贴板内容是本机临时上下文；自动触发不暗用另一个页面的当前选择，延迟或接力时失效的上下文需重新取得或明确不可执行。

停用触发只停止新的接收，已排队和已运行实例分别处置。推荐停用时冻结尚未开始的队列并报告数量，正在运行者继续按原授权执行，除非另行请求暂停或取消。重新启用不默认重放历史事件或释放旧队列，恢复范围由明确操作选择。

回收流程默认关闭其触发器、冻结未开始运行，并请求正在运行者在安全边界暂停；界面报告正在停止的实际状态，已提交效果保留。恢复流程不自动重新启用触发。解释既有结果所需的版本按 U05 保留，永久删除的实际范围需与运行和恢复依赖核对，不能清掉定义后伪称旧任务仍可恢复。

#### 条件、遍历、等待与并行

条件是无副作用的类型化判断，读取本次明确输入或前序结果；需要新数据时通过显式查询动作取得。未知、锁定或读取失败不等于 false，不能悄悄走另一分支。首次选定分支及依据版本记录到本次运行，恢复时沿原分支继续；重新评估须作为有明确范围的新步骤或新运行。

遍历开始时固定成员身份、顺序和范围，逐项记录状态；恢复不因查询新增对象而多处理一项，也不以列表下标识别成员。空集合是合法结果时返回无需处理，不伪造成功处理数。动态再次查询和分批读取须有明确游标及完整性契约，不能暗自改变已确认集合。

默认按依赖顺序执行。受控并行仅适用于明确独立的步骤或成员，声明并发、数量和时长预算；共享同一可变目标的步骤不能仅因没有数据连线就视为独立。按默认失败策略，任一步失败后停止派发本次运行的新步骤，已在执行者按取消能力收尾并报告实际效果，不能假定其它步骤从未开始。

若显式配置逐项继续或错误分支，只对声明范围内可分类且结果已知的失败生效，最终如实报告部分结果；不能吞掉权限失败或结果未知后继续产生副作用。没有这类配置时仍按用户已确认的停止等待策略执行。

步骤间需要读取本运行前序修改时，通过已确认的输出版本衔接；不能把初始版本永远用于所有步骤，也不能静默接纳外部并发修改为原计划。冲突仍按对象和执行契约处理。

等待节点保存时间条件或事件条件及有效期，不依赖进程一直睡眠。有限重试与循环有明确上限和退出条件；流程调用流程固定被调用版本并形成子运行身份，保存时检查直接或间接递归，运行时还需深度与资源限制。未知无限循环不能因“完整能力”而默认放行。

#### 手动、定时与事件触发

| 来源 | 推荐触发契约 |
|---|---|
| 手动命令、按钮或快捷键 | 显式启动一个新运行，解析当前输入并固定；补全、保存和浏览不触发 |
| 定时 | 按 U07 的时区、时间语义及规则修订生成稳定槽位；槽位身份与执行尝试分开 |
| 业务提交事件 | 稳定事件身份、对象及版本、原始来源、提交关联、因果链；不能以 UI 刷新通知次数代替 |
| 本机系统观测 | 来源设备、实际观测身份和捕获内容；说明观测可能不完整，不把内容去重当事件去重 |
| 显式流程调用或接力 | 已登记来源和范围，固定被调用版本或待转交运行，不因数据同步自动运行 |

同一触发配置面对同一逻辑事件或定时槽位，不应重复建立本应唯一的运行。事件到达可重复，处理需保留可核对身份；触发记录与业务提交如何保持可靠关联由 U02/U04 验证，不能把进程内 NotificationCenter 当持久事件流。

来源与因果信息由可信提交和适配器产生，普通输入不能伪造“用户操作”。推荐默认不接收本流程自己产生的事件；接收其他流程或同步来源要显式声明。同步保留原事件身份，不在每台设备生成新的业务发生事实。事件链须有循环检测及有界预算，不能只用内容哈希阻止 A→B→A 回流。

剪贴板触发对应实际观测变化，不能补造轮询期间未捕获的中间内容；相同内容被再次复制仍可能是新事件。应用写回、历史复制、流程结果和系统同步来源分别处理。历史条目同步到另一设备不等于该设备发生了用户复制，也不自动写其系统剪贴板。

定时触发必须声明错过槽位策略：跳过并记录、合并为一次待处理候选，或有界逐槽补跑。推荐默认合并并等待用户选择是否补跑，不在恢复时倾倒全部历史任务；已接收运行的等待与未接收槽位的补跑分开。若需自动迟到执行，须在触发配置中明确有效期、范围和上限。时区或规则修订不静默重命名旧槽位。

#### 启用条件、设备与后台限制

每个触发器单独启用，预先明确动作范围、输入来源、目标选择规则、执行设备、效果及权限条件。保存或导入不是启用。已明确授权范围内可以自动执行；扩大范围、新增副作用或需要新的受保护条件时重新核对，不能让定时器替用户制造确认。

解锁是设备本地会话条件。敏感步骤开始、迟到结果提交、恢复及接力都重新核验访问；锁定时等待用户或报告受阻，不后台反复弹认证、不从其它设备继承解锁、不把输出降为公开。流程运行记录、参数、结果和恢复材料遵循同一内容保护，普通诊断不保存正文或凭据。

本轮用户已选择：指定自动执行设备离线时默认等待原设备恢复，或由用户明确手动接力；不能自动选择另一台设备执行。每次运行有明确协调责任，每个产生效果的步骤同一时刻只能有一个有效执行责任。同步定义、结果和进度不自动转移责任。

平台能力区分前台可执行、受限后台可执行、需用户交互和当前不可用。macOS 也要区分应用仍在菜单栏运行、已退出、设备睡眠或锁定；窗口关闭不等于后台执行服务已经具备。

[Apple BGTaskRequest](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate)的最早开始时间不保证该时刻启动；[watchOS 后台任务](https://developer.apple.com/documentation/watchkit/using-background-tasks)受系统预算和调度限制。因此“每天某时刻触发意图”不能直接承诺所有设备都能精确后台运行整条流程。应呈现已到期、等待运行条件、已开始和结果状态；通知排程不是任意流程执行的证明。具体系统版本、后台持续性和能耗预算留 U01/U11 实测。

#### 失败、暂停、取消与恢复

用户已确认默认失败策略：保留此前已成功成果，停止后续步骤并等待处理；修复后从未完成部分继续。默认不自动撤销，也不自动重试失败步骤。若流程明确配置有限重试，只有动作声明可重试、效果可核对且条件满足时才按预算尝试；权限、解锁、输入错误和结果未知不能被当普通瞬时失败循环重做。

| 意图或状态 | 推荐语义 |
|---|---|
| 暂停请求 | 不启动新的步骤，到实际可恢复边界再进入已暂停；不可中断的动作可以继续收尾 |
| 恢复 | 固定原运行及定义版本，核对剩余步骤的输入、权限、目标与输出；不换新版或扩大集合 |
| 取消请求 | 停止可停止的剩余工作，等待已开始步骤回执；已提交效果保留，取消不等于撤销 |
| 重试步骤 | 保留原步骤和效果核对身份，增加尝试记录；不会因新的尝试 ID 又产生同一效果 |
| 重新运行 | 新运行身份，按明确选择的定义和输入再做一遍，不能伪装为恢复 |
| 撤销已完成效果 | 单独发起，只覆盖原运行实际变化及当前允许恢复的部分，核对后续编辑与引用 |
| 结果未知 | 先核对外部结果或本地提交，不能按失败直接重放或转交给另一设备 |

“业务已提交但步骤回执尚未保存就崩溃”和“先记完成但业务未提交”都必须覆盖。能在同一可靠本地事务提交的效果与回执应保持一致；不能共同提交的系统效果必须有核对或明确未知状态。没有历史行、没有响应或超时都不证明未执行，不能通过比较标题或正文猜测是否已经追加。

恢复依赖本次分支、遍历成员、已完成步骤、输出版本和实际效果身份。输出暂时锁定或未下载时等待，不用空字符串继续。允许重算的纯计算可在输入版本和处理条件仍可核对时另记尝试；输出丢失不能成为重做已有副作用的理由。不可恢复的步骤明确报告需要重新输入或新运行。

长任务收尾也需重新检查取消、访问与目标版本，迟到成功不得写入已经失效的目标。运行元数据和资料保留受 U05 约束，不能无限保存私密输出；若用户清理了恢复必需资料，应如实降低可恢复性。

#### 跨设备接力

接力只在明确的边界转移尚未完成部分。请求包含 RunID、定义修订、已完成步骤与效果回执、待执行范围、目标设备及所需资源版本；本机路径、窗口、前台应用、选区和权限会话不能作为可直接搬过去的能力。

接收设备先核对定义/动作版本、目标类型、资源可用性、本机授权及执行条件，确认能接收后再转移责任。交接中、待接受、责任已转移、结果已返回和结果未知分别表达；单纯收到数据副本不算接力完成。

发送方不能因超时就假定接收方没有执行，接收方重复收到同一请求也不能启动第二次。原执行者是否仍可能运行、外部效果是否未知，在手动接力前必须核对；用户选择换设备不等于证明原步骤未发生。无法确认时停在待核对，而不是两端同时执行。

已成功的步骤和输出作为结果继续使用，不在新设备重放。无法迁移的上下文需重新取得并确认影响，不能拿另一设备的“当前窗口”替代原窗口。执行责任、重复消息、离线重入及外部结果核对的具体协议留 U03/U04；此处不是已实现的跨设备一致性保证。

#### 统一入口与实际例子

保存、查看、编辑、运行、启停触发、查询进度、暂停、继续、取消、重试、手动接力和撤销均进入 U08 同一能力登记。完整参数可由命令提供，缺项在原入口处理；可视化编辑只作为同一结构的可选呈现，不是运行前必填的第二套表单。

例如“截图 → OCR → 追加到记录 → 创建关联事项”：截图形成稳定资源，OCR 输出保留来源版本；记录追加和事项创建各有可核对效果。如果追加成功后创建事项失败，默认保留截图与记录，停在创建步骤；继续时复用前面结果，不能再次截图或再次追加。若追加是否成功未知，先核对该次效果再继续。

运行历史展示真实状态及受权限约束的结果；排队、等待设备或解锁、进行中、暂停、失败、已取消、部分完成和全部完成不能折成一个“成功”。原生输入撤销、业务变更撤销和运行恢复分别路由。

#### 流程现状差异与验收样例

| 当前源码事实 | 新流程契约要求 |
|---|---|
| [CommandHandoffContract.swift](../AreaChain/Domain/CommandHandoffContract.swift) 第 3 行说明其身份不是认证凭据；[CommandHandoffCoordinator.swift](../AreaChain/Domain/CommandHandoffCoordinator.swift) 第 11–15 行仅有内存宿主与票据 | 现有本机查询宿主交接不能作为持久运行或跨设备协议 |
| [UnifiedSearchProductionAssembly.swift](../AreaChain/Features/Search/UnifiedSearchProductionAssembly.swift) 第 75、168 行起装配并唤起本机工作台 | 切换本机输入宿主不等于远端步骤执行，跨端另有版本、数据和责任协议 |
| [ActionHistoryStore.swift](../AreaChain/Services/ActionHistoryStore.swift) 第 5、100、229 行是可裁剪展示历史和撤销材料；[ActionRegistry.swift](../AreaChain/Services/ActionRegistry.swift) 第 161 行先 perform 后记录 | 运行及效果回执需独立持久契约，历史落盘不证明崩溃可恢复 |
| [BoardEvents.swift](../AreaChain/Services/BoardEvents.swift) 第 38、43 行发送无对象/版本载荷的进程内通知 | UI 刷新不能直接用作耐久业务触发或发生次数 |
| [ClipboardHistorySession.swift](../AreaChain/Services/ClipboardHistorySession.swift) 第 297 行仅对特定历史回写确认 changeCount；[ClipboardTextWriter.swift](../AreaChain/Services/ClipboardTextWriter.swift) 第 13 行普通复制仍可进历史 | 所有来源需要明确因果和触发策略，不能声称已有全局回流防护 |
| [ClipboardHistoryMonitor.swift](../AreaChain/Services/ClipboardHistoryMonitor.swift) 第 37、47 行轮询当前内容 | 本机观测不是完整系统事件日志，内容去重不代替事件去重 |
| [PrivacyVault.swift](../AreaChain/Services/Privacy/PrivacyVault.swift) 第 120、147、182 行存在锁定、会话失效和迟到认证检查 | 保留失效语义并扩展到步骤、受保护输出及恢复，不把旧解锁复制到远端 |

本次限定检索未发现通用持久流程定义、多步骤运行及外部效果核对机制；现有专项重试、查询恢复和系统排程不能证明上述能力已实现。以下只定义后续验收，本轮未运行：

| 场景 | 应观察到的结果 |
|---|---|
| 修改已保存流程后继续旧运行 | 旧运行仍用原修订，新修订不偷偷替换未执行步骤 |
| 保存、导入或同步流程 | 不自动启用触发，不继承设备权限，不自动运行 |
| 同一事件/定时槽位重复到达 | 本应唯一的运行不被重复创建，重复尝试可核对 |
| 自己写回剪贴板、两流程互相触发 | 按来源和因果规则拦住回流，触发链预算生效 |
| 轮询期间多次复制、同文再次复制 | 只处理实际观测，事件与内容身份区分，不虚构中间内容 |
| 分支已选 A、遍历已固定甲乙后中断 | 恢复不切到 B、不自动加入新增丙 |
| 第三步失败，前两步已有成果 | 默认停止并保留结果，继续只处理未完成部分 |
| 业务提交与回执之间崩溃 | 识别已完成或未知，不因缺一行记录再次追加或创建 |
| 暂停/取消时外部操作已开始 | 如实等待回执并保留实际效果，不虚报已回滚 |
| 私密步骤锁定、资源回收或输出缺失 | 等待条件或明确不可恢复，不降级明文、不用空值继续 |
| 指定设备离线、接力回执丢失 | 默认等待或手动核对，不能自动换端重放 |
| 接力后本机窗口或选择不同 | 重新取得合法目标，不误操作另一设备当前窗口 |
| 触发停用、流程回收、重新恢复 | 新触发、队列和运行分别处置，恢复不自动释放旧任务 |
| 手机/手表后台受限或睡眠错过时间 | 状态与补跑策略准确，不声称精确运行或凭通知判成功 |

该范围用于完整重构和整体验收；内部按依赖推进不会改变已约定交付范围。持久化、授权、跨服务效果和责任转移机制的实现仍须结合 U02/U03/U04 与项目高风险边界另行核验，本轮没有实施这些机制。

## 本地优先 同步与端到端保护

### 同步与冲突方案

本节是 U04 的推荐契约。用户已确认两项产品规则：同段文字无法可靠自动合并时保留双方版本，由用户选择或合并；回收与离线修改相遇时保持回收状态，保留修改供检查或显式恢复。其余类型规则、因果表示及重入流程为设计推荐，具体算法、协议格式和运行证据尚未完成；本轮没有实现同步、操作真实资料库或连接云账户。

推荐采用“明确共同基线、按数据含义合并、无法可靠判断时保留冲突”的方向，不以最后更新时间覆盖全部内容，也不先选一套通用合并库代替产品规则。各设备收到同一组合法变化、具备相同必要基线及访问条件后，应得到相同的有效结果或冲突集合；重复、乱序和重连不能改变最终含义。离线时可以暂时不同，不能承诺所有设备随时显示完全一致。

#### 本机提交、版本与因果

每台设备独立存储，共用逻辑身份。对象、关系和必要待同步变化可靠提交后反馈本机已保存，同步状态单独表达；这不等于所有设备已接收，也不等于并发冲突已经解决。同步传播版本化变化，不重放原命令。账户和本地存储方向见[技术候选与验证标准](#技术候选与验证标准)。

以下身份各有用途，不能合成一个“最新时间”字段。名称仅为设计术语，不是已建立的类型或协议。

| 概念 | 推荐职责与边界 |
|---|---|
| ChangeID（变更身份） | 一次逻辑业务变化的稳定身份，重试、重复接收与传输换包沿用；同身份对应不同的已验证逻辑内容属于异常，不能随机选一份 |
| 业务修订与共同基线 | 保存本次实际观察过的版本或父变化，区分后续修改与彼此未见过的并发修改；缺少共同基线时不假装可以三方比较 |
| 副本与写入代次 | 区分设备、本次本地副本及其恢复历史；重装、数据库回退或计数器重置不能重用已发过的变更身份；副本身份本身不是写入授权 |
| 删除与恢复身份 | 记录明确删除操作、受影响对象/关系及恢复所针对的删除，不用相等时间戳推定同一次级联 |
| 同步基线与历史覆盖范围 | 表明当前还保留哪些因果、去重和删除依据，以及哪些旧副本必须重新取得基线；不能与密钥代次混用 |
| 保护与授权代次 | 按 U03 判断材料和来源是否仍有资格参与处理；可解密、签名曾有效或设备声称创建于撤销前都不单独证明当前接纳条件 |
| 云记录 change tag 与增量 token | 适配器的条件写入、续传及取数状态，不是业务因果时钟、删除身份或授权依据 |

设备时间可以表达用户安排、实际发生时间和展示来源，但不决定谁覆盖谁。相同业务变化因密钥轮换重新封装时，密文字节可以变化，逻辑变更和效果身份不因此变成一次新的编辑、OCR 或触发事件。

本机编辑会话保留输入与其基准修订。同步到达不能直接替换脏草稿；提交前重新检查目标和基线，干净会话可刷新。草稿恢复、正式业务版本和云镜像缓存分别持久化，不能因为同步重建而一起清空。

#### 接收、校验与发布

接收先核对环境、账户和资料库绑定、格式/协议版本、大小预算、完整性、合法来源与访问条件，再处理依赖和业务规则。未知格式、缺少基线、缺钥匙和已损坏分别表达；未解锁私密内容不能当空值参加合并。允许暂存的密文进入有保护及容量约束的待处理区，超限或拒收有明确状态，不能无限积压或悄悄丢弃唯一内容。

变化所依赖的对象、关系及资源版本可以分次到达。只有完整且验证通过的业务提交组才成为权威结果；某条关系尚待目标资料时不把它改成空关系，也不据此删除目标。各保护范围内互不依赖的变化可继续，跨范围且声明共同提交的变化不能只发布可读的一半。引用已成立但字节尚未下载，与整组业务尚未提交是不同状态。

接收记录、待合并材料、业务提交、引擎状态和游标必须形成可恢复的检查点：只有此前收到的数据已进入相应耐久状态，才保存会让引擎跳过它们的进度。密文已可靠接收不要求立即解锁，但必须保留后续处理依据。崩溃恢复允许重复取回，不能漏掉未提交变化或重复产生业务效果。

同步合并走共同领域校验、事务和提交后发布边界。索引、统计、界面及本机提醒按已提交的期望状态协调；它们失败不把业务提交改报为失败，也不允许重新执行原来的复制、导出、截图或流程步骤。

#### 按数据含义合并

| 数据或变化 | 推荐合并规则 |
|---|---|
| 普通字段 | 同值变化收敛；只有一方改变的字段沿用该变化；独立字段可组合，但必须复核整体约束。同一字段不同值且无明确领域规则时保留冲突 |
| 时间和安排 | 开始、结束、时区及模式按受约束整体检查。原来 09:00–17:00，一端改开始为 16:00、另一端改结束为 12:00，不能保存 16:00–12:00，也不静默交换、截断或猜测意图 |
| 结构化正文 | 稳定块身份帮助合并互不影响的修改；同块重叠文字无法可靠合并时按已确认规则保留双方。块的移动、删除和编辑还需核对顺序/父子约束，不能只拼接字符串 |
| 执行状态与事实 | 同一 Occurrence 的相同完成结果不制造两次执行；互斥的并发完成/跳过/取消保留冲突。确已观察旧状态后的合法重开是后续变化，不能与并发修改混淆；相互矛盾的完成时间保留来源及未决状态，不据最早或最晚时间粉饰准时率 |
| 重复规则与实例 | 模板修订、适用范围及实例例外分别处理；改期不换执行身份，更新模板不抹掉并发手动例外或重新生成重复执行。历史和已固定实例仍遵守 U06/U07 |
| 标签、引用与集合成员 | 增加、解除和成员顺序具有关系身份及所见基线；独立关系变化可组合，同一关系的矛盾变化无可靠规则时保留冲突。不能仅取数组并集、整表覆盖，也不能靠新增引用复活已回收目标 |
| 父子、块位置及手动排序 | 合并后校验单一归属、无环、成员不丢失不重复。两端分别把甲放到乙下面、乙放到甲下面时保留两个意图及一致冲突，不能永久以先到者为准；依赖争议层级的整组操作须等待解决或明确无歧义范围 |
| 资源内容 | 字节版本不可用文本规则拼接；并发编辑保留独立内容版本和来源。跟随当前版本的引用显示版本待解决；明确选定且具备访问条件的某个版本可查看或处理，不暗中决定整个对象的当前版本 |
| 流程定义 | 产生不可变修订，并验证整张图的输入输出、依赖、循环及预算。合并后的不合法图不能作为可执行版本；已有运行固定原修订，自动触发不悄悄切换修订 |
| 保护、信任及恢复材料 | 使用 U03 的专用授权和密钥协议，不当普通布尔、标量或数组合并。条件不明时等待核验，不扩大访问；不能以“取更严格值”为由销毁唯一恢复材料或跳过合法保护转换 |

多个候选都在各自本机合法，不代表组合后合法。保存冲突材料与发布有效投影分开；相同输入应产生一致的冲突描述，临时本机预览不能当权威赢家。没有争议且不依赖争议字段的操作可继续；需要争议内容的统计、计划、整组动作或触发应明确缺口或等待，不能偷偷采用有利值。

同一次执行的多个相同完成候选如何归并为稳定业务事件，必须与执行身份和状态代次一同定义、验证，不能每台设备各产生一次“完成发生”。接收、补齐事实和重新索引不是新的业务发生；已经执行的外部效果保留真实回执，事后发现冲突也不能假装它从未发生。

#### 冲突记录与用户解决

冲突记录保留对象、共同基线、候选变更集合、适用规则版本和必要来源，保护等级与其内容一致；本机时间只能作说明，不能当自动裁决依据。相同因果输入应识别为同一个未决问题，不能每次同步生成一个新冲突或反复提示已经解决的候选。

解决冲突是一项新的明确变化，指明所处理的候选及基准版本，并给出选定/合并结果。执行时重新核对：若又到达未被这次解决覆盖的第三份修改，应重新合并或继续保留冲突，不能因用户选过一次就丢掉后来的版本。解决失败保留原候选和编辑输入，不先清空冲突记录。

查看、比较、选择版本、提交合并、恢复及另存为新对象都使用 U08 的共同能力；完整命令可给出目标、候选/基线和结果，比较界面是同一功能的可选呈现，不是强制业务输入表单。待选候选尚不明确时原入口给出可选择对象或缺项，不擅自弹出第二套创建页。含私密内容的参数和结果仍遵守受保护输入、历史与日志规则。

选择某一版本不等于销毁其他版本；何时允许回收已解决材料由 U05 决定。用户明确要求永久删除时也不能以“冲突留档”为由暗中保留正文，应说明会失去哪些恢复依据，并保留协议允许的最小防复活信息。

#### 删除、恢复与引用传播

用户已确认的默认规则是：回收与合法并发编辑相遇时保持回收状态，修改保留在受保护的回收/冲突资料中供检查或显式恢复，不回到活动列表。拒绝篡改或未授权变化与保留合法编辑是不同路径，不能把可疑消息当成同等有效版本。

| 情况 | 推荐生命周期规则 |
|---|---|
| 普通回收与重复投递 | 删除有稳定身份、因果基线及范围；同一删除重试不产生新级联。对象已在回收站时，普通重复回收不刷新成一份虚假的新删除；独立并发删除仍保留各自依据 |
| 显式恢复 | 恢复指定当前已知的删除操作/版本，只撤销其效果。未见过的新删除不被旧恢复清掉；仍有有效删除时结果明确仍在回收站，不虚报已回活动列表 |
| 父对象级联 | 记录本次实际影响的成员/关系及删除身份；恢复只还原本次级联造成的删除，不还原此前独立删除、此后另行删除或已永久删除的成员 |
| 删除父对象时并发增加/移动子对象 | 保留内容和关联意图，进入待处理归属；不丢掉子对象、不自动变成活动根节点，也不以恢复父对象为由静默解决尚有争议的关系 |
| 引用与共享资源 | 解除引用、回收源对象、回收目标资源、永久删除和物理清理分别处理。删除一个来源不级联删除其它对象仍引用的资源；缺文件或未下载不等于对象已删除 |
| 永久删除 | 关闭旧对象身份在当前资料库中的恢复路径；旧编辑、旧引用和迟到流程结果不能复活它。确需从材料找回内容时，受控恢复明确产生新对象或新空间，不向原同步空间重新激活已关闭的身份 |
| 找回后的关系 | 明确建立新引用和身份映射；旧引用不凭相同标题或内容自动指向找回对象，不以隐藏别名绕过永久删除 |
| 删除后的外部结果 | 停止后续工作、处理已排程提醒及迟到结果，但不声称撤回已显示通知、抹除已导出副本或自动撤销外部日历效果；分别报告真实状态 |

逻辑永久删除完成、本机字节清理、远端密文清理及备份过期是不同结果。清理失败需可重试和准确反馈；不能承诺远程擦除长期离线设备或用户已经导出的材料。清理范围与备份推荐见[历史版本、备份与资源保留](#历史版本备份与资源保留)，具体预算和协议仍待验证。

#### 长期离线与过旧副本重入

墓碑（删除标记）、去重依据和共同基线不能只靠固定天数或“本机零引用”判定全局安全。方案必须保留足够的因果/删除摘要，或建立明确的历史覆盖与重入边界；不能同时声称无限离线自动合并、任意清理历史、有限元数据而无需附加条件。

离线副本可以保留本机未同步内容，但重连时先判断协议、基线覆盖、资料库及当前授权。缺少必要历史时推荐如下流程：

1. 可靠保留未上传变化、草稿、资源及其来源基线，按保护要求隔离；不能先清空旧库或待发送队列。
2. 停止将旧整库直接上推，取得当前可验证基线及资料库/信任状态。拉取未完成、对象暂不可读或查询覆盖不足都不能推定为空。
3. 按当前生命周期、访问和版本规则重新评估待上传意图。依据足够且合法的内容可以继续；已删除、已撤销、来源不明或缺少共同基线的内容分别待处理。
4. 无法证明旧身份仍可写时，不把“云端没找到”当作可创建。需要保留的旧内容可经明确审阅作为新对象导入，核对关系和保护映射；这是用户主动找回，不是自动同步恢复。
5. 达到当前覆盖条件后建立新检查点，保留应有的效果去重和删除约束；旧队列、提醒、流程运行与设备权限不随内容导入自动重放。

授权撤销与历史保留分别判断：已合法接纳的历史不因设备后来撤销就全部消失；撤销后才到达、尚未接纳的消息不能仅凭旧签名或自报创建时间取得写入资格。必要的内容找回经过当前授权的审阅/导入路径，不因此重新授予旧设备资格。

旧备份恢复也需判断环境、资料库、数据/保护代次、同步覆盖与恢复方式；不能一打开就把旧活对象、删除状态、触发队列和密钥资料重新推入现有空间。恢复数据、恢复设备信任和重新启用同步是不同结果，U05 继续定义具体恢复与保留流程。

#### 跨设备责任与副作用

普通内容合并与“谁可以执行下一步”分开。接收了运行副本、时间较新或云记录写入成功，不等于取得流程/外部日历写入的责任。推荐对运行、外部日历连接和其它需唯一执行者的工作保存明确的责任代次、可执行范围及效果回执；责任转移属于专用协议，不走普通字段合并。

沿 U09 已确认的等待或手动接力规则：原执行端离线时不自动故障转移；手动请求也需证明原端已停止相应范围、效果已核对，或具备对所有相关效果确实有效的隔离机制。外部系统不支持旧执行者失效检查时，单改云端“负责人”不能阻止旧端继续操作；无法确认就保留待核对，不承诺强制接管后仍绝不重复。未转移责任的原端能否离线继续，按原有授权、固定范围及平台条件判断，不让两端各自根据超时开始执行。

共享定时安排的“跟随当地时间”建议显式指定有效时区来源及变更版本，不能每台设备依据所在地独立漂移同一次执行。来源设备暂不可用时保留最近已确认安排并显示状态；变更来源与接力一样须明确，不能按最后上线设备偷偷切换。系统日历连接也需稳定映射和执行责任，观察到远端变化不让每端分别创建相同事件。

业务提交、领域事件和本机触发接纳应有可靠持久关联；同一触发配置处理同一逻辑事件/槽位时保留稳定运行身份，重复取回不再启动。跨端触发仍核对执行责任，不能靠各端自己的内存去重。与外部系统不能共同提交的效果使用可核对回执或明确结果未知，不能以没有响应推断未执行。具体条件写入、交接和崩溃恢复协议须在 U02/U03/U09 联合验证，不在此承诺跨系统恰好一次。

#### CloudKit 适配的已知边界

以下是查阅官方资料得到的平台约束，应用行为是本方案的推荐推论，不是 CloudKit 自动提供的产品保证。

| 平台事实 | 应用适配要求 |
|---|---|
| 条件保存检查记录 change tag；冲突可带服务器、客户端及可选祖先记录。[条件保存](https://developer.apple.com/documentation/cloudkit/ckmodifyrecordsoperation/recordsavepolicy/ifserverrecordunchanged)、[祖先记录](https://developer.apple.com/documentation/cloudkit/ckerror/ancestorrecord) | 保存返回的系统字段，用合法共同基线合并后重试；缺祖先时补取或保留冲突，不能最后写入覆盖密文。tag 不表示业务因果、授权或跨记录次序 |
| 获取记录变化不保证顺序。[FetchedRecordZoneChanges](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5/event/fetchedrecordzonechanges) | 按依赖、身份及版本处理重复/乱序，不能把串行回调当作因果顺序 |
| 引擎状态由应用持久保存；待发送枚举只有保存/删除及记录身份。[StateUpdate](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5/event/stateupdate)、[PendingRecordZoneChange](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5/pendingrecordzonechange) | 业务原件和待上传依据不能仅依赖序列化引擎状态。上传修订甲得到回执时，如果本机已编辑成乙，只确认甲，不覆盖乙或清掉乙的待发送状态 |
| CKSyncEngine 批次的 atomicByZone 默认 false；CKModifyRecordsOperation.isAtomic 默认 true，但受同一区域及区域能力限制。[atomicByZone](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5/recordzonechangebatch/atomicbyzone)、[isAtomic](https://developer.apple.com/documentation/cloudkit/ckmodifyrecordsoperation/isatomic) | 必须按实际 API 配置并逐项处理结果；跨区域、批次、资源文件和本地库不具有由此推导的全局原子事务。业务提交组另有完整性和恢复规则 |
| 增量 token 可能过期，需要重建缓存并重新获取。[数据库变化回调](https://developer.apple.com/documentation/cloudkit/ckfetchdatabasechangesoperation/fetchdatabasechangescompletionblock) | 重建的是云镜像及取数进度，不扩张成删除唯一的本地业务、草稿和未上传资源；完整重拉也不自动补全永久删除的历史 |
| 记录/区域缺失、用户删除区域、加密数据重置是不同信号。[unknownItem](https://developer.apple.com/documentation/cloudkit/ckerror/code/unknownitem)、[区域删除原因](https://developer.apple.com/documentation/cloudkit/cksyncenginezonedeletionreason)、[加密数据重置](https://developer.apple.com/documentation/cloudkit/encrypting-user-data) | 首次明确初始化与已绑定空间消失分别处理。保留本地内容并暂停不安全上传，核对原因与恢复选择；不能自动重建后倾倒旧库，也不能自动清掉本机唯一内容 |

这些 API 不替代业务墓碑、授权、冲突保留和历史覆盖协议。本轮未取得 CloudKit 永久保存业务删除依据、全局恰好一次或自动防复活的保证，也未运行真实账户的传输、删除或恢复。

#### 现状差异与合并验收

| 当前源码事实 | 对新体系的要求 |
|---|---|
| [CalendarReconciliation.swift](../AreaChain/Domain/CalendarReconciliation.swift) 第 129–138 行按已存本地/远端基线比较整体内容，双方变化进入冲突 | 保留有基线才判断的原则，不能作为多副本字段级因果合并实现 |
| [DiaryEditorSession.swift](../AreaChain/Features/Diary/DiaryEditorSession.swift) 第 255–270 行区分干净会话刷新与脏会话冲突 | 保留草稿保护；结构块、持久版本及跨端合并仍需新设计 |
| [SoftDelete.swift](../AreaChain/Domain/SoftDelete.swift) 第 7–38 行用同一删除时间戳恢复级联子项 | 新删除/恢复用操作及关系身份，不把时间戳相同视为分布式因果证明 |
| [SnapshotImporter.swift](../AreaChain/Services/SnapshotImporter.swift) 第 109–126 行按对象 ID 采用导入字段，包括 deletedAt | 这是显式导入，不是同步合并；旧快照不能凭未删除字段自动复活对象 |
| [AttachmentCleanup.swift](../AreaChain/Services/AttachmentCleanup.swift) 第 50–79 行根据本机引用和清理结果保留文件/重试元数据 | 本机引用检查不能证明多端、历史与未同步内容已不再需要资源 |
| [CalendarSyncEngine.swift](../AreaChain/Services/CalendarSyncEngine.swift) 第 119–130 行分别写系统日历、本地数据及账本 | 外部效果与业务回执之间有实际失败边界，不能靠同步重放修复 |

以下是后续合成验证要求，本轮仅阅读相关源码及测试定义，未运行这些场景。算法实现需同时检查有效结果、冲突集合、未丢内容及副作用次数，不能只比较最后显示的标题。

| 场景 | 必须取得的证据 |
|---|---|
| 同值、独立字段、冲突标题及非法安排组合 | 合法变化收敛，矛盾候选保留；09:00–17:00 的并发修改不形成非法区间 |
| 同块文字双改、块删除撞编辑、移动撞移动 | 不丢文字，不复制或丢失块；身份、顺序及冲突可解释 |
| 同次完成双报、完成撞跳过、观察后重开 | 不多造执行/触发，后续变化与并发区分；冲突时间不会悄悄提高完成率或准时率 |
| 模板更新撞实例改期、时区来源变化 | 稳定执行身份、手动例外及已确认来源保留，不生成重复槽位 |
| 同一关系增删、并发父子环及争议层级整组操作 | 不采用数组覆盖或先到者永久获胜，整体图有效；未决依赖不会错误批量修改 |
| 回收撞编辑、重复删除、旧恢复撞新删除 | 保持已确认的回收规则，合法修改保留；旧恢复不能清掉未见的新删除 |
| 父恢复撞子项独立删除、并发子项加入 | 只恢复对应级联，独立生命周期和待处理归属不被抹掉 |
| 多对象/设备共享资源、资源版本冲突与部分下载 | 引用仍有效，不凭本机零引用清理；选定版本可用与当前版本冲突分别表达 |
| 上传甲在途又编辑乙、部分批次失败与检查点崩溃 | 甲的回执不覆盖乙，成功/失败准确；已收/待合并/待发可恢复，无丢失与重复效果 |
| 三个副本交换次序、重复消息、中断恢复及历史压缩 | 相同合法输入最终得到相同有效数据或冲突集合；压缩不丢仍需的删除和去重依据 |
| token 过期、云区域被清空、过旧备份/设备重入 | 保住本地唯一内容，不自动清库、倾倒旧库或复活旧身份；恢复选择和覆盖范围准确 |
| 已撤销来源迟到、旧授权重放、密钥重新封装 | 不凭旧时间/签名授新资格；仅换密文不产生第二次业务变化或触发 |
| 私密锁定、缺基线、未知格式和跨保护范围的提交组 | 不用空值合并、不半发布原子业务组；独立合法变化按规则继续 |
| 冲突解决同时到达第三份修改 | 新候选不被旧解决静默吞掉，解决重试不重复写入 |
| 原设备离线、接力回执丢失、外部效果未知 | 责任未证实时等待，不两端执行；已成功效果不重做，同步不重放原命令 |

该设计不冻结同步协议、合并库或保留期限。完整重构仍须完成 U02/U03 的持久化与安全协议、U05 的历史/回收规则，以及 U11 的多副本故障测试与真实平台证据；文档一致性检查不能证明收敛、安全或跨端运行成立。

### 安全目标与密钥边界

本节是 U03 的产品安全契约与技术验证要求。用户已确认：新设备通过已有可信设备确认或独立恢复材料加入；正式启用跨端同步前完成恢复材料校验，未完成时仍可本地使用并显示恢复尚未就绪。本轮不生成密钥/恢复码、不接收真实凭据、不实现密码协议或操作钥匙串；具体算法套件、封装格式、授权消息和参数仍需独立安全设计与原型验证。

#### 保护范围与承诺边界

全部业务正文、标题、标签名称、收藏地址、资源、OCR 结果、流程定义中的业务参数、关系及含内容的历史/撤销/恢复材料，在交给云适配器之前形成受验证密文。协议必须同时满足保密与完整性，不能只把内容编码、隐藏字段或加 TLS 当作该目标完成。

普通与私密内容都具有云端保护；私密内容再增加本机独立访问门槛。锁定时，普通访问路径不能获得私密正文或可解封它的材料；保护覆盖查询、命中与计数、排序、预览、索引、缩略图、草稿、历史、流程输出和备份，而不只是在界面盖一层遮罩。

云端可能仍能观察服务账户、随机传输标识、包大小、传输时刻和协议必需的路由/版本信息。明文元数据须形成最小清单；业务对象类型、私密标记、人类可读名字及关系不能仅因被放进“元数据”就绕开保护。实际出站包及服务端结构需用合成资料检查，不宣称零流量或零关联信息暴露。

目标包含拒绝篡改、错库/错对象材料、未授权来源及可识别的旧授权重放；最新性判断与冲突协议需 U04 证明，不能只凭服务端时间或签名有效就认定当前有效。云端删除、隐瞒或拒绝服务时不能承诺仍可取得完整最新资料。

已被完全控制的获准终端、用户主动导出的明文、其它应用已经取得的副本及他人已看到的内容，不在“可以远程追回”承诺内。减少明文驻留并清理可控缓冲是实现要求，清空一个变量不证明所有内存、交换或系统副本已经物理擦除。

#### 六类职责与密钥使用隔离

| 职责 | 推荐边界 |
|---|---|
| 资料库与设备身份 | 确认环境、资料库、设备及管理资格；Apple 账户、设备名字、Bundle ID 或 UUID 本身不等于可信授权 |
| 业务内容加密材料 | 普通与私密访问域分开，按对象/资源及内容版本形成可轮换封装；具体层级与粒度由协议验证 |
| 设备身份与授权材料 | 验证设备来源和授权消息，签名/协商用途与内容解密用途明确分离，不靠共享内容密钥冒充每设备身份 |
| 本机解锁保护材料 | 使用系统安全存储、支持时的设备绑定能力及明确本机口令包装；不作为可迁移的唯一恢复来源 |
| 独立恢复材料 | 用户保管的恢复凭据与受保护密钥包，绑定资料库、版本和覆盖范围；不是 Apple 账户密码或普通标识 |
| 内容备份及其保护 | 保存特定恢复点的数据、资源与关系及所需保护材料；有恢复资格不等于具备数据副本 |

推荐使用成熟、受维护的密码学实现，业务模块只调用统一保护/访问服务；原始密钥不作为普通命令、仓储值或流程结果流转。不能为了“一个基类”把所有职责压成一把常驻的万能钥匙。

普通域可用不能推导私密域可用。尤其要检查密钥包装链和授权包缓存：不能在普通可用材料中保存一份可随时重新解封私密钥匙的包，让本机私密锁失去意义。私密授权材料在接收、持久化和再次使用时也必须受本机独立保护；本节不凭几层 API 调用宣称这一隔离已经成立。

恢复秘密不常驻普通访问域，也不以普通密钥可打开的方式存成唯一恢复副本。若协议需要保留恢复公钥或验证信息，必须证明这些信息自身不提供解密资格；具体机制在安全协议选型时核验。

#### 本机保护与平台条件

[LocalAuthentication](https://developer.apple.com/documentation/localauthentication)返回系统验证结果，应用拿不到指纹等底层认证数据；生物特征不能作为跨设备共享的密钥。单独弹一次验证框也不证明密钥材料受到访问控制，需把实际材料的保存和使用条件一并验证。

[CryptoKit 密钥存储说明](https://developer.apple.com/documentation/cryptokit/storing-cryptokit-keys-in-the-keychain)区分普通钥匙串存储与设备绑定密钥表示；Secure Enclave 导出的相应表示不是可在任意设备恢复的原始私钥。[WhenUnlockedThisDeviceOnly](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly)也不迁移到新设备，不能用复制本机钥匙串条目代替换机恢复。

算法、硬件和系统版本分别核验，不笼统沿用“Secure Enclave 永远只支持某一种算法”的旧结论。支持时采用设备绑定能力；缺少硬件或某个认证方式时，提供满足同一目标的已验证方式或明确不可用，不静默降为明文。Mac 的钥匙串体系、iPhone/iPad 的生物识别、Watch 的本机策略不能互相等同。

保留系统验证和独立本机口令的能力方向，实际启用方式在每台设备上明确配置。多个解锁途径若是“任一可用即可”，就不能宣传成必须同时满足的多因素验证；严格生物录入集合和允许设备密码回退也是不同取舍。不能只按最强的一条途径描述整体保护。

更换或移除本机解锁方式前，实际验证保留路径；新材料可靠保存并核对后再清理旧材料，不删除当前唯一可用钥匙。材料不可访问时保留密文和恢复线索，不自动生成新钥匙覆盖旧配置。

私密解锁是有限范围、有限生命周期的本机会话。普通日用不反复要求私密认证；高敏管理、授权或恢复操作另要求新鲜认证。失焦遮罩、正式锁定、系统会话失活和认证窗口的焦点变化分开，避免把正常系统认证变成自锁循环。

会话时效使用适合的单调时间与失效代次，不能仅由用户可调整的墙钟决定；跨设备授权的新鲜度则由相应协议证明，不把本机会话计数当跨端凭据。保护标记、信任状态及密钥引用也不是普通字段编辑权限，通用修改接口不能绕过专门管理用例。

锁定、退出、切换资料库、凭据变化等使旧访问能力失效；在途解密、OCR、查询和提交前后均核验，旧认证迟到不能重新打开新会话。草稿持续按保护策略封存，锁定时及时停止新的私密访问并处理已有输入；封存失败不能虚报耐久保存或留下普通可读副本，异常恢复策略需实测。

#### 新设备加入与授权范围

新设备登录同一 Apple 账户后，可以发现相应云端资料，但尚不具备解密资格。推荐的加入过程是：

1. 新设备在正确环境中建立本机身份与保护能力，生成绑定资料库、环境、接收公钥/身份及有效期的加入请求。
2. 具有有效管理资格的可信端，在新鲜认证后核对请求、接收身份和授权范围；仅相同设备名字或公钥字符串存在不代表可信。
3. 使用经审查的认证配对/密钥封装机制交付相应材料，确认内容绑定本次请求、双方身份、资料库、环境、权限和信任/密钥版本，具备重放与替换防护。
4. 接收端核验、建立本机访问保护并可靠保存，再返回接收回执；授权包已发而回执缺失时显示待核对，不能假定从未授权。

二维码、短码或链接只承载协议允许的请求信息，不把数据密钥或恢复秘密塞进普通深链。具体配对机制、消息格式和管理资格模型尚未定案，不能把扫码或按钮点击本身当完整安全协议。

授予包含私密内容的资格时，授权端须具备对应保护域的有效资格，接收端须建立自己的私密访问方式；只取得普通域资格不能显示为完整接入。设备加入不永久解锁私密内容，不复制另一设备的解锁会话。

管理操作须核对可验证的信任状态；无法确认必要的新鲜度或存在未解决的信任冲突时，等待核对，不通过旧名单继续扩大授权。普通离线使用仍按已持有的本机访问条件进行。开发/QA 身份不能凭同 Apple 账户、同团队或相同库名加入日用信任。

#### 恢复材料校验与状态

| 状态 | 能说明什么 |
|---|---|
| 本机可用 | 当前设备具备相应访问材料，可本地保存/读取，不证明丢设备后可恢复 |
| 恢复材料已验证 | 指定材料确实能恢复所声明范围的密钥，记录资料库、包版本及覆盖范围 |
| 同步已启用/可运行 | 账户与资料库绑定、授权和恢复前置条件满足；网络及平台条件仍可能使同步等待 |
| 内容备份可恢复 | 具体快照、关系和必要资源在独立环境恢复成功，不只验证口令或文件摘要 |

用户已选择在正式启用跨端同步前完成恢复材料校验。校验必须使用用户保留的材料，在不借当前已解锁钥匙或原机残留帮助的上下文中，验证真实受保护密钥包、身份绑定和普通/私密覆盖范围；仅勾选“已保存”、比对校验码或解开一个无关示例不算通过。

未校验时仍可本地使用并提示尚未具备恢复保障，不自行开启上传。恢复记录关联具体版本和保护范围，不能只存一个永久 true。正常新增对象沿已覆盖保护域使用，不要求反复输入恢复材料；更换恢复根、加入新保护域或改变关键封装时重新核对覆盖并取得必要校验证据。

恢复材料与唯一数据副本分开保存；不能仅放进它自己才能解开的同一资料库作为唯一份。恢复材料的展示、复制或导出属于高敏明确操作，使用受保护输入输出通道，不进入命令历史、日志、普通剪贴板采集或日用诊断。本轮不要求用户把真实材料提供到对话中。

没有旧设备时，凭有效恢复材料和可取得的数据副本，在隔离上下文核验恢复点及版本，再建立新设备保护与信任。恢复密钥不能恢复已经没有任何副本的数据；缺少所有有效材料和获准设备时，也不能仅凭重设 Apple 账户密码解开原资料。

若没有旧库恢复材料，但有完整的独立加密备份及其有效解锁材料，可以讨论在新资料库恢复那份快照；这不自动恢复原在线库的管理资格。恢复后的合并、切换或重建必须明确，不能自动覆盖当前云端或执行旧流程。

#### 设备撤销、材料更换与密钥轮换

| 操作 | 推荐语义 |
|---|---|
| 改本机口令或系统解锁途径 | 更新本机材料的保护方式；不自动撤销其它设备、旧备份或已复制材料 |
| 撤销设备 | 撤销其后续授权，拒绝已撤销来源；处理未来内容的密钥代次，不承诺追回已有副本 |
| 换发恢复材料 | 先验证新恢复路径及覆盖，再退役旧路径；旧材料仍可能解开持有者保存的旧包/旧数据 |
| 怀疑设备或恢复材料泄露 | 进入独立泄露处置，评估信任与内容密钥轮换、未同步变化及历史副本；普通改密码不能代替 |
| 退出/切换 iCloud | 处理传输绑定，不等于自动撤销所有设备或销毁所有本地资料 |

仅删除设备名字、改一层包装或重命名恢复文件不能证明旧材料失效。未来写入须使用不再由被撤销授权材料取得的有效密钥代次；已经拿到旧内容密钥的设备仍可能读取旧数据，所以需要明确旧版本、历史和备份的影响范围。

离线可信设备重连上传前核对信任/密钥状态，不能继续把新明文封装在已失效的旧代次下发送；已保存的本地修改保留并按受控流程升级封装。来自撤销、旧版本或状态不明设备的内容不能直接作为新业务状态，隔离核对及合法离线修改的处理交 U04。

撤销请求已保存、云端信任变更已提交、各可信端已接受、内容轮换进度及旧副本残留分别回执。超时或取消不能证明授权包没有送达；撤销不承诺全球即时生效或远程擦除所有明文。

业务内容版本与加密封装/密钥版本分开；只做密钥轮换不应伪造一次用户改文、触发重复 OCR 或破坏固定内容引用。轮换、清理和恢复须可中断核对，不在失败时删掉唯一可用密钥或唯一密文。

#### 密文包、派生数据与访问服务

推荐使用成熟认证加密机制及用途隔离，格式包含可验证版本与必要上下文绑定。环境、资料库、对象/版本、用途和密钥代次不能互换；但认证附加数据并不负责隐藏信息，敏感业务元数据仍需放在密文内，不能因为“参与认证”就说已加密。

认证上下文采用稳定机器身份和版本化编码，不依赖用户可改名字、本地化文案或显示日期。改语言或重命名不能使原内容无法解密，跨平台编码与错误处理需独立样例核对。

nonce（单次加密使用的值）、派生、封装及签名使用遵守所选算法要求。[CryptoKit 的 nonce 说明](https://developer.apple.com/documentation/cryptokit/aes/gcm/nonce)强调避免重复使用；不能用对象 ID 或设备时间自行凑重复 nonce。重发已生成密文与重新加密不同内容分别处理。密码派生算法、参数、输入编码和成本基线须单独审查与测量，不直接照搬当前常量。

密钥、口令、恢复材料不经过普通 NLP、命令大小写处理或暗中 trim；材料的输入容错、校验和真正授权分别定义。仅限制界面重试次数不证明可以抵抗离线猜测，普通按钮可见性也不等于密钥使用权限。

资源和备份的分块封装要验证文件身份、版本、顺序与完整结束，不能因单块可解密就宣称完整恢复。对未知格式或不可信长度先做边界检查；认证失败、钥匙缺失和不支持版本不回退明文、不伪造空记录或删原件。

引用不自动授予访问或传播所有保护级别。私密记录引用本来普通的资源时，须明确保护的是记录/关系，不能同时宣称源资源已变私密；若也要保护资源，明确对其它引用的影响。由私密内容复制、识别或生成的正文继承保护要求，不能因结果类型是普通文字就降级。

改变保护级别是有影响范围的操作，核对正文、资源、索引、缓存、草稿、历史、运行输出和已导出副本。普通转私密不能只换标签就宣布全部完成；存在旧明文清理或传播缺口时准确报告。降为普通或明文导出需相应授权，不由后台流程自动扩大范围。物理残留与旧副本的清理承诺继续在 U05 核验。

所有读取、编辑、预览和后台处理使用统一访问服务；私密授权能力绑定当前本机会话、环境和资料库，不能序列化进流程、URL 或另一设备作为解锁事实。普通域、恢复包缓存及设备授权包均须检查是否形成私密访问旁路。

#### 当前实现与安全验证门槛

| 当前源码事实 | 新方案需要补齐的范围 |
|---|---|
| [PrivacyVaultMethods.swift](../AreaChain/Services/Privacy/PrivacyVaultMethods.swift) 第 13 行起创建本机内容钥匙；[VaultCrypto.swift](../AreaChain/Services/Privacy/VaultCrypto.swift) 对手记/附件使用认证加密 | 扩展到全部对象、资源、关系、历史及流程的共同保护，不能把局部加密当全业务 E2EE |
| [SystemVaultKeyStore.swift](../AreaChain/Services/Privacy/SystemVaultKeyStore.swift) 使用 ThisDeviceOnly、userPresence 及非同步项 | 是本机解锁途径，不是跨设备钥匙分发或恢复协议 |
| PrivacyVaultMethods.swift 第 39 行改密码重新包装同一内容钥匙 | 改本机途径与泄露后的密钥/信任轮换分别处理 |
| [PrivacyVault.swift](../AreaChain/Services/Privacy/PrivacyVault.swift) 第 120、147、182 行及 [VaultKeyAccess.swift](../AreaChain/Services/Privacy/VaultKeyAccess.swift) 第 28 行有锁定、代次与迟到拒绝 | 保留失效思想，覆盖所有消费者及跨会话/重启边界；清空引用不宣称物理擦除全部副本 |
| [PrivateBackupFile.swift](../AreaChain/Services/Privacy/PrivateBackupFile.swift) 第 25 行起为备份单独建钥匙并读回验证；[PrivateBackupService.swift](../AreaChain/Services/Privacy/PrivateBackupService.swift) 在目标本机保护下恢复 | 备份与在线加入/恢复分开；标准动作的旧 JSON 回退路径不能当本服务或新协议证据 |

实现前需形成可审查的密钥关系、算法套件、封装格式、信任/恢复消息与状态机、元数据清单及平台矩阵；采用成熟机制并独立核对，不因引用平台 API 或密钥管理指南就宣称密码协议安全。现有代码和下列规格均不构成本轮安全验收：

| 合成验证场景 | 必须观察到的结果 |
|---|---|
| 同 Apple 账户但未经加入授权的新设备 | 可按协议取得密文或请求加入，不能直接取得业务明文/管理资格 |
| 同名设备、公钥替换、过期/重复或错环境请求 | 核验绑定并拒绝错误授权，不凭名字或 UUID 放行 |
| 普通域可用但私密域锁定 | 包括缓存授权包/恢复包在内的路径均不能恢复私密明文 |
| 授权含私密内容但新端尚无本机保护 | 不宣称完整接入，不长期保留普通可解封的私密材料 |
| 恢复校验缺私密域、用错库材料或借原机钥匙 | 校验失败或明确范围不足，不标完整恢复就绪 |
| 丢旧设备、不同设备/签名恢复、无数据副本 | 资格与数据分别判断，不能由本机绑定钥匙表示伪造换机成功 |
| 解锁中锁定、换库、改凭据，旧认证随后返回 | 旧结果不安装到新会话，输入和恢复状态按保护规则保留 |
| 撤销后离线设备重连、旧授权或旧密文重放 | 按信任/密钥版本核对，保留合法本地变化，不恢复已撤销资格或静默泄露新内容 |
| 改本机密码、换恢复材料、旧备份仍在 | 正确说明各自影响，不宣称旧副本全部失效 |
| 密文错对象/版本、分块截断/调换、nonce 或格式异常 | 拒绝不合法包，不返回空内容或重新覆盖唯一资料 |
| 私密转化、OCR、索引、通知、历史及诊断 | 派生保护和普通访问限制一致，清理未完成不报全面成功 |
| 密钥/配置提交或清理过程中中断 | 不删除当前唯一有效材料，可核对恢复且不跨环境 |
| 最低系统/硬件缺少某认证方式 | 使用声明且验证过的方式或明确不可用，不静默关闭保护 |

本节不选择未经评审的密码参数或承诺完全无泄露；安全协议独立审查、真实钥匙串/系统认证和恢复演练仍需相应授权及证据。业务合并、撤销传播和保留回收与 U04/U05 联合验证，不把文档一致性复核当成密码学审计通过。

### 历史版本、备份与资源保留

本节是 U05 的推荐契约。用户已确认回收站默认保留到主动清空，自动到期删除需明确开启；备份默认先恢复到独立资料库检查，再决定如何取回当前库。其他保留分类、恢复流程与清理条件为推荐；独立备份 24 小时恢复点目标及验证边界见[测试体系与验收预算](#测试体系与验收预算)，期限、容量、恢复时长及实际协议仍需规模和平台证据。本轮没有备份、恢复或清理真实数据。

#### 保留对象与唯一责任来源

同步让当前变化传播，历史版本保留可回看的内容状态，备份提供明确范围的恢复点，恢复材料帮助取得解密资格；四者不能互相替代。一个备份包能够解密，不表示内容和资源齐全；另一台设备同步成功，也不表示存在独立历史备份。

| 数据类别 | 推荐保留规则 | 允许释放的边界 |
|---|---|---|
| 活跃业务对象与正式资源 | 事项、记录、收藏、主动保留的截图/文件及关系是正式资料；暂时无人引用的独立资源也可以是用户保留的内容 | 按明确的生命周期操作处理，不能以无人引用、很久未打开或磁盘紧张自动删除 |
| 回收站内容 | 默认手动清空；保留恢复所需版本、关系和字节，合法并发修改按 U04 保留 | 主动永久删除，或用户已明确开启并满足条件的到期策略；普通缓存清理不触发 |
| 当前与固定内容版本 | 当前版本、显式固定版本引用、用户标记保留的版本及其资源具有保留理由 | 先明确处理相关引用/保留意图；不能把固定旧版本偷偷换成最新版本 |
| 自动历史版本 | 推荐按有意义的提交节点记录，并按可说明的时间密度和容量预算保留 | 只裁剪没有其他保留理由的旧版本；不能裁剪当前版本、未解决冲突或尚需的恢复依据 |
| 未解决冲突 | 保留合法候选、基线、来源和处理输入，沿 U03 保护 | 明确解决后按历史策略处理，或用户明确永久删除对应范围；不以普通历史到期吞掉未处理冲突 |
| 草稿与未上传内容 | 可能是唯一原件，按编辑会话、设备和基线可靠保存；已提交待同步内容仍是正式数据 | 成功转入正式版本、明确舍弃，或完成受控找回；不能当缓存或只按年龄清理 |
| 流程与处理中资料 | 未完成运行、暂存资源、已完成效果回执和需要继续使用的输出分别有依赖 | 完成/终止后按规则释放；如主动清理恢复材料，先停止相关自动处理并说明不可继续的范围 |
| 剪贴板普通历史 | 未正式保留的观测历史可按公开的数量、年龄及字节策略裁剪，具体默认值待测量 | 已保留、收藏、正式引用的内容先成为耐久对象/资源；裁剪原历史不影响正式内容 |
| 可重建本机缓存 | 缩略图、索引、已有可靠来源的下载副本与派生显示数据 | 能重新取得/生成且无唯一内容、未完成操作或明确离线保留需求时驱逐；不产生业务删除 |
| 同步协议依据 | 删除摘要、因果基线、重入边界和效果去重依据按 U04 保留 | 由协议覆盖与重入条件决定，不跟着界面历史条数或缓存期限裁剪 |
| 备份包及恢复材料 | 按明确目的、完整性、依赖链、位置和用户保留策略管理 | 自动轮换不能先删唯一可用恢复点再尝试生成新备份；用户明确删除另行说明实际后果 |

“保留理由”不是页面各自维护的计数。推荐由领域定义对象/版本的存活、引用与保留规则，LocalData 管理可靠清单和字节状态，SyncCore 提供跨端覆盖及重入依据，应用层协调清理/备份/恢复计划，平台适配负责文件目的地与访问条件。共享接口按职责拆分，不建立包办所有对象、云端和窗口的万能基类。

事项、记录、资源查看器、剪贴板、流程和设置共同查询这一来源；页面不各写一套“孤儿”“过期”“安全可删”的判断。保留理由附对象/内容版本、来源和范围；计数只是可核对的派生结果。读取清单失败、私密范围不可读或引用覆盖不足时是未知，不能当作零引用。

#### 版本、撤销与恢复旧内容

用户可见版本、操作列表、撤销材料、编辑草稿和底层同步日志分别定义。推荐每次可靠业务提交都有可追踪变化，但不把每次按键都永久展示为一个版本；编辑会话可形成有意义的版本节点，压缩中间记录仍需保留同步、冲突及恢复所需依据。

恢复历史版本是基于当前对象和基准修订产生新变化，不把全库时钟倒退。它可以恢复指定正文/字段，但必须核对当前关系、保护与生命周期：恢复旧正文不自动解除后来设置的私密保护、恢复已删资源、覆盖新安排或重放完成事件。对象已永久删除时遵守 U04，只能明确找回到新身份或新空间。

历史查看与固定版本引用也受当前有效访问控制约束，不能用旧版本绕开私密锁；普通转私密时，库内保留的历史、草稿、冲突、派生索引和受管副本需纳入保护转换的实际范围。已导出备份或其他设备已有副本不能声称自动消失。

自动历史建议分层保留近期较密、远期较疏的节点，并支持用户明确保留重要版本；具体间隔、数量和字节上限尚未选定。若采用差分存储，清理中间版本前须重建或保留后续版本所需依赖，不能只按日期删除文件。保留期限从明确的提交/保留事件计算，不能用设备漂移时间直接授权不可逆清理。

裁剪操作列表不等于删除对象版本；撤销材料过期也不等于原操作未发生。撤销仍检查目标当前状态和可恢复范围，不从没有历史行推断可以再次执行。容量不足时先减少可重建缓存、提示受影响操作；必要时停止新写入并保住现有输入，不静默挤掉唯一草稿、正式内容或未解决冲突。

#### 回收站与永久删除范围

已确认默认手动清空。界面和命令提供查询、恢复、选择性永久删除及清空当前明确范围的能力；“清空”不能隐含跨资料库、跨环境或删除无法审阅的私密内容。自动到期策略作为单独配置，明确对象范围、起算事件、期限和例外；在旧数据上启用时先展示既有受影响集合，不一开开关就立即清掉全部积存。

永久删除的影响计划绑定环境、资料库、目标身份、版本及范围；执行前重新核对，变化使原计划不再适用时重新准备。私密影响清单受访问条件约束，不能在锁定状态泄露名称、正文或反向引用；缺少必要访问时不伪称已完整检查。

| 范围 | 推荐处理 |
|---|---|
| 选定对象自身 | 关闭原身份的恢复路径，处理其当前正文、自有历史、冲突候选、对应草稿和库内受管派生副本；不能只删列表行却暗中保留可恢复正文 |
| 引用该对象的位置 | 保留可解释的不可用引用或按明确计划解除；不删除引用者的其它内容，也不自动指向同名的新对象 |
| 共享资源及复用字节 | 删除来源对象不删除另一个正式对象仍有权保留的资源；物理字节被合法对象共享时，逻辑删除不等于这些字节已从所有位置消失 |
| OCR、独立副本及其它派生对象 | 已成为独立正式内容者不因删除来源就自动销毁；需要一并删除时明确扩展目标范围及引用影响，不能靠名称/哈希猜测全部副本 |
| 进行中的编辑、处理与流程 | 协调停止新提交，保留取消/结果未知的真实状态；迟到结果不能复活旧身份。若清理后不可恢复，应在计划中明确 |
| 受管历史备份 | 标明哪些仍含该内容，并提供明确的备份删除或重建选择；不能静默重写已验证备份或仍宣称该内容在所有恢复点已消失 |
| 外部导出、用户另存及离线副本 | 告知应用当前无法确认或清理的范围，不宣称远程擦除、全球即时删除或物理不可恢复 |

用户明确要求删除的正文不能为了统计、排障或协议去重无限保留；只保留协议必要且受保护的最小身份/删除依据。清理需区分逻辑删除已提交、本机清理、远端传播、远端字节清理、备份处理及不可控副本，不能用单个“全部删除成功”掩盖未完成项。

自动保留与清理遇到仍有依赖时应保留或等待。用户主动永久删除则核对如何解除依赖、停止恢复和关闭旧身份，而不是永远以“某设备未上线”为由拒绝任何删除；未上线设备重入按 U04 处理。这不会授权删除其他对象仍在使用的共享内容。

#### 本机缓存与跨端资源清理

普通清缓存只处理本机可重新生成/取得的副本，不清空回收站、不裁剪正式版本、不清理唯一待上传字节，也不把本机缺文件同步为逻辑删除。用户指定离线可用的内容具有本机保留意图；解除离线保留后才参与相应缓存预算，系统已清掉的内容要如实显示不可离线读取。

仅凭远端曾经返回上传成功不能删除本机唯一安全副本：需核对目标环境/资料库、确定资源版本、实际完整性和可用访问材料，以及本次保留/恢复承诺。源站链接随时可能变化，收藏的下载正文或 OCR 人工修订也不能因为“可以再联网”一概视为可重建缓存。

建议资源清理经过以下可恢复边界：

1. 从已验证清单计算候选，核对活对象、版本引用、回收站、冲突、草稿、运行、备份依赖和主动保留意图；范围不完整则停止相应删除。
2. 固定候选版本与清理操作身份，协调正在读取/写入的消费者及新引用，记录尚未完成的清理工作；不能按后缀或修改时间删除另一操作的暂存文件。
3. 在真正释放前重新核对资格和存储归属，防止计划后新引用、资源替换、路径变化或另一进程写入。数据库、文件和云端删除不是天然同一事务。
4. 文件/远端删除逐项留回执，失败保留重试依据；迟到回执不删除已经换代的新内容。逻辑释放量、估计空间和实际可用磁盘变化分别报告。
5. 完成后只清除不再需要的清理元数据，保留 U04 所需删除与去重依据；索引、缩略图和诊断中的相关受管副本也需处理。

全局清理不能仅用某台设备的引用计数或固定 TTL（存活期限）证明安全。必须能证明所采用的同步覆盖/历史代次足以处理已接受依赖，或使过旧副本进入明确重入流程。不能承诺被回收历史版本在任意多年离线后仍可取得；旧副本的未上传内容仍先保全，缺失资源如实表达，不能假造空内容或偷偷恢复旧身份。具体全局判定与压缩算法未定，须用 U04 的乱序/离线反例验证。

#### 备份种类与内容范围

| 产物 | 推荐定位与约束 |
|---|---|
| 内容交换导出 | 供阅读或迁移所选内容，可使用文本、Markdown 或结构化格式；明确关系、格式和资源损失。它不是完整资料库备份，明文导出仍需相应范围与访问条件 |
| 资料库恢复备份 | 具有明确逻辑恢复点、范围和受保护清单，包含该范围内正式内容及必要字节，能在独立环境验证恢复；推荐默认加密 |
| 本机安全快照 | 帮助操作前回退或排查错误；若与原库同设备/同故障域，不称为丢设备后的独立保障 |
| 增量备份 | 若采用，明确依赖的完整基包和后续片段，验证整个链；单个片段不称为独立可恢复，轮换不能删掉仍被依赖的基包 |
| 恢复材料 | 受保护的密钥恢复或备份解锁材料，按 U03 独立保管与校验；材料本身不含全部业务内容，也不能补回已没有副本的资源 |

推荐“完整资料库备份”覆盖声明恢复点内的活对象、回收站、尚保留的历史/冲突、对象和版本身份、关系/块/表格结构、集合与共享定义及可迁移偏好、相应保护信息和库内所需资源字节。尚无人引用但主动保留的资源、正式保留的剪贴板内容也必须纳入；不能只备份某几张旧模型表后宣称全部功能可恢复。

本机已可靠保存但尚未同步的业务变化纳入恢复范围，并保留其来源/基线供检查；已可靠保存的草稿按声明的编辑会话范围保存为草稿，不自动提交。未提升为正式资料的普通剪贴板历史默认不纳入完整资料库备份，若用户选择附带则单独列明；“完整资料库”不等于所有设备临时观测和窗口状态。

流程定义、必要运行/效果依据以及保留的输出需要支持安全解释和明确恢复，但备份中的触发开关、运行责任、系统排程与待发队列不能直接成为新设备的执行许可。恢复后按 U09 冻结并核对；已成功效果和结果未知均不得自动重放。

缓存和可重建索引可排除；设备本地权限、解锁会话、签名/账户凭据和可信设备资格不能当作可搬运配置自动恢复。备份应带足保护与版本说明，但不能把本机秘密或旧授权复制进去冒充新设备已获授权。

外部文件链接备份其关系与来源说明，不凭路径宣称外部字节已保存。若需要把外部文件内容也带走，应在有权读取的范围明确收录；云端尚未下载的库内必需资源则须取得并校验后，才可声称该范围完整。缺字节、缺权限或无法解封时等待，或生成明确标注缺口的部分产物；不能静默跳过。

备份涵盖的是已声明逻辑边界和覆盖范围，离线设备尚未送达的内容不能凭时间戳声称已包含。“完整”不等于整个多端资料库在同一真实时刻的最新全局状态；需明确本次已包含哪些来源、哪些尚未知，而不是只显示文件创建时间。

#### 生成、验证与保管备份

推荐由统一备份协调能力固定逻辑恢复点和资源版本清单，在生成期间保留所需字节及依赖；并发的新编辑可以进入之后的恢复点，不能把不同时间的对象、关系和资源随意拼起来。清单本身经过认证，描述格式/契约版本、空间和来源、恢复范围、必要保护材料、资源数量/长度/摘要、依赖及排除项；敏感清单也在受保护范围内，摘要不替代来源认证。

生成到独立暂存产物，检查写入、完整结束、认证及内容清单，达到声明的耐久条件后才发布。路径存在、写入返回或包能打开都不能单独当作完整恢复证明。替换现有备份必须保留明确的失败边界；若新包已发布后另一步失败，反馈“已生成但后续检查/登记未完成”等实际结果，不能假称目标从未改变。

预览、校验和恢复计划绑定实际包内容、格式与目标基线；预览后文件被替换或目标变化，不能沿用原确认。解包不信任文件名/路径，校验长度、总量、身份唯一性、父子/引用约束、帧顺序、截断、尾随内容及来源完整性。资源预算在读取或展开大内容前生效，不把不可信包一次性无限载入内存。

完整备份的恢复材料需要证明覆盖普通及私密范围，且新环境不借原机残留也能恢复。后台或锁定时生成备份不能绕过私密访问门槛；如能合法复制已有受保护封装，仍须证明独立材料覆盖与恢复后的私密保护；无法满足时明确等待或部分范围，不降级为明文、不偷偷遗漏。具体封装与密码协议按 U03 独立审查。

备份状态至少分为生成中、产物完整性已检查、缺少范围/资源、已独立恢复验证、目的地保存状态未知和失败；“最近一次成功生成”与“最近一次独立恢复演练”分别记录。恢复验证关联具体包/链、版本、环境与覆盖，不能用一个永久有效的成功标记替代所有后续备份。

支持手动备份与用户明确配置的自动备份/轮换。自动任务按实际后台条件尽力执行，错过计划如实显示；RPO（可接受数据损失窗口）的初始独立备份目标为 24 小时，具体覆盖条件见[数据保障与恢复点目标](#数据保障与-24-小时恢复点目标)。任务间隔、版本层级、容量及 RTO（恢复所需时间目标）仍需测量制定，不在没有证据时承诺已达标。新包失败时保住既有可用包；受依赖、用户固定或必要恢复覆盖保护的包不参与普通自动轮换。

保存位置与故障域分开说明：同盘快照不能抵御设备丢失；同步源和备份都依赖同一云空间时，仍有共同清空/账户不可用风险。用户选定外部或系统文件位置不等于服务端已经完成上传；只报告实际可证实的状态。恢复材料不能只有一份且位于它自己才能解开的备份里。

#### 隔离恢复与取回当前资料库

用户已选择默认先独立恢复检查。这里的独立资料库可以是受保护的恢复区，复用同一领域、仓储和内容查看能力，不要求另造一套备份页面或产品体系。恢复区有独立存储、环境/空间标识及访问状态，不接当前同步、触发、通知或外部日历服务；开发/QA 仍遵守 U14，不因文件可读就取得真实数据处理授权。

推荐恢复过程：

1. 读取包头并核对格式、来源及预算，在适当保护条件下检查清单与完整性；原包保留，错误不当空库继续。
2. 在独立目标恢复固定范围，重新建立本机保护；包内旧身份作为来源和内部关系依据，不因此获得向原在线空间写入或恢复设备信任的资格。
3. 校验内容、资源、关系、回收/冲突、保护及必要运行事实，关闭重开后再检查；报告缺项与范围，不依赖原机附件、钥匙缓存或原在线服务补成假成功。
4. 用户检查后选择取回对象、作为新资料库使用，或对明确仍存在的对象恢复指定历史内容。默认取回产生新身份及可审查的引用映射；同标题/同 UUID/同字节不自动覆盖当前对象。
5. 确需修改当前仍存活的对象时，使用显式目标和当前基线产生新变化，按 U04 处理冲突与保护；当前库永久删除的旧身份不得重新激活。相关依赖未选中时明确补选、保留不可用来源或拒绝，不能悄悄串到另一库同名对象。
6. 可靠提交取回结果后保留实际回执，取消或重试不能重复创建、覆盖或改绑。新空间启用同步仍走 U02/U03 的绑定、信任与恢复校验，旧队列和触发不得顺带启动。

同一备份内部多处共用的资源和关系在映射后仍共用，不因为每个记录各导入一次就复制成多份。重复取回是恢复同一次操作还是明确创建另一份副本，应由操作身份区分；内容哈希只帮助字节复用，不代替对象意图。

恢复老内容不能撤销已经发生的外部效果，也不能把曾经成功但当前包没有完整回执的步骤直接重做。需要继续旧运行时按 U09 单独核对原责任、实际效果和输入；资料找回成功不代表运行已恢复。

恢复失败保留原库和原包；已提交的取回不因后续清理失败改报为完全未发生。恢复区的保留和删除有明确状态，包含唯一找回资料时不按普通临时文件到期清除；舍弃恢复区不能删除作为来源的外部备份。应用版本回退、数据恢复和凭据恢复分开，旧程序不兼容新格式时不强行打开或直接覆盖。

#### 存储与平台事实的适配边界

以下为官方资料约束及本项目推论，不表示已选定备份实现或实际运行通过。

| 官方事实 | 对本方案的推论 |
|---|---|
| SQLite WAL 是持久状态的一部分；脱离相应 WAL 复制主数据库可能丢失已提交事务或损坏。[WAL 文件](https://sqlite.org/wal.html#the_wal_file) | 不能只复制运行中主数据库便宣称完成；依次复制几个文件也不能凭文件齐全证明同一恢复点 |
| SQLite 提供 Online Backup API；VACUUM INTO 可生成一致逻辑快照，但中断可能留下不完整输出。[Backup API](https://sqlite.org/backup.html)、[VACUUM INTO](https://sqlite.org/lang_vacuum.html#vacuum_with_an_into_clause) | 需要检查完成和错误；数据库副本不自动覆盖外部资源、恢复材料及全部业务范围。具体数据库候选采用同一恢复契约验证 |
| Apple 区分长期资料目录与可清理的 Caches/temporary。[文件系统指南](https://developer.apple.com/documentation/foundation/using-the-file-system-effectively) | 唯一原件、未上传变化和需保留的回收资料不能放入可清理目录；长期目录也不承诺永不丢失或已经有备份 |
| 排除备份属性不保证数据绝不进入系统备份，部分文件操作还可能重置属性。[iCloud Backup 优化](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup) | 排除属性不是加密、删除或安全擦除机制；不能借其宣称敏感副本已彻底清除 |
| iPhone/iPad 的 iCloud Backup 与数据同步分开，备份范围受已同步内容和用户配置影响。[Apple 备份范围](https://support.apple.com/en-us/108770) | CloudKit 同步不作为独立备份完成证据；也不能据此推导 Mac 的 Time Machine 已启用、覆盖或验证完成 |

数据库压缩、删除文件、删除密钥和删除云记录各有实际范围；不能据单一 API 成功承诺磁盘、系统快照、旧包和离线副本全部物理不可恢复。不同平台的数据目录、后台执行、文件访问及系统备份需分别取证。

#### 现状差异与保留恢复验收

| 当前源码事实 | 新体系需要明确的变化 |
|---|---|
| [SyncPort.swift](../AreaChain/Services/SyncPort.swift) 第 13–23 行排除特定受保护手记/附件，但标签仍导出；[ExportSnapshot.swift](../AreaChain/Domain/ExportSnapshot.swift) 第 82–88 行附件只有元数据 | 普通交换文件不称完整备份，不笼统宣称其没有敏感元数据；完整恢复核对全部约定对象、字段与资源 |
| [PrivateBackupFile.swift](../AreaChain/Services/Privacy/PrivateBackupFile.swift) 第 25–64 行独立口令封装、分帧写入、读回后替换目标；[PrivateBackupService.swift](../AreaChain/Services/Privacy/PrivateBackupService.swift) 第 20–21 行在替换后再比对来源 | 保留完整性与失败检查，但来源变化、产物已发布和登记结果分开反馈，不把后续错误解释成目的文件未变化 |
| [PrivateBackupService.swift](../AreaChain/Services/Privacy/PrivateBackupService.swift) 第 25–67 行重新读取包、准备资源并按原 ID 合并到目标，提交后还可能清理失败 | 新默认为隔离恢复检查；预览绑定实际包与恢复计划，提交和清理分别报告，不把导入 upsert 当整库回退 |
| [ClipboardHistory.swift](../AreaChain/Domain/ClipboardHistory.swift) 第 183、369 行默认裁剪未固定数量，固定项额外保留；[ClipboardHistoryStore.swift](../AreaChain/Services/ClipboardHistoryStore.swift) 第 27 行说明历史不进业务备份 | 数量上限不代表总字节预算；正式保留/引用独立提升，不能依赖原历史目录永久存在 |
| [LocalStorageInspector.swift](../AreaChain/Services/LocalStorageInspector.swift) 第 159–168 行清理可回收数据时调用清空回收站；第 341 行起用 load 构造文件保留集，而 [ClipboardHistoryStore.swift](../AreaChain/Services/ClipboardHistoryStore.swift) 第 42–44 行将非 decoded 读取转换为空数组 | 普通清缓存与永久删除分开；清单读取失败不能当零引用继续删除。这里只记录静态风险，本轮未修复或执行清理 |
| [ActionHistoryStore.swift](../AreaChain/Services/ActionHistoryStore.swift) 第 44、213、242 行有限历史与裁剪/持久化；[EditDrafts.swift](../AreaChain/Services/EditDrafts.swift) 第 4 行为进程内草稿 | 操作列表、跨重启草稿、内容版本与耐久效果依据分别建设，现有历史不是全对象版本库 |

后续合成验收至少覆盖下列场景；本轮仅阅读源码和现有测试定义，未执行备份、恢复或清理测试。

| 场景 | 必须观察到的结果 |
|---|---|
| 普通清缓存、存储压力、回收站长期未清 | 回收内容、正式原件、固定版本、唯一草稿和未上传资料保留；无声丢弃不能作为释放空间方案 |
| 自动历史裁剪、差分链裁剪、未解决冲突 | 所有保留理由生效，后续可保留版本仍能重建，未决候选不被到期吞掉 |
| 正式引用剪贴板内容后清空原历史 | 正式对象及资源可读；取消固定不等于删除已提升内容，提升失败不虚报保存 |
| 索引/引用清单损坏、无权限、范围不完整 | 停止相关清理，不把错误转为空集合；修复后再核对 |
| 清理计划后新增引用、资源换代或并发暂存 | 删除前重新判断，不误删新版本和另一操作材料，重复回执不造成第二次效果 |
| 永久删除有引用/历史/草稿/派生与备份的对象 | 准确展示并处理声明范围，旧身份不复活；共享对象与不可控副本的实际状态明确 |
| 导出期间改正文、关系、资源与保护 | 包中内容属于声明恢复点，不混入不一致版本；发布与后续失败回执准确 |
| 缺字节、私密锁定、坏口令、篡改、截断和未知格式 | 不静默跳过、不生成假完整包、不降级明文，原件和唯一内容保留 |
| 空间耗尽、中断、目标替换或备份轮换失败 | 原可用备份不被先删；暂存、已发布和部分完成可解释，依赖基包不误清 |
| 预览后替换备份或目标状态变化 | 原计划失效，不能确认甲后恢复乙，重试不重复取回 |
| 新环境无原附件/钥匙缓存且断开原云服务 | 可独立核对已声明内容、资源、关系及保护，未包含的范围如实缺失 |
| 老备份含已删除身份、旧触发/排程和运行责任 | 先隔离检查，新身份映射明确；不自动上线复活或重放副作用 |
| 恢复提交后清理失败、锁定或取消 | 不把已提交内容当完全未发生，原包保留，受保护暂存与清理可追踪 |
| 过旧设备在资源回收后重入 | 依 U04 保全本机唯一内容、核对覆盖；缺资源不造假，旧引用不越过删除边界 |

现有 PrivateBackupTests、SnapshotImportValidationTests、ClipboardHistoryReadTests 和 LocalStorageInspectorTests 可提供局部回归来源，但有些旧预期（例如清理同时清空回收站）需随新契约调整；用例存在不表示本轮或新架构已通过。保留天数、容量、恢复时间、实际系统备份覆盖和全局清理证明均保留待验证状态。

## 原生界面与多语言目标

视觉基线沿用现有 Daybook；先把颜色、字号角色、间距、圆角、动效与组件实现集中维护。后续重绘通过公共来源完成，不逐页复制修改。概念预览不代表风格已变更或原生验收通过。

基础控件、对象内容组件、功能内容、页面壳和平台宿主分别组合。公共按钮绑定动作及可用性，不自行维护平行业务真假。具体平台的输入与窗口生命周期可以使用适当基类，跨平台共同能力通过契约连接。

同一图片查看能力服务截图、剪贴板、记录与事项。对象可以使用行、卡片、内嵌或完整展示模式，但源内容与行为一致。窗口、焦点、滚动、缩放和草稿按实例持有。

正文输入沿原生输入法、选区、键盘、触摸、撤销和无障碍能力适配。命令输入与正文编辑分别定义 Return、取消、失焦和提交语义。私密展示只获得允许的投影，不能先取得完整明文再用遮罩隐藏。

国际化覆盖文案、提示、错误、帮助、格式参数、日期数字格式、长文本、布局和无障碍名称。稳定标识与用户正文不翻译。平台尺寸规格集中适配；各端不要求相同像素布局。

### 主题与界面语言入口的接续状态

设置选择器、原 `/theme`、`/lang` 命令及明确装配的 Core 命令共用 [偏好动作](architecture.md#主题与界面语言)。命令读当前值后轮转或设置，同值仍走原写入和通知流程，不增加撤销项。实际写回匹配后才能记录变化，外观或通知异常另行反馈。日用和 Core 的指令都保护提交代次；保留后来同文输入。Core 使用局部内存注册表与注入的偏好实例，原未注入宿主维持旧动作范围。候选文件后端未启用或迁移。

终版隔离 QA 真正执行 53 方法、66 实例，失败、跳过均为 0。覆盖原选择器与命令的交叉操作、主题模式和双语渲染更新、真实读回与异常路径、撤销重做、局部历史及同文代次、诊断同挂载语言更新。首轮 Actor 标注导致编译未执行，第二轮记录的原选择器夹具误含既有第四个外部访问菜单及新增用例读布局过早，经限定原三项布局、等待原生重绘后回归通过。报告见 `build/appearance-language-first-gate.json`、`build/appearance-language-second-summary.json`、`build/appearance-language-final-summary.json`。原生合成截图位于 `build/appearance-language-native/`。终版 1733 份构建输入摘要 `d770fed55eae022b1e90a98d4b94dbdd2367150cbbb4d18a470f151be9a684e2` 相同，独立 local Debug 编译验签通过。常规 development 缺应用和扩展描述文件；未替换日用应用、真实偏好或资料库。

## Debug 与开发工具专项

### 现状静态核对

本节在 2026-11-07 根据源码核对，用于补齐此前仅泛化讨论测试与诊断、未单独核对应用 Debug 能力的缺口。未启动应用、切换设置或运行相关原生测试。

| 已看到的实现 | 源码依据 | 能说明的范围 |
|---|---|---|
| Debug 构建标识 | [工作台顶栏](../AreaChain/Features/Workspace/WorkspaceHeaderBar.swift)、[菜单栏顶栏](../AreaChain/Features/MenuBar/MenuBarPopoverView+Header.swift)、[调试徽标](../AreaChain/Theme/DaybookChip.swift) | 顶栏在 DEBUG 编译条件下呈现标识，不是运行时环境隔离的完整证明 |
| Debug 存储路径 | [AppGroup](../AreaChain/Services/AppGroup.swift)、[动作历史](../AreaChain/Services/ActionHistoryStore.swift)、[剪贴板存储](../AreaChain/Services/ClipboardHistoryStore.swift) | 数据库路径、动作历史和剪贴板默认存储沿 containerURL，在 DEBUG 下使用 debug 子目录 |
| 存在共享状态路径 | [AppGroup](../AreaChain/Services/AppGroup.swift)、[偏好服务](../AreaChain/Services/AppPreferences.swift) | language.pref 使用基础共享根，语言也写入共享偏好；不能据数据库路径推断所有状态都隔离，是否共享需明确设计 |
| QA 与测试启动保护 | [AppStartup](../AreaChain/Services/AppStartup.swift)、[QA 配置](../Config/QA.xcconfig) | QA 编译身份、启动证据与内存容器是独立机制，不能等同普通 Debug 构建 |
| 控件预览 | [设置入口](../AreaChain/Features/Settings/SettingsSections.swift)、[预览窗口](../AreaChain/Services/ControlsPreviewWindowController.swift)、[预览内容](../AreaChain/Features/Settings/ControlsPreview/DaybookControlsPreview.swift) | 复用生产控件展示合成样例，提供语言、外观和状态变化；入口本身未通过 DEBUG 条件包裹 |
| 工作台重构预览 | [预览开关与页面](../AreaChain/Features/Settings/ControlsPreview/DaybookWorkspaceShellPreview.swift) | 独立偏好开关控制布局预览，包含滚动与固定布局样例，属于开发者展示能力 |
| 测试挂钩 | [密码学实现](../AreaChain/Services/Privacy/VaultCrypto.swift)、[存储维护](../AreaChain/Services/Privacy/PrivacyStoreMaintenance.swift) | DEBUG 下存在测试计数、回调和中断注入；这些静态分支不构成实际测试通过或安全保证 |
| 数据面选择依据不完全一致 | [隐私配置](../AreaChain/Services/Privacy/VaultConfigurationStore.swift)、[系统钥匙存储](../AreaChain/Services/Privacy/SystemVaultKeyStore.swift)、[剪贴板会话](../AreaChain/Services/ClipboardHistorySession.swift) | 隐私配置另用 Application Support，钥匙 service 取 Bundle ID；剪贴板测试另读 XCTest marker，不能仅从主库内存模式推断全部服务隔离 |
| Widget 可选择环境 | [Widget 配置](../AreaChainWidget/WidgetConfiguration.swift)、[Widget 存储](../AreaChainWidget/WidgetPersistence.swift)、[主应用 Intent](../AreaChain/Services/WidgetIntents.swift) | 当前显式 isDebug 可影响库和偏好选择，与主应用可信启动装配不完全一致；不以静态路径推断已实际串库 |
| 系统副作用依赖正确装配 | [通知](../AreaChain/Services/NotificationScheduler.swift)、[日历](../AreaChain/Services/CalendarSync.swift)、[截图](../AreaChain/Services/ScreenCapture.swift)、[剪贴板会话](../AreaChain/Services/ClipboardHistorySession.swift) | 部分入口有测试跳过或 fake 注入，但截图无同等 XCTest 守卫、剪贴板 nil 路径仍可回退 general；QA 标识不是任意方法直调的通用保证 |

相关测试入口包括 [App Group 测试](../AreaChainTests/Services/AppGroupTests.swift)、[启动测试](../AreaChainTests/Services/AppStartupTests.swift)、[控件预览测试](../AreaChainTests/Features/SettingsControlsPreviewTests.swift) 和 [布局预览设置测试](../AreaChainTests/Features/WorkspaceShellPreviewSettingsTests.swift)。本轮仅阅读，不把测试存在写成已执行。

### 新体系的目标边界

用户已确认：开发/隔离 QA 与日用应用采用独立身份并存，数据和偏好分别隔离；日用保留基础本地诊断和用户主动导出的脱敏报告，故障注入、测试重置及样例管理仅在开发/QA 开放。以下是 U14 的推荐落地契约，不表示身份、容器、签名、云资源或系统权限已经配置。

#### 编译配置、运行环境和能力分别定义

| 维度 | 决定什么 | 不能由此推断 |
|---|---|---|
| Debug / Release 编译配置 | 优化、断言、符号及适用诊断代码 | 使用哪份用户数据、已获系统授权、已可正式发行 |
| 开发 / QA / 日用运行环境 | 应用身份、数据与服务命名空间、宿主及依赖装配 | 整个环境内任意方法直调都安全 |
| 能力与实际授权 | 当前允许装配的模拟/真实服务、具体访问条件与执行范围 | 有某个开关或命令参数就拥有 OS 权限、解锁或外部写入资格 |

同一份共享核心、业务规则和公共组件服务各环境，颜色、字号及组件实现继续只有一份来源；环境偏好值不共享。例如开发环境改语言不改日用偏好，预览窗口的局部主题也不改所在环境的应用主题。不能为开发和日用分别复制一套业务页面或降低安全规则。

推荐组合如下，具体标识和构建设置待实施时验证：

| 环境 | 编译与宿主 | 数据及系统能力 |
|---|---|---|
| 开发 | 独立应用身份，通常 Debug；需要时以优化配置检查 | 独立持久测试资料，默认合成/手工测试素材；真实系统能力按明确实测配置单项启用 |
| 隔离 QA | 独立 QA 身份；自动测试宿主及必要的优化构建验收 | 每次或每组独立内存/临时数据；默认模拟系统服务，真实系统验收单独定界 |
| 日用 | 独立日用身份，通常 Release 候选及经验证发行配置 | 真实资料库与已配置服务；仅产品能力和基础诊断，无故障注入、测试重置或样例管理 |

推荐普通开发包和 QA 包不连接日用资料，不以 Debug 配置直接替代日用包作为日常验证手段。Release 优化后的 QA 可以验证优化业务路径，但仍需声明与日用产物的身份、测试依赖和签名差异；它不证明日用包已经通过实际安装、系统认证或发行验收。

现有 QA 启动只在完整测试注入证据下允许运行，脱离测试宿主会被拒绝。未来若需要手动交互 QA，应定义单独可信宿主及验证规则，不伪造 XCTest 环境变量或绕过现有门禁。本页不改变当前构建、测试和安装入口。

#### 启动时冻结可信环境

建议所有宿主先取得并验证同一环境描述，再构造存储、窗口、系统服务和运行队列。描述至少包括：

- 构建身份与角色、主应用/Widget/Intent/分享/预览/测试宿主角色。
- 环境及资料库身份、持久/内存/恢复模式、数据格式和支持能力。
- 数据根、临时根、缓存根、偏好域、共享投影范围和钥匙命名空间。
- 同步后端与账户/容器环境的明确绑定，或无/未配置状态。
- 允许的系统适配、开发工具及测试依赖，实际授权状态则动态核对。

环境选择来自经过核验的应用构建与启动配置；普通命令、URL、Widget 参数、导入文件或流程不能自己声明已处于 QA、已解锁或改接日用后端。标识冲突、未知根目录、缺失所需模拟依赖或 QA 混入未允许真实服务时，在首次业务副作用前拒绝，不以默认 live、shared 或 general 补空。

依赖构造与允许的初始化动作分开，不能在尚未验证的构造过程中先写语言投影、读钥匙或启动监听。全局共享入口如仍存在，只能属于已冻结的当前环境服务图，不能在内部重新根据编译标志或单个测试变量选择另一后端。

环境标识应在开发/QA 应用名称、窗口和诊断中清楚可辨，优化后的 QA 仍标明 QA，不能只凭 DEBUG 徽标判断环境；标识只是提示，真正边界来自身份、依赖和访问控制。启动核对防止错误装配，不替代系统沙盒、代码签名或对恶意篡改的安全协议。

#### 数据与钥匙隔离清单

| 数据面 | 推荐隔离要求 |
|---|---|
| 数据库和事务/同步变更记录 | 环境与资料库共同绑定；QA 内存或临时库与其它服务一致，不能混装日用资源后端 |
| 图片、附件、历史版本与暂存文件 | 根目录和资源清单按环境隔离，引用不能通过同 UUID/同哈希跨环境命中 |
| 全文索引、缩略图、OCR 和其它缓存 | 缓存身份含环境、资料库、内容版本及必要访问条件；不共用业务明文缓存 |
| 偏好、语言/主题及共享投影 | 开发、QA、日用分别存储；同环境主应用与扩展按明确投影共享，不能沿共同基础根写跨环境 language.pref |
| 草稿、窗口与编辑状态 | 按环境、资料库及编辑会话持有；保存或恢复不会自动落到另一个环境 |
| 动作历史、流程定义、触发、运行和效果回执 | 环境绑定与保护一致；同步或导入到测试环境不启用日用触发，不把历史行作为跨环境恢复授权 |
| 剪贴板历史与本地文件引用 | 历史库、图片和排除偏好隔离；系统剪贴板本身仍是外部共享资源，另有能力门禁 |
| 隐私配置、设备信任及恢复资料 | 不共用日用材料；同 Apple 账户或同开发团队不自动把开发/QA 设备加入日用信任 |
| 系统钥匙 | 应用/访问组边界和 service/account 命名同时核对，环境及资料库避免误匹配；测试默认假存储或明确随机测试条目 |
| 云同步环境 | 后端侧资源及授权也隔离，不能只给记录加 test 字段；具体容器、账户及协议留 U02/U03/U04，当前不假设已配置 |
| 备份、导入导出与诊断产物 | 携带明确来源及格式身份，目标必须核对；不因文件名相同连接真实库或恢复真实凭据 |

[Apple App Groups](https://developer.apple.com/documentation/xcode/configuring-app-groups)允许同组应用和扩展共享容器，因此仅改 Bundle ID 而仍共用数据组不能证明隔离。[钥匙串访问组](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)由相应 entitlement 和条目访问组约束；service 字符串前缀不能代替访问组边界。该钥匙组说明在 macOS 还涉及数据保护/同步钥匙串的适用条件，具体实现需依实际存储类型验证。

推荐环境间不授予共享业务容器或钥匙组；同一环境内主应用与扩展只共享必要投影和能力，不默认授予所有私密数据。具体 App Group、应用标识、访问组、签名和服务端资源的注册/变更仍须单独核对与授权，本轮没有执行这些外部动作。

默认不提供把日用库自动复制给开发或 QA 的捷径。测试使用合成资料；确需处理真实备份或故障材料属于单独的数据与安全范围，不由“开启 Debug”授权。换签名、团队、应用标识或钥匙组不能被当成无损切环境，恢复证据仍适用。

#### 主应用、扩展与外部入口

主应用、Widget、Intent、分享接收、后台任务和 URL 都验证自己的宿主角色与目标环境，不能只依赖主应用启动时检查一次。每个开发/QA/日用应用的扩展绑定自己的环境；推荐将当前 Widget 的跨 Debug/Release 选择改为各环境内的配置，普通 isDebug 布尔值不再有跨环境选库资格。

同一日用环境内的资料库选择也需要明确身份和访问条件，但不因此新增跨环境授权。旧资料库引用、未下载资源和无效会话返回真实不可用状态，不能因为当前库为空就搜索其他环境。

URL 和系统入口须明确目标应用身份及环境，避免多份应用争用同一入口后随机落到另一环境。输入文字中的环境名只能请求已有合法操作，不能改变接收应用的可信后端。日用诊断可帮助用户辨认入口归属，不暗中读取开发或 QA 内容。

#### 系统副作用的真实与模拟边界

| 能力 | 普通开发/QA 的默认边界 | 真实验收需要另有的范围 |
|---|---|---|
| 通知及后台排程 | fake 接收、取消和状态；不凭测试身份直接提交系统通知 | 独立应用标识、测试请求清单、实际权限与清理回执 |
| 日历 | 假日历服务及合成映射账本 | 明确临时目标日历/事件，不扫描或清理其它内容 |
| 剪贴板读写、贴回 | 注入假内容或专用测试粘贴板，不读取真实通用剪贴板 | 明确全局剪贴板及目标应用操作范围，不能假设应用身份会隔离系统剪贴板 |
| 截图、辅助功能及窗口控制 | 合成图像、窗口引用和模拟权限结果 | 合成测试应用/窗口、系统授权、焦点及输入验证 |
| 快捷键、登录启动、系统打开 | 假注册和回调，默认不抢真实快捷键或注册自启 | 明确的注册目标、生命周期及清理，不撤销其他应用配置 |
| 网络、云服务及链接抓取 | fake 或明确隔离服务端点，不借日用账户上传 | 单项真实服务和数据范围，权限及远端副作用独立取证 |
| 钥匙串与系统认证 | 假钥匙存储和受控认证结果 | 已声明 QA 身份、随机条目及真实取消/失败/重建/清理验证 |

新的真实能力要进入可信启动配置和依赖清单，不能由业务入口临时把 nil 后端回退为系统全局服务。运行期间 OS 权限可以变化，每次使用与迟到提交仍重查；操作系统授予的权限范围可能比测试目标更广，程序的测试范围限制和 OS 访问控制分别报告。

Debug 不授予屏幕录制、辅助功能、通知、日历或钥匙串权限。模拟认证成功只证明相应分支可走，不证明系统解锁可用。真实服务单项验证也不能顺带开放其它系统能力；现行原生焦点串行、构建锁、签名与真实授权门禁保持有效。

#### 开发工具与日用诊断

| 工具 | 推荐可用环境与责任 |
|---|---|
| 组件/布局预览 | 建议开发/QA 使用生产组件及独立合成状态；局部语言、主题和导航不写应用业务偏好 |
| 样例导入、重置与数据生成 | 用户已限定开发/QA；只操作本环境拥有的样例和明确目标，不接受日用路径作为重置范围 |
| 故障注入 | 用户已限定开发/QA；按作用域注入超时、取消、保存失败、资源缺失和乱序等受测依赖结果 |
| 性能与运行检查 | 明确源码、构建配置、环境、样本与真实/模拟后端；优化构建也在隔离环境验证 |
| 基础诊断 | 日用保留版本、环境、权限、同步/存储健康状态和必要错误类别，遵循访问可见范围 |
| 诊断报告导出 | 用户主动选择后在本地生成可检查的脱敏报告；不自动上传或发送，不默认附正文、图片、剪贴板、完整路径、令牌或密钥 |

所有可操作工具仍经 U08 登记与执行；工具目录可按环境呈现，但隐藏菜单不是执行权限控制。日用未装配的测试能力即使被直接按 ID 调用也必须拒绝，不能依赖一个可修改的界面开关。

故障注入只改变受测依赖结果，不跳过鉴权、降低真实加密要求、扩大目录访问或接受错误签名。假密码学服务只验证控制流；真实算法、钥匙及恢复须有独立证据，不能把模拟结果算为安全验收。测试挂钩按作用域安装并撤销，不跨测试或运行残留。

Release 是优化配置，优化 QA 可以使用明确测试装配；日用发行产物不得意外带有可执行的故障注入、测试重置或样例管理入口。测试与日用的构建差异要可追溯，不能把任何名为 Release 的产物当作正式发行已完成。

诊断采集与业务读取分开，先按字段范围采集，不先取得私密正文再事后遮罩。稳定错误码和脱敏关联信息用于定位；框架原始错误描述、URL、路径或堆栈可能包含用户信息，不能整段直接导出。报告保存成功、用户选择分享以及实际发送分别是不同结果。

#### 日用本地诊断的接续状态

原支持区实时绑定预览生命周期，同一语言下保持当前快照，切换界面语言后重新读取已观察的状态，保留上次成功导出文件的身份。日用源码中的设置按钮与 `/diagnostics export`、`/diagnostics reveal` 共用动作。已有故障注入、测试重置和旧数据维护未改。本地文件落地及外部入口规则见[本地诊断报告](architecture.md#本地诊断报告)。

源码摘要 `9253bb91ae6a1196f04e3455b624e27746af1d129ba528223334310638d409a4` 的全范围隔离 QA 前台 66 方法、74 实例，后台 2 方法、8 实例，无失败或跳过。语言切换补修后的受影响范围前台 13 方法、16 实例，后台 2 方法、8 实例，同样无失败或跳过。终版 1729 份源码清单摘要 `85c264cebcb43c22f19fd50f01bd20a41852ffa9f36cfc18de346d6f6d1aae23`。记录位于 `build/project-diagnostics-final-{front,render}-summary.json` 与 `build/project-diagnostics-language-{front,render}-summary.json`。四张原生中英文正常浅色及最小深色截图位于 `build/project-diagnostics-native/`。报告输出使用合成目录，访达用可注入回调核对选中文件；未执行实际日用导出、系统权限探测或真实访达验收。标准 development 构建缺应用和小组件的描述文件，独立 local Debug 已通过编译与验签，见 `build/project-diagnostics-language-local.json`。

#### 关闭、重启、重置与恢复

环境身份在服务图存续期间保持不变。切换到另一环境应启动对应的独立应用，而不是在当前窗口里把既有依赖悄悄改接真实库。环境配置确需调整时先停止新调用，处理草稿、队列、流程、订阅、轮询和热键，失效访问会话与迟到回调，再按新可信配置启动。

异步工作携带原环境、资料库、目标及必要版本，旧环境结果不能写到新服务图。取消或退出不代表系统副作用已经回滚；真实测试创建的通知、日历事件、文件和随机钥匙条目按本次拥有清单逐项清理，失败列为残余，不清空整个系统域。

数据根、共享容器或密钥不可用时，不退到另一环境或新建空日用库并同步。可进入明确的只读/恢复状态；若提供临时内存草稿，必须说明不具备日用耐久保存保证，所有资源/历史依赖一致隔离，不混装部分磁盘服务。

重置和清理验证规范化目标及归属，处理符号链接、路径变化、资源占用和并发；范围限定在当前环境拥有的资料。恢复核对环境、资料库、格式与保护身份，跨环境导入是明确的数据操作，不能由重启或空目录自动发生。具体故障恢复和资料保留继续由 U03/U05/U12 定义。

#### 验收条件与现行工作流衔接

环境隔离需同时检查声明、实际签名与 entitlement、解析到的存储根、依赖装配、系统效果以及清理结果；应用名、图标或目录包含 debug 字样都不足以证明通过。

以下为后续合成验收规格，本轮没有运行应用或访问真实系统数据：

| 场景 | 应观察到的结果 |
|---|---|
| 开发与日用有相同对象 UUID、文件名或内容哈希 | 数据、索引、缓存、偏好及钥匙仍各自隔离，不误共享业务内容 |
| 开发改语言、预览改主题，Widget 同时刷新 | 只影响应有环境/会话，日用偏好与其它宿主不被误写 |
| QA 内存库混装默认磁盘或 live 系统服务 | 在首个业务副作用前拒绝，不能默默回退生产 |
| Widget/URL 参数请求另一环境 | 按可信宿主拒绝或明确转交合法入口，不因布尔值选到日用库 |
| App Group 不可用、库损坏、钥匙不可访问 | 进入明确失败/恢复状态，不接其他根、不把空库同步成删除 |
| 缺少 fake 后端、权限失效或测试中断 | 不调用 general/live 补空，残余监听/热键/队列和测试效果可核对 |
| 故障注入结束或切换优化 QA 构建 | 注入状态不残留，证据标明配置差异，日用安全规则未降低 |
| 日用直接请求测试动作 ID | 拒绝执行，不靠隐藏按钮维持边界 |
| 重置目标被符号链接或配置指向日用目录 | 拒绝越界，真实内容不被读取或清理 |
| 停止环境后收到旧异步结果 | 旧访问会话失效，不写入新环境或当前资料库 |
| 真实单项验收清理失败 | 明确列出本次残余，不假报环境已恢复干净 |
| 导出诊断报告或运行私密失败场景 | 日志、临时产物和报告没有越权正文、图像或凭据，状态可解释 |

项目仍使用现有三个技能和统一质量门禁，具体命令及签名边界见[质量门禁](quality-gates.md)、[签名文档](signing.md)和[隔离验收](architecture.md#隔离验收与真实启用门禁)。本节不另建执行器或私有检查脚本；实际实现时同步这些权威来源、测试与平台配置，不能因设计文档已写好就宣称隔离验证已通过。

## 技术候选与验证标准

本节是 U02 选型推荐与验证规格。用户已确认同一 Apple 账户的 iCloud 为优先同步方式，不另建 AreaChain 账号；可以先本地使用，启用同步后自动同步，离线或暂时未登录不取消已具备访问条件的本地操作。具体存储库、传输装配、密钥及合并协议在该推荐形成时尚未通过原型验证；本轮已授权仅引入下述固定 GRDB 候选，在隔离临时数据库验证，本轮不创建云端资源或操作真实库。

### 推荐方向与职责

推荐优先验证“SQLite + GRDB 本地层、独立资源存储、应用自己的变更/运行记录、客户端加密、CloudKit 私有库 + CKSyncEngine 适配”；Core Data 本地层保留为同场景对照。选择这一验证顺序是基于对象关系、明确事务、流程回执和可审查查询的项目需求推断，不是性能测试结论或已最终选定的实现。

| 层次 | 责任 | 不能代替的内容 |
|---|---|---|
| 共享领域与用例 | U06–U10 的对象、执行、关系、保护及操作语义 | 不依赖数据库实体、ModelContext 或 CKRecord 才能运行 |
| 本地数据层 | 可靠保存、唯一性/版本条件、事务、待同步变化及必要效果回执 | 不以界面刷新或内存历史充当持久提交 |
| 资源层 | 稳定资源/版本与字节、暂存、发布、可用性和回收 | 数据库事务不自动覆盖任意文件及系统副作用 |
| 加密与访问层 | 按资料库/对象保护要求生成可验证密文和本机访问能力 | 具体密钥、恢复、轮换及设备信任留 U03 |
| 应用同步协调 | 待发送、接收、验证、合并、冲突、删除及恢复状态 | 不把原用户命令在另一设备再执行一遍 |
| CloudKit 适配 | 传输密文记录/资源、处理账户及服务状态、保存引擎状态 | 不自动给出业务冲突或全局恰好一次保证 |
| 界面与系统宿主 | 消费值、稳定引用及提交后观察，提交共同调用 | 不各自维护另一套保存或同步算法 |

每台设备持有同一逻辑资料库的本地副本，不把 SQLite 文件、WAL 或 Core Data 文件包放进云盘当实时同步协议。资源在设备上的缓存副本不产生新的业务身份。保存、上传、另一端接收、合并、资源就绪与索引就绪分别表达。

### 本地候选的取舍

| 候选 | 与目标契约的契合点 | 维护成本及验证重点 | 当前推荐位置 |
|---|---|---|---|
| SQLite + GRDB，显式同步 | 显式关系和约束、可控制事务、业务变化与回执同库、可审查查询及迁移 | 自行维护 schema、迁移、跨进程观察与恢复；系统 SQLite 版本、配置和异常路径须实测 | 首选验证 |
| Core Data 本地存储，显式同步 | 原生对象持久化、模型演进和持久历史可复用，也能围绕统一保存建立业务记录 | 仍需隐藏 managed context/entity、设计跨进程消费、业务回执、加密和索引，不由框架自动完成 | 保留同条件对照 |
| SwiftData / Core Data 自动云同步 | 可作为系统自动同步的对照，减少部分通用适配工作 | 必须证明密文模型、合并时机、删除与恢复、回执边界满足全部目标；不能把原始明文模型自动上传 | 当前不作为主路线 |
| 自建同步服务与独立账号 | 可获得额外协议与跨生态控制 | 新增账户、安全、部署、运维与持续费用责任，超出已确认的优先账户方向 | 仅在明确需求或候选实证不足时另议 |

Core Data 并非无法实现当前契约，GRDB 也不会自动减少所有复杂度。两个本地候选采用同一领域输入、数据规模、资源接口、模拟传输及失败样例，比较新增字段/规则的改动集中程度、失败可解释性和长期维护成本；不以 API 行数或单次速度定胜负。

本轮查证的 [GRDB 7.12.0](https://github.com/groue/GRDB.swift/releases/tag/v7.12.0)及对应 [Package.swift](https://github.com/groue/GRDB.swift/blob/v7.12.0/Package.swift)要求 Swift 6.1 工具链，README 列出 Xcode 16.3+、iOS 13+、macOS 10.15+、watchOS 7+。这些低于目标主版本下限，但不证明本项目组合已通过；该推荐初次查证时没有修改 Swift 语言模式或增加依赖。本轮已在独立包 manifest 用官方 URL exact 7.12.0，首次解析后的 `Package.resolved` 仅有该依赖，固定修订 `92a554cd0d5e8d67cb18993c6054e73fe42c066c`；真实 checkout HEAD 一致且干净，已读官方 MIT LICENSE。未据依赖解析宣称编译、SQLite 事务或存储选型已最终验收。

[GRDB 多进程共享说明](https://github.com/groue/GRDB.swift/blob/master/GRDB/Documentation.docc/DatabaseSharing.md)明确存在连接创建、锁竞争、后台挂起以及外部进程变更不被自动观察的问题；WAL 不是完整跨进程协调方案。[SQLite WAL 文档](https://www.sqlite.org/wal.html)还区分本机共享、提交和检查点，不能由启用 WAL 推导多设备同步或跨库整体原子性。实际链接的 SQLite 版本、编译选项、耐久配置及已知问题需纳入验证。

2026-11-08 限定核对[SQLite 官方 WAL-reset 说明](https://www.sqlite.org/wal.html#walreset)及[3.51.3 发布记录](https://www.sqlite.org/releaselog/3_51_3.html)：官方报告该罕见损坏竞态影响上游 3.7.0–3.51.2，修复于 3.51.3 及后续，另有 3.44.6/3.50.7 回补；条件涉及同一 WAL 文件多个线程/进程连接同时写入或检查点。本机实测系统 SQLite 报 3.51.0，但 Apple 是否在该系统构建回补此修复尚未核实，不能仅凭版本字符串判定已修或未修。当前两连接 CAS/busy 测试未覆盖官方精确 WAL-reset 竞态，也不证明补丁存在。生产选型前必须核实所支持系统的具体 SQLite 修复来源/构建，或在另行评审的固定 SQLite 方案下取得修复及检查点/并发/恢复证据；未关闭前仅保留临时候选，不自动替换 SDK、全局 SQLite 或启用生产库。

固定 v7.12.0 的[GRDB 官方 CustomSQLiteBuilds](https://github.com/groue/GRDB.swift/blob/v7.12.0/Documentation/CustomSQLiteBuilds.md)指出其描述的自定义 SQLite 流程不兼容 SPM，使用 Xcode 工程与 SQLiteLib；不能声称存在一个现成 SPM 开关便可锁定修复 SQLite。本轮不 vendor GRDB/SQLite、不替换 SDK 或全局库，继续使用已记录的系统链接验证临时进程故障；Apple 回补未知仍是生产门槛。本轮 Core Data 已执行上文有限值端口的共同语料对照，旧 App 的 SwiftData 测试不是该对照；完整选型仍需共同故障/恢复与同规模/配置、跨进程、性能和维护成本证据，不能把 GRDB 单方通过写成最终选定。

[Core Data 持久历史](https://developer.apple.com/documentation/coredata/consuming-relevant-store-changes)可以记录存储变化、供消费者按 token 获取；消费者状态和清理仍需设计，已清理历史可能使旧 token 失效。不能将持久历史等同业务同步日志、备份或流程执行回执。

### 本地提交、资源与观察

本地业务提交需要同时保留对象/关系变化、必要同步意图以及已承诺的流程效果依据，或者采用经过验证的等价恢复机制。不能出现界面已看到业务成果，却没有任何可恢复的传播或去重依据；也不能先写“完成回执”再让真正业务写入失败。

草稿由编辑会话持有，事务只处理本次明确提交；失败不吞掉此前未提交输入。嵌套用例沿同一事务与环境边界组合，提交后才发布变化。发布或系统副作用失败不能伪称数据库没有提交，也不能自动重做已成功业务。

对象、执行、关系、变更与请求身份的唯一性由领域规则和实际持久约束共同保证；跨 context/进程的“先查再插”不是充分证据。版本不符返回冲突，不随机取重复行中的第一条继续。

文件与数据库需要可恢复的准备、发布、版本替换和清理状态。资源只有达到所声明的耐久条件才作为正式可用结果；未下载、暂存、损坏和缺失分别表达。删除一个引用不清掉其它引用仍需的字节，待上传的唯一副本也不能被普通缓存清理误删。具体算法与保留规则留 U04/U05。

查询与观察经过统一接口输出领域值或受权限约束的投影，不把 SwiftData/Core Data 实体、GRDB 数据库句柄或 CKRecord 交给页面操作。观察发生在可靠提交后；索引可重建且报告覆盖范围，普通索引、私密索引及解锁后的临时投影必须符合 U03。全文能力需验证中文短词、英文、Unicode、排序和私密访问，不能因 SQLite 有全文功能就宣称搜索契约已满足。

主应用与 Widget/Intent 的读写方式是选型硬门槛。可以比较安全的多进程共享写入与受控写入者方案，但主应用不在前台或未运行时，现有 Widget 操作的结果必须真实。仅排队的方案只能反馈待处理，不能当作已完成来通过验收。同一设备/环境的同步责任要协调，不能每个视图或扩展各自开启一套互相竞争的引擎。

### iCloud 账户与资料库绑定

使用 iCloud 不等于把本地内容自动上传。[CloudKit 私有库](https://developer.apple.com/documentation/cloudkit/ckcontainer/privateclouddatabase)依赖设备 iCloud 账户并使用用户存储配额；取得数据库对象本身不证明账户可用。Apple 账户可用也不代表已取得本应用资料库的解密能力。

| 情况 | 推荐行为 |
|---|---|
| 尚未启用同步或没有 iCloud 账户 | 使用已具备本机访问条件的本地资料库；明确本地保存，不初始化会擅自上传内容的同步路径 |
| 首次启用同步 | 核对环境、账户、资料库、设备资格及已验证的恢复覆盖；云端已有库时明确加入哪一库或如何处理本地内容，不按相同名称自动合并 |
| 已绑定且账户可用 | 本地提交后自动安排同步，提供明确的主动同步入口；受网络和系统条件影响时显示待同步 |
| 网络、配额或账户暂时不可用 | 保留本地内容及待同步意图，停止无意义的网络重试；仍允许有本机访问资格的操作，不改接其它库 |
| 退出或切换账户 | 停止旧绑定的网络工作、失效旧会话，保存和新上传均校验绑定；不自动删除旧本地资料，也不把旧队列发往新账户 |
| 新设备登录同一账户 | 可以发现相应云端数据，解密仍需 U03 的可信设备加入或恢复流程；不把登录状态当独立私密解锁 |
| 账户切换期间有请求在途 | 记录旧环境/账户/资料库及实际结果，取消不等于请求未执行；未知结果核对后再处理，不让旧回调更新新空间 |

旧资料库保留后的本机访问和显式迁移由访问与恢复契约控制。首次启用、解绑、云端空间不存在和本地空库的含义必须分开；不能因为一次读取失败就创建空库覆盖云端，或将所有旧数据上传到另一个账户。账户、环境和资料库共同限定状态、钥匙关联及待发记录，普通参数不能改写授权事实。

开发/QA 仍沿 U14 使用隔离后端或模拟服务，不因使用同一个 Apple 账户就连接日用云数据。具体云容器、账户声明和权限配置尚未创建或验证。

### CloudKit 作为密文传输与存储候选

推荐通过自己的同步协调器适配 [CKSyncEngine](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5)，而不是让界面或领域对象直接依赖云记录。文档最低版本为 macOS 14、iOS/iPadOS 17、watchOS 10，落在本次系统目标之内；自动调度仍受网络、电量和后台条件影响，不提供确定到达时限。

“显式同步协调”指应用明确管理变化、目标、状态和合并，用户启用后仍是自动同步。主动同步只是明确发起请求，不保证立即完成。框架处理的暂时错误和应用负责的冲突/配额/账户问题分开，不再叠一套无界重试覆盖框架退避。

应用必须保存引擎内部的序列化状态，并把它与本地业务变化、待发送记录、接收记录及账户绑定的恢复顺序设计一致；引擎回调串行不等于本地库和云端原子提交。状态丢失或 token 失效需要可核对重建，不能借重置状态抹掉未上传修改。处理服务器变化是合并数据，不是重新执行原操作；本机提醒、索引和界面可根据提交后的期望状态协调刷新。

CloudKit 批次可部分成功，冲突需业务处理；跨多个记录区域及资源不能假设整体原子。记录上传成功、资源字节齐全、另一端接收、通过访问/完整性校验、合并与索引就绪分别反馈。版本、删除与重入推荐见[同步与冲突方案](#同步与冲突方案)；具体记录分区、协议和崩溃恢复仍需验证。

[CKAsset](https://developer.apple.com/documentation/cloudkit/ckasset)保存资源内容而非业务文件名等元数据，下载暂存需要接收方可靠接管。上传应使用稳定的密文资源版本，文件名、说明、关系等业务含义也进入受保护内容；自有资源清单与保留规则不能完全依赖服务端资产回收。

#### 端到端保护的选择边界

[CKRecord.encryptedValues](https://developer.apple.com/documentation/cloudkit/ckrecord/encryptedvalues)支持设备侧加解密字段，但引用类型并不加密，资产另有默认机制，加密字段不可用于服务端索引；文档在启用 Advanced Data Protection 的条件下说明密钥的独占范围。因此，使用该 API、私有库或 CKAsset 默认加密，都不能直接兑现无条件“全部业务内容端到端加密”。

本方案优先验证应用在交给云适配器之前，已经把正文、标题、标签、收藏地址、关系、资源及敏感流程材料封装为受验证的密文；云端只保留协议所必需的最小路由元数据。具体可见元数据清单、密钥、认证加密、恢复、轮换和撤销由 U03 定案，不宣称零元数据暴露。

普通与私密内容的本机访问仍分开；收到密文不等于已经解锁或可建立明文索引。缺钥匙或保护条件不足时可保留受控的待处理密文，但不把未验证内容作为可信业务状态，不通过查询或错误回显泄露正文。

选择 GRDB 不等于选择了 SQLCipher，云端端到端加密也不等于本机整库已经加密。普通本机数据、私密字段、索引、缓存、日志和备份分别核对威胁边界与保护方式；不能让存储选型替代安全方案。

### 现状约束与验证门槛

| 当前源码事实 | 对候选的要求 |
|---|---|
| [Persistence.swift](../AreaChain/Services/Persistence.swift) 使用本地 SwiftData；限定源码/entitlement 扫描未见显式 CloudKit 容器、账户服务或同步配置 | 新同步是新增架构，不把 SwiftData 名称、SyncPort 或 iCloud 提示当已实现云同步 |
| [ModelChanges.swift](../AreaChain/Services/ModelChanges.swift) 第 134 行起组合嵌套事务，先处理旧 pending，提交后再发布 | 保留草稿与提交边界，新增可靠变更/效果依据，发布失败不重做业务 |
| [TaskRepositoryProtocol.swift](../AreaChain/Domain/Protocols/TaskRepositoryProtocol.swift) 暴露 ModelContext/存储模型，部分页面直接 @Query | 隔离领域、持久化与观察接口，不能只换 Persistence 而保持框架实体贯穿所有层 |
| 业务 UUID 并非全面存储唯一约束，Widget 有独立 context 和模型副本 | 验证跨进程唯一性及版本冲突，使用同一业务契约，不以 MainActor 代替进程间协调 |
| [AttachmentStore.swift](../AreaChain/Services/AttachmentStore.swift) 先写文件再插入记录，[AttachmentCleanup.swift](../AreaChain/Services/AttachmentCleanup.swift) 分步处理文件与模型 | 资源准备、发布、回收可恢复，不假设文件和数据库天然共同原子 |
| [ActionRegistry.swift](../AreaChain/Services/ActionRegistry.swift) 先执行业务再写展示历史 | 业务、同步意图和流程回执须有可靠共同边界，不能靠历史行存在与否推断是否执行 |

两个本地候选采用同一组下列合成验证，具体规模、设备和预算在 U11 固定后再运行；下表是实验规格，不是本轮已执行结果或原型实施授权。

| 验证组 | 必须取得的证据 |
|---|---|
| 编辑与事务 | 预保存、提交、发布分别失败时，旧草稿不丢，原子范围正确；嵌套用例不换环境/保存者 |
| 唯一性与并发 | 两个上下文/进程对同一对象、执行、关系和请求身份并发写，墓碑与重放均不产生随机重复实体 |
| 业务与回执崩溃恢复 | 在业务、待发送、流程回执和引擎状态边界中断后恢复，未上传变更不丢，已有效果不重复 |
| 资源生命周期 | 共享图片写入、版本替换、引用解除、文件清理各边界失败；恢复后状态可解释且不误删仍需字节 |
| 多进程与观察 | 主应用关闭或后台时 Widget 合法操作仍有真实结果，其它宿主重读正确，旧草稿不覆盖新版本，锁等待可控 |
| 离线、账户及隔离 | 多副本离线修改、重连、账户切换与在途请求交叉，开发/QA/日用不串库，不错误上传旧账户队列 |
| 传输与保护 | 部分批次/资源失败、配额耗尽、缺钥匙、错误密文及未知版本有准确状态；上传仅有既定密文与允许元数据 |
| 演进、损坏与恢复 | 合成旧/新格式、坏库、缺文件、不可写根和历史清理后可拒绝/恢复，不退到真实库；备份独立恢复而非靠原机缓存 |
| 查询及资源成本 | 中文/英文/私密查询、索引重建、批量写入、观察与恢复在相同规模和冷/热条件下测量，不先猜性能优劣 |

先用隔离本地候选和模拟传输验证职责与失败路径；真实 CloudKit 验证需明确测试容器、签名、账户和写入/清理范围，初始化订阅等隐含写入也计入范围。普通设计讨论不创建这些资源。模拟传输通过不等于真实云同步通过，密文样本传输也不等于密码协议安全。

最终锁定具体依赖版本前核对来源、许可证、传递依赖、实际 SQLite 链接/配置、工具链及支持系统；本轮仅在独立共享包加入上文固定 GRDB 候选，不修改 App 工程配置；完整存储选型仍待相同契约和失败路径证据，依赖解析不代表验收通过。若首选验证存在可修复原型错误，先定位修正；真实限制无法以可接受复杂度满足硬门槛时，再以同样证据比较替代候选，不靠偏好宣称某框架必然可靠。

## 验收目标与工程治理方案

### 测试体系与验收预算

本节是 U11 的推荐契约。用户已确认按日常约 1 万条内容、压力约 10 万条内容设计验收，并单独覆盖大量图片、历史版本和剪贴板；这不是产品数量上限。用户也已确认独立备份采用最近可恢复副本不超过 24 小时的初始设计目标：前提是已启用备份、目的地可用且应用具备运行条件，超时必须明确提示保障已过期。以上为目标，不是已取得的测量或恢复证据。

完整验收覆盖已约定的全部功能和平台职责；内部按依赖实现、日常按影响选择测试，不改变整体交付范围。测试设计随产品契约一起维护，不等全部页面写完后才补，也不以测试数量、覆盖率或门禁汇总颜色代替行为成立。

#### 验证层次与实际证据

| 层次 | 应证明什么 | 不能据此推导什么 |
|---|---|---|
| 结构与接入 | 模块依赖、动作登记、声明格式、资源键、文档引用及环境装配约束符合规则 | 文本扫描不能证明完整调用图、按钮行为或运行授权 |
| 共享领域与契约 | 身份、时间、状态、引用、解析/结果、保护投影与保留规则符合独立预期 | 纯函数和内存模型通过不证明磁盘耐久、文件或平台系统正确 |
| 存储与进程集成 | 真实隔离磁盘、候选仓储、资源文件、多 context/进程、事务与重开保持约定 | 正常关闭重开不能代替异常终止；同一进程 fake 保存不能证明跨进程一致性 |
| 多副本与故障模型 | 因果、重复/乱序、冲突、删除、历史压缩和重入在确定调度下满足不变量 | 模拟传输不证明 CloudKit、系统后台或跨设备授权实际可用 |
| 平台适配契约 | 具体平台实现与 fake 接受同一输入/结果/错误约束，版本和权限分支真实 | fake 返回成功或 API 存在不证明系统交互完成 |
| 多入口与完整业务链 | 命令、按钮、快捷键及其它已支持入口取得等价领域效果，流程和资源互联贯通 | 只测登记表、handler 被调用或返回文字不能证明实际对象/效果正确 |
| 原生交互与可访问性 | 实际宿主的输入法、焦点、键盘/触摸、窗口、朗读、尺寸与语言行为成立 | 离屏布局、截图或程序化赋值不替代真实事件链 |
| 安全与独立恢复 | 访问、密钥用途、迟到回调、资料输出、备份范围及新环境恢复符合 U03/U05 | 静态扫描、假钥匙或单个密文样例不是密码学审计、真实认证或灾难恢复证明 |
| 性能、容量与持续运行 | 固定平台、数据和状态下的延迟、内存、能耗及恢复成本符合测得并审定的预算 | 测试宿主数值不能冒充应用本体，局部延迟不能代表端到端体验 |
| 文档、工作流与 Debug | 新功能接入和反例演练能验证规则发现、技能分工、隔离与门禁报告 | 文档存在或脚本语法正确不等于实际工作流已完成闭环 |

共享用例表达业务输入、预期状态与禁止效果，平台驱动负责实际输入和结果观察。不同本地仓储候选可运行同一契约套件，各系统适配也有对应套件；通过同一个 fake 不等于两个真实实现行为等价。不会为每个平台复制一份业务预期，也不为了共用用例把平台限制抹平。

现有 Swift Testing 与 XCTest 可按职责保留。Apple 将 Swift Testing 用于逻辑测试，XCTest/XCUIAutomation 用于原生 UI 测试，性能另有测量机制；本方案据此推荐共享核心优先使用易参数化的逻辑测试，保留适用的原生/性能工具，不为了统一框架重写有价值的旧用例。[Apple 测试说明](https://developer.apple.com/documentation/xcode/testing)

框架共存、断言互操作、指标 API 与测试宿主的支持条件均按实际工具链验证；编译成功不单独证明失败能被正确记录。当前官方迁移文档的互操作规则随 Swift/工具版本变化，不能把某个旧版本的绝对禁令写成永久项目事实。具体选择尚未修改工程或依赖。[迁移说明](https://developer.apple.com/documentation/testing/migratingfromxctest)

#### 从功能承诺到可核验场景

每项公共能力关联稳定动作/对象契约、消费者、支持平台及适用状态，再关联用例和实际结果。登记和声明可以生成遗漏清单、类型/文案检查及基础契约用例，但复杂行为的预期来自产品规则和独立样例；不能由被测实现算出答案后再与自身比较。

| 能力族 | 必须覆盖的结果 |
|---|---|
| 统一查询与命令 | 普通文字搜索不写业务；斜杠进入命令；候选/补全不执行；完整参数无需普通业务表单；解析歧义、字面文本、缺项、权限/私密条件和取消有准确结果 |
| 多入口同一能力 | 命令、按钮、菜单、快捷键、流程及适用 Widget/Intent 使用同一规则、目标、范围和授权；不能只比较相同提示文字或一次回调 |
| 事项与时间 | 普通完成仅当前事项、整组范围固定；真实计划区间、截止/提醒独立；重复执行身份、例外、改期、时区/夏令时、补做和统计口径一致 |
| 正文、集合与资源 | 同一资源多处引用，块/表格定位稳定；嵌套集合无环、混合成员去重；旧版本/OCR 来源明确；未下载、锁定、损坏和回收分别显示；草稿不被外来更新覆盖 |
| 本地提交与多宿主 | 已回执保存的变化在声明故障范围内可恢复；主应用、扩展和多个编辑会话不丢改动、不重复实体，提交/发布/副作用分别回执 |
| 并发同步与删除 | 同一合法输入最终得到一致有效数据或冲突集合；文字保留双方，回收撞编辑不复活，旧恢复不清新删除，过旧副本重入先保全唯一内容 |
| 工具链与流程 | 截图/多图/多页 PDF→OCR→记录引用→事项等完整链可追踪；页级部分失败、恢复不重复追加；收藏正文/图片断网可读且不自动加载远端内容；设备离线等待或明确接力，未知结果先核对 |
| 保留、清理与备份 | 清缓存不清回收站/正式原件/草稿；引用和清单未知时不误删；备份独立检查、绑定实际包，恢复不覆盖当前库或重放旧队列 |
| 保护与账户 | 锁定、撤销、材料换代、账户/环境切换及迟到结果不扩大访问；普通索引、日志、历史、通知、剪贴板和派生内容不泄露私密数据 |
| 平台与宿主 | 支持能力在对应平台成立，缺条件明确不可用/待条件/接力；移动端、手表不以桌面替身作为运行完成证据 |
| 多语言、设计系统与无障碍 | 中英及扩展语言机制、主题、尺寸、缩放、输入、朗读、减弱动态效果和共有组件消费者符合共同规则 |
| 接入与工程治理 | 新增能力缺登记/语言/正确依赖或必要验证时，实际机制能发现；已知失败、未执行和环境缺口不能被汇总成全部功能通过 |

对每族选择有意义的正常、边界、拒绝、取消、执行中变化、部分提交与恢复场景，不机械为每个内部辅助函数制造同形测试。对不可逆或敏感效果，除了检查发生了什么，还要检查不允许发生的写入、泄露和重复效果确实没有发生。

旧测试按新契约判断保留、改写或退出；旧行为与新规则不同的预期不能强行保留，例如清理缓存同时清空回收站。替换前保留有价值的边界案例，不把新实现输出直接更新为新的正确答案。覆盖率帮助寻找遗漏，不承诺一个统一百分比即可证明完整性。

#### 确定性、故障注入与独立预期

时钟、日历/时区、身份生成、随机种子、文件 IO、网络、权限、调度和外部效果应在所属边界可注入。用例有独立环境、资料库、目录、偏好和操作身份，不能依赖执行顺序、全局 shared 的偶然初始状态或其他测试留下的数据。

共享规则使用独立的表格样例、状态模型和性质检查。可生成带固定种子的操作序列，并打乱/重复投递验证不变量；失败保存可重放的最小合成序列与必要状态，而不是用户真实正文或秘密。旧实现只在行为本应等价且其局限明确时作为对照，不能为新语义充当唯一裁判。

并发使用可控事件屏障表达“提交前、回执后、锁定后”等时序，不以随机 sleep 代替因果验证。改变输入顺序、并发排列及副本数量后，应检查合法结果/冲突、未丢内容、版本身份和效果次数，而不只检查最终标题。

| 故障位置 | 推荐注入与断言 |
|---|---|
| 本地提交前/后、变更发布前/后 | 核对草稿、业务变化、待同步依据和真实成功状态；发布失败不重复业务写入 |
| 资源准备、指针切换、清理 | 缺文件、空间不足、权限失败及中断不删唯一原件，已提交与待清理分别恢复 |
| 上传回执与本机新编辑交叉 | 旧修订回执不覆盖新修订或清掉新的待发意图 |
| 三副本分区、重复/乱序和旧历史压缩 | 收敛或一致冲突，恢复/删除屏障有效，过旧副本不直接倾倒旧库 |
| 外部效果完成但本地回执缺失 | 保留结果未知并核对，不因超时或缺历史行重放 |
| 锁定/撤销/账户切换后迟到回调 | 原访问、环境和目标重新核验，不落入新空间或恢复旧会话 |
| 备份发布后校验/登记失败、恢复提交后清理失败 | 如实区分已产生的结果，取消和重试不覆写或重复取回 |
| 云配额、服务暂不可用、游标过期与区域清空 | 本地工作保留，状态准确，不误判空库或自动重建旧数据 |
| 坏格式、超长声明、重复身份和不完整包 | 在适当预算内拒绝，原资料不变，不将错误转为空内容 |
| 退出/挂起/恢复与长任务取消 | 已允许的工作释放资源或可恢复，迟到结果不重新激活关闭的目标 |

Task 取消、抛错、正常退出、进程被终止和设备断电是不同故障。隔离子进程终止只能证明对应进程边界；断电耐久依赖真实存储配置及相应证据，不能声称模拟一次取消便完成灾难测试。普通故障测试使用合成资料及受控的临时空间，不能通过填满用户磁盘、杀死日用应用或操作真实库获得证据。

内存 fake、临时磁盘和真实适配器须分别标记。假实现也运行适用契约反例，防止它接受真实系统会拒绝的输入，或假造取消必定回滚。安全协议另有独立审查；测试覆盖不等于密码学证明。

#### 原生、多语言与平台矩阵

矩阵维度包含平台/系统、硬件、宿主、应用配置、运行环境、语言、主题、尺寸/字体、输入方式、权限/锁定、网络和生命周期。沿 U01 的最新正式主版本加前两代政策冻结实际系统补丁、设备型号和工具链；新系统发布后重新核验，不把“最新版通过”推广到旧系统。

| 维度 | 推荐选样与证据边界 |
|---|---|
| 平台和系统 | 各平台已承诺能力在支持世代具备核心运行证据；API 分支、数据格式及后台限制按实际变化覆盖。缺少目标设备/系统时标未验证，不能用一台最新 Mac 代替全部 |
| 原生宿主 | 工作台、菜单栏、独立窗口、Widget/Intent、移动端场景及手表入口按声明覆盖；同一组件的关键消费者不能因共享源码而省略全部宿主验证 |
| 文案与语言 | 所有新增/修改可见文案、错误、占位与无障碍标签中英完整；格式参数、复数/日期/数字和用户正文不混淆。伪本地化可帮助发现截断，但不算新增语言已翻译验收 |
| 样式与尺寸 | 沿现有 Daybook 令牌检查浅深色、正常及最小窗口，移动端方向/分屏及适用动态字体；共享外观修改扩大到相关消费者 |
| 输入与无障碍 | 真正键鼠、中文组合输入、选择/粘贴、Return/⌘Return/Esc、焦点/撤销；触摸和手表交互按各端方式。VoiceOver、键盘导航及减弱动态效果有可观察结果 |
| 生命周期与系统条件 | 前后台、睡眠/锁定、取消系统选择、权限拒绝/撤回、账户不可用及扩展独立运行；模拟器、程序化宿主和真机证据分别标示 |
| 环境与配置 | Debug/优化构建、开发/QA/日用分别核对；同一业务规则与安全边界保持，故障开关和样例不进入日用能力 |

风险组合优先完整覆盖，例如私密锁定＋迟到结果、离线＋回收、账户切换＋在途上传、旧系统＋不可用 API。其余外观排列可采用有依据的代表组合，保留选择原因和遗漏；“完整”指全部承诺有适用证据，不宣称穷举无限排列。

焦点敏感场景串行运行，截图检查与交互执行分开；环境缺少真实事件条件时保留未完成状态，不能取消焦点/输入法断言来获取通过。手工验收记录动作、预期、实际结果和配置，不能只留下无上下文截图。

#### 合成数据规模与容量口径

日常约 1 万条、压力约 10 万条是用户确认的测试档位。推荐将“条内容”的基准计数定义为事项定义、记录和收藏的稳定对象总数，另列活跃/回收分布；执行实例、正文块/表格单元、集合/关系、资源及页数、历史版本和剪贴板条目分别计数，不能用顶层对象数掩盖实际数据库规模。

| 数据档位 | 目的与构成 |
|---|---|
| 小型边界集 | 空库、单对象、重复/冲突身份、极端日期、长字段、非法关系及损坏资源；便于独立核对预期 |
| 日常约 1 万条内容 | 中英混合、真实长度分布、重复事项与例外、互相引用、回收/历史、普通与私密内容；承载主要交互和完整业务链验收 |
| 压力约 10 万条内容 | 同类结构扩展并包含长尾长文、高引用节点、大量执行/版本；验证延迟、分页、取消、内存和恢复，不作为硬性容量上限 |
| 资源与剪贴板专项 | 按资源数、真实编码字节、像素、格式、单项大小、历史数量和保留比例建档，覆盖多处共享、孤立保留、坏文件、正式提升与缓存驱逐 |
| 长期与故障专项 | 稀疏长时间跨度、离线积压、历史压缩/重入、多窗口反复开关、循环导入/恢复/清理及长期空闲/捕获；确认资源增长与恢复依据受控 |

数据均为生成或许可明确的合成资料。实际用例固定种子、生成器版本、内容类型比例、正文长度/编码、关系拓扑、版本/执行数量、私密比例、资源字节和索引/下载状态，清单可重建。不同方案比较使用同一数据与测量条件；不能用短标题或全零文件冒充真实长文、图片解码与传输成本。

大资源测试可以拆分元数据规模和字节压力，但两类证据分开；稀疏文件、mock 字节或不可解码占位图不能证明真实 IO/图像/OCR 性能。相关资源数量、总字节、单对象/正文/像素上限与流程预算尚需原型测量，不能因为 10 万条压力集通过就宣称文件大小和存储无限。

超出容量或处理预算时应准确拒绝、暂停或等待条件，保留已保存内容和唯一输入；不能为了达到延迟指标静默截断正文、少算查询结果、漏同步、跳过私密内容或删掉保留数据。

#### 性能测量与预算建立

目标、实测基线和验收阈值分别记录。本轮确认了数据档位及备份恢复点目标，未取得新架构的延迟、峰值内存、能耗、容量上限或 RTO 数值。后续在明确的参考设备/支持下限代表设备上测量，再结合体验要求制定门槛；不能直接照搬旧局部 Debug 上限或以第一次慢结果自动认可产品表现。

| 指标 | 测量起止与必要条件 |
|---|---|
| 启动与可操作 | 区分进程首次启动、已有进程开窗、首次建库和已建库重开；从明确开始到主要内容可用及首个有效交互，报告索引/资源是否仍后台准备 |
| 搜索与补全 | 从明确查询变更到首屏正确结果和必要完成状态，计入实际防抖/解析/授权/查询/投影；索引冷/热、普通/私密、语言及数据覆盖分别测量 |
| 命令与本地保存 | 即时反馈、业务耐久提交、系统效果和同步完成分开计时；不能靠提前显示成功缩短“保存” |
| 原生响应 | 输入、滚动、切换、窗口恢复和关键交互观察延迟/卡顿；目标进程、刷新率、后台工作及主线程阻塞明确 |
| 资源处理 | 导入、缩略图、图片解码、OCR、裁剪/导出及资源下载关联实际格式/字节/像素、语言、输入版本及缓存状态 |
| 同步与恢复 | 分别测本地提交、传输、校验/解密、合并、索引、字节可用和恢复取回；网络/配额/系统调度等待单列，不猜固定跨端到达时限 |
| 内存与持续运行 | 应用本体、扩展、测试 runner 分开；峰值、稳定占用和反复操作后的增长分别测量，不把一次前后差值当峰值 |
| 空闲、后台与能耗 | 无事件空闲、剪贴板捕获、索引/同步和长处理各建场景，记录 CPU、唤醒、IO/网络及适用能耗指标；不以单个 CPU 数值代替电量 |
| 存储与保留 | 逻辑内容、字节去重、索引/缓存、历史/墓碑及备份开销分开，报告实际可用空间和增长，不只数对象行 |

样本记录设备型号/架构/内存、系统补丁、SDK/工具链、构建优化、源码身份、数据清单、磁盘余量、网络、电源/热状态、并发背景、预热方式、样本数及测量区间。进程重启不等于系统页缓存已冷；不为制造“冷测”擅自清理系统或用户缓存。

预先确定采样、异常与失败计入规则，保留原始合成测量及适用的分位/极值；少量样本不声称可靠尾延迟，不只报平均值或最好一次。波动过大先查环境和原因，不能反复运行直到遇到一次通过再删掉失败记录。精确体验预算未建立时明确未建立，回归相对变慢与绝对体验不达标是不同问题。

Apple 建议真实性能测试使用 Release 配置、关闭 Debug executable、覆盖率及运行时 sanitizers；据此本项目将诊断测试与性能测量分开，仍保持 U14 的隔离身份和数据，不借性能测试启动日用库。现有 Debug 基线继续按其原条件解释，不能直接与新优化构建比较。[性能测试配置](https://developer.apple.com/documentation/xcode/writing-and-running-performance-tests)

具体 Instruments、XCTest 指标和进程测量方式按平台/SDK验证；指定目标应用与默认测量测试进程的语义不同，内存差值、峰值和 CPU 时间也不同。原生 Mac、移动端和 Watch 不能因为某指标名称相同就共享未经核实的驱动或阈值。[XCTMemoryMetric](https://developer.apple.com/documentation/xctest/xctmemorymetric)、[XCTCPUMetric](https://developer.apple.com/documentation/xctest/xctcpumetric)

设备上的 profiling 更接近实际运行；模拟器和 Debug 功能测试仍有价值，但不替代目标平台性能证据。能耗工具还受设备、充电和热状态影响，部分指标不支持跨设备型号直接比较；各端工具可用性另核。[性能诊断](https://developer.apple.com/documentation/xcode/improving-your-app-s-performance)、[Power Profiler](https://developer.apple.com/documentation/xcode/measuring-your-app-s-power-use-with-power-profiler)

#### 数据保障与 24 小时恢复点目标

本机已保存、同步到其它设备、独立备份可恢复和恢复所需时间分别验收。对声明覆盖的进程异常退出等故障，不能丢失已确认耐久保存的业务；设备损毁、所有副本丢失或材料不可用是另一范围，不能把本机提交保证扩张成无条件零损失。

独立备份的 24 小时目标针对逻辑恢复点：用当前时刻与最近满足既定完整性、内容范围、资源/增量依赖、恢复材料覆盖及独立目的地条件的副本所覆盖的逻辑时点比较，不用任务启动时间、文件修改时间或较晚的复制完成时间刷新旧恢复点。年龄取值与时钟异常有明确处理，不能靠把系统时间调回去获得“未过期”。

| 情况 | 推荐状态与验收要求 |
|---|---|
| 有范围完整且条件可核对的独立副本，恢复点年龄在 24 小时内 | 如实报告所覆盖资料和检查证据；独立恢复演练另列具体包/链与结果，不冒称每份包都已实际演练 |
| 新包尚未完成、只有同盘副本、缺依赖/资源或覆盖未知 | 不计作已满足独立恢复点目标；保留已有可用副本并显示待完成/待验证或覆盖不足 |
| 已超过 24 小时 | 明确提示保障已过期和最近可用恢复点；不能以任务已排队、网络重试中或用户未打开应用继续显示正常 |
| 目的地不可用、后台受限、私密条件不足或未启用备份 | 如实说明未建立/当前无法更新；不暂停年龄计时或隐式解锁，只在条件满足后受控继续 |
| 数据只存在于另一台长期离线设备 | 显示备份来源覆盖不足；本机不知道的未送达修改不被宣称已经备份 |
| 24 小时内独立恢复实际失败 | 对相应副本/格式/材料范围取消可恢复声明并调查影响，不能仅因文件较新而保留绿色状态 |

备份频率、最迟开始时间与重试/轮换策略应为完成目标留下处理余量，不能简单“每 24 小时启动一次”就认为最老恢复点永远不超时。后台执行受平台约束时，目标未达标仍需准确显示，不把设计目标写成系统必然准点执行的保证。

RTO 按打开已验证包、解封、重建内容/资源、检查、可浏览/编辑、取回当前库及后续同步分别计时。先声明是局部可用还是全范围恢复；元数据出现不代表图片已恢复。具体恢复时长在确定数据、目标设备、介质和保护条件后测量制定，本轮不编造分钟数。

正式启用同步前的恢复材料校验仍按 U03；24 小时备份目标不能替代它。例行完整性检查、具体包独立恢复演练、新格式/密钥变化后的重新验证和真实新设备恢复分别报告，不能以格式曾经测试成功永久代表每个新产物。

#### 失败分类、测试到达与证据

测试报告需要区分计划选择、实际发现、实际执行、通过、失败、已知失败、跳过、未到达和不适用。构建失败导致用例没启动、条件跳过真实认证、筛选器未匹配或零用例执行都不能记为该行为通过。汇总成功须能追溯至所需用例及其配置的实际结果。

已知失败登记继续是现有流程的一部分，但不能遮蔽新原因、不同环境或新增关键缺陷。目标报告保留原始失败与归类依据；只有实际发现、执行并通过的登记用例才可建议移除，不能凭“被筛选且未出现在失败列表”推断通过。多轮执行逐轮核对构建、发现、运行与结束状态，不能把另一轮的已知失败掩盖本轮未到达。

不稳定用例记录所有尝试及原因，修复时序、隔离或真实缺陷；有限重试用于诊断而非抹除第一次失败。长期隔离/跳过应有明确缺口与复访条件，不能默默让整体范围缩小。数据丢失、隐私泄露、跨环境/账户写入、静默覆盖、重复不可逆效果及虚报成功是整体验收阻断项，不能由性能优势或“已知”标签抵消。

每份证据绑定源码与未提交相关差异、资源/配置、依赖/工具链、数据清单、平台/宿主、测试范围和实际结果。随机失败另带种子及最小重放序列；日志、截图与包仅用合成资料并遵守保护/保留规则。运行中相关源码改变后重新评估受影响证据，不只凭相同 HEAD 继续使用旧结果。

独立只读复核检查需求、实际差异、验证覆盖与残余风险；测试、安全审查、复核和用户授权各自独立，任何一项不能替代其它项。

#### 日常工作、整体候选与现行入口

继续扩展现有 scripts/quality_gate.py、项目验证技能与质量文档作为唯一入口，不另建平行执行器或私有门禁。下表是新体系的目标节奏，当前实际命令与权限仍以[质量门禁](quality-gates.md)和[技能路由](../skill-routing.md)为准，本轮仅将纯值包接入现有门禁脚本，未修改 CI。

| 时机 | 推荐范围 |
|---|---|
| 日常局部变更 | 按真实影响选择共享规则、直接/间接消费者及适用平台定向测试；保持快速反馈，不默认每次全量 |
| 公共契约、资源、夹具或平台适配变化 | 扩大对应消费者/实现矩阵，补存储、并发、失败与原生证据；自动推导结果由实际调用链复核 |
| 存储、同步、安全、恢复和环境边界 | 运行相应跨层/故障/隔离验证，再独立只读复核；真实系统项按明确的单项范围取证 |
| 完整重构候选 | 对全部约定能力及平台职责完成整体验收，兼容、数据档位、长任务和恢复证据齐全；日常被裁剪的范围不能永远未测 |
| 发行与维护 | 按 U12 的候选身份、签名/权限、支持矩阵、升级恢复和维护要求另取证；构建/测试通过不等于已安装或已发布 |

测试推导仅作为选择建议，未解析依赖、触发阈值而省略的套件、资源/语言、Widget、生成配置及共享夹具间接消费者应显式列出并补选。完整候选的范围依据能力/变更基线，不能只看最后一次提交或干净工作树就认为没有行为需要验收。已通过的证据在源码/配置仍有效时可复用，不因内部检查点机械重跑全量。

前后台原生测试沿现有隔离策略串行，构建/测试沿原锁等待及源码前后核对。未来多平台可以并行互不争用的纯逻辑/独立环境工作，但不能同时操纵同一桌面焦点、共用可变资料库或复用真实系统效果。测试产物与残余清理可追踪，不清理别的任务或日用环境。

CI 的目标是无凭据结构/规则检查、可重复共享核心与适用平台测试及候选证据汇总；云资源、真实账户、钥匙串/系统认证、原生桌面条件不足的项目单列受控验收。何时接入何种 runner 和远端必需检查需实施时验证，配置文件存在不等于远端执行成功，本轮不修改远端保护或创建云资源。

#### 现有测试与门禁的适用范围

| 当前证据来源 | 可保留的方法与不能外推的部分 |
|---|---|
| [CalendarSyncTestSupport.swift](../AreaChainTests/Services/CalendarSyncTestSupport.swift) 第 78–113 行注入时钟、读写与发布；[DiaryEditorSessionTests.swift](../AreaChainTests/Features/DiaryEditorSessionTests.swift) 第 29、60 行故障/外来更新检查 | 保留显式依赖和脏草稿保护；目前不证明多设备因果合并或正文块模型 |
| [PrivacyPersistenceTests.swift](../AreaChainTests/Services/PrivacyPersistenceTests.swift) 第 9–50 行合成 fixture、假系统钥匙和秘密哨兵；[PrivateBackupTests.swift](../AreaChainTests/Services/PrivateBackupTests.swift) 有新密钥、坏包和取消案例 | 可扩展到新保护/恢复范围；fake 与旧模型集不能证明真实认证、全部资料或新设备恢复 |
| [WorkspaceRenderingTests.swift](../AreaChainTests/Features/WorkspaceRenderingTests.swift) 第 20–31 行语言/主题/尺寸参数化；[InputSyntaxInteractionTests.swift](../AreaChainTests/Features/InputSyntaxInteractionTests.swift) 第 389 行起实际前台交互 | 复用选样与宿主方法，离屏/后台程序化与前台事件证据分开；均不是移动端/Watch 已验证 |
| [LifecycleBaselineTests.swift](../AreaChainTests/Services/LifecycleBaselineTests.swift) 第 18–105 行局部打开、约 2000 条重开、测试进程 RSS 及约 256KB 资源恢复；[性能登记](performance-baselines.json) 当前 19 项，其中 5 项未建立，其余为 provisional | 旧上限只按其 Debug/合成环境解释，不是独立 App 冷启动、峰值内存、10 万条或完整备份 SLA |
| [swift_test_scope.py](../scripts/swift_test_scope.py) 第 16–31、184–255 行文本引用及阈值裁剪；[quality_gate.py](../scripts/quality_gate.py) 第 488–503 行 UI 无匹配测试可编译豁免并记 passed | 需要独立的实际到达/未覆盖报告及手工影响补选；当前推导不是编译器依赖图，资源和非主 target 也不保证完整覆盖 |
| [quality_gate.py](../scripts/quality_gate.py) 第 431–450 行已知失败归类；[known_failures.py](../scripts/known_failures.py) 第 81 行依据筛选与未列失败推导可移除 | 当前归类没有逐用例实际到达证据，也仅以轮次退出码及聚合失败列表判断；新体系须防止跳过/未发现或某轮未到达被误报通过。本轮仅记录静态局限，不宣称已修复 |
| [quality.yml](../.github/workflows/quality.yml) 第 16–63 行 push/PR 的静态及 Mac 编译/lint，手动才跑以 HEAD^ 为基线的定向 Swift | 不是自动全量、多端或整个 PR 行为覆盖证明；本轮未查询远端执行状态 |
| [build.sh](../scripts/build.sh) 第 145、173、219–235 行锁、QA 授权变量清除、串行测试及宿主身份核对 | 保留隔离与串行边界；锁不阻止源码编辑，宿主身份不等于全部数据/系统效果已隔离 |

本轮只读了上述源码、现有测试定义与官方资料，没有运行 Swift、原生、性能、多设备、备份恢复或真实系统测试。新测试工程、用例、数据生成器、预算与远端门禁尚未实现；后续实施要让实际行为、权威说明和报告一致，不能把本节的完整矩阵写成已通过清单。

### 编码与模式

目标规范保留英文代码标识符与中文说明；注释解释原因、不变量、平台或安全限制。公共契约说明前置条件、结果与副作用，例外和待办可追溯，普通代码不要求重复性注释。

命令模式用于统一用户能力，适配器用于平台差异，基类用于共同生命周期，组合用于界面差异，状态机用于复杂执行与恢复，仓储和事务用于数据边界，依赖由应用入口装配。普通值类型与纯函数保持简单。

文件与函数规模、参数和嵌套的现行门禁仍生效；新规范中的阈值或例外调整另行审定。拆分要改善职责和可读性，不以文件变短单独证明质量。

### 新功能完成标准

新功能定义用途与身份、类型明确的输入输出、平台和访问条件、变化与副作用、错误取消及恢复行为。按需补充长任务、同步、界面与系统适配契约，不要求每个小动作建立完整新模块。

完成需分别证明行为成立、接入完整、数据可靠、适用验证有证据、交接与权威说明一致。安装和发布另行报告。模板和技能指导接入，不代替行为验证。

### 规则来源与维护

| 载体 | 责任 |
|---|---|
| AGENTS.md | 硬性约束、授权边界、完成标准和来源入口 |
| 产品与架构文档 | 功能、职责、状态、契约与重要取舍 |
| 功能与组件声明 | 可执行元数据及可派生的目录信息 |
| 技能路由 | 按任务选择来源、技能与复核入口 |
| 三个项目 Skills | 工作流编排、原生界面、验证交接，各自引用权威规则 |
| 独立只读复核 | 按需求、实际差异和证据检查重要变更，不替代测试 |
| 检查脚本与 CI | 执行可判断的门禁，记录证据和覆盖缺口 |

未来应扩展现有三个项目技能以服务新架构和多平台；本轮不新增或修改技能，不把新方法写成已经可用。权威内容各有出处，不在多个文件复制完整规则。

## 主对话与子代理协作

### 已确认的协作方向

用户要求当前对话继续统筹，不另开项目聊天；全部具体操作交给执行子代理，以减少主对话上下文占用。执行子代理采用 GPT-6.1 Sol、高推理强度，对应当前工具中的 `gpt-6.1-sol` 和 `high`。这是任务派发偏好，不表示主对话模型或全局配置已经改变。

本节补充目标工作流，尚不表示应用重构已开始或项目规则、技能与工具配置已全部更新。讨论阶段的委派仍限定为讨论、检索与只读核验；实际实现任务要有明确目标、文件责任和适用授权。

当前使用由主对话派发并接收结果的子代理，不为本项目创建独立聊天。当前会话支持主代理加至多三个同时工作的子代理，角色按需要轮换，不为并行而拆分任务。

### 职责与结果归属

| 角色 | 责任 | 交接结果 |
|---|---|---|
| 主对话 | 仅统筹调度与结果决策：收敛最短可用流程，指定文件责任与可执行验收/失败标准，安排关键假设复核 | 任务边界、基于证据的取舍与剩余缺口，不重复执行具体操作 |
| 探索子代理 | 回答限定范围的现状、选型和平台问题，区分事实与建议 | 可核验的源码位置、官方资料、结论及未知项 |
| 执行子代理 | 在明确范围内负责上下文阅读、修改、集成操作、测试和证据回填；复用既定契约，发现跨边界需求时先回报 | 实际差异、行为变化、检查结果、尚未完成与集成依赖 |
| 验证执行者 | 按项目验证技能运行与最终源码匹配的检查，维护构建与原生交互的执行顺序 | 命令、源码与环境条件、结果及覆盖缺口 |
| 独立复核子代理 | 在相关最终验证后，以独立上下文只读核对关键假设、失败路径、差异与证据；未参与被复核实现，不能由执行者自审充当 | 按现有技能路由返回问题、出处和未覆盖项；不替代测试 |

角色不要求常驻五个代理；同一时刻只派发当前需要、互不冲突的任务。主对话依据执行证据和独立复核结论对最终结果负责，不把子代理的“完成”回复直接视为整次重构完成。

### 派发契约与并发控制

每次派发只需目标、文件范围、验收/失败标准和边界，附必要权威来源或契约链接，不再编写长计划或另建任务执行器。执行子代理负责沿来源补齐上下文，保留共享工作区中他人改动，不回退或覆盖不属于自己的工作。

新派发使用独立上下文并提供足够的任务材料，不假定子代理已读到全部历史对话。子代理默认不再派生子代理；新增任务和职责调整回到主对话协调，用户也无需向每个子代理重复需求。

共享工作区不会自动隔离文件。同一文件同一时刻只安排一个修改责任人；公共模型、协议、应用装配、工程配置、语言资源和规则文档尤其需要明确所有者。接口变化由主对话汇总影响并通知相关消费者，不能让多个模块分别发明不兼容的版本。

相互独立的检索和文件修改可以并行；依赖未确定的实现、同一文件修改、集成与适用验收按依赖执行。更大范围需要独立工作副本时，另行安排源码基线与集成责任，不能假定子代理已经拥有独立分支。

构建和原生验收由主对话统一调度、子代理执行，遵循[并发构建与测试](quality-gates.md#并发构建与测试)的锁、源码核对和隔离约束。验证期间暂停受影响文件的写入；发生相关修改时，执行者核对影响并重新取得有效证据。不得为并行速度绕开构建锁、原生焦点串行或真实数据边界。

### 从讨论到完整交付

1. 主对话按当前授权派发最小有界任务；执行子代理完成阅读、具体操作、适用检查与证据回填，讨论任务不实施代码。
2. 最终相关验证后，主对话安排未参与实现的独立只读关键路径复核；发现问题交执行者修复，重跑受影响检查并重新复核。
3. 主对话依据证据和复核作结果决策；完整功能、消费者、失败恢复、平台及工程验收缺口仍需关闭，局部通过不等于整体验收完成。

这套顺序用于协作和持续核验，不将完整产品拆成多个缩水交付。安装、远端写入与发布继续遵循各自授权和证据边界。

### 文档与模型配置的落点

当前设计和未决项集中在本草案；定案后的长期规则按职责归入既有 AGENTS、技能路由、产品及架构说明、三个项目技能和检查脚本，替换对应草案内容或保留来源链接，避免出现两份互相竞争的规范。任务进展和证据使用实际交接及项目已有记录，不另建总任务执行器或依赖聊天记忆作为唯一依据。

模型偏好通过每次派发时显式指定 `model: gpt-6.1-sol`、`reasoning_effort: high`、`fork_turns: none` 落实。创建前核对角色是否固定了模型或强度；本次会话默认只读角色固定为 Astra low，不适用于此偏好，应选择支持指定配置的角色。复核仍须独立上下文且限定只读，任务指令不等于额外建立了只读文件系统沙盒。

子代理配置资料见 [Codex 子代理及模型配置](https://learn.chatgpt.com/docs/agent-configuration/subagents)；此前引用的 [GPT-6 Astra 模型](https://developers.openai.com/api/docs/models/gpt-6-astra)仅保留为历史资料，不代表当前派发偏好。实际模型与强度以当前工具及成功派发结果为准，文档职责不等于实际模型配置；不将偏好声称为已创建代理，不默认替换为其他模型或强度。

## 完整重构与整体验收

本节是 U12 的推荐契约。用户已确认完整交付先面向自己的设备和明确邀请的测试者，公开发行另作决定；这只限定分发受众，不缩减功能或质量。独立发行 Mac 版默认提示新版本，由用户选择安装，普通兼容版本自动安装只能作为明确开启的选项。本轮没有构建候选、修改签名/账号/权限、安装或发布。

用户要求完整讨论、完整重构和整体验收，内部依赖顺序不构成拆小交付后推迟其余已约定能力的理由。此前 Mac 优先、随后开发手机、平板和手表的安排保持：Mac 重构按完整目标验收，共享核心从本轮考虑并验证跨平台；移动端/手表尚未实现时不声称这些应用已交付。平台顺序、功能完整性和证据层次分别表达。

### 整体交付的完成条件

| 条件 | 必须形成的结果 |
|---|---|
| 完整范围闭合 | 对照功能域、U13 的现有动作/页面/额外入口及新增目标逐项形成去向；实现、合并、替代或因真实限制待决定明确，不暗删能力 |
| 产品与公共契约一致 | 对象、关系、执行、命令、流程、保护、同步、保留和平台能力有唯一来源；入口、语言、页面/组件职责与其一致 |
| 技术证据成立 | 存储、同步、密钥/恢复、外部窗口能力、平台适配和环境隔离满足明确要求；文档、mock 和 API 存在不能代替必要实证 |
| 全部消费者贯通 | 内容、资源、工具、窗口、设置、扩展、诊断和流程均按共同契约工作，旧平行规则有明确去向 |
| 完整验收有效 | U11 的行为、故障、兼容、规模、原生与恢复矩阵取得适用证据，未到达和已知失败单列，阻断缺陷未被隐藏 |
| 候选可追溯 | 源码、依赖、工具链、配置、权限、包身份与验证结果绑定，实际交付物可以核对 |
| 运行与恢复成立 | 对应分发路径的首次使用、升级、异常退出、数据保护、备份恢复及实际能力经过验证 |
| 维护交接完整 | 权威文档、三个项目技能、门禁、支持矩阵、已知限制及故障处理方法与实际实现一致 |

贯穿场景包括命令创建记录与事项、共同引用图片、截图/OCR 处理、流程部分失败后继续、本地重开、跨端变化及冲突、回收恢复和独立备份取回；这些是检验共享边界的样例，不代替完整功能矩阵。

源码编译、局部测试、静态签名、安装请求、原生可用、云端操作和渠道发布各自取证。任何一个检查点通过都不单独代表整次重构完成；多端模拟不冒称真实跨端验收。内部可以持续集成和定向验证，最终仍对完整约定负责。

### 分发受众、渠道与环境

“邀请测试者”描述谁能取得候选，不自动授予资料库访问、私密解锁或开发者账户权限。各测试者使用明确隔离的测试数据与身份；邀请不意味着共享用户的真实库、密钥或账号。自用日用版、开发/QA 和渠道的 beta 标签也不是同一个概念，环境隔离继续按 U14 验证。

| 场景 | 推荐渠道方向 | 必须先核对的条件 |
|---|---|---|
| 本机源码开发与隔离 QA | 继续使用适用的本机/开发签名及独立 QA 工具 | 真实能力条件和隔离身份；不能当作任意设备均可安装的发行包 |
| Mac 自用日用与明确邀请分发 | 优先验证 Developer ID 签名、公证的独立分发路径，具体包形式与交付位置另定 | 账户资格、所需 profile/entitlement、Hardened Runtime、系统信任、完整能力与升级恢复 |
| iPhone/iPad/Watch 的已知设备开发验收 | 使用符合条件的 development 或 ad hoc 受控分发候选 | 注册设备、证书/profile、平台 target、配对/独立应用安装和实际权限；不承诺永不过期 |
| 更方便的明确邀请测试 | TestFlight 作为候选，测试包仍满足相应功能/数据承诺 | 平台与审核条件、构建有效期、测试身份和独立云环境；续期与用户资料访问安排 |
| 未来公开发行 | App Store 或适用独立分发另作产品/渠道决定 | 分发资格、实际能力、说明及数据声明与审核要求；本轮不提交或承诺上架 |

这些是渠道验证方向，不代表已经锁定所有平台的长期安装方式。Mac 店外路线不能保证所有桌面能力都能实现，也不能以离开商店为由关闭不必要的安全边界。当前外部原窗口持续置顶仍按 U10 验证；若公开可靠路径不能满足目标，应明确讨论取舍，不能用镜像或反复抬前假装完成。

Apple 明确 Developer ID 分发可以使用 CloudKit 等高级能力；受限制权限仍需要匹配的描述文件与授权。公证的签名、运行时和时间戳要求与本地 Release 构建分开，公证不替代产品验收。本项目所需的实际权限组合、容器和成品连云行为尚未验证。[Developer ID](https://developer.apple.com/help/account/certificates/create-developer-id-certificates)、[Mac 分发签名](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac)、[公证要求](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

Apple 的开发描述文件和注册设备分发资料涵盖适用的 iOS/iPadOS/watchOS 路径；不能由此推导当前仅有 Mac 的工程已经具备移动端/Watch 包和安装链路。具体独立/伴随手表应用、配对设备及证书/profile 续期需实际验收。[开发描述文件](https://developer.apple.com/help/account/provisioning-profiles/create-a-development-provisioning-profile/)、[注册设备分发](https://developer.apple.com/documentation/xcode/distributing-your-app-to-registered-devices)

TestFlight 单个构建最长测试 90 天；外部测试首个构建需审核，后续构建也不能预先保证免审。内部测试者属于具有相应内容访问的 App Store Connect 用户，不能为了邀请普通测试者就默认扩大开发者后台权限。有效期与续期需要维护，不把 TestFlight 当作永久自用安装承诺。[TestFlight 说明](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/)

CloudKit 的 development/production 是服务环境，不能由应用名、Debug 配置或 QA 标签推断。Apple 的 CloudKit 测试指南说明 TestFlight/商店使用 production；ad hoc 的环境选择要按实际导出工具、成品授权和当前支持核对。因此推荐 QA 使用独立 QA 容器及相应服务环境，不能连接日用容器的 production；Developer ID 的完整导出环境约束仍待当前工具链和成品验证。[CloudKit 测试指南（存档）](https://developer.apple.com/library/archive/documentation/DataManagement/Conceptual/CloudKitQuickStart/TestingYourApp/TestingYourApp.html)、[环境 entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.icloud-container-environment)

未来的商店 Public、Unlisted 或面向组织的 Custom App 有不同用途；仅有直接链接不等于邀请名单访问控制，组织私有分发也不能直接当个人私有渠道。本轮不根据局部地区政策推导所有地区可侧载，也不改变已确认的自用/邀请范围。[商店分发方式](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/set-distribution-methods)

### 候选、验证与交付证据

推荐每个完整候选有一份可追溯的发行记录，沿已有质量/签名入口维护，不另建平行总执行器。记录包含应用版本/build、源码 revision 与相关差异、依赖及锁定状态、工具链/SDK、支持平台/硬件、环境和权限、数据/协议兼容范围、包摘要、验证结果、已知限制与恢复路径。必要元数据可由现有工具生成，不能靠手填“全部通过”。

| 状态 | 能说明什么 |
|---|---|
| 源码与契约就绪 | 范围、实现及适用文档已闭合，不代表已经构建 |
| 候选已生成 | 指定配置的具体产物存在并有身份，不代表测试、安装或发行完成 |
| 对应检查通过 | 指定源码/包/环境的相应静态、测试或原生证据成立，保留覆盖边界 |
| 渠道资格就绪 | 实际签名、profile、权限、公证/审核等适用要求满足，不代表已经交给用户 |
| 已安装或启动请求已接受 | 对应系统动作发生，不代表数据库、保护和关键功能已经运行正常 |
| 运行验收通过 | 明确设备与环境上的场景已完成，不推导所有平台或历史升级路径 |
| 已分发/发布 | 已执行且核对具体渠道、版本和对象，不能用本地文档或候选包代替 |

测试证据必须对应最终交付物。重建、重签名、改变权限/嵌套扩展、云环境或资源后，重新判断哪些检查失效并补证；不能把旧包的通过结果直接贴到新包。测试配置与优化发行配置之间的差异也需验证，不只测 QA 条件编译分支。

签名、钥匙串访问组、应用/扩展身份、App Group 和云容器的连续性分别核对，包签名相同不代表数据环境相同。发布说明写清新增行为、数据/协议变化、已知限制及恢复条件；文案沿多语言机制维护，不把实现日志当普通产品说明。

实际安装、账号资源创建、公证/上传、邀请发送和发布仍需对应明确范围与授权。已有授权内的可逆准备、检查和修复继续完成，不把每个内部步骤都变成用户审批；需要授权时应提供具体候选、影响和已有证据，而不是让用户批准尚未形成的方案。本草案不是这些外部动作的授权。

### 版本、格式与混合客户端

应用显示版本、build、数据库 schema、对象/正文单元格式、资源/备份格式、动作/流程契约、同步消息和安全/信任协议分别管理。版本之间有兼容关系，不能只比较一个应用版本字符串，也不能把云端 change tag 当数据格式版本。

| 兼容情形 | 推荐行为 |
|---|---|
| 新程序读取已支持旧格式 | 走已验证读取/迁移路径，保留原件和必要恢复依据；不能靠默认空字段掩盖缺失语义 |
| 旧程序遇到新对象/正文单元 | 能无损保留并保证规则时允许声明的局部操作，否则限制编辑或明确要求升级；未知内容不能被保存为默认值而丢失 |
| 数据库或关键安全格式不支持 | 停止不安全打开/写入，提供可说明的状态；不删库重建、不回退明文、不将内存空库当同步真相 |
| 不同客户端同时在线 | 按实际读写能力、对象/消息版本和授权协作；身份仍可信不代表格式兼容 |
| 旧设备长期离线后重连 | 保全未上传内容，核对 U04 的历史覆盖及当前协议；不兼容与已撤销来源分别处理，不直接重放旧队列 |
| 命令或动作契约演进 | 稳定动作身份与显示名/翻译分开，已保存流程固定动作/定义版本；不支持时给明确迁移或处理路径，不将旧参数按新含义静默解释 |

推荐每个产品版本公布实际支持的读取、写入、同步和恢复兼容范围。尽量采用可兼容增加的演进，但关键语义/安全变化不能只追求旧端继续写入；需要最低写入能力时按经过授权验证的协议处理。未知服务端字段或不可信版本提示不能直接改变权限或触发任意代码。

新格式启用、旧写入能力停止和资料迁移需要协调条件及失败路径，不因某一设备刚更新就让其它端静默丢字段。仍可安全执行的本地操作与必须等待升级的对象/动作分开；不能用“保持离线可用”绕过当前写入规则，也不能因单项不兼容无说明地删除本地内容。

当前旧开发数据不要求兼容，不等于新体系正式使用后可以每次重构清库。初始隔离验证用合成新库；实际舍弃旧库、切换空间或转换真实数据仍需明确现场范围，不能从产品取舍推导已有删除授权。

### 升级、迁移与异常恢复

推荐升级流程先检查实际来源/目标格式、磁盘与资源条件、当前写入者、保护/恢复材料及兼容范围，再形成有操作身份的迁移计划。是否需要完整独立备份由变更风险和 U03/U05 的恢复要求决定；不可逆数据/保护转换不能只有旧应用包作为回退材料。

迁移需协调主应用、扩展、后台服务与其它本机写入者，期间不接受会破坏版本一致性的旧写入。进度、已提交范围、待转换资源及清理状态可靠记录；同一计划重试不重复转换、重复生成业务事件或重新派发流程。跨设备传播沿 U04 协议，不把本机迁移成功当作所有设备同步升级。

| 失败位置 | 推荐恢复边界 |
|---|---|
| 迁移前检查失败 | 原资料与运行资格保持，解释缺少条件；不先删原件腾位置 |
| 准备数据库/资源时失败 | 识别未发布部分并保留原件及可恢复输入，按计划安全重试或舍弃本次暂存 |
| 数据已提交、资源/索引/清理尚未完成 | 如实报告相应完成与待处理，不把整个升级伪称未发生，也不按旧状态重做 |
| 进程异常退出或系统挂起 | 重开识别计划与实际状态，核对后继续或进入受控恢复，不能把半升级库作为空库 |
| 首次启动或保护条件不成立 | 先诊断版本/身份/材料，不能通过删配置、换钥匙串组或清空数据让启动变绿 |
| 新程序已写数据后请求回退 | 先确认旧程序支持当前格式；不能直接恢复旧包并自动打开新库 |
| 恢复数据或凭据 | 沿 U03/U05 在隔离范围核验，再明确取回或切换；旧设备信任、触发器和运行责任不自动恢复 |

迁移验证覆盖实际支持的来源版本、长期离线、未同步变化、私密资料、回收/冲突和资源引用，不仅测试空库到新库。格式演进、数据恢复和密钥轮换各有边界；重新封装不伪造用户编辑，成功打开也不证明所有资源和保护均可用。

如果提供存储失败后的临时输入或只读模式，必须明确其能力与耐久状态，可靠保留能保留的用户输入，禁止自动接通空同步空间。普通用户应看到可采取的恢复动作，详细实现信息仅在适用诊断中呈现。

### 更新、安装与回退策略

独立 Mac 版默认提示新版本，用户明确选择后才安装。检查更新、取得候选、准备安装、数据检查、替换和首次运行分开反馈；不因发现新版就结束当前工作、强制重启或自动提高权限。未来用户开启普通兼容更新自动安装时，也应满足明确空闲/可退出条件；数据/密钥/身份或不兼容协议转换仍按其实际影响处理，不能藏在普通自动更新中。

更新检查、查看变化、准备/安装更新、查看失败与恢复状态接入共同能力。完整命令可以表达目标版本和范围；系统身份认证、文件选择或必要不可逆确认仍是执行条件，不另造普通业务表单。App Store/TestFlight 的安装与自动更新由系统/渠道控制，应用不能声称 Mac 独立版偏好能关闭或接管这些渠道的更新；首次打开仍需执行数据兼容检查。

更新来源、元数据和包真实性需有可验证信任关系，核对目标平台/架构、支持系统、环境、版本及摘要/签名，防止替换、误投环境或未允许的降级。具体更新组件和供应链验证方案尚未选择，优先评估成熟维护方案，不自创未经审查的更新信任协议。版本检查不上传业务正文、资料库身份、剪贴板或密钥，必要请求字段另行最小化。

安装前协调草稿、长任务、待提交数据及外部结果未知的工作，不能只强杀进程。候选与现用包在确认后变化时重做核对；替换失败保留原包和真实状态。安装完成不自动宣布首次运行验收成功，启动请求失败也不自动触发可能不兼容的数据降级。

程序回退、数据恢复和凭据恢复分别执行。只有旧程序能安全读写当前格式、身份与访问条件匹配时才可使用旧包；否则明确停止降级，采用前向修复或已验证的隔离恢复。不能为了保留“回退按钮”而假装所有版本都可互换。

证书/profile 续期、团队/应用身份或钥匙串组变化不属于普通版本号变化。续期和身份转换分别核对访问连续性、备份及恢复；不将开发凭据复制给测试者，也不靠删除旧保护资料解决失效。

### 支持范围与长期维护

OS 支持继续采用最新正式主版本加前两代实际发布主版本；每个应用版本冻结具体补丁、硬件、宿主和功能矩阵。新系统发布不自动证明新版本已经支持，也不让已有安装在没有升级时突然丢失资料访问。Intel/Apple silicon、手机/平板型号、Watch 配对和后台条件需要实际设备清单与验证，不能只写系统版本。

应用版本的维护窗口与 OS 世代政策分开。推荐优先维护当前稳定版本，并为明确支持的旧客户端/格式保留升级与读取/恢复路径；具体维护期限、旧写入退出条件及最后兼容版本在实际发行前明确，不在没有人员和证据时承诺永久支持或固定响应时限。安全或协议原因限制旧端写入时仍要保全其未同步内容，说明更新/导出/恢复路径，不能静默清库。

| 维护职责 | 推荐闭环 |
|---|---|
| 问题接收 | 提供版本、平台、影响和最小复现方式；日用默认本地诊断，用户主动预览/导出或提交 |
| 诊断与复现 | 区分业务、权限、兼容、网络、存储及完整性问题，优先用合成资料复现；不索取真实正文或恢复材料凑测试 |
| 修复与验证 | 记录实际原因和范围，补有意义的反例，重跑影响检查及必要独立复核 |
| 候选与交付 | 关联具体包与修复证据，升级/恢复影响透明，不以部署成功替代用户结果 |
| 重大数据/安全问题 | 停止有风险的发布或操作路径、保全现场和可恢复内容，按具体授权处理；不盲目远程清除或强制全量重置 |
| 依赖/系统更新 | 核对来源、版本、许可与能力变化，重新验证受影响平台、数据及更新链，不把依赖升级当无影响替换 |
| 退出支持 | 明确最后可用版本、变化原因、数据访问/导出与升级恢复条件，实际写入兼容规则同步更新 |

维护记录应有负责角色、复访条件和实际状态，主对话/实现者/复核者按现有协作分工交接；不假设已经具备全天值守团队。关闭问题需要结果和回归证据，不能仅凭新增注释或用户暂未反馈判定已解决。

诊断包包含必要环境、错误类别、状态与可核对操作身份，去除正文、图片、完整路径、账户标识、凭据及恢复材料中的敏感部分。用户预览和选择范围后才导出/提交，失败准确反馈。应用不自动新增遥测、日志上传或巡检；分发服务自身的测试指标/反馈范围需按渠道另行核对，不能由“应用没有遥测代码”推导渠道没有收集。

发现问题、帮助、恢复、更新和诊断都复用共同动作与原生组件，可从统一入口调用；不在设置之外复制第二套业务规则。稳定新约定随实现迁入现有权威文档、技能和脚本，本草案对应条目转为来源/状态链接，避免新旧两份规范长期竞争。

### 现状差异与发行维护验收

| 当前源码/文档事实 | 新方案的要求与缺口 |
|---|---|
| [signing.py](../scripts/signing.py) 第 42–55 行仅支持 local/development，固定 distributionReady=false；[build.sh](../scripts/build.sh) 第 253–256 行 Release 构建/验签不运行测试 | 当前是本机候选能力；Developer ID、公证、邀请渠道与完整候选证据仍需实现验证 |
| [app_manager.py](../scripts/app_manager.py) 第 299–333 行暂存/比对候选、保留旧包，并明确 dataBackupCreated=false | 保留身份与确认后复核；应用本体回退不替代数据备份、格式兼容或钥匙恢复 |
| [app_manager.py](../scripts/app_manager.py) 第 402–407 行启动只返回 launchRequested=true、runtimeVerified=false | 保留真实状态，补实际启动与业务运行证据；现有工具不是自动更新系统 |
| [Persistence.swift](../AreaChain/Services/Persistence.swift) 第 16–30 行直接创建当前 Schema，磁盘打开失败转带 openError 的内存库 | 新体系需显式格式/迁移状态和失败模式，不能推定已有多版本升级或安全只读能力 |
| [ExportSnapshot.swift](../AreaChain/Domain/ExportSnapshot.swift) 第 3–43 行无显式格式版本、部分缺字段默认空；[PrivateBackupFile.swift](../AreaChain/Services/Privacy/PrivateBackupFile.swift) 第 7、119 行有局部 version 检查 | 局部格式验证可借鉴，但不证明整库、对象、同步和安全协议统一兼容 |
| [DiaryProtection.swift](../AreaChain/Services/Privacy/DiaryProtection.swift) 第 134–153、226 行核对备份/源状态并处理转换 | 保留有验证恢复材料和状态变化拒绝继续的原则，不能将旧私密转换当全产品迁移框架 |
| [ProjectSupport.swift](../AreaChain/Domain/ProjectSupport.swift) 第 11–34 行只生成版本/系统/语言摘要；[ProjectSupportSections.swift](../AreaChain/Features/Settings/ProjectSupportSections.swift) 第 132 行起用户触发复制并打开反馈页 | 保留最小化和用户主动提交；打开页面不等于反馈已提交，也不证明完整诊断闭环 |
| [签名与安装手册](signing.md)及[质量门禁](quality-gates.md)已有候选、隔离、恢复边界 | 当前入口继续有效，新渠道/升级实现后同步维护，不能先把本轮目标写成现状 |

候选验收还必须实际覆盖：新安装和同身份升级、过期/不匹配签名材料、候选在确认后改变、安装中断与首次启动失败；支持格式升级中的资源/数据库/清理中断；新旧客户端同时修改未知内容、旧离线端重入；旧包拒绝不兼容新库；QA 与日用的本地/云/权限隔离；独立恢复不借原机残留；更新提示/手动安装和用户选择的自动策略；反馈复制/打开/提交各自失败与脱敏检查。具体场景沿 U11 执行，不凭这些条目存在宣称完成。

本轮只读检查了源码、脚本、测试定义和官方资料，未执行候选构建、签名、公证、安装、升级、真实恢复、云资源或公开发布。当前账户资格、签名材料、各端实际安装与长期续期均未核实。

### 整体定稿与技术验证入口

本次于 2026-11-08 对可见用户要求、已确认表、U01–U14 及 U13 盘点作了交叉核对，未发现所列明确需求被整项遗漏。混合/嵌套集合、基础表格、多图/多页 PDF OCR 及收藏正文/图片离线范围已在本轮确认并写回对应章节。此结论是文档范围核对，不是实现、每个运行分支或全部历史对话的覆盖证明。

#### 总核对后的决定分类

| 类别 | 当前结论 | 后续处理 |
|---|---|---|
| 已确认的产品规则 | [已确认方向](#已确认的产品方向)为唯一摘要，包含本轮补齐的内容组织与资料处理范围 | 沿用，不在每个模块或新对话重新询问；新证据要求改变时明确影响后再讨论 |
| 足够具体的推荐契约 | U06/U07 的对象、执行、时间和统计，U08 调用/结果，U09 流程行为及 U03–U05/U14 的保护/恢复/隔离边界均已有具体推荐 | 作为整体设计定稿的候选；不自动改写成“用户已逐条确认”，也不从头重复讨论已有规则 |
| 常规实现定稿 | 类型/接口命名、最终命令词表、字段编码、模块/文件边界、集合视图与基础表格交换格式等 | 执行子代理按共同契约提供接口与样例，主对话作结果决策；涉及范围、语义、授权或不可逆影响的改变回到相应决策 |
| 必须实证的技术项 | 存储候选、因果/删除、信任/密钥/恢复、资源/备份、跨端责任、外部原窗口置顶及真实平台能力 | 按下表形成限定场景与证据，不能用“推荐”代替选型成立 |
| 需到使用节点核实的事实 | 实际 SDK/设备、数据分布、延迟/容量/RTO 阈值、账号/签名/容器、渠道与维护窗口 | 不阻塞无关的只读设计；在依赖其结果的原型、验收或交付前核实，缺项明确不通过相应门槛 |

这次集中范围选择后，没有发现需要立即继续逐项追问的产品分叉。仍为推荐的细则要随整体基线明确采用并检查一致性；不把界面布局或类型命名都转成用户问题，也不把尚未得到证据的能力悄悄删掉。实际动作/平台支持矩阵仍需沿盘点逐项落实，不能只完成标准注册表中的入口。

#### 首先定稿的最小共同契约

具体值对象、Swift 风格签名、门面/端口边界、独立输入/预期和候选路径已集中在[共享核心接口草案](#共享核心接口草案)，不在本节复制第二份定义。技术候选使用同一可观察契约，先比较机制，再冻结存储/消息格式；不必等待每种对象全部字段，也不能先落表再迫使业务与保护规则迁就格式。

实施已完成共享包、领域、ApplicationCore 两个完成动作的结构化/文本准备以及临时候选端口基线；最新状态与后续事项链路见[最短实施交接](#最短实施交接)。完整应用门面、统一提交运行时与App消费者仍未贯通，不能把目录建议当成已经授予整个 Domain/Services 的修改范围。

#### 技术验证的输入、依赖与出口

下表每行是验证责任集合；一次委派只选择明确的有界场景，实际文件与证据来源在派发时固定，不让一个长期子代理自行扩展整组范围。各组共用最小契约和 U11 的数据/结果记录规则，结果就地回填相应主题，不另建平行任务执行器。

| 验证责任 | 输入及关键合成场景 | 依赖、产出与失败处置 |
|---|---|---|
| 本地事务与多进程 | 同一领域接口下比较候选；两个 context/进程竞争同一对象/执行/请求，主应用未运行，提交/发布前后中断 | 最小提交契约先定；输出耐久结果、唯一性、版本拒绝、观察与重开证据。不满足则调整写入者/候选，不能用提前反馈成功规避 |
| 因果、合并、删除与重入 | 至少三个合成副本，文字冲突、非法区间、关系环、回收/旧恢复、压缩后旧副本 | 可先用独立内存模型与存储比较并行；输出可重放序列、合法收敛或一致冲突、保留内容和删除屏障。失败调整协议，不靠墙钟覆盖 |
| 信任、密钥与恢复状态 | 密钥用途/持有方、设备加入/撤销/轮换消息、保护域与恢复材料；迟到授权、旧消息、全部旧设备不可用 | 与因果组共同确定授权时期及接纳边界；先形成可审查协议和状态模型，再按允许范围验证实现。没有安全审查与所需系统证据，不冻结正式保护协议 |
| 密文封装与传输检查点 | 认证上下文/允许元数据、错库/错用途/未知版本、分块乱序、部分批次、游标/账户/区域变化 | 包字段由合并与安全责任共同确定；输出编码向量、拒绝篡改、接收/提交/游标恢复证据。模拟不替代真实 CloudKit；不能让云适配器先自定暴露字段 |
| 资源、版本与清理 | 正式提升剪贴板、多对象共享、固定 OCR 输入、未下载/唯一暂存、替换/删除中断和离线引用 | 本机文件状态机可先行；完整整合依赖本地提交、删除与保护。输出准备/发布/回收状态、保留理由、缺失及重开结果，失败不得将正式原件降格为缓存 |
| 独立备份与恢复闭包 | 仅使用声明的包/依赖和恢复材料，在独立合成环境恢复，覆盖缺块/旧格式/中断/重复取回 | 依赖资源闭包、保护和格式；输出内容/身份/结构/字节/保护比对与实际恢复点、耗时。不能靠原机缓存或旧钥匙补成假完整 |
| 业务事件、流程效果与接力 | 事件已提交未消费、重复/自触发、效果成功而回执缺失、原端可能仍执行、接力回执丢失 | 事件耐久依赖本地事务，责任代次联动合并与授权；输出效果身份/次数、未知状态及停止/继续依据。不能隔离旧执行者时等待核对，不按超时抢占 |
| 平台、隔离与预算 | 共享核心跨目标、主应用/扩展、独立环境、原生工具和固定规模；外部原窗口置顶单独早核 | 是各组取证的基础，可先准备规格和装配检查；真实系统按单项范围核验。输出实际测试到达/平台能力及测量，缺设备或权限只阻断相应结论，不冒充能力已成立 |

依赖关系是：最小共同契约先对齐；本地候选、合并模型、安全协议和验证装配可在独立责任下并行；包格式由合并与安全共同收敛，资源提交与存储汇合；完整备份依赖资源和保护闭包，流程贯通依赖提交、事件和执行责任。共享核心和各平台编译边界贯穿验证，不在 Mac 全部写完后才考虑。

外部原窗口持续置顶需尽早取得独立可行性证据，因为它影响“完整 Mac 目标已满足”的结论；它不阻塞无关的内容/存储设计。证据若表明既定效果不可实现，再回到产品取舍，不能擅自换成镜像、抬前或删除目标。合成成功、假系统服务和平台文档均不能代替所要求的真实效果。

#### 工作面、文件责任与集成

本轮已分别派发共享纯值包与现有门禁/事实文档实施，既有盘点与其他改动保留。以下为后续责任划分，不是功能交付批次，实际文件写入仍以明确派发为准：

| 工作面 | 唯一责任与共享文件边界 | 集成要求 |
|---|---|---|
| 公共契约与启动装配 | 主对话指定单一负责人管理公共身份/结果/环境/协议、工程与装配；候选接口变化先汇总再通知消费者 | 接口/版本一致，可信上下文来源清楚，禁止各模块补造私有保存/授权入口 |
| 领域与应用用例 | 按事项/执行、正文/表格、组织/查询、资源/关系分明确源文件及对应测试 | 复用公共规则并对照 U13 全部入口；作用范围、草稿及失败语义不因页面重绘改变 |
| 数据、安全与同步 | 仓储/资源、因果/传输、保护/恢复分别设责任人；共同包和持久格式只由指定所有者修改 | 同一合成契约取证，关键协议未定时不并行固化互不兼容结构 |
| 原生宿主与工具 | 页面/窗口组合与平台系统适配分别负责；Theme、文案资源和路由各有单一写入者 | 沿现有 Daybook，完整命令可执行；假适配与真实平台结果分别报告 |
| 测试与工程证据 | 实现者维护本职责行为测试，跨模块夹具/故障驱动及门禁脚本另定唯一责任人 | 主对话调度构建/焦点测试，最终相关编辑后验证，再交不同责任的只读代理复核 |

每次派发按[派发契约](#派发契约与并发控制)给出目标、实际文件范围、验收/失败标准和边界；上表模块名不代替精确文件责任。同一时间不让多人编辑公共模型、语言资源、工程配置或门禁。新包/目录只在架构路径明确后建立，不为每个功能建立一份框架或测试执行器。

执行子代理完成公共契约、入口去向、跨模块副作用、资源/恢复闭包与环境装配核对，依据最终源码运行适用验证并回填问题与证据；主对话调度独立复核并作结果决策。子代理报告完成不是整体验收完成；出现他人改动时执行者重新核对，构建锁与真实输入串行规则继续生效。

授权进入实施后，单纯源码/合成准备、系统适配原型和真实系统/云验收按实际风险区分；新的高风险实现或外部副作用提供具体范围与证据，不把一次“开始开发”解释成任意账号、真实数据或发行操作。已有明确范围内的普通实现不重复要求逐步批准。

#### 前置事实与权威来源迁移

现在可继续定稿共同契约、消费者映射、状态表、合成场景和故障位置，无须用户提供账号、设备 ID 或真实资料。开始相应原型时再核对实际 SDK、候选依赖/许可、编译目标和文件范围；参考设备及数据分布在性能门槛冻结前核实；真实权限、QA 容器、签名/访问组和清理范围在真实系统取证前核实；发行资格、支持窗口与续期在候选交付前核实。

新架构的规则按责任迁入现有来源：已确认硬约束和新模块边界在相关实施开始时更新 AGENTS/架构，技能引用规则并补方法，检查脚本实现并实际验证后才写为可用；产品现状说明随真实实现和证据更新。旧规则与新目标冲突时先明确该次架构变化，不让代理同时按两套有效规范执行。三个项目技能继续承载工作流、原生 UI 和验证，不再拆平行技能或总计划。

当前存储/同步/密码协议、真实系统与性能均无新运行证据。接口形状、独立样例和候选文件责任已具体化；下一步是在明确的实施范围内形成可编译声明、实际测试到达及其结果，再按验证依赖接入具体实现。本轮已明确开启纯值包与门禁实施；真实数据转换、系统/云操作和发布尚未执行。

## 未决事项与后续证据

| 标识 | 待收敛问题 | 形成结论所需依据 |
|---|---|---|
| U01 | 精确系统版本、硬件与平台职责 | [最新正式版加前两代的政策及主版本映射已明确](#兼容目标与平台能力矩阵)；补丁、硬件、工具链和各功能能力仍需对应平台运行证据 |
| U02 | 本地存储、同步服务与账户模式 | [候选比较与统一验证门槛已形成](#技术候选与验证标准)；同一 Apple 账户 iCloud 已确认；SQLite/GRDB 首选验证、Core Data 对照和 CloudKit 显式适配为推荐，库版本及真实同步仍待原型和依赖审查 |
| U03 | 密钥层级、设备信任、恢复协议与元数据边界 | [保护与恢复推荐契约已形成](#安全目标与密钥边界)；可信设备/独立材料加入及同步前恢复校验已确认；算法套件、封装/配对/撤销协议与元数据清单仍需独立安全设计及真实恢复证据 |
| U04 | 并发合并、删除传播、离线重入 | [类型级合并、生命周期与重入推荐契约已形成](#同步与冲突方案)；同段文字保留双方、回收撞离线编辑保持回收并保留修改已确认；因果/删除/责任协议、收敛与故障模拟及真实同步证据仍待验证 |
| U05 | 历史版本、资源保留、物理回收与缓存 | [保留分类、清理及备份恢复推荐契约已形成](#历史版本备份与资源保留)；回收站默认手动清空、先在独立资料库恢复检查已确认；期限/容量、完整包与恢复证据、跨端清理及中断协议仍须按 U11 方案测量和原型验证 |
| U06 | 对象、记录、资源、层级与执行契约 | [具体推荐契约与验收样例已形成](#对象-内容与生命周期方案)；普通完成仅当前事项、真实计划区间、基础表格及混合/嵌套集合范围已确认；具体接口/表示与推荐细则需定稿，身份/合并/编辑证据待补 |
| U07 | 时间、统计、日历映射与提醒投递契约 | [具体推荐与验收样例已形成](#时间与提醒)；计划已过/截止逾期区分、补做恢复连击且准时率另算已确认；其他细则待整体定稿，时区、后台、多端投递与日历往返仍需平台证据 |
| U08 | 共同调用、命令语法与结果契约 | [具体推荐和验收样例已形成](#命令表达与共同调用契约)；普通搜索、/ 进入命令及候选不自动执行已确认；最终词表、端口绑定、解析与交互验证仍待整体定稿及实现 |
| U09 | 流程完整范围与运行边界 | [具体推荐与验收样例已形成](#流程定义与运行)；离线等待/手动接力及失败保留成果停止等待已确认；既定条件/遍历/触发等能力对应的动作与平台映射待落实，触发耐久性、恢复、后台及跨端责任协议需验证 |
| U10 | 工具深度与外部窗口置顶 | [工具范围与推荐契约已形成](#工具边界)；截图常用处理、多图/多页 PDF OCR、简中/英/混合验收及正文/图片离线收藏已确认；格式/语言/平台质量待验证，外部原窗口持续置顶公开路径尚未确认，不能以镜像或反复抬前充数 |
| U11 | 性能、容量、能耗、恢复与测试预算 | [测试层次、覆盖矩阵、测量和证据方案已形成](#测试体系与验收预算)；日常 1 万/压力 10 万条、独立备份 24 小时恢复点目标已确认；实际设备/数据清单、延迟/容量/能耗/RTO 阈值及全部运行证据仍待建立 |
| U12 | 发行渠道、支持期限和整体交付条件 | [完整候选、渠道、升级与维护推荐契约已形成](#完整重构与整体验收)；自用/邀请交付及独立 Mac 默认提示手动更新已确认；实际账号/渠道资格、长期分发/续期、支持窗口及签名/混合版本/升级恢复证据仍待核验 |
| U13 | 现有全部动作的迁移去向 | [静态盘点与推荐去向已形成](redesign-inventory.md)：96 个标准动作、17 个工作台页面及其他入口；映射随共同契约定稿，迁移与运行验收未开始 |
| U14 | Debug 模式与开发运行环境 | [环境与能力推荐契约已形成](#新体系的目标边界)；独立身份/数据/偏好及基础日用诊断已确认；实际容器、钥匙、签名、云环境、系统副作用与清理证据仍待实现验证 |

后续按[整体定稿与技术验证入口](#整体定稿与技术验证入口)进行总核对：会改变产品结果的取舍集中处理，常规实现选择沿既有规范推进；需要技术实证的项目保留明确门槛，不把讨论倾向当作选型结论，也不无限重复已经确认的问题。

## 选型查证入口

以下是讨论中使用的官方或项目作者资料入口，仅用于查证约束；文档中的 API 声明不代表本产品已兼容或通过运行验收，实施时需按所选版本重新核对。

- [Apple 本地 Swift 包组织](https://developer.apple.com/documentation/xcode/organizing-your-code-with-local-packages)：共享代码与编译边界。
- [Apple 多平台应用配置](https://developer.apple.com/documentation/xcode/configuring-a-multiplatform-app-target)：平台宿主和 target 配置。
- [SwiftData 跨设备同步](https://developer.apple.com/documentation/swiftdata/syncing-model-data-across-a-persons-devices)：自动同步的模型条件。
- [CKSyncEngine 状态](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5/state-swift.class)：框架状态与应用持久化责任。
- [CloudKit 加密字段](https://developer.apple.com/documentation/cloudkit/ckrecord/encryptedvalues)：加密、查询与引用字段的边界。
- [CryptoKit 密钥存储](https://developer.apple.com/documentation/cryptokit/storing-cryptokit-keys-in-the-keychain)：本机密钥保护与硬件绑定。
- [Apple 安全钥匙串同步](https://support.apple.com/guide/security/secure-keychain-syncing-sec0a319b35f/web)：设备信任与恢复机制的调研入口。
- [GRDB](https://github.com/groue/GRDB.swift) 与 [多进程访问说明](https://github.com/groue/GRDB.swift/blob/master/GRDB/Documentation.docc/DatabaseSharing.md)：本地候选及共享访问条件。
- [Apple 移动端屏幕捕获示例](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios)：按平台、系统版本与授权查证截图能力。
- [Apple 文字识别](https://developer.apple.com/documentation/vision/vnrecognizetextrequest)：OCR 平台和输入条件。
- [Apple 粘贴访问](https://developer.apple.com/documentation/uikit/uipastecontrol)：移动端内容接收的交互与授权条件。
