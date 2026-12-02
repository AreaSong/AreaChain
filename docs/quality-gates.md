# AreaChain 质量门禁与完整开发闭环

本页是 AreaChain 的工程质量入口。它把需求、实现、注释、复用、安全、性能、测试、构建、交付和维护连接起来；它不把“规则存在”写成“运行证据已经通过”。具体产品语义仍以 [产品与功能](features.md)、[架构文档](architecture.md) 和 [使用说明](usage.md) 为准。

## 使用方式

用户只需用自然语言描述目标。代理自行读取 [项目规则](../AGENTS.md)、[技能路由](../skill-routing.md)、[组件目录](component-catalog.md) 和相关源码，再根据影响选择门禁；不要求用户提供技能名或路径。

从仓库根目录运行默认入口：

```bash
python3 -B scripts/quality_gate.py
```

常用范围：

```bash
# 只做文档、规则和本地静态门禁
python3 -B scripts/quality_gate.py --profile static

# 纯 UI / 视图微调：加 SwiftLint 和 Xcode 编译验签，只跑同名或引用测试，没有则豁免
python3 -B scripts/quality_gate.py --profile ui

# 任意场景仅验证编译通过，跳过运行测试套件
python3 -B scripts/quality_gate.py --profile swift --build-only

# Swift 业务逻辑变更：加 SwiftLint 和定向 Swift 测试（按变更推导，或显式指定目标）
python3 -B scripts/quality_gate.py --profile swift --only-testing AreaChainTests/DayBoardLogicTests

# 性能相关变更：核对基线并运行登记的性能测试
python3 -B scripts/quality_gate.py --profile performance

# 明确需要全量回归时：执行完整 Swift 测试套件
python3 -B scripts/quality_gate.py --profile full

# 明确需要候选包时：在 Swift 验证后构建并核验 Release
python3 -B scripts/quality_gate.py --profile release
```

`auto`（默认）根据当前差异选择最小适用范围。需要机器读取时加 `--format json`。定向测试由 [swift_test_scope.py](../scripts/swift_test_scope.py) 按变更文件逐个推导，不限文件数，改什么测什么，两类取并集：① 同名测试（`Foo.swift` → `FooTests.swift` 里声明或扩展的套件）；② 引用测试——变更文件声明的类型被哪些测试套件直接引用，夹具文件再展开一跳；只含扩展的文件（如 `extension UnifiedSearchController`）按扩展块里非私有、非通用的成员名直接匹配（不经夹具再展开），不把被扩展类型的全部使用者带上；出现在 30 个以上测试文件里的常见成员名（如 `accept`）没有区分度，跳过并在说明里列出。两类都找不到时不按层目录兜底，列为无法推导：只编译并给出 `swift-test-scope` 提示。被大量测试引用的核心文件（超过 60 个测试类）不跑全部直接引用，只跑同名测试加一组固定冒烟集（`SMOKE_SUITES`，覆盖统一搜索、任务、手记、隐私、菜单栏），说明里列出省略的引用数；整次推导超过 120 个测试类时同样收敛到同名测试（含被改测试文件自己的套件）加冒烟集。经协议、夹具链、运行时或被省略的引用间接受影响的测试，留给用 `--single` 替换日常应用之前的那次 `--profile full`。只看推导不运行时加 `--plan-only`（可配 `--format json`）。夹具无论单独成文件还是写在套件文件里（非 private 顶层类型）都会展开。改动测试文件时跑它声明或扩展的套件，加上经其共享夹具受影响的套件；删除的测试文件不需要运行。`AreaChain/` 下的非 Swift 资源按文件名找读取它的测试（如 `Localizable.xcstrings`），找不到算无法推导。兜底原因写进 `swift-tests` 的说明。

全量由 `--profile full`、`release` 或明确指定整个 `--only-testing AreaChainTests` 触发。平时各批只跑定向测试。全量只在用 `--single` 替换日常应用之前或用户明确要求时跑一次。

编写 Swift Testing 断言时，先用显式 `try` 将可能抛错的调用求值到局部常量，再用 `#expect` / `#require` 比较；不要把 throwing 调用混进 `&&` 或宏生成的自闭包。宏展开可能改变 `try` 的传播位置，导致测试目标编译失败、用例零执行，这属于编译证据，不能算运行断言通过。

**已知既有失败登记表**：[`scripts/known_test_failures.json`](../scripts/known_test_failures.json) 逐条记录测试标识（类.方法）、首次复现提交与原因摘要。测试照常全部运行、不跳过；汇总时只有在各轮都正常跑完（退出码 0 或 65）的前提下，命中登记表的失败才单列为“已知”，不计入本次失败、不触发重新对照；登记表外的失败照常失败；登记用例本次实际运行且通过时，在 `swift-tests` 的问题里提示“可从登记表移除”。每个退出码为 65 的轮次都必须有可解析的运行失败清单。一轮编译失败、超时或清单不可解析时，其他轮次的已知测试失败不能将该门禁转为通过。

全量之外，无法推导的变更（没有同名或直接引用测试的文件、工程配置）不会静默退回全量或整层，而是报 `swift-test-scope` 警告并列出文件，同时仍编译验签；需要时用 `--only-testing` 指定或改跑 `--profile full`。纯 UI 变更（只涉及 `AreaChain/Features/`、`AreaChain/Theme/`）推断为 `ui`：编译验签后只跑同名和引用测试（单个文件引用超过 60 个时只跑同名）；都没有时豁免测试，ui 下无法推导的文件只写进说明，不报警告。

Swift 测试分两轮执行，各起一次标准隔离 QA 测试（`build.sh qa`：标识 `com.areachain.privacy-qa`、目录 `build/PrivacyQA`，首次全编译后增量复用，不碰日用应用的偏好；不带批次是因为隐私／钥匙串测试的宿主守卫要求标识精确等于它）。QA 宿主保持沙盒开启、不转发 Phase1 日志目录，所以登记的性能测试仍走 `build.sh test`（关闭沙盒、写 `phase1-logs`）以保持基线环境。测试只证明 QA 配置（`AREACHAIN_QA`）；门禁另跑一次 `build.sh build` 给日用配置的编译与验签证据：**前台轮**先跑需要前台 key window 的测试（模拟键鼠、输入法、焦点），期间不要操作电脑；**后台轮**只跑标了 `.tags(.backgroundWindow)` 的套件，窗口开在其他应用之后、不激活应用，可以照常用电脑。macOS 14 起应用让出前台后无法再强行抢回（`activate(ignoringOtherApps:)` 不生效），所以两类不能混在一个测试进程里，也不能“先后台、要发事件再切前台”。套件里只要有一个用例发键鼠事件就不能打这个标签；标签是唯一开关：`SystemPageHost` 开窗、`UnifiedSearchNavigationFixture.start` 和 `UnifiedSearchTestHost.start` 读当前用例的套件标签，标了就只排窗不激活；导航夹具误发键鼠会直接报错，`SettingsButtonTestSupport.click` 等要求 key window 的动作也会失败。打标签前还要查 `extension 套件名` 所在的其他文件，扩展里有键鼠用例的套件不能进后台轮。混合套件（大部分程序化、少数发键鼠）的做法：原套件打标签留在后台轮，把发键鼠的用例移到同文件新建的前台套件（命名如 `UnifiedSearchNavigationClickTests`），用例内容不改。测试进程启动时系统仍可能把它拉到前台一次，点回自己的窗口即可。`build.sh qa` 默认开启前台守护（只选中 `.backgroundWindow` 套件时自动关闭，`--no-keep-front` 手动关闭；门禁前台轮显式 `--keep-front`、后台轮显式 `--no-keep-front`）：测试期间挂起 [keep_front.py](../scripts/keep_front.py)，只在用户空闲 5 秒以上、QA 应用正在运行却不在前台时，从测试进程外用 `open -b` 把它切回前台（macOS 14 起应用自己申请会被拒，Claude 等前台应用不让出时测试会一直等人点）；只接受 `com.areachain.privacy-qa…` 标识，开发宿主与日用应用同一标识，绝不激活；前 5 次切回在输出里记时间和原前台应用，结束时汇总总次数。测试结束、被中断（trap）、父进程被强制结束（守护每秒自查）或运行满 4 小时，守护都会退出。每轮测试超时：定向 30 分钟，`full`／`release` 3 小时。`build.sh test`／`qa` 用 `--skip-testing` 排除后台套件；直接调用 `build.sh` 时不会自动分轮。

推导只看源码文本：经协议、泛型或运行时间接使用的测试可能漏选，由替换日常应用之前的那次 `--profile full` 兜住。也可以通过 `--only-testing` 显式限定测试目标，或通过 `--build-only` 仅编译而不跑任何测试。脚本中的 `security-static` 和 `comment-contract` 分别守住可机械判断的安全与注释契约。SwiftLint、Xcode 编译和测试只属于 `swift`/`ui`/`performance`/`full`/`release` profile，静态 profile 不依赖 macOS 工具链，便于 Ubuntu CI 执行。非严格模式扫描适用的 App 与共享包源码；仅包改动只扫描包，混合改动扫描两者，不把 `build`、`.build`、`.swiftpm` 生成文件混入历史债务；严格模式只阻断本次变更涉及的 SwiftLint 文件。警告默认不会伪装成失败，也不会阻断低风险文档任务；合并或发布前可使用 `--strict` 将警告升级为失败。

## App 测试结果

[`build.sh`](../scripts/build.sh) 在原构建锁内为每个 Xcode 编译或测试调用分配独立结果包路径。编译结果位于各自 DerivedData 的 `Logs/Build/AreaChain-*/AreaChain.xcresult`，测试仍在 `Logs/Test/AreaChain-*/AreaChain.xcresult`。QA 的前置编译失败时，还没有进入测试调用。每个阶段先报告分配路径，返回后报告目录是否生成。目录存在只证明已出现，不能据此判定结果完整。超时未收到状态时保留已记录的路径并注明存在状态未确认。没有路径记录时明确说明，不查找旧包替代。

失败报告从标准输出和错误输出保留有界摘录，优先显示带文件和坐标的原错误。最多 12 条，单条长前缀或消息和摘要长行会截短，并报告省略量。提取只读取诊断行的内容，不附编译器的源代码上下文。成功摘要沿原入口。Xcode 失败传回其退出码；只在测试调用退出 0 后，[结果核对](../scripts/xcode_test_result.py) 用 `xcresulttool` 读取该轮包。缺包、不可读、失败终态、实际零例和全部跳过均返回 4。只有适用的实际测试失败可按登记表处理。`qa-compile` 仍只提供编译与验签。

工具分别报告顶层方法数与配置下的实际实例。参数化的一个方法可执行多个实例，混合运行的跳过项单列。Xcode 标为预期失败的执行单列，仍要求存在对应实际计数。每轮非空仅证明该轮有测试运行。要核对多个选择器各自命中的具体方法或参数实例，可从输出的同轮结果包查看明细。

合法 `--only-testing` 选择器按原值交给 Xcode。XCTest 可用 `AreaChainTests/套件/方法`，Swift Testing 参数化方法应使用 Xcode 报告的完整方法标识，含参数标签的选择器用引号包住。门禁前台、后台的推导保持原范围，只有 `AreaChainTests` 作为无斜杠选择器可表示整个测试目标，其他裸名称报错。见 [Xcode 测试选择格式](https://developer.apple.com/documentation/xcode/running-tests-and-interpreting-results)。

## 共享包检查

`Packages/AreaChainCore/Package.swift` 是独立 SwiftPM manifest，仓库根仍无 manifest。当前包的值层为 `CoreContracts`、仅依赖它的 `Domain`；`ApplicationCore` 仅依赖这两者，候选 `LocalData` 依赖上述三层、非产品 TaskStoreCoding 及固定版本 GRDB；CoreDataCandidate 使用 Core Data 与相同值层/编码，合成测试由 `AreaChainCoreTests` 承担，没有 App 宿主。外部依赖的来源、固定版本/修订与许可证沿[存储候选证据](redesign.md#技术候选与验证标准)核对。包内源码、测试、编译夹具或 manifest 变更都进入同一 `--profile swift`，`auto` 也会识别为 Swift；不会当成文档或套用 UI 的无测试豁免。

- 仅包改动运行 SwiftLint、静态/脚本守卫、包发现与测试，不触发 App 构建、前台 QA 或日用应用。混合改动分别选择包与原 App 检查；App 构建范围包含 `AreaChain`、`AreaChainTests`、嵌入的 `AreaChainWidget` 全部源码/非 Swift 资源、工程及 `Config` 配置，并包含实际构建/验签入口 `build.sh`、`signing.py`。包加扩展的 Info.plist、entitlements 或资源变更同样需要 App/扩展构建；App 的定向推导不会收进包路径。显式 `full` / `release` 会覆盖现有包及原 App 范围。
- [swift_package_gate.py](../scripts/swift_package_gate.py) 只是 `quality_gate.py` 调用的内部模块，没有独立 CLI。它沿原 `build/.build.lock` 等待最多 900 秒，以 `--package-path <仓库>/Packages/AreaChainCore --scratch-path <仓库>/build/AreaChainCore` 构建，并关闭 SwiftPM 凭据查找。当前含外部依赖的包要求包根 `Package.resolved` 已存在；首次解析需按授权沿原锁/隔离 scratch 先完成并审查固定依赖，不能把初次解析与最终验收混在一起。所有 SwiftPM 发现、执行、构建及模块定位命令带 `--force-resolved-versions`，锁文件缺失或与 manifest 不符不能静默更新后通过。申请锁前、取得锁后、运行后核对包全部非生成文件（包括 `Package.swift`、`Package.resolved`、Domain/端口/LocalData 与测试/编译夹具）及相关门禁源码的 SHA256；文件新增/删除/内容变化或越界链接都会使本轮源码证据不能通过。
- 共享包默认Debug；`--package-configuration release`仅为SwiftPM构建/发现/执行/模块定位统一选择Release，helper及编译夹具拒绝配置目录不符。Release测试可带`-enable-testing`，不冒称正式发行优化边界。它不等同`--profile release`，也不改变原App的Debug/QA/发行调度；混合改动仍按原规则分别验证。
- 先 `swift test … list` 真正构建并发现 `AreaChainCoreTests` 用例，再 `swift test … --skip-build --no-parallel` 串行执行。报告逐例 XCTest 终态与发现 ID 的完整对应、发现/执行/跳过/失败数，并在 executionOutput 保留完整实际 stdout，不能只靠末尾汇总或截断摘要证明引擎/失败诊断。当前 SwiftPM 的非 parallel XCTest 不产生 xUnit 文件，门禁读取逐例终态，不依赖汇总或附带的 Swift Testing 零例输出。零发现、缺例、重复/错误 ID、跳过、失败、命令非零或不可识别结果均不能通过；前置失败时明确报告测试未到达。现有解析支持当前包的 XCTest，改用其他测试框架时需要扩展真实结果解析和反例。
- 依赖 checkout/下载和编译产物位于隔离 scratch，不进入项目源码摘要或 Git；另核对 `Package.resolved` 与真实 checkout 的修订、官方许可证。数据库测试仅写 `TemporaryDirectory` 或 `build/` 下的合成库，关闭连接后清理主库/WAL/SHM，不用内存替身证明关闭重开和两连接争用，也不写 Sources 目录或真实用户库。
- 包内 `TaskStoreProcessProbe` 是 macOS 隔离测试辅助可执行目标，不是 App 或共享库依赖。唯一门禁在原锁、严格 resolved 下先 `swift build --product TaskStoreProcessProbe`，用同一 scratch 的 `--show-bin-path` 定位，拒绝缺失/不可执行/符号链接逃逸，记录 SHA256 及 `otool -L`；test list可能以测试性设置重链接helper，因此保留初始SHA，发现后/实际执行前无重建地记录即将执行的SHA与链接，测试及实验后再次核同一产物，任何异常变化阻断。前置失败使 XCTest 未到达。探针构建/退出码不计入测试通过，只有实际 XCTest 断言参与发现/执行计数；测试不得嵌套构建或从 PATH/旧目录回退。非 macOS 明确报告探针 skipped，不能冒称其进程场景通过。
- 长存储探索默认不运行；显式 `python3 -B scripts/quality_gate.py --profile swift --storage-experiment-scale 10 --format json`（10/100/1000/10000/100000可选；1万/10万仅显式GRDB）才在完整包功能门禁后进入同锁内部阶段，不与App/only-testing/build-only混用。`--storage-experiment-engine all|grdb|coreData`与`--storage-experiment-journal wal|delete`明确选择；默认all/WAL，DELETE仅允许显式GRDB，CoreData组合拒绝，不静默改模式。示例Release大档：`python3 -B scripts/quality_gate.py --profile swift --package-configuration release --storage-experiment-engine grdb --storage-experiment-journal wal --storage-experiment-scale 10000 --format json`。已有探针子进程通过结构化stdin接收请求，stdout直写 `build/storage-experiments/<runId>/` JSONL，stderr/request/manifest并存；每engine/scale自建临时根。每子进程180s硬限只kill该Popen并reap后清理，30s为同步操作返回后软预算，2GiB根大小/保留8GiB为实验安全限。超时/limited记录warning及未到达，不能改成该规模通过或产品容量/SLA。GRDB实验显式绑定请求busyMilliseconds=3000并核对实际A/B写连接，构造/第二连接/重开均使用该请求；业务Store默认200毫秒不变，旧实际200失败与新3000属于不同profile。CoreData标notApplicable，不声称消费或观察该设置。失败终态仍带PID/请求身份/阶段/计数和闭合failureCategory，非零退出归failed，不能计complete或被后续passed覆盖。JSONL逐行有界解析，保留全部raw文件，前部错误/缺失尾部不能被末尾完成标记掩盖。manifest关联实际配置、helper SHA/链接、公开硬件/工具链、余盘及thermal命令观测；未知不猜。两遍逐index生成替代整正文数组，完整种库wall包含再生成，扣除再生成的值仅是额外估计；canonical JSON指纹用于两遍语义身份核对，不冒称实际存储字节hash。
- 现有存储探索可显式选 `--storage-experiment-scenario workspaceMixed --storage-experiment-engine grdb --storage-experiment-journal wal --storage-experiment-scale 100`。默认仍是原 `legacy` 场景。混合场景每百个对象包含 40 事项、40 记录、8 资源、4 收藏、4 集合和 4 标签，其中每类分别产生 1 个墓碑。正文、版本、请求、业务效果和受管资源字节另计。使用正式类型创建、变更及读取端口，测量包含正文搜索及定位、最近回收首屏与续页、单次记录提交及回执、无变化、业务历史和连接重开。首次体量只作为诊断输入。
- 混合实验另检查实际临时卷，至少留 8 GiB 再预留 2 GiB 临时库预算。每阶段记录样本、累积用户及系统 CPU 时间、峰值 RSS 和主库/WAL/受管文件字节。种库 wall 包含生成和进度/安全监控，字节准备与各次提交另计。关系阶段按资源打开、字节读、反链和标签边次序记录；重开阶段按构造、配置快照、当前记录和原回执次序记录，独立计数另计。同步软限用 API 返回时立即取得的耗时。结束前读回正式结果并从独立只读 SQLite 连接核实际计数。超限仍保留最后确认提交数量和未开始阶段。连接重开保留 OS 缓存。该实验使用同一探针、源码身份及原 JSONL 证据。若大档搜索仅触达搜索候选预算，结果为部分覆盖，即使其它阶段完成仍计警告。限额不定义日用容量或响应阈值。
- 发现成功后核对编译期类型隔离：先用 `swiftc -typecheck` 证明有效夹具可编译，再验证身份、修订、调用身份三个错型夹具得到明确类型不匹配诊断。缺 SDK/模块等编译错误不能当作预期拒绝。
- `--build-only` 只编译共享包并报告测试 skipped；`--plan-only` 只预览包/App范围。包声明的 macOS 15、iOS 18、watchOS 11 下限不证明跨 SDK 或设备验收；纯值通过不证明磁盘事务、密码、安全资格或同步实现。

`check_workflow.py` 的 CoreContracts 源码导入守卫仅允许 Foundation，包内 Domain 仅允许 Foundation/CoreContracts，ApplicationCore 仅允许 Foundation/CoreContracts/Domain，保持 `ApplicationCore → Domain → CoreContracts` 单向依赖，不导入具体存储或平台适配；LocalData 仅允许 Foundation/CoreContracts/Domain/ApplicationCore/TaskStoreCoding/GRDB。ResourceByteStore 另允许 CryptoKit/Darwin；[ManagedStoreFiles.swift](../Packages/AreaChainCore/Sources/LocalData/ManagedStoreFiles.swift) 精确允许 Darwin 文件原语，[OrdinaryStoreOpening.swift](../Packages/AreaChainCore/Sources/LocalData/OrdinaryStoreOpening.swift) 精确允许 SQLite3 查询实际只读状态。检查器分别拒绝其他文件及嵌套同名导入。CoreDataCandidate 仅允许 Foundation/CoreData/SQLite3/CoreContracts/Domain/ApplicationCore/TaskStoreCoding，TaskStoreCoding 仅允许 Foundation/CoreContracts/Domain/ApplicationCore，不能反向泄漏数据库到值层/端口。共享库及编码层禁止引用 Process/NSTask；测试探针单独允许 Foundation/Darwin/CryptoKit 与现有值/存储模块，CryptoKit仅用于实验输入指纹而非产品加密，不放开共享库的平台进程控制边界。500 行、进度注释及路径检查覆盖包内非生成 Swift 文件。安全/注释扫描与 SwiftLint 同样覆盖新路径；静态检查仍不等于完整依赖图或运行安全审计。

## 并发构建与测试

后续任务默认复用仓库的 `build/.build.lock`：锁忙时在同一次申请中等待最多 900 秒，取得锁后继续；超时才停止本次构建或测试并报告未完成，不自动另起一轮等待。用户在当前任务明确要求非等待时才立即退出。

- 常规构建与测试使用 [build.sh](../scripts/build.sh) 的默认等待模式，不默认传 `--no-wait`。原 PrivacyQA 隔离命令继续使用同一把锁及相同的有界等待策略，保持完整目标、独立标识/目录、合成数据、真实授权变量清除和原生事件串行等原有要求；不能为套用普通测试命令而丢失隔离配置。
- 不删除锁文件、换锁路径或终止其他任务来绕过等待。锁文件存在或其中的 PID 文本不能单独证明锁仍被占用；文件锁的实际状态才是依据。等待期间可继续无关只读检查，并及时报告等待状态。
- 申请前记录本轮相关源码、测试、资源和构建配置的文件集合及内容摘要；取得锁后、启动构建或测试前再次核对，包括新增和删除的文件。若发生变化，先读取差异并调整受影响的测试范围，以当前源码建立本轮基线；存在会改变范围或验收结论的未决冲突时停止依赖该冲突的验证并说明原因，不覆盖他人的修改。
- 执行后再次核对同一范围。构建锁只协调遵守它的构建/测试进程，不阻止其他对话编辑源码；运行期间相关文件改变时，不把该批结果直接算作最终源码通过，查明影响后重跑受影响检查。
- App 源码摘要与影响核对由执行验证的代理负责，`build.sh` 不自动完成这些步骤；共享包由上述门禁模块自动记录三次核对与文件摘要。脚本已有的 [锁竞争测试](../scripts/tests/test_build.py) 覆盖默认等待成功和显式非等待退出；这些隔离测试不证明所有对话已遵循规则，也不替代实际原生验收。

## 状态语义

| 状态 | 含义 |
|---|---|
| `passed` | 已运行并通过，或静态契约已满足 |
| `warning` | 已运行但发现需要处理的债务/人工复核项；不能写成全部通过 |
| `failed` | 检查发现可复现的问题，必须修复或明确授权暂缓 |
| `blocked` | 环境、权限或必要材料缺失，不能推断通过 |
| `skipped` | 根据影响明确不适用，不能写成未运行的通过 |

总结果只在没有 `failed` 或 `blocked` 时允许继续交付；存在 `warning` 时必须在交接中列出。`--strict` 会把 `warning` 也作为失败退出。

## 生命周期闭环

| 阶段 | 必须回答的问题 | 主要证据 |
|---|---|---|
| 需求与范围 | 目标、非目标、受影响入口、验收结果和高风险边界是什么 | 用户目标、影响/复用表、产品/架构来源 |
| 上下文与复用 | 哪个现有入口是权威实现，哪些是真实消费者 | `skill-routing.md`、`docs/component-catalog.md`、符号检索 |
| 设计与契约 | 输入、输出、状态所有权、错误、保存和兼容语义是否明确 | 架构说明、调用方、测试和必要的决策记录 |
| 实现与注释 | 责任是否留在正确层，注释是否解释不明显的原因和不变量 | Swift 源码、注释门禁、差异审阅 |
| 安全与隐私 | 是否引入秘密、敏感日志、权限扩大、数据泄露或不安全依赖 | `scripts/quality_gate.py` 安全扫描、隐私/签名规则、人工复核 |
| 性能与可靠性 | 真实热点、规模、冷/热状态、耗时/内存预算和失败恢复是否有证据 | [`performance-baselines.json`](performance-baselines.json)、定向测试、故障路径 |
| 测试与构建 | 相关行为、失败、取消、兼容和 UI 状态是否实际执行 | 脚本测试、Swift 测试、构建/验签命令及结果 |
| 原生验收 | 键盘、输入法、焦点、双语、主题、窗口和最小尺寸是否在原生宿主验证 | `areachain-verify`、隔离原生场景、截图/交互证据 |
| 文档与交接 | 组件目录、规则、快捷键、限制和变更证据是否同步 | 文档引用检查、交接记录、未覆盖项 |
| 交付与维护 | 候选物是否可追溯，发布、回退、诊断和重访条件是否明确 | [签名文档](signing.md)、下文“诊断与反馈”、授权后的发行证据 |

不是每个任务都运行所有阶段，但每个不适用或未运行的阶段都要有理由。真实钥匙串、日历、安装、数据恢复、签名身份和正式发布属于独立授权门禁。

## CI 与本地证据

`.github/workflows/quality.yml` 在 push 和 pull request 上运行不依赖 Swift 工具链的无凭据静态门禁，以及 macOS Debug 构建加全库 SwiftLint。macOS job 使用 `macos-15` 和 Xcode 16+ 能打开的工程格式；GitHub `macos-14` 会因 objectVersion 77 打不开本仓库。Swift 测试只在 `workflow_dispatch` 中运行，范围是 `HEAD^` 到 `HEAD` 差异推导出的定向测试，走 `build.sh qa`，推导失败时不退回全量；该作业带 `--strict`，出现 `swift-test-scope` 警告会直接判失败，需要改用 `--profile full` 手动重跑。托管 runner 上该套件可能因无交互桌面而把 `build.sh test` 拖到 1800s 超时，不能把那次失败写成代码回归；全量 Swift 以本机质量门禁和隔离 PrivacyQA 为准。push 与手动 `workflow_dispatch` 使用不同的 concurrency 组，避免互相取消。`ci-contract` 只是关键标记守卫，不能替代 YAML 语义和远端执行验证。`main` 的分支保护只要求静态检查 `Static quality gates`，不要求评审，也不强制管理员遵守（避免检查名错误时锁死仓库）；它约束合并进 `main` 的 pull request，管理员直接 push 仍可绕过。工作流文件存在不等于 runner 已通过。

CI 与本地统一调用 `scripts/quality_gate.py`，不维护第二套检查逻辑。第三方 action 使用不可变 revision；修改 action、runner 或触发条件时要重新核对来源、权限和成本。

## 注释与代码可读性

- 注释解释“为什么”、不变量、平台限制、安全边界或暂时的兼容取舍；不重复代码已经表达的“是什么”。
- 公共共享组件、领域规则、跨模块契约和复杂并发/恢复路径应有简洁的契约说明；普通局部代码不要求逐行注释。
- `TODO`、`FIXME`、`HACK` 和 `XXX` 必须说明后续动作与可追踪标识；没有实际事项时不要留下占位注释。
- `token-exempt`、`control`、静态检查禁用和其他豁免必须写明原因与范围，禁止无理由的文件级关闭。
- 注释不写批次、检查点、阶段或文档章节编号，进度只放在 git 历史和文档；`check_workflow.py` 的 `progress-notes` 只在注释里匹配这些字面模式（不拦决策代号），同一行写 `progress-note-exempt: <原因>` 可豁免。
- 代码质量检查不能判断注释是否真正准确；人工差异审阅仍是必需证据。质量脚本只守住可机械判断的格式和豁免契约。

## 安全与隐私

- 不把凭据、私密正文、附件内容、用户标题、令牌或完整外部响应写入日志、测试产物或提交。
- 新的系统权限、钥匙串访问、加密、迁移、删除、外部写入和依赖引入必须按高风险边界单独核对。
- 静态扫描发现高置信秘密或私钥时失败；疑似敏感日志先报告警告并要求人工确认，不用脆弱正则替代安全审计。
- 真实安全扫描、依赖公告、系统认证和漏洞披露不由普通开发任务自动执行；缺少环境或授权时报告 `blocked`。

## 性能与可靠性

- 任何性能数字都必须关联设备/系统、构建配置、数据规模、冷/热状态、样本和测量方法。
- 现有局部阈值登记在 [`performance-baselines.json`](performance-baselines.json)；启动、大库重开、合成加密恢复、测试进程 RSS 安全网和重开增长是 Debug 合成数据的 `provisional` 上限。NSApplication 完整冷启动、独立 App 峰值内存和真实恢复仍未建立，不能猜数字。
- 性能优化必须同时通过功能、取消、资源释放和隐私回归；一次测试很快不等于没有泄漏或规模退化。
- 失败、重试、部分提交、迟到结果、取消和恢复路径要说明状态所有者及可重复证据。

### GRDB 混合内容测量

同一份 schema 40 源码以 SwiftPM Debug 和 Release 各运行一次 100 对象的 `workspaceMixed`。设备为 Apple M4 Pro（Mac16,8，12 核，24 GiB），macOS 26.6.2 arm64，Xcode 26.6、SDK 26.5、Swift 6.3.3。每档使用新合成库及实际 GRDB/WAL。表中时间单位为秒，CPU 与峰值 RSS 是探针进程累计值。搜索列为本轮多次查询的中位数，其余操作为该轮实测。连接重开保留操作系统文件缓存。

180 秒由父进程按整档设置硬截止。2 GiB 占用、剩余至少 8 GiB 及单次 30 秒在已定义的监测点或同步操作返回后核对。初次构造触及软限后仍有配置观察，关闭与清理也未逐一计时。三档都未触发实际磁盘限额，磁盘故障路径未实测。

| 构建 | 全程 | 种库全程 | 提交及回执核对 | 自身文字搜索 | 回收站首屏 / 续页 | 记录提交 | 用户态 / 内核态 CPU | 峰值 RSS（字节） |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Debug | 17.314 | 13.196 | 13.039 | 0.138 | 0.111 / 0.112 | 0.224 | 16.910 / 0.318 | 29,032,448 |
| Release | 12.864 | 9.848 | 9.722 | 0.095 | 0.081 / 0.081 | 0.164 | 12.480 / 0.284 | 25,067,520 |

两档各确认 100 个对象、6 个墓碑、80 份正文、81 个正文版本、8 个资源版本、109 个请求和 108 个业务效果。独立计数阶段的主库均为 2,342,912 字节，受管字节均为 2,464。种库全程含再生成、资源准备及进度采集。初轮 Debug 曾完整执行使用阶段，但把同一临时目录的路径别名误作不同位置，文件计量被门禁拒绝。表内为修正及收紧后最终同源结果，各配置包测试 705 例、脚本回归 431 例通过。

Release 的 1,000 对象档在 180.010 秒实验硬限额后停止。最后一条完整事件确认 449 对象及 519 次种库 API 调用，提交及回执核对累计 171.969 秒，资源准备累计 6.425 秒。累计用户态和内核态 CPU 为 174.753 和 3.188 秒，峰值 RSS 为 35,487,744 字节。最后报告的数据库、WAL 和受管字节分别为 8,036,352、3,720,392 和 12,448 字节。种库未结束，搜索、回收站分页、编辑、业务历史和连接重开均未执行。探针 PID 34827 在确认 227 对象时接受一次约 2 秒采样（UTC 2026-11-30 03:40:20.429–03:40:22.648）。样本在记录提交的事务校验中观察到业务账本投影及请求 JSON 解码，尚不能量化各成本占比。探针结束后临时库已清理。

原报告保存于本地忽略目录 `build/WorkspaceMixedEvidence/`，最终两档 100 和受限档分别为 `debug-100.json`、`release-100.json` 和 `release-1000.json`。采样时段及源码、探针身份见同目录 `release-1000-sampling.json`，调用栈见 `release-1000-owned-pid-sample.txt`。三档运行时的源码摘要均为 `06f6dae4199943fef04cdbfc13b146b9dcfccbd295bad7379815f1a226740d83`。独立复核后收紧 Python 结果解析，超出搜索预算的对象规模不能由自报完整的终态通过。以修正后的解析器重读三份原始 JSONL，仍分别得到完整、完整和限额终态。探针和业务实现没有重新修改或重跑。1 万和 10 万对象尚未运行，正式工作台的产品性能基线仍未建立。

#### 全审内复用事项与记录请求

关系全审用原请求解码器、历史正文与执行校验核对事项和记录。业务效果投影在这次审计内按请求身份、类型、物理行号和提交身份复用核验后的值。写前、写后及其他连接分别重新审计，单独的业务历史投影仍原样读请求。暂存值随本次审计释放，长历史或较大正文的峰值内存仍需测量。新增实库测试比较全审与独立历史投影，实证外部连接的错类型、错调用、错库和损坏输出拒绝，事务后触发器损坏的整笔回滚，以及取消后的独立审计。

使用相同设备、工具链与未修改的混合探针，无采样运行 Release 100。最终全程从上述 12.864 秒降到 8.606 秒，种库从 9.848 秒到 6.553 秒，提交和回执核对累计从 9.722 秒到 6.430 秒。自身文字搜索中位 0.067 秒，首屏及续页中位各 0.054 秒，单次记录提交 0.109 秒。峰值 RSS 从 25,067,520 字节增至 26,017,792 字节，主库、受管字节、对象和请求效果数保持相同。单轮对照只反映该合成负载。最终包 709 例及脚本 432 例通过，SwiftLint、类型正反夹具与适用静态检查通过。初次优化轮完整通过 100 对象及共享包测试，当时 SwiftLint 报局部结构告警，整理后重跑。

同源、无采样的 Release 1,000 对象档在 180.006 秒达到硬限额，最后一条进度确认 553 个对象及 638 次种库 API。该条报告峰值 RSS 为 44,957,696 字节。以原始日志的同一进度（449 个对象、519 次 API）对比，提交及回执核对累计从 171.969 秒降到 113.679 秒，峰值 RSS 从 35,487,744 增至 39,665,664 字节。此前档次带单次短采样，本档无采样，不能从这组比较精确隔离采样与运行波动。种库仍未结束，搜索、回收站、编辑及其他使用阶段未到达。父进程已回收探针并清理本轮临时库。1 万和 10 万对象仍未测量。

最终对照在本地 `build/RequestEvidenceAudit/release-100-final.json` 和 `release-1000.json`。报告链接到各自原始 JSONL，源摘要均为 `7b7067ba09236546edd044f98838f13a6fde159642bc55d2eab5f053b7ba6fa3`，探针摘要均为 `448a4c1ff1ca5b82f4170cdc9bc3e1a9ac3cccdfe896d1c18f84b34758b8a3e7`。两个规模各自与优化前的同规模输入指纹一致。

#### 业务历史读取与撤销、重做

完整审计通过后，业务历史读取和新撤销、重做直接使用同一 SQLite 快照内形成的投影。历史读取做一次完整审计及一次投影，新撤销、重做在写前及写后各做一次完整审计及投影。写后的校验从新状态重建，旧请求仍先核对原回执。任一后续校验失败或取消都不会交付已算出的旧投影。

真实 SQL 追踪验证了上述次数，独立连接上的原投影给出相同历史结果。四条新增用例覆盖了原完成事实和时间、已提交变更的回执重放、另一连接的过期请求与损坏、写后失败的回滚，以及末段取消后的重试。Release 包 713 例和脚本 432 例通过，类型夹具、SwiftLint 和适用静态检查通过。

同一设备与未变探针输入的 Release 100 中，历史读取的单次样本从 0.091057 秒降至 0.055040 秒。全程为 8.776 秒，种库为 6.664 秒，前一轮分别为 8.606 秒和 6.553 秒。峰值 RSS 为 26,050,560 字节，前一轮为 26,017,792 字节。这一对照只观察到历史读取的变化，普通记录和事项仍走原写前、写后全审。本轮未复跑 1,000 档，规模基线仍未建立。

本地报告 `build/BusinessHistoryAudit/release-100.json` 对应原始实验 `2332debb-5e85-4359-bf4d-52af190621dd`，源摘要为 `eb02900a9cfd3e9a9c33da3fcc524640bca6fc60b75aa28aac9ad519fd83849d`。

#### 普通记录的受控写入

普通记录的首次创建、编辑或无变化请求，可以在同一私有 SQLite 写连接的 `BEGIN IMMEDIATE` 事务中使用既有审计状态。完整审计先证明该连接的状态及 redo 为空。以后的普通请求只在连接未经借用、没有触发器、schema 与配置相同、外部版本和本地变更计数都准确相符时复用。物理请求行、完整前后像、正文及已发行版本、该请求的业务效果与各账本头逐项核对。创建、正文变化、仅元数据变化及首次无变化分别预期 8、7、5、1 行。超出预计影响会回到完整审计，读回不符会回滚。事务内取得的凭据只在真实提交成功后生效。

已提交回放、补偿、回收恢复、redo 非空和准备作业保留的原请求或创建目标继续走完整审计。外部 SQLite 写入及未覆盖条件也回到完整审计。任一共享完整校验发现失败或在校验中取消，会撤销普通记录凭据。校验之后发生的普通目标缺失、资源字节不可用或搜索遍历取消仍按原业务处理。记录局部后检不授予 primitive 写入资格，primitive 的局部后检也不授予普通记录资格。原始文件经 SQLite 之外改写时，这种连接级证据无法保证每笔操作都发现损坏。开库仍保留全量准入与历史验证。

严格 Release 门禁通过 723 项包测试、432 项脚本测试及类型夹具。双库对照用同一请求输入，比较持久正文、版本、请求原字节与业务效果，仅映射两库实际分配的提交身份，并在受控库另执行完整准入。实际反例覆盖准备中的离线收藏资源、剪贴板预留、外部连接改写与额外索引、行号极值、触发器写入异常、redo 和真实提交忙失败。审计中取消的测试用原 SQL 跟踪机制验证零 DML、撤销凭据及随后全审。

未改生成和使用场景，探针额外记录实际普通记录审计次数。Release 100 同输入无采样全程 7.165 秒、种库 5.254 秒，前一轮为 8.776 和 6.664 秒。峰值 RSS 为 26,345,472 字节，前一轮为 26,050,560 字节。种库的 41 个记录请求中，39 个成功复用写前并完成后检，另有 4 次完整审计。使用阶段加入编辑和无变化请求后，合计 40 次写前复用和逐项后检，另有 6 次完整审计。

同源无采样的 Release 1,000 对象档在 180.011 秒达到硬截止，最后报告确认 689 个对象与 790 次种库 API 调用。记录有 273 次写前复用、273 次逐项后检和 28 次完整审计。峰值 RSS 为 47,054,848 字节，父进程已回收探针并清理临时库。与前一次无采样的 1,000 档相比，同一进度（553 个对象、638 次 API）的提交和回执核对累计由 171.879 秒降至 102.495 秒，峰值 RSS 由 44,957,696 增至 45,432,832 字节。种库仍未完成，搜索、回收站、编辑及其余使用阶段未到达。其它常规写入仍按原审计，日常 1 万和压力 10 万对象未测量。

原始结果在本地 `build/ControlledRecordWriteAudit/release-100-final.json` 与 `release-1000.json`。两档分别对应实验 `b94909ac-2c7d-4c8c-a081-05e5546b0021` 和 `5f6f8da1-3024-4971-bedc-7f41faab73d9`，源码摘要 `a8e98dc43d838d8e0669c37c50a2399a3fc7623cee94a8ab0df640cdf8c53a7e`，探针摘要 `79bc5845d9484f9b2671dece2c1041ed197e7e594fc0647d6e927824362137a0`。

#### 一次性事项创建的受控写入

同一事务内的状态标记、请求行号和账本头检查复用于正式的一次性事项创建。创建独立核对全部 10 行，包括定义、唯一待办执行及其发行、规范正文与版本、原请求和业务效果。原有计划、截止、提醒、优先级和引用资格沿原领域及事务规则。事项创建、记录局部写入和旧 primitive 路径的凭据互不代用。完整校验失败或在校验中取消会撤销两类聚合凭据，校验完成后的查询取消仍按原流程处理。正式开库验证保持原范围，连接证据无法保证逐笔检测绕过 SQLite 的文件改写。

重复及派生事项、已有事项变更、历史、确认与精确重放，以及捕获、OCR 和其他预留来源继续按原路径校验。双库测试采用相同请求，实际核对 SQL 次数、定义与执行实值、正文及请求原始字节和业务效果。定义和执行仍用原来未固定键顺序的 JSON 编码，对照仅忽略这两列的键序差异。首轮极值夹具假定随机物理行号必能依序追加，实际全审拒绝了该假设。末轮分开核对原顺序通过或回滚的结果，两种都要求前后全审且无局部凭据。

最终严格 Release 门禁通过包测试 731 项及脚本测试 432 项，同时通过 SwiftLint 和类型正反夹具。新增 8 个用例以实际数据库覆盖外部写入、触发器与异常、忙提交失败、同原请求核对、分类型凭据、取消和正常业务输入。已有准备离线资源或剪贴板记录时，事项创建的反向目标冲突也由原路径拒绝。

同输入无采样的 Release 100 全程 4.509 秒、种库 2.448 秒，上一轮普通记录优化后的结果为 7.165 和 5.254 秒。峰值 RSS 由 26,345,472 降至 26,198,016 字节。40 次事项创建中，有 39 次通过写前复用及逐项后检，另有 2 次全审。记录累计仍为 40 次受控写入及 6 次全审。本轮探针只增记事项审计计数，生成与操作保持相同。

同源无采样的 Release 1,000 在 180.006 秒达到硬截止。最后一条完整进度确认 993 个对象与 1,140 次种库 API 调用。事项创建有 390 次受控写入与 20 次全审，记录有 390 次受控写入与 40 次全审，峰值 RSS 为 53,264,384 字节。在两轮都到达的 689 个对象和 790 次 API 进度点，提交及回执核对累计由 169.624 秒降至 71.375 秒，峰值 RSS 由 47,054,848 降至 46,301,184 字节。完整种库和之后十二个使用阶段均未到达，原性能基线保持未建立。1 万和 10 万对象仍未运行。

本地报告 `build/ControlledTaskCreationAudit/release-100-final.json` 与 `release-1000.json` 分别对应实验 `4764f4a0-5308-4475-90fc-a7099938e0df` 和 `c511367d-4421-4a04-8ab3-a45d7e2846d1`。两档使用同一源码摘要 `926fcfbc67446a20b54c26795bd8a84d0135ef3e0dba1a0db60d539841ec80d2` 和探针摘要 `c88abfc6d251549b83e68029958cf6b48c2f369cb200baf1ece5aaa4d1df8117`。

#### 全审内复用资源请求

资源请求通过原历史与所属关系校验后，在同一次全审中按原请求身份、类型、行号和提交身份复用已解码值。普通资源效果及回收、恢复共用原事实校验，独立投影仍读取原请求。无变更请求及离线收藏子资源原本没有独立效果，继续排除，收藏作业仍独立核对原子请求。资料库开关、受管字节校验、写前和写后审计的范围都沿原契约。

真实 SQL 追踪中，普通创建、回收和恢复在全审投影里不再按主键重读三笔资源请求，独立投影仍读三笔且结果相同。离线收藏子资源继续由其作业核对一次，伪造的独立效果仍拒绝。独立连接修改已发布时刻、写后失败回滚和投影取消后的重试均通过。首轮一个夹具因写回了错误纪元的秒数而失败，改为原样恢复落盘值，生产代码未变。最终严格门禁通过 736 项共享包测试、432 项脚本测试及类型和 SwiftLint 检查。

同输入无采样 Release 100 全程 4.329 秒、种库 2.339 秒，前一次分别为 4.509 和 2.448 秒。峰值 RSS 从 26,198,016 增至 26,345,472 字节，两类受控写入计数相同。单次观察的变化不足以重估规模能力，未复跑 1,000 档。本地报告 `build/ResourceRequestEvidence/release-100-final.json` 对应原始实验 `abd8d6eb-274b-45de-b163-d10b2d7e8e24`，源码摘要 `4f69348b216146f7bbfe4a4f30a8d42657a520bff38a28b266e976644be869ce`。

#### Release 千对象复测

同一台 M4 Pro 和同一工具链使用新临时库，无采样复测 `workspaceMixed` Release GRDB/WAL 1,000 档。探针实测写连接 busy timeout 3,000 毫秒、外键开启、synchronous 为 2。请求与原千档相同，种子为 7341，`samples` 请求字段为 5。生成的规范编码 3,721,051 字节及 SHA-256 `6787b048f2426a352b59838a52c79e6912879069136ed9b02b190932f06c8b01` 均一致。

输入生成和首次开库分别用时 0.164449 和 0.009591 秒。整档在 180.002450 秒触及原硬限，探针被回收，临时根已移除。种库未完成，最后完整进度为 999 对象及 1,148 次种库 API 调用。提交及回执核对累计 157.808 秒，资源准备 19.271 秒，用户态及内核态 CPU 累计 172.228800、6.064249 秒，峰值 RSS 53,313,536 字节。最后报告的主库、WAL 和受管字节为 18,980,864、510,912、24,928 字节。任务和记录各有 390 次受控写入，完整审计分别为 20 和 40 次。最终种库输入指纹未生成。

自身文字搜索、打开搜索命中、回收站首屏及续页、关系读取、编辑前读取、记录编辑、核对回执、无变化、业务历史、保留系统缓存的重开和独立计数全未到达。与旧千档同一进度（993 对象、1,140 次 API）比较，提交及回执核对累计为旧 155.930 秒、本次 149.283 秒。此单次对照仅表明这轮可在硬截止前多确认 6 个对象，证据不足以定位新的单项热点或归因于某一改动。千档仍未证实完整通过，1 万和 10 万对象未运行，产品基线沿用原未建立状态。

工作树包含全部事项草稿的 App 改动，外层 `quality_gate.py` 按整树范围拒绝调度混合改动的存储实验。本次直接调用其包分支 `swift_package_gate.run_checks`，沿原锁、固定依赖、包先验及现有探针 CLI。冻结候选包（含未提交的混合列表读取）SHA-256 为 `d19d6adbebd752fceec3ce418643ed808f87e68ad0d47994cc1ff6d941b6e4c0`，取锁前、取锁后和运行后匹配。Release 包 767 例及类型正反例通过，执行探针 SHA-256 为 `69f2411d6f547f3d222f36a901298e334c2f5027c9bcb5f3093a863863095c2f`。完整报告为 `build/CoreMixedScale1000/release-1000.json`，原始实验目录为 `build/storage-experiments/7ce9dd0c-2139-433c-bfba-bb95f17b44e8/`。

另起的诊断轮复用同源包先验及相同探针，在原锁与原限额内运行。只对该轮进程 PID 59210 采一次 1 秒栈。采前和采后最后完整事件均为 897 对象、1,030 次 API。按探针的进度输出顺序，已确认 Tag896 创建，下一项是将其直接关联到记录。样本在标签写事务的写前和写后全审中都观察到 `TaskStoreSchema.validateRelations → LocalRequestLedger.validateAll → validateEffectRequest`，以及 `TaskRequestRecord`、`RecordRequestRecord` 重新解码已有请求及正文内容。该成本由本次标签关联附带触发，样本范围只覆盖这一写入窗口。本轮未调整审计或受控写入范围。[标签事务](../Packages/AreaChainCore/Sources/LocalData/TagStore.swift#L149) · [全审请求验证](../Packages/AreaChainCore/Sources/LocalData/TaskStoreSchema.swift#L287)

两种请求记录构造器先解码 `input`、`baseline` 和 `output`，随后分别检查行身份、重放结果和关系。根据该观察，后续以事务内纯解码复用为候选实验，继续逐快照核对关系、历史与完整性，并测量缓存开销与峰值内存。[事项请求](../Packages/AreaChainCore/Sources/LocalData/TaskRequestRecord.swift#L25) · [记录请求](../Packages/AreaChainCore/Sources/LocalData/RecordRequestRecord.swift#L25)

诊断轮的种库阶段用时 179.222975 秒，确认 1,000 对象、1,150 次 API，二次生成与已种入指纹一致。首次自身文字搜索已开始，整档在 180.009982 秒达到硬限时尚无搜索结果，其余 11 个使用阶段未到达。种库完成事件的用户态及内核态 CPU 为 172.424130、6.087085 秒，峰值 RSS 53,526,528 字节。探针已回收并清理临时根。诊断轮有采样，不用于无采样耗时对照，仍未验证千档完整使用。原始实验目录为 `build/storage-experiments/b2f8a98c-a9f5-483b-a5f7-ef26ec9df7b6/`。`build/CoreMixedScale1000/diagnostic/` 保存 `release-1000-diagnostic.json`、`sample.json` 和原始调用栈。

#### 标签事务内纯解码复用试验

候选仅在单笔标签写事务内为事项和记录请求及快照保存四种原始 JSON 解码值。键使用各解码类型及完整相同字节。写前与写后重新读取数据库，两次执行原领域转换、规范重编码、请求身份及关系与历史校验。缓存每笔上限为 4,096 项、8 MiB 原始键字节，超过 256 KiB 的单项或达到总量上限后到来的新项沿原解码路径。字节上限只统计原始数据，进程峰值内存另行测量。

开关对照的单笔关联 SQL 都执行两轮完整请求、业务效果及外键检查。四笔原事项和记录请求共调用载荷解码入口 20 次，候选实际执行 JSON 解码 8 次、命中 12 次。六个候选回归还核对了可解码但无效或非规范载荷、容量限制、原始字节相同但行身份或库不同、触发器修改请求或关系历史后的回滚、真实忙提交后的原请求重试。候选严格 Release 包 773 例全部通过，类型正例及三个反例通过。

同一台 M4 Pro、同一工具链及固定依赖，以新临时库无采样执行一次相同 `workspaceMixed` Release GRDB/WAL 千档。规范输入和已种入指纹同为 `6787b048f2426a352b59838a52c79e6912879069136ed9b02b190932f06c8b01`，3,721,051 字节。输入生成、首次开库及完整种库分别用时 0.164155、0.008757、178.793126 秒，完成 1,000 对象及 1,150 次种库 API。首次自身文字搜索在 180.008179 秒硬限时尚未完成，其余 11 个使用阶段未到达。探针已回收，临时根已清理。种库完成事件用户态及内核态 CPU 为 172.214405、6.198096 秒，峰值 RSS 75,202,560 字节。

无采样的共同进度点为 999 对象及 1,148 次 API。提交及回执核对由 157.808243 秒降至 154.897299 秒，减少 2.911 秒（1.84%）。峰值 RSS 由 53,313,536 增至 75,202,560 字节，增加 21,889,024 字节（41.06%）。事项及记录受控写入和全审计数一致。候选在单次硬限内多完成了最后一个对象，搜索仍未完成，且峰值内存上升约 20.88 MiB。千档完整使用仍未验证，1 万与 10 万对象未运行，产品性能基线沿原未建立状态。

单轮的耗时变化很小，峰值内存代价较大，完整使用流程仍未在硬限内跑完。此次撤回候选实现，包源码逐文件恢复到复测前的 SHA-256 `d19d6adbebd752fceec3ce418643ed808f87e68ad0d47994cc1ff6d941b6e4c0`，该包已有同源 Release 767 例及类型正反例通过的证据。

因工作树含全部事项草稿 App 改动，与先前复测同样调用 `swift_package_gate.run_checks` 的原包分支，持原锁、核对源码和探针摘要、使用固定依赖及原硬限。候选包 SHA-256 为 `a19de55c122546485910413c7026381b2506bc51820e57091196879e6d9583ab`，探针为 `5fd7c7f6ba4da31fb799a0873f9f7af9b381efd92ee5db9644e365b302796195`。`build/TagRequestDecodeMemo/` 保存门禁报告 `release-1000.json`、候选源码差异 `candidate.patch` 和摘要清单 `candidate.manifest.json`。原始实验目录为 `build/storage-experiments/d35c52bc-0cd3-4f8d-8f57-b6d4b0c11bf1/`。

#### 请求输出规范字节对照试验

事项和记录请求的输出解码已经核对规范编码与本行原始字节相等。候选只将原请求重放的编码与同一原始输出比较，省去再次编码已验证的输出。原解码、请求重放、关系校验及写前和写后全审均保留。候选 Release 实际执行 802 例和原类型正反例，新增合成库用例覆盖两种请求的非规范输出、规范但与重放不符的输出、另一连接修改及写后触发器造成的整笔回滚。

同一设备和工具链按基线三次、候选三次的顺序执行无采样 Release GRDB/WAL 100 对象 `workspaceMixed`，每次使用独立临时库。六次均完成完整使用场景并清理临时根。生成与种入指纹一致，各有 100 个对象和 115 次种库 API。事项创建为 39 次受控写入及 2 次全审，记录为 40 次受控写入及 6 次全审。耗时为秒，括号内为三次范围。

| 观察项 | 基线中位数 | 候选中位数 |
|---|---:|---:|
| 全程 | 4.157（4.141–4.173） | 4.178（4.143–4.206） |
| 种库全程 | 2.261（2.252–2.289） | 2.242（2.230–2.274） |
| 提交及回执核对 | 2.148（2.141–2.178） | 2.129（2.116–2.140） |
| 用户态及内核态 CPU 合计 | 4.105 | 4.102 |
| 峰值 RSS（字节） | 26,902,528 | 27,246,592 |

种库略快，全程区间重叠，CPU 几乎相同，内存中位数略升。非交错对照不足以支持有意义的性能改善，候选源码和试验用例已撤回，未复跑千档。包逐文件恢复到原已通过 Release 800 例和类型检查的 `412893bb131a11f98fde965c066c5bd36bf3b9703cab08822a9e8e9e13cd9d24`。见 `build/RequestCanonicalOutput/` 的六组原始报告、`comparison-100.json`、已存基线探针和候选源码差异。本次没有建立产品性能基准。

#### 标签事务的额外回放诊断

诊断只针对合成库的真实单笔标签创建和关联。原端口种入 40 个事项、40 条记录、12 个标签及 24 条成员关系。检查点确认 WAL 为 0/0 后关闭种库。每笔各用一套新临时库，逐文件核对主库、空 WAL 及 SHM 的集合和字节，沿原只读准入重新打开。种库、快照复制及打开不计入事务时长。SQL 追踪与计时分开，两种操作均按顺序观察到「全审请求扫描、标签回放、实际写入内的额外标签回放、全审请求扫描、标签回放」。

唯一有效的隔离 Release 定向方法执行了两笔独立 SQL 追踪和 28 笔计时。每种操作各交替执行 7 次带阶段回调和 7 次同编译树的空回调。表中为毫秒中位数，括号内是最小值至最大值。额外回放是实际操作段的子段。占比先逐笔除以该次事务总时长，再取中位数。

| 观察项 | 创建 | 关联 |
|---|---:|---:|
| 启用阶段计时的事务总时长 | 47.291（46.885–48.527） | 47.019（46.779–48.152） |
| 写前全审 | 22.292（22.097–23.768） | 22.215（22.089–23.263） |
| 实际操作段 | 2.145（2.060–2.317） | 2.161（2.121–2.228） |
| 其中额外标签回放 | 1.803（1.730–1.948） | 1.805（1.757–1.866） |
| 写后全审 | 22.306（22.055–22.945） | 22.297（21.892–22.718） |
| 额外回放／两次全审占比 | 3.841%／94.390% | 3.829%／94.351% |
| 同编译树空回调的事务总时长 | 47.333（47.005–47.756） | 47.421（46.786–48.716） |

两组事务总时长区间重叠。空回调仍运行在临时插桩编译树中，这个对照只反映该树内监测的影响。前三次夹具分别在文件集合校验、路径别名校验和缺侧车的只读准入处失败，任何观测均未使用。本轮只测量小合成库。额外回放约占单笔时长的 3.8%，主要时间仍花在两次全审，因此不接入回放缓存，不重跑千档。两处临时 Swift 文件已逐字恢复，包重新匹配 `412893bb131a11f98fde965c066c5bd36bf3b9703cab08822a9e8e9e13cd9d24`。有效轮、失败轮及恢复证明见 `build/TagReplayDiagnostic/`。

## 覆盖缺口

各列独立：有方法不等于已自动化，已自动化不等于本次运行通过。“未运行”不是“不适用”。

| 环节 | 现有方法与自动化 | 未覆盖或不适用 |
|---|---|---|
| 需求、范围与验收 | 用户结果→入口/契约→适用验收；[产品与功能](features.md)；需要判断，未自动判定需求 | 无已授权真实业务任务的全链路试跑 |
| 架构、依赖与状态 | [架构边界](architecture.md#开发时的边界与状态核对)，沿符号追踪消费者；Domain 导入守卫 | 完整符号依赖图、所有权不由文本扫描证明 |
| 实现、共用代码与重构 | 模块内→项目共享→跨项目库按实际收益选择；相关仓储/解析测试；本地行为测试与静态门禁可运行；远端执行未取证 | 没有经授权的真实重构试跑；不强行提取跨项目库 |
| 界面、语言与交互 | [原生验收](architecture.md#隔离验收与真实启用门禁)、项目 UI/验证技能；Theme/Features 隔离测试已有 | 真实键盘/输入法/系统集成不可用离屏样例替代 |
| 环境、配置与依赖 | 下文环境记录；核对工程、清单、来源/许可证、定向回归；部分构建配置检查；无工具链固定/CI | 尚无认证过的支持版本矩阵；无第三方包时不制造锁文件 |
| Git、评审与 CI | 下文检查顺序；跨模块契约采用[指定独立只读复核](../skill-routing.md#指定只读复核入口)；本地检查与 `.github/workflows/quality.yml` 已接入；push/PR 跑静态和 macOS 编译+SwiftLint，完整 Swift 测试仍手动触发 | 完整 Swift 测试不在每次 push 上跑；分支保护仍只要求静态检查；管理员可绕过 |
| 测试、构建与验签 | `quality_gate.py`（Swift 测试走隔离 `build.sh qa`）、构建/验签；见 [signing.md](signing.md)；本地质量入口与脚本回归已接入 | 编译/候选包/原生运行是独立证据，不等于发行 |
| 数据、迁移与恢复 | `ModelChangesTests`、`SnapshotImportValidationTests`、`PrivateBackupTests`、迁移夹具；有内存/临时磁盘测试 | 全历史升级、真实恢复、RPO/RTO 与应用进程被 SIGKILL 未验收；进程内 VACUUM 由进度回调中断覆盖语句中途失败/取消后的标记保留；独立 `sqlite3` SIGKILL 覆盖辅助进程被杀后库仍可读、随后 `finish` 成功 |
| 错误、并发与资源 | 日历 generation、事务后清理、草稿/窗口生命周期；按故障注入验证；对应局部测试已有 | 排程真实失败、生产等待时序和长期泄漏未覆盖完整 |
| 性能与成本 | 1000 天连击、行交互、空库打开、2000 条重开、合成加密恢复、测试进程 RSS 安全网与重开增长；见下文；登记测试已纳入 performance profile | NSApplication 完整冷启动、独立 App 峰值内存、长期泄漏和真实恢复仍未建立 |
| 安全、隐私与供应链 | 按变更范围安全审查、依赖公告/来源核对、日志字段检查；静态候选扫描已接入本地/静态 CI | 仓库根 `LICENSE` 为 Apache-2.0；真实系统验收和完整漏洞审计仍待做 |
| 正式发行、安装与回退 | [签名文档的发行准备](signing.md#发行准备)；`distributionReady` 明确为 false；候选验签/本体回退脚本；无公证/上传流水线 | 渠道、许可证、Developer ID/公证、升级/发行验收未落实 |
| 运行诊断、故障处置 | 支持区和统一动作提供主动导出的基础本地诊断；脱敏取证→复现/定位→获准修复→回归 | 无自动遥测或监控管线；止损/恢复动作需独立授权 |
| 升级、废弃、反馈与文档 | 下文“诊断与反馈”；版本支持、消费者、回访条件；引用检查已有本地入口；维护决策非自动化 | 尚无正式发布说明和全历史支持窗口；不自动创建工单/定时任务 |
| 云端账号、多租户、服务部署 | [README 的边界](../README.md#明确不做)；不适用 | 当前无自建云端/计费；设置里的 iCloud 说明不代表已实现同步 |

普通合成资源的本机QA已有59服务实例、原生4渲染参数/独立输入1例与同库CUA/正常重开证据。精确口径、旧错误期待/失败、同步metadata读取及unknown仅wrapper等缺口见[资源原生验收](redesign.md#普通合成资源的原生验收)。包398同源复用；脚本391在intent-static阶段复用，最终docs-static实际另跑391例通过，两轮口径不混写；该资源单元不覆盖后续OCR/截图；生产profiles、真人IME、强杀/断电与性能仍未被覆盖。

OCR App本机限定证据按快照分层：严格服务73、页联动修后定向19、原生4+1与真实CUA，见[OCR原生验收](redesign.md#普通合成ocr的原生验收)。旧AX red、编译0、partial CUA和缺前置identity中间轮保留；只改UI/测试附件时不重有效服务或包424，按未变SHA映射复用。67,113,170-byte TIFF为真实fixed有界流样本，不是性能/总大小承诺。

本工具链多次实际出现throwing测试宏与复杂组合表达式编译失败；新增测试先在普通语句try取值、单独try #require，再以局部值#expect，避免把throwing宏嵌入短路运算。此窄写法不放宽断言、不新增检查器，也不把0执行算通过。

时间列的故障注入先保存实际落盘值，测试后按原值恢复。直接断言独立时间编码时应注明所用纪元，避免将 Unix 秒与 Foundation 参考日期秒混用。

截图验收按来源和快照分开：合成三模式/真实PNG桥、几何金值、21实例恢复边界、后续候选/诊断定向、原生4参数+输入1及CUA分别解释，见[截图原生验收](redesign.md#截图资源的原生验收)。真实SCK仅interactive登记自有opaque合成窗；普通testing必须在登记前拒绝，不把fake或包437当live证据。保留两次live失败、sRGB采样红、编译0与fake同步屏障卡MainActor的sample/精确自有PID救援；关闭未ACK失败输入前须明确清除。后修仅禁候选窗动画/完成其绘制，严格几何守卫未放宽，单次成功不证明动画是根因。原生markedText不代表真人IME，未做真实桌面/权限、强杀断电、性能或其它OS验收。本截图App最终static实际执行391脚本例/8.983秒（步骤9.095秒），见 `build/capture-app-final-static.json`；包437与未变服务只按各自源身份复用，不写成此次重跑。

主工作区三模式平台候选的4213为32方法47实例，1388/c4889e35前后与当前产品源码一致；包含mock provider/configuration、clipped/window几何、真实dispatcher、control no-settle/remount和4参数render。较早Input1的Panel/Test文件SHA已不同，不贴成当前全源通过；候选checkpoint已补11063当前Input1/1，1418/14052962前后无漂移，保程序化markedText范围。新collector仅补30个CI/脚本/配置项，不扩大旧47的原1388口径。当前目录/平台像素尚未执行，permission不足停不request，真实screenScope仍待答。旧编译0/0发现、readiness red、共享autocomplete循环精确PID救援、window错密度red与fixture颜色/混型比较失败均留原件，详见[候选](redesign.md#三模式平台候选尚未真实执行)。

图片编辑按快照分层核实：初轮编码EXIF全nil错误断言、6523缺完整pre清单、cache错header/fresh-wrapper、88640 marker crash red、normal close原fixture前提错误与校正真red、逐键restore red均保历史。故障服务用真实store/第二连接或丢回执wrapper，不用GUI假故障替代；marker前像新包477和QA位置后481均按各自Source报告解释。最新控制命令/close/Task/Session受影响联合69558为18方法22实例，1445/5bbc4007；此前marker联合14/22及late-reply11/17只对未变实现SHA复用，不重全量。native4参数两尺寸与输入1分别取证，IME仅程序化markedText，后续新close/逐键行为由真实合成CUA再验。

最终CUA使用稳定QA Support根5F，实际normalquit/reopen未render/raw草稿、有效命令只恢复不执行（1→明确Return2→Undo1）、五操作/default新版本/独立copy/current-fixed和fresh原journal两次retry；normalquit后immutable DB/PNG/SHA见 `build/image-edit-cua-final-evidence.json`。旧8DB tmp根在运行时被移走/删除，lsof仅支持路径在CacheDelete discardedCaches，不证明具体原因；其normalquit被保护拒后仅精确TERM，属于partial。TMPDIR被忽略、旧逐键恢复partial与新稳定根正例分别保留，不写成同一轮通过。无生产/真实资料/真实屏幕、JPEG、任意色彩或性能/跨OS/断电恢复结论；UI未注入unknown，未发布/未知恢复由真实store+wrapper及native prepared按钮范围单列。最终静态 `build/image-edit-final-static.json` 实际8项通过，脚本391例/8.843秒（步骤8.962秒）；另60个变更Swift文件严格lint通过。包481及未变服务只按原源码证据复用，不写成本轮重跑。

本地整合的新证据单独取源1455/51ae：58561为15方法17实例，96278为47方法68实例；31352两套render共8参数各两尺寸、全局串行，19075/95172两组Input串行各1通过。新B572 Support/schema8合成CUA正常退出重开两purpose原请求，2资源/3版本/3输出计数与原载荷不变，managed PNG直接核字节/view；具体入口见[组合验收](redesign.md#截图平台候选与图片编辑的本地整合验收)。Package/scripts/Config未变，481仅复用原同源证据；不代表真实platform、未发布/unknown GUI故障、真人IME、生产或性能通过。

图片查看的新raw路径9354严格37方法63实例、68061独立前台Input1通过，1466/43c586fb前后一致；含P3/16bit原ImageIO profile/位深、真实managed EXIF8投影与查看旋转、101资源/50搜索真实分页、旧回调及dirty编辑草稿隔离。初编译nan歧义、ColorLCD/Generic RGB错误采样red及91856额外转sRGB8的P3/16bit真red保留。受控sRGB宿主要求实际cache为sRGB并按嵌入profile解释，exactRGBA未放宽；不据此保证任意显示profile/HDR。新62943实物与00BE Support会话CUA及只读业务表对照见[查看器验收](redesign.md#固定资源图片查看的限定验收)，不重未变包481。

手动混合集合的包、服务、原生状态和真实合成会话证据见[集合接续](redesign.md#手动混合集合的接续状态)。组合验证覆盖原请求的成功、无变化、回收、新进程只读核对，以及精确旧 schema12 的只读拒绝。程序化输入与正常进程重开各有证据。异常终止后的未落盘意图、生产入口切换、旧依赖清退与真实资料迁移仍待相应验收。

### 固定的本地第三方解析依赖

App target的HTML Services仅使用[ThirdParty/SwiftSoup](../ThirdParty/SwiftSoup/Package.swift)本地包装，不把依赖放入AreaChainCore纯值/持久层。固定上游2.14.3、revision e7f85f4d3dd91ca9a1e94d3328aa1ed5120a8c0f，MIT原[LICENSE](../ThirdParty/SwiftSoup/LICENSE)保留；原文件SHA、两patch完整SHA在[UPSTREAM.json](../ThirdParty/SwiftSoup/UPSTREAM.json)，差异与本地manifest职责在[PATCHES.md](../ThirdParty/SwiftSoup/PATCHES.md)。两个诊断补丁只开放读取/截断事实及沿原算法跟踪片段错误，不改HTML tree/tokenizer，不反射或修改下载缓存。

固定vendor的来源/白名单/patch独立核验、vendor-only变更的App消费者构建与真实Decoder定向测试、精确第三方风格边界均由现有门禁闭环；一方adapter/核心/测试继续受自有规则约束，不能以第三方目录给任意自研代码免检。每轮App消费身份须纳入实际vendor Sources、manifest与配置；来源校验或编译不代替转换语义/零联网与原生运行证据。当前数据预算与RTF未支持结构见[转换架构](architecture.md#剪贴板富文本提案与精确接纳)，不是完整多平台/任意格式承诺。

## 环境、配置与依赖

- 最低要求以 [README](../README.md#构建与运行) 为准：macOS 15+、Xcode 16.3+、Python 3.9+。本机实际工具版本不是低版本兼容通过的证据。
- 工程中的 `SWIFT_VERSION = 5.0` 是语言模式，不是本机编译器版本。`MACOSX_DEPLOYMENT_TARGET = 15.0` 也不证明已在 macOS 15 真机运行。
- App/测试目标已链接本地 AreaChainCore 的 CoreContracts、Domain、ApplicationCore、LocalData，间接使用固定 GRDB；包与 Xcode workspace 各保留对应 Package.resolved，Widget 不链接这些产品。脚本仍只使用 Python 标准库；依赖来源、锁定、许可证与真实 CI 运行分别核对。
- App 层离线抓取候选固定 SwiftNIO 2.100.0 及 NIOSSL 2.32.0，传递依赖随 Xcode workspace 的 `Package.resolved` 锁定。共享 AreaChainCore manifest、Widget 与原存储分层不引入网络依赖。首次解析使用显式 `xcodebuild -resolvePackageDependencies`。最终 `build.sh` 使用记录的包版本，核对实际 checkout 修订与 [App 随包声明](../AreaChain/Resources/OfflineNetworkingNotices.txt)。静态签名和合成测试不代表真实联网或发布已验收。
- 配置隔离仍沿 `Config/Signing.xcconfig` 和未入库的个人配置；本手册及检查器不读取个人签名内容、凭据或用户数据库。实际构建/验签由签名工具按授权读取必要有效参数。
- 每次需要环境证据时在当前环境重新查询 `python3 --version`、`xcodebuild -version`、`xcrun swift --version`；构建证据还须关联源码、配置及产物，不只记录工具存在。
- 当前工程默认版本为 `1.0.0` / build `1`；在打上发行标签之前不把构建号当成发布史。仓库根 `LICENSE` 使用 Apache-2.0；若要更换，替换该文件即可，不同时保留第二份许可证。

## 检查器的范围与边界


| 改动/声明 | 本地入口 | 结果能证明什么 |
|---|---|---|
| 工作流文档、组件目录、Domain UI 依赖、项目技能格式与 Git 边界、单文件行数 | `python3 -B scripts/check_workflow.py` | 内联本地引用/锚点、工作流入口、稳定复用符号、显式 import、技能 frontmatter/`openai.yaml`、已共享技能和本地状态忽略边界、Features/Theme 的 theme-tokens 字面模式，以及 `AreaChain` / `AreaChainTests` / `Packages/AreaChainCore` 非生成 Swift 文件不超过 500 行；CoreContracts 仅允许 Foundation、包内 Domain 仅允许 Foundation/CoreContracts、ApplicationCore 仅允许 Foundation/CoreContracts/Domain、LocalData 仅允许 Foundation/CoreContracts/Domain/ApplicationCore/TaskStoreCoding/GRDB 和[共享包检查中列明的确切例外](#共享包检查)，CoreDataCandidate 仅允许 Foundation/CoreData/SQLite3/CoreContracts/Domain/ApplicationCore/TaskStoreCoding，TaskStoreCoding 仅允许 Foundation/CoreContracts/Domain/ApplicationCore 显式导入 |
| 本检查器改变 | `python3 -B -m unittest discover -s scripts/tests -p test_check_workflow.py -v` | 临时夹具的正/反例、作用域、输出与退出码；不是技能决策质量 |
| 构建/验签/管理/工作流脚本 | `python3 -B -m unittest discover -s scripts/tests -v`；改 Shell 时另做 `bash -n` | mock 外部命令和临时目录中的行为，不是真实安装、签名或恢复 |
| Swift 业务/接口/数据 | `python3 -B scripts/quality_gate.py --profile swift`（按改动推导，或 `--only-testing AreaChainTests/具体测试类`），走隔离 QA 分前台／后台轮；全量 `--profile full` 只在替换日常应用之前或用户明确要求时 | 实际执行且未跳过的用例；测试存在不能代替执行 |
| 编译或候选包 | 按 [签名文档](signing.md) 构建/验签 | 指定配置的产物，不证明原生运行或发行 |
| 原生 UI / 磁盘兼容 | 按 [架构隔离命令](architecture.md#隔离验收与真实启用门禁) 选择范围并串行 | 已走到的隔离场景；不可启用普通测试之外的真实钥匙串授权 |

`check_workflow.py` 仅用标准库和只读 Git 命令。支持 `--format json`（`schemaVersion: 1`）、`--root` 指定 AreaChain 工作副本；全部选定检查通过返回 0，失败/依赖阻塞返回 1，参数错误返回 2。输出区分 passed/failed/blocked 的检查项；不忽略依赖缺失后报成功。

`theme-tokens` 扫描 `AreaChain/Features` 和 `AreaChain/Theme` 的字面模式。同行有 `// control:` 或 `// token-exempt:` 则跳过。圆角已经写成 `DaybookRadius` 的形状，以及不带颜色名的视图显隐透明度，不报。它不证明界面看起来一致。

默认不扫描个人目录；本次确需验证个人规则时，显式加 `--personal-root <实际目录>`，范围只有该目录的 AGENTS、路由及自有 `areasong-development` 文档，不扫描其他技能/插件缓存。技能入口格式由本检查器的 `skill-format` 核对；受控新会话是否实际发现并调用技能仍是单独证据。

检查器不解析完整 Markdown/Swift 语法，不验证引用内容正确性、远端网页、宏生成依赖或所有源码符号；未用尖括号包裹的括号路径等特殊链接、Swift 正则字面量等语法仍需人工/编译补充。不能靠跳过真实缺陷维持绿灯。项目技能的入口、文档及其中显式链接的文件须 Git 可见，允许目录与现有 `.gitignore` 对齐；新增共享技能时须同时检查范围，不能放开整个 `.agents`。

合并前人工确认本次差异、适用测试和必需只读复核均有最终证据；未获授权不提交/推送。仓库已有质量工作流文件：无凭据的文档/脚本检查作为 push/PR 首层，macOS 编译/单测作为手动平台层，焦点敏感及真实系统验收另设受控门禁。工作流文件是否提交、runner 实际成功和远端 required checks 三者分开取证；本地不会擅自修改远端设置或凭据。

## 数据与恢复演练

现有基础及边界：

- [ModelChangesTests](../AreaChainTests/Services/ModelChangesTests.swift) 和 [SnapshotImportValidationTests](../AreaChainTests/Services/SnapshotImportValidationTests.swift) 有事务/通知、坏输入及此前编辑保留检查。
- [SubtaskTagMigrationTests](../AreaChainTests/Services/SubtaskTagMigrationTests.swift) 使用临时旧库及已关闭目录备份；只冻结发生变化的两个实体，不能代表全部历史 schema，也不证明新库可被旧应用打开。
- [PrivacyMigrationTests](../AreaChainTests/Services/PrivacyMigrationTests.swift) 有合成磁盘迁移、冷清理和重开；[PrivateBackupTests](../AreaChainTests/Services/PrivateBackupTests.swift) 有换钥恢复、缺图/坏密码/篡改/保存失败、导出/恢复/附件暂存/标签转换取消等夹具。[PrivateBackupCancellationTests](../AreaChainTests/Services/PrivateBackupCancellationTests.swift) 把写入/回读取消分别卡在 HMAC 轮次中与派生返回后。[PrivacyStoreMaintenanceTests](../AreaChainTests/Services/PrivacyStoreMaintenanceTests.swift) 确认打开的库上 `request` 不会 VACUUM；`sqlite3_progress_handler` 在正在执行的 VACUUM 上返回 `SQLITE_INTERRUPT` 后标记保留、库仍可读、随后 `finish` 成功；任务取消走 `cancelled`；对独立 `sqlite3 VACUUM` 发 SIGKILL 后合成库仍可读、随后 `finish` 成功。缺库文件同样保留标记。备份文件写入取消也可卡在第二次附件回调（暂存写入），回读取消可卡在附件帧回调。备份口令派生走可中断 PBKDF2-HMAC-SHA256（每 2048 轮检查取消）；解锁仍用 CommonCrypto，派生前后再检查取消。杀死的是辅助 `sqlite3`，不是日用 AreaChain；进程内语句中断靠进度回调，不是 SIGKILL 测试宿主。fake 系统钥匙与内存库不等于真实系统认证或全流程灾难恢复。Phase1 测量不得写入 `/Library/Containers/`（含日用应用容器）。`build.sh test` 用测试专用 entitlements 关闭测试宿主沙盒；样本写到仓库 `build/phase1` 或 `TEST_RUNNER_AREACHAIN_PHASE1_LOG_DIR`（derivedData/phase1-logs），不得写入日用容器。在 Xcode 里用日用 entitlements 跑时若仍不可写，`PHASE1_LOG` 路径为 `-`，样本只留进程内存和 stderr。

下一次获准的数据/恢复任务按以下链路验收，先用合成数据：

1. 定义来源/目标程序与格式版本、七张表关联、附件、配置/密钥依赖、备份包含与排除项。普通 JSON 排除私密记录且无图片二进制，不能充当完整备份。
2. 确认恢复点目标 RPO（可接受损失窗口）和恢复时长目标 RTO；当前没有项目级承诺，不编造目标数字。
3. 在独立临时源与目标准备历史夹具，验证备份可读，再实际恢复、关闭重开，比较内容/标识/关联/图片及锁定行为；不得依赖原机残留文件形成伪成功。
4. 按改动加入适用的损坏、缺失、磁盘失败、中断、重复执行和不兼容版本检查；保留原件，确认部分失败状态和重试不重复副作用。
5. 报告真正覆盖的版本/失败点、耗时、数据差异和剩余风险。若旧程序不兼容新数据，明确只能从已验证备份恢复或前向修复。

真实迁移/恢复、加密流程/凭据变化、不可逆清理须先说明风险、验证与回退后确认；本手册的演练步骤不是实际数据操作授权。

## 运行可靠性

- 日历协调通过代次与串行合并处理取消/迟到结果，局部提交失败保留基线供重试；相关 [CalendarSyncEngineTests](../AreaChainTests/Services/CalendarSyncEngineTests.swift) 使用 fake 外部服务，不证明真实 EventKit 写入。
- 草稿、窗口、附件已有生命周期/失败测试；普通测试仍跳过 400ms 驻留，[PendingCompletionTimingTests](../AreaChainTests/Features/PendingCompletionTimingTests.swift) 关闭跳过后覆盖单次、批量与减弱动态效果时序。这仍不是真人勾选的生产动画验收。
- [TaskRowInteractionTests](../AreaChainTests/Features/TaskRowInteractionTests.swift) 有行回调 100ms 阈值，[DayBoardPageProjectionTests](../AreaChainTests/Domain/DayBoardPageProjectionTests.swift) 有 40 个习惯加待办的页面投影 200ms 阈值（Debug、UTC、热身后 3 次取样取中位数），[HabitStreakEmpiricalTests](../AreaChainTests/Domain/HabitStreakEmpiricalTests.swift) 有 1000 天连续打卡 200ms 阈值（Debug、UTC、热身后 3 次取样取中位数），[HabitStreakEquivalenceTests](../AreaChainTests/Domain/HabitStreakEquivalenceTests.swift) 另有 10000 天空稀疏对照 NaiveCursor 的 200ms 上限；连击索引的产品 RSS 未建立。[LifecycleBaselineTests](../AreaChainTests/Services/LifecycleBaselineTests.swift) 另有空库打开 3000ms、2000 条重开 5000ms、合成加密恢复 8000ms，以及 2000 条重开时测试进程 RSS 安全网与 8 次重开增长上限。它们都是 `provisional`。RSS 条目测量的是 Debug 测试进程，不是独立 App 峰值；XCTest 下 AppDelegate 会提前返回，因此也不是 NSApplication 完整冷启动。已登记的局部 ID（含 `agenda-overdue-routines-1000-days`、`dayboard-month-unfinished`、`dashboard-heatmap-365`、`board-search-overdue-20x1000`、`catalog-listed-routines-40x365`）以 [`docs/performance-baselines.json`](performance-baselines.json) 为准，本段不另写预算。
- [NotificationScheduler](../AreaChain/Services/NotificationScheduler.swift) 的排程日志当前只保留请求标识、目录计数、授权状态和错误 domain/code，不输出任务标题、提醒分钟、具体触发时刻或原始错误描述；这不替代日志保留策略审查和完整安全审计。

## 诊断与反馈

1. 从用户症状、准确版本、最近变化和影响范围收集最小脱敏证据；[StoreHealth](../AreaChain/Services/StoreHealth.swift) 和 [MutationFeedback](../AreaChain/Services/MutationFeedback.swift) 是现有入口，不能把它们当成完整诊断系统。
2. 区分输入/业务拒绝、暂时失败、权限/认证、完整性损坏和部分成功。只在安全幂等且预算明确时重试；权限失败或读库失败不能伪装为空数据继续写入。
3. 用合成数据、可注入时钟/系统接口和小范围测试验证假设。暂停服务、改配置、清理缓存/数据、恢复或修复都要符合当前授权；仅诊断不实施。
4. 将明确问题转成需求或缺陷，说明优先级/影响→获准修复→回归→获准交付→用户确认；无法复现、技术债和暂缓项记录理由、责任与重访条件，不默认创建外部工单。
5. 依赖/OS/工具链升级先查兼容与安全公告；废弃接口/功能前查消费者与历史数据。影响架构/公共契约的决定就地记录，发布时再维护实际版本说明，不为每个小任务创建 PRD/ADR。

本地应用默认采用本地脱敏诊断；不自动引入遥测、云监控、日志上传或定时巡检。安全问题的审查范围、外部披露与修复/发布分别授权。

## 交接最小格式

每次实现或验收交接至少列出：

1. 改动和保持不变的契约。
2. 复用的组件/权威规则及真实消费者。
3. 实际执行的命令和结果。
4. 警告、失败、阻塞、跳过和未运行项。
5. 剩余风险、回退条件和需要重访的基线。

计划中的命令、存在的测试、构建成功或静态检查通过，都不能单独替代运行时、原生界面、恢复或正式发行证据。
