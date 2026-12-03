# AreaChain 重构现状与能力去向盘点

静态盘点日期：2026-11-07；源码参照：`299a1216a408`。推荐去向及设计链接更新于 2026-11-08，不改变上述源码快照或扩张运行证据。本页是[重构设计草案](redesign.md)中 U13 的证据附录，不是新的命令手册、执行计划或产品规范。动作 ID 是现有源码身份，目标命名与语法按 [U08 推荐契约](redesign.md#命令表达与共同调用契约)继续定稿。

本轮只读源码、规则与相关测试定义，没有启动应用、执行 Swift 测试或读取真实数据。下文区分现状和推荐去向：保留的是用户能力，调整或合并的是契约与实现；不要求兼容旧开发数据或保留旧组件，也不授权删除真实数据。完整覆盖指列明本次扫描的注册集合与入口语义，不代表每个运行分支已经验收。

## 范围与判定

- 标准动作：沿 `StandardActionCatalog.all()` 展开七个动作族、历史动作及外部策略，静态核对 **96 个唯一 ID**。注册表初始历史动作按同 ID 覆盖，不重复计数。
- 页面与窗口：核对 **17 个 WorkspaceTab**、标签关联与搜索内容宿主、重复事项管理、六类 BaseWindow 控制器、菜单栏、应用菜单与快捷键。
- 其他入口：核对设置、隐私、备份、剪贴板、图片资源、截图、Widget、通知、系统日历、URL 与 Debug 预览。按用户操作语义合并重复按钮，不按控件实例数统计功能数量。
- 已接统一动作：必须看到调用进入 Registry；只有 `actionID`、统一外观、记录历史或引用公共 mutation，均不足以证明调用同一个动作。
- 视图操作：筛选、排序、日期导航、展示模式、选择和窗口控制也须有明确宿主与统一调用能力。光标、输入法、焦点与悬停等原生交互保留其输入和展示职责，不机械复制成持久业务写入。

## 标准动作的静态集合

装配依据：[StandardActionCatalog.swift](../AreaChain/Services/Actions/StandardActionCatalog.swift) 第 9–21 行；历史注册与覆盖规则：[ActionRegistry.swift](../AreaChain/Services/ActionRegistry.swift) 第 26–33 行。下列行号用于定位此次快照，后续以符号和实际源码为准。

| 动作族 | 唯一 ID 数 |
|---|---:|
| 窗口、导航与历史 | 29 |
| 待办 | 12 |
| 重复事项与子事项 | 12 |
| 规划视图 | 7 |
| 记录、标签与附件 | 15 |
| 剪贴板与回收站 | 9 |
| 设置、隐私与数据 | 11 |
| 外部调用策略 | 1 |
| 合计 | 96 |

### 窗口、导航与历史

来源：[WindowAndNavActions.swift](../AreaChain/Services/Actions/WindowAndNavActions.swift)。历史来源：[ActionHistoryStore.swift](../AreaChain/Services/ActionHistoryStore.swift)。

保留导航、窗口及历史能力；导航和窗口参数化，状态属于指定宿主。历史需重建可撤销性与真实结果契约。H 行号来自 ActionHistoryStore.swift，W 行号来自本组动作文件。

| 现有 ID | 现有语义 | 源码行 |
|---|---|---|
| `history.undo` | 撤销 | H:263 |
| `history.redo` | 重做 | H:305 |
| `history.query` | 查询历史 | H:347 |
| `win.open` | 打开工作台、剪贴板、快速录入或预览窗口 | W:85 |
| `win.close` | 关闭自有窗口 | W:135 |
| `win.pin` | 自有窗口置顶 | W:170 |
| `win.unpin` | 取消自有窗口置顶 | W:170 |
| `win.resize` | 调整窗口尺寸 | W:195 |
| `win.center` | 居中窗口 | W:238 |
| `go.dashboard` | 总览 | W:50 |
| `go.today` | 今日 | W:51 |
| `go.pending` | 待处理 | W:52 |
| `go.allItems` | 全部事项 | W:53 |
| `go.calendar` | 日历 | W:54 |
| `go.quadrant` | 四象限 | W:55 |
| `go.gantt` | 甘特视图 | W:56 |
| `go.diary` | 手记 | W:57 |
| `go.attachments` | 附件 | W:59 |
| `go.clipboard` | 剪贴板 | W:63 |
| `go.tags` | 标签 | W:64 |
| `go.privacy` | 隐私 | W:65 |
| `go.dataBackup` | 数据与备份 | W:66 |
| `go.trash` | 回收站 | W:67 |
| `go.settings` | 设置 | W:68 |
| `go.shortcuts` | 快捷键 | W:69 |
| `go.searchGuide` | 搜索指南 | W:70 |
| `ui.inspector` | 详情栏显隐 | W:278 |
| `ui.overlay` | 菜单栏浮层显隐 | W:297 |
| `app.quit` | 退出应用 | W:312 |

### 待办

来源：[TaskMutationActions.swift](../AreaChain/Services/Actions/TaskMutationActions.swift)。

保留全部业务语义，合入事项用例。新契约明确对象、目标集合、确定状态及结果；标签添加和移除不能都依赖切换操作。

| 现有 ID | 现有语义 | 源码行 |
|---|---|---|
| `todo.create` | 创建待办 | 158 |
| `todo.complete` | 完成 | 207 |
| `todo.reopen` | 重新打开 | 207 |
| `todo.title` | 改标题 | 240 |
| `todo.notes` | 改备注 | 265 |
| `todo.move` | 改安排日期 | 288 |
| `todo.priority` | 改优先级 | 324 |
| `todo.remind` | 设定或清除提醒 | 358 |
| `todo.due` | 设定或清除截止时刻 | 358 |
| `todo.tag` | 切换标签 | 390 |
| `todo.convertRoutine` | 转为重复事项 | 417 |
| `todo.trash` | 移入回收站 | 451 |

### 重复事项与子事项

来源：[RoutineAndSubtaskActions.swift](../AreaChain/Services/Actions/RoutineAndSubtaskActions.swift)。

保留重复、打卡、跳过、暂停恢复和父子关系。统一事项与执行实例、转换身份、父子联动和时间口径已有 [U06 对象推荐](redesign.md#事项定义与每次执行)及 [U07 时间推荐](redesign.md#时间与提醒)；普通完成仅当前事项等已确认取舍继续沿用，接口与运行证据尚待落实。

| 现有 ID | 现有语义 | 源码行 |
|---|---|---|
| `routine.create` | 创建重复事项 | 111 |
| `routine.check` | 切换指定日期打卡状态 | 154 |
| `routine.skip` | 指定日期跳过 | 154 |
| `routine.pause` | 暂停 | 200 |
| `routine.resume` | 恢复启用 | 200 |
| `routine.weekdays` | 修改星期规则 | 245 |
| `routine.convertTodo` | 转为一次性事项 | 282 |
| `routine.trash` | 移入回收站 | 321 |
| `subtask.add` | 添加子事项 | 345 |
| `subtask.toggle` | 切换子事项完成状态 | 378 |
| `subtask.rename` | 改子事项标题 | 403 |
| `subtask.delete` | 软删除子事项 | 431 |

### 规划视图

来源：[PlanningBoardActions.swift](../AreaChain/Services/Actions/PlanningBoardActions.swift)。

保留视图操作；日历状态归指定视图。象限移动复用事项优先级，甘特移动复用事项安排能力，不维护第二套写入规则。

| 现有 ID | 现有语义 | 源码行 |
|---|---|---|
| `cal.layout` | 月历布局偏好 | 24 |
| `cal.today` | 检查日期回今天 | 82 |
| `cal.prev` | 检查日期前一天 | 92 |
| `cal.next` | 检查日期后一天 | 102 |
| `cal.selectDay` | 选择检查日期 | 133 |
| `quadrant.move` | 修改目标象限 | 161 |
| `gantt.shift` | 按天偏移目标安排 | 206 |

### 记录、标签与附件

来源：[DiaryAndTagActions.swift](../AreaChain/Services/Actions/DiaryAndTagActions.swift)。

手记进入记录域，编辑会话与正文提交分离；转事项保留来源关系。标签归组织能力，私密性归公共保护规则，附件删除恢复归资源及引用生命周期。

| 现有 ID | 现有语义 | 源码行 |
|---|---|---|
| `diary.create` | 创建正文 | 139 |
| `diary.edit` | 替换正文 | 139 |
| `diary.pin` | 切换列表置顶 | 232 |
| `diary.toTodo` | 由手记创建待办 | 237 |
| `diary.openWindow` | 打开手记小窗 | 242 |
| `diary.togglePrivate` | 切换私密保护 | 247 |
| `diary.trash` | 移入回收站 | 253 |
| `tag.create` | 新建标签 | 336 |
| `tag.rename` | 重命名标签 | 337 |
| `tag.color` | 改标签颜色 | 338 |
| `tag.merge` | 合并标签 | 339 |
| `tag.trash` | 回收标签 | 340 |
| `tag.cleanUnused` | 清理未使用标签 | 341 |
| `attachment.trash` | 回收附件 | 468 |
| `attachment.restore` | 恢复附件 | 468 |

### 剪贴板与回收站

来源：[ClipboardAndTrashActions.swift](../AreaChain/Services/Actions/ClipboardAndTrashActions.swift)。

保留采集、固定、清理和恢复能力；区分历史条目操作与系统剪贴板副作用。通用回收站动作当前目标集合只有待办、重复事项、手记和标签，附件由单独动作处理。

| 现有 ID | 现有语义 | 源码行 |
|---|---|---|
| `clip.togglePanel` | 切换剪贴板小窗 | 102 |
| `clip.toggleRecording` | 暂停或恢复采集 | 107 |
| `clip.pin` | 切换历史条目固定状态 | 113 |
| `clip.delete` | 删除一条历史 | 118 |
| `clip.clearUnpinned` | 清理未固定历史 | 123 |
| `clip.plainDefault` | 修改默认纯文本贴回 | 128 |
| `trash.restore` | 恢复对象 | 355 |
| `trash.deletePermanently` | 永久删除对象 | 361 |
| `trash.empty` | 清理回收站 | 366 |

### 设置、隐私与数据

来源：[SettingsAndPrivacyActions.swift](../AreaChain/Services/Actions/SettingsAndPrivacyActions.swift)。

保留用户能力，统一偏好、系统配置、认证及数据交换契约。加密备份必须使用真实加密服务，不能把普通快照换扩展名作为实现。

| 现有 ID | 现有语义 | 源码行 |
|---|---|---|
| `pref.theme` | 应用外观 | 101 |
| `pref.language` | 应用语言 | 103 |
| `pref.truncation` | 标题省略模式 | 105 |
| `pref.calendarSync` | 系统日历同步偏好 | 107 |
| `pref.stampApp` | 捕获来源应用偏好 | 109 |
| `privacy.lock` | 锁定 | 246 |
| `privacy.unlock` | 请求解锁 | 246 |
| `data.exportJSON` | 导出普通快照 | 292 |
| `data.importJSON` | 导入普通快照 | 294 |
| `data.exportBackup` | 导出加密备份的标准动作入口 | 296 |
| `data.restoreBackup` | 恢复加密备份的标准动作入口 | 298 |

### 外部调用策略

来源：[ExternalActionGateway.swift](../AreaChain/Services/ExternalActionGateway.swift)。

保留外部访问策略管理；权限、用户确认、私密解锁和调用来源必须分别核验，不能以其中一个代替其他条件。

| 现有 ID | 现有语义 | 源码行 |
|---|---|---|
| `pref.externalAccess` | 修改外部调用策略 | 258 |

## 页面与宿主去向

工作台页面枚举实际位于 [WorkspaceNavigation.swift](../AreaChain/Features/Workspace/WorkspaceNavigation.swift) 第 3 行；BoardPage.swift 的 BoardTab 仅表示任务、手记两类菜单栏内容。下面 17 个页面的渲染来源是 [MainSplitWorkspaceView.swift](../AreaChain/Features/Workspace/MainSplitWorkspaceView.swift)，表中为对应分支行号。侧栏第 130 行直接修改 navigation，标准 go 动作则另走 Registry，二者尚不能视为一条执行路径。

| WorkspaceTab | 渲染行 | 推荐去向 |
|---|---:|---|
| dashboard | 281 | Core 原总览入口接同一只读锚的统计和钻取；旧 SwiftData 投影仍为旧工作台所用。见 [Core 总览](redesign.md#core-总览的接续状态) |
| today | 283 | 保留今日事项查询及捕获宿主 |
| pending | 285 | 保留逾期、未来等条件视图 |
| allItems | 287 | 保留完整事项查询和类型、状态筛选 |
| calendar | 289 | 保留日历布局，日期查询与事项改期复用 |
| quadrant | 291 | 保留象限布局，优先级变更复用 |
| gantt | 293 | 保留安排视图，采用已确认的真实计划开始—结束；拖移、拉伸与截止/提醒分离沿 U07 推荐，运行证据待补 |
| diary | 295 | 合入记录域，复用权威记录内容 |
| attachments | 297 | 合入独立资源域 |
| clipboard | 299 | 保留捕获及历史视图 |
| tags | 302 | 保留组织与关联内容视图 |
| privacy | 275 | 保留统一保护与设备解锁管理 |
| dataBackup | 278 | 保留数据交换、备份、恢复与维护 |
| trash | 304 | 保留生命周期查询与恢复 |
| settings | 306 | 保留偏好与系统能力管理 |
| shortcuts | 309 | 保留动作绑定与快捷键管理 |
| searchGuide | 312 | 保留从声明派生的发现、帮助和示例 |

不能只按这 17 项迁移。以下宿主另外登记：

| 宿主或入口 | 当前来源 | 推荐去向 |
|---|---|---|
| 标签关联内容 | MainSplitWorkspaceView.swift:271、TagRelatedContentPanel.swift:184 | 作为显式查询或集合路由，相关事项、记录操作复用同一能力 |
| 搜索对象只读内容 | MainSplitWorkspaceView.swift:266、UnifiedSearchNavigation.swift:25 | 保留来源定位及返回搜索状态，使用同一对象展示 |
| 重复事项管理 | WorkspaceTodayView.swift:95 → ResidentsPage | 保留管理内容，统一事项契约；不是独立 WorkspaceTab |
| 重复事项编辑 | WorkspaceTodayView.swift:88 → RecurringItemEditor | 保留可选编辑会话；完整参数命令不强制开表单 |
| 待处理规划投影 | WorkspacePendingView.swift:60 → AgendaProjection | 不登记虚构的独立 Agenda 页面，明确目标“安排”的查询含义 |
| 菜单栏任务、手记 | MenuBarPopoverView.swift:229、262 | 保留随手捕获宿主、独立草稿与输入语义，使用相同业务用例 |
| 工作台窗口 | AppWindows.swift:32、140、182 → PanelWindowController | 保留唯一工作台路由、原生生命周期和窗口能力 |
| 手记对象、草稿窗口 | DiaryWindows.swift:16、24、63 → DiaryWindowController | 记录内容与编辑会话分离，保留保存、丢弃、取消关闭及置顶 |
| 快速录入窗口 | QuickEntryPanelController.swift:5、25 | 推荐改为统一命令捕获宿主或直接唤起命令框，移除平行解析及写入 |
| 剪贴板浮窗 | ClipboardHistoryPanel.swift:110、157 | 保留独立历史宿主和自有窗口置顶 |
| 图片查看器 | AttachmentImageViewerWindow.swift:80 → AttachmentImageViewerWindowController | 合并为所有资源消费者共用的查看内容与宿主 |
| 控件预览窗 | ControlsPreviewWindowController.swift → DaybookControlsPreview | 保留开发能力，受可信运行环境控制，样例状态隔离 |

六类窗口的继承覆盖可见 [BaseArchitectureGateTests.swift](../AreaChainTests/Services/BaseArchitectureGateTests.swift) 第 10–17 行；这里只阅读了测试定义，没有运行。窗口数量按控制器类型计，不按运行时实例或手记草稿数量计。

## 业务界面的操作覆盖

本节记录标准目录之外或存在多条调用路径的真实消费者，重复语义在同一行合并。源码根为 AreaChain/Features，Services 或 Domain 单独标注。

| 操作语义 | 核对入口 | 当前方式与推荐 |
|---|---|---|
| 普通创建、捕获转手记 | Workspace/WorkspaceTodayView.swift:171、MenuBar/MenuBarPopoverView.swift:387、Calendar/CalendarPage.swift:342 | 直接调用 DayBoardMutations；改为共享创建用例，日期和输入由宿主提供 |
| 快速录入提交 | QuickEntry/QuickEntryView.swift:213 | 另行解析并通过 ModelChanges 插入；合并创建语义，失败必须保留草稿 |
| 完成重开、标题编辑、删除、移动、提醒、子项完成 | Tasks/TaskRowFactory.swift:91 | TaskRowAction 分派 mutation 或回调；同一事项用例服务列表与命令 |
| 复制整条、标题或备注 | Tasks/TaskRow+Actions.swift:86 | 已复用 TaskCopyContent，补统一复制调用与结果 |
| 优先级、标签、周期、启停、跳过 | Tasks/TaskRow+Menus.swift:100、121、229、244 | 回调与 mutation；参数使用确定状态及目标引用 |
| 详情全部字段 | Workspace/TaskDetailSections.swift:12、32、79、119、151 | 标题、备注、象限、提醒、截止、改期、转换与标签均须覆盖，不能只迁列表按钮 |
| 子事项及重复子事项 | Tasks/DayBoardMutations+RoutineSubtasks.swift:26、174；Workspace/TaskDetailSubtasksView.swift:131 | 新增、标题、完成、标签、删除和排序归公共父子及发生日规则 |
| 批量处理 | Workspace/WorkspaceBatchActionBar.swift:72、Tasks/BatchActionBar.swift:183 | 完成重开、今日明日改期、重复启停、加去标签、回收；显式闭包直调，需统一目标集合和部分失败结果 |
| 昨日或逾期全部移今日 | Tasks/TasksPage+Actions.swift:5、24 | 直接循环变更；归批量安排契约 |
| 行拖放排序 | Tasks/BoardReorderDrop.swift:20 | ManualOrder 与 mutation；拖放只产生排序意图 |
| 重复事项管理及新建 | Workspace/ResidentsPage.swift:45、54、137、178；RecurringItemEditor.swift:102 | 创建、改名、排序、启停、星期、提醒、回收均保留，合并同类用例 |
| 今日、待处理、全部事项筛选 | Tasks/TasksPage+Header.swift:21、Workspace/WorkspacePendingView.swift:70、156、WorkspaceAllItemsView.swift:61 | 查询和展开状态须有明确宿主，不隐式改变全局默认搜索 |
| 日历交互 | Calendar/CalendarPage.swift:158、242、342、353、368 | 月周布局、区间、回今日、选日、创建与拖放改期；保留各视图上下文 |
| 四象限交互 | Quadrant/QuadrantPage.swift:36、99、194、222 | 日期、完成、详情、拖放优先级及复制复用公共能力 |
| 甘特交互 | Gantt/GanttPage.swift:86、398、419、437、443、472 | 筛选排序、月份、详情、复制、单多项拖移、键盘移日、完成和手工排序；GanttSpanStore 展示跨度与业务起止日期必须区分 |
| 记录创建、编辑和保存 | Diary/DiaryQuickComposerView.swift:421、DiaryCardComponents.swift:124、DiaryNoteCard.swift:159、312 | 包含归属日期、标签、置顶、回收、冲突重载及丢弃；统一记录用例，保留会话所有权 |
| 记录派生和资源操作 | Diary/DiaryCardComponents.swift:38、58、62、72；DiarySummaryRow.swift:365 | 转事项、复制、浮窗、工作台、附件、粘图、保护显隐分别调用对应共享能力 |
| 草稿转小窗 | Diary/DiaryQuickComposerView.swift:455 | 保留转交、取消与失败语义，不通过提前保存或复制记录实现 |
| 标签管理 | Workspace/TagManagementPage.swift:411、441、467；TagManagementPage+Privacy.swift:190、240、252、346 | 新建、改名、排序、颜色、合并、保护、批量回收、清理未用、恢复和永久删除全部保留 |
| 标签关联面板 | Workspace/TagRelatedContentPanel.swift:184、218、256 | 事项、重复事项与手记操作不得另立业务语义 |
| 统计钻取 | Dashboard/DashboardNavigation.swift:5、DashboardView.swift:119、DashboardActivitySection.swift:242 | 统计卡、热力图、趋势和最近内容使用统一查询及定位 |
| 回收站 | Trash/TrashPage.swift:144、335、367、380、387 | 分类、展示、详情、恢复、永久删除和清空；显式 Dispatcher 闭包仍直接执行业务 |
| 查询与内容导航 | Search/UnifiedSearchController.swift:149、171、180；UnifiedSearchResultsContent.swift:134、200；UnifiedSearchNavigation.swift:25、108、138 | 查询、分页、分组、选择、对象打开、来源定位与返回搜索归共享查询和导航 |
| 命令执行及发现 | Search/UnifiedSearchCLIBridge.swift:105、132、243、303、414；SearchGuidePage.swift:35 | CLI 已进入 Registry；保留确认取消、补全与一份声明派生的目录 |

## 设置与维护操作覆盖

下表文件根为 AreaChain/Features/Settings。可见说明与可执行能力分开登记；预览的局部语言和主题不等同应用偏好。

| 能力 | 当前入口 | 推荐去向与边界 |
|---|---|---|
| 应用语言与主题 | SettingsSections.swift:18、25；MainSplitWorkspaceView.swift:410 另有主题入口 | 保留系统、简中、英文及浅深主题；多入口使用同一偏好契约 |
| 标题截断与默认展开子任务 | SettingsSections.swift:52、62 | 保留两项可操作偏好 |
| 开机启动及系统批准 | SettingsSections.swift:75、137；SettingsView.swift:93 | 统一系统配置能力，授权状态与设置成功分开 |
| 捕获来源与权限说明 | SettingsSections.swift:99、109 | 来源开关保留；截屏权限说明仅展示，不能计为截图执行 |
| 外部调用策略 | SettingsSections.swift:115 | 保留四档策略，不能由普通输入自行提升权限 |
| 通知管理 | SettingsSections.swift:190；SettingsView.swift:55 | 状态、请求权限、测试通知、系统设置入口都保留 |
| 系统日历管理 | SettingsSections.swift:220、233、236、245 | 开关、重试、权限入口、冲突定位都保留；不等同跨设备业务同步 |
| iCloud 提示 | SettingsSections.swift:254 | 当前仅说明，不登记为已实现同步开关 |
| 版本、帮助、问题和建议 | ProjectSupportSections.swift:25、36、45、52、85、94、132 | 版本展示；帮助、仓库、许可证和反馈使用系统适配；反馈复制摘要须维持内容边界 |
| 快捷键录制与恢复 | ShortcutsSettingsView.swift:27、36；HotKeyRecorder.swift:25、58 | 单项重录/恢复、全部恢复共用配置能力 |
| 存储管理 | DataBackupView.swift:83、328 | 空间统计、附件定位、缓存清理、Finder 目录入口；清理范围明确 |
| 普通快照 | DataBackupView.swift:199、211、248、308 | 文件选择、验证、导入预览和确认写入；普通 JSON 不替代完整备份 |
| 外部生成计划 | DataBackupView.swift:189、220、232 | ZIP 模板含公开标签；JSON/文本/Markdown 导入复用校验；不是内置 AI 服务 |
| 加密备份与恢复 | DataBackupView.swift:389、412 | 密码输入、文件选择、预检确认、认证与 PrivateBackupService 保留真实服务语义 |
| 存储降级恢复 | DataBackupView.swift:154、384 | 内存降级提示、重置磁盘库及退出是独立恢复能力，不能被普通清理替代 |
| 私密初始配置 | PrivacySettingsSection.swift:95；PrivacySetupSheet.swift:41、82、87、105、134 | 系统/密码、保护标签、legacy 处理、必要备份与转换；迁往新保护协议时明确替代去向 |
| 私密管理 | PrivacySettingsSection.swift:149、154、165、172、175 | 管标签、锁定解锁、启停系统解锁、设置/更换/移除密码；保留至少一种可用解锁方式 |
| 自动锁和首选解锁 | PrivacySettingsSection.swift:182、191 | 当前 1/5/15 分钟及系统/密码选择，迁移时完整登记，不等同冻结新数值 |
| 隐私维护 | PrivacySettingsSection.swift:107、122、134、267 | 重试附件清理、退出、重试密钥清理与认证，保留失败恢复能力 |
| 控件预览与样例 | SettingsSections.swift:32；ControlsPreview/DaybookControlsPreview.swift:53、75、293、320 | 卡片、输入、选择、日期、按钮等真实组件样例；重置、语言、外观、禁用、减弱动画、长文案和计数仅影响预览 |
| 工作台外壳预览 | SettingsSections.swift:39；AreaChainApp.swift:84 | 开关与启动参数均纳入开发环境能力；当前入口不是 DEBUG 条件专属 |

## 捕获、资源与系统入口覆盖

| 能力 | 核对入口 | 推荐去向与边界 |
|---|---|---|
| 剪贴板监听和清理 | Services/ClipboardHistorySession.swift:108；Features/Clipboard/ClipboardHistoryPage.swift:16、25、31 | 采集、浮窗、暂停、清未固定和全部清理使用同一服务 |
| 历史查询和显示 | ClipboardHistoryBrowser.swift:237、247；ClipboardHistorySession.swift:56；ClipboardHistoryDetailViews.swift | 混合、精确、正则，列表及文本/图片/文件详情保留；统一查询和预览契约 |
| 历史条目 | ClipboardHistoryBrowser.swift:411 | 复制、贴回、纯文本贴回、固定、忽略来源应用、删除全部补入调用契约 |
| 历史设置 | ClipboardHistoryOptions.swift:35、41、49、57、65、72、79、85、91、93、94、99 | 通用剪贴板、数量、轮询间隔、搜索模式、浮窗位置、单击动作、默认纯文本、声音、忽略下一次、忽略 App、正则、格式类型逐项保留 |
| 贴回与系统授权 | Services/ClipboardHistoryActions.swift:28、35、42 | 写剪贴板、辅助功能、安排粘贴按键分开返回结果；安排发送不等于目标应用接收 |
| 剪贴板加今天 | Services/ClipboardCapture.swift:73、112、143 | 有文字时保留原文且只解析标签；只有图片时附图。与普通任务输入的解析语义不能强行合并 |
| 菜单栏辅助点击 | Services/StatusItemController.swift:131 | Option 暂停/恢复，Option-Shift 跳过一次，是同一采集能力的入口 |
| 图片资源库 | Features/Attachments/AttachmentBrowserPage.swift:96、101、106、421 | 选图、粘贴无归属图片；检索、筛选、排序、标签、选择及网格/列表/分栏/画廊保留 |
| 图片管理 | AttachmentBrowserPage.swift:354、372、378、390、404 | 改名、引用 token、引用者定位、单项/批量回收归资源与关系能力 |
| 图片查看 | AttachmentImageViewerWindow.swift:80、92、97、115、120、129、134、143、155、164 | 缩放、复位、双击、旋转、前后图、复制图片/token、另存；当前旋转是查看状态，不能声称改写原图 |
| 已有截图 | Services/ScreenCapture.swift:7；Features/Tasks/TaskCatalogChoices.swift:127；Features/Attachments/AttachmentPicker.swift:162 | 捕获鼠标所在显示器全屏并附到指定事项；保留，扩展成独立捕获后产生资源 |
| 通知操作 | Services/NotificationScheduler.swift:252、281 | 完成、稍后 10/60 分钟、打开目标共用事项及提醒用例 |
| 系统日历映射 | Services/CalendarSyncStorage.swift:25、40、48；EventKitCalendarClient.swift:9、14 | 专属日历的标题/日期/提醒双向协调及冲突保留；不扩大为全部日历管理 |
| 全局热键 | Domain/ShortcutCatalog.swift:112；Services/HotKeyCenter.swift:228 | 浮层、剪贴板加今天、工作台、历史四能力保留；NotificationCenter 分派改为适配统一调用 |
| 应用内菜单与键盘 | AreaChainApp.swift:203、207、211；ShortcutCatalog.swift:116；FooterBar.swift:161、176 | 搜索、筛选、帮助、设置、退出、撤销重做、编辑保存、打开复制删除、全选等按目标宿主调用；原生输入优先级保留 |
| URL | App/AreaChainApp.swift:93、106 | action/cli 进入网关；quick-task/quick-diary/today/diary/quadrant 为直接窗口导航，需一并收敛 |
| Widget | AreaChainWidget/TodayTasksWidgetView.swift:172、197、414、468；DiaryWidgetView.swift:60、96、398；WidgetConfiguration.swift:16、32 | 两类、多尺寸、切页、快速新增、完成、快速记录和微状态全部保留 |
| Widget 写入 | Services/WidgetIntents.swift:27、76、183；AreaChainWidget/ToggleTaskIntent.swift:27、75；DiaryIntents.swift:80 | 主应用与扩展各有直接模型写入；共享用例及结果，平台 Intent 保留适配职责 |

除明确 AreaChainWidget 外，路径以 AreaChain 为根；简写剪贴板文件位于 Features/Clipboard 或 Services，图片文件位于 Features/Attachments。已有截图入口不是完整独立截图工具；本次在 AreaChain Swift 源码中检索 OCR/Vision、链接收藏及外部窗口控制相关符号，未见独立 OCR、收藏模块或外部应用原窗口持续置顶实现。系统书签或 bookmark 图标不等同链接收藏功能。

## 会影响整体重构的实际差异

### 命令、界面与历史尚未共用完整执行契约

- 完整新增命令已经直接创建：[TodoCreateAction](../AreaChain/Services/Actions/TaskMutationActions.swift) 第 167–183 行直接调用 DayBoardMutations；[UnifiedSearchCLIBridge.swift](../AreaChain/Features/Search/UnifiedSearchCLIBridge.swift) 第 132 行起走 Registry。不能沿用“所有新增命令都会弹表单”的旧结论。
- 快速录入仍是平行创建路径：[QuickEntryView.swift](../AreaChain/Features/QuickEntry/QuickEntryView.swift) 第 213 行起直接插入；保存结果未用于阻止清空关闭。建议统一创建用例和失败保留草稿，快速入口只负责准备命令或编辑会话。
- 按钮 ID 不证明执行动作：[DaybookActionButton.swift](../AreaChain/Theme/DaybookActionButton.swift) 第 129–137 行优先调用 explicitAction，其次 handler，最后才到 Registry 的 fallback。批量、回收站、设置等消费者仍需逐项改接。
- 字符串参数与消息不足以支持全部串联：[BaseActionContract.swift](../AreaChain/Domain/BaseActionContract.swift) 第 136 行及 [BaseAction.swift](../AreaChain/Services/BaseAction.swift) 第 34、187 行所示现有输入输出，需要扩展为对象引用、明确类型、异步状态、取消与部分结果契约。
- 目标解析存在首项或焦点回退，不能直接成为可靠流程契约：TaskMutationActions.swift:68、DiaryAndTagActions.swift:31、76、ClipboardAndTrashActions.swift:40。明确目标找不到时应报告失败，重名应消歧，不能转而修改其他对象。
- 持久化历史不等于跨重启撤销：[ActionHistoryStore.swift](../AreaChain/Services/ActionHistoryStore.swift) 第 132–180 行在无内存闭包、无 payload handler 时仍可移动游标。生产源码未检索到 payloadUndoHandler/payloadRedoHandler 赋值；需要重建可撤销性、变更材料、版本条件及真实结果。
- 批量操作存在逐项保存和部分计数路径，undo/redo 闭包也有忽略 mutation 返回值的情况。新契约需明确事务范围、部分成功、无变化和失败，不能以一条成功文案代替实际状态。

### 认证、备份与外部入口需要独立收敛

- 标准解锁动作声明 privacy 权限；[ActionRegistry.swift](../AreaChain/Services/ActionRegistry.swift) 第 201 行在锁定时先拒绝 privacy 动作。因此可靠锁定上下文下，该动作不能到达认证请求。另有异步解锁后立即回显成功的路径，见 SettingsAndPrivacyActions.swift:246–281。设置页面另有认证入口，不能据此宣称所有解锁功能失效。
- [ExternalActionGateway.swift](../AreaChain/Services/ExternalActionGateway.swift) 第 200–215 行自动补确认并将 confirmed 设为 true，缺失上下文时解锁状态默认为 true；[AreaChainApp.swift](../AreaChain/App/AreaChainApp.swift) 第 101 行的 URL 调用没有传入上下文。外部策略检查仍存在，不能据此推断已绕过底层加密；但这与可靠确认及访问上下文契约不符，必须专项处理。
- 标准加密备份动作无 handler 时，实际仍用 SyncPort 编解码普通快照，只选择不同扩展名，见 [SettingsAndPrivacyActions.swift](../AreaChain/Services/Actions/SettingsAndPrivacyActions.swift) 第 335–375 行；生产源码未检索到相关备份 handler 赋值。设置页则使用 [DataBackupView.swift](../AreaChain/Features/Settings/DataBackupView.swift) 中 PrivateBackupService 路径，二者不能互相证明正确。新体系必须统一真实备份服务，明确格式及受保护输入。
- 普通快照、私密手记及附件保护、完整加密备份、目标全部业务内容端到端加密是不同能力。重构不得把其中任一存在当成其他能力已完成。

以上为源码静态核对，不是漏洞利用测试、真实认证或数据恢复验收。本轮不修改权限、密钥、备份或真实数据。

### Debug 与平台入口存在单独的环境契约

Widget 扩展通过 WidgetPersistence.makeContainer(isDebug:) 选择资料库；主应用 WidgetIntents.swift:27、76、183 使用 Persistence.session，部分偏好才区分 isDebug；URL 分派未解析 debug 参数。应列入 U14 验证环境身份与数据目标，尚不能断言实际系统派发必然串环境。

控件预览的语言、主题、禁用及样例操作是局部状态；应用设置中的同名偏好影响正式内容。统一的是能力定义和组件来源，不能合并成同一份可变状态。

### 现行文档与检查范围有差异

现行统一动作文档的七族表列出 79 行 ID，和静态装配的 96 个 ID 不同。旧索引的 64 项说明已失效；例如 win.size 与源码 win.resize 不同，nav.tab/nav.focusSearch 不在标准集合，部分旧 ID 是兼容别名，部分表中行为只存在其他入口。此附录记录快照，不再另维护参数和别名命令手册。

[BaseArchitectureGateTests.swift](../AreaChainTests/Services/BaseArchitectureGateTests.swift) 第 20 行起检查注册数量下限、身份、元数据和 alias 可解析；第 43 行起检查 Dispatcher 可用性及提示，第 58 行起抽查一个 UI 变更与历史路径。这些用例不逐项覆盖全部界面调用、跨重启撤销或备份格式。工作流静态检查也不能证明这些运行行为。已有门禁的通过不能取代完整消费者验收。

## 推荐的迁移责任与待定边界

| 统一责任 | 需要纳入的现有消费者 | 需要定案或验证 |
|---|---|---|
| 事项及执行实例 | 列表、检查器、重复管理、日历、象限、甘特、批量、通知、Widget、快捷捕获 | [U06 事项/执行](redesign.md#事项定义与每次执行)与 [U07 时间/统计](redesign.md#时间与提醒)已有推荐；真实计划区间等已确认，具体接口及消费者运行待验证 |
| 记录与编辑会话 | 菜单栏、工作台、卡片、对象窗、草稿窗、Widget、导入 | [正文/基础表格与编辑](redesign.md#记录正文与编辑)已有范围及推荐，来源引用与草稿语义明确；各端编辑/转换与并发证据待补 |
| 资源与关系 | 附件库、事项附件、手记粘图、截图、剪贴板、查看器、导出、回收 | [资源版本](redesign.md#生命周期与资源版本)、[保留恢复](redesign.md#历史版本备份与资源保留)和 [U10 工具](redesign.md#工具边界)已有推荐；物理清理/共享字节/平台处理待验证 |
| 组织与查询 | 标签页、关联内容、全局搜索、页内筛选、统计钻取、回收站 | [混合/嵌套集合](redesign.md#集合层级与混合成员)已确认，[查询与目标](redesign.md#查询与目标)已有推荐；去重、保护及批量范围需贯通验证 |
| 统一调用及运行 | CLI、按钮、菜单、热键、拖放、URL、Widget、通知、流程 | [U08 调用](redesign.md#命令表达与共同调用契约)与 [U09 流程](redesign.md#流程定义与运行)已有推荐；持久回执、取消、部分效果和平台/动作映射待验证 |
| 平台宿主 | 六类窗口、工作台页面、菜单栏、扩展、图片查看和预览 | [U01 平台矩阵](redesign.md#兼容目标与平台能力矩阵)、[U10 窗口](redesign.md#自有窗口贴图与外部原窗口置顶)与 [U14 环境](redesign.md#新体系的目标边界)已有推荐；外部置顶及各端原生能力仍需取证 |
| 偏好、权限与保护 | 设置、外部访问、日历通知、登录启动、私密管理、开发工具 | [U03 保护](redesign.md#安全目标与密钥边界)与 [U14 隔离](redesign.md#新体系的目标边界)已有推荐；实际密钥/信任协议、授权来源和环境隔离待验证 |
| 数据交换与恢复 | 普通快照、计划导入、加密备份、存储降级、清理 | [U02 候选](redesign.md#技术候选与验证标准)、[U04 同步](redesign.md#同步与冲突方案)、[U05 恢复](redesign.md#历史版本备份与资源保留)与 [U12 交付](redesign.md#完整重构与整体验收)已有推荐；实际格式、恢复闭包与升级证据待补 |

推荐整体保留已经列明的用户能力，合并重复执行来源；不因旧数据无需兼容而静默删除功能。完整命令不再依赖普通业务表单，受保护输入和系统选择仍作为明确条件。快速录入的旧表单实现可被统一命令宿主替代；完整对象编辑器仍服务用户主动阅读编辑。

U13 已形成静态盘点及推荐去向，尚不表示所有映射已定稿或迁移完成。共同语义由主草案的对应章节维护，接口、执行结果和访问条件共同约束技术选型；[整体核对与验证入口](redesign.md#整体定稿与技术验证入口)维护后续依赖，当前进展只维护在[主草案接续入口](redesign.md#接续入口与当前状态)，本页不复制第二份规范或任务状态。

## 证据范围与后续验收

静态盘点证据来自三个独立只读代理的限定范围盘点及主对话对装配、创建、Dispatcher、历史、认证、备份和门禁范围的抽查；源码没有修改。后续设计链接更新不代表重做运行取证。动作集合和页面枚举可静态枚举，动态菜单、权限状态、失败、输入法、系统派发和运行窗口仍需实现阶段的受控验证。

完成迁移时应以“用户入口 → 同一能力及上下文 → 保存或系统副作用 → 真实结果 → 对应验证”逐项核对。本页不是 96 个动作分别通过的测试记录，不代替后续安全复核、平台能力实验或整体验收。
