# 当前代码阅读顺序

手写代码中的中文注释说明职责、关键步骤和限制。后续新增代码遵循同一约定；Flutter 和插件生成文件保持原样。

通知阅读顺序：`NotificationSettings → TransferNotifications → WindowsNotificationHost → DesktopTray.NotifyTransfer`。通知开关独立保存到 `notification_settings.json`（v1、最多 1 KiB），默认关闭；写入成功才改变开关，损坏或未知版本保持关闭和只读，不覆盖原文件。保存期间暂停提示并请求撤回当前通知；正常退出等待已接纳的设置写入。

调度只观察本会话历史的真实变化，不回放启动恢复或关闭开关期间的记录。接收仅在最终保存后提示，内部接收副本及单次数据接收不冒充完成；提供方使用“文件数据已发送”或“文件区段已发送”，不声称对方已保存。失败 / 暂停延后 3 秒判断，重试活动、取消及已校验副本会撤销旧提示，当前最后动作仍失败时才发送；接收成功不能掩盖之后的保存失败。全局间隔 30 秒，同任务同类结果 5 分钟去重，最多 16 项延后判断、256 项去重索引，不堆积通知队列。短时间额外提示可能省略，传输历史仍是结果依据；历史损坏或满额而未记录的新任务不生成可定位通知。

原生端复用 [Shell_NotifyIcon](https://learn.microsoft.com/en-us/windows/win32/api/shellapi/nf-shellapi-shell_notifyiconw) 的托盘系统通知，后台判断在原生提交时执行，使用实时提示及安静时段标记。接口接纳不保证用户可见，显示仍受 Windows 设置影响。依据 [通知区数据结构](https://learn.microsoft.com/en-us/windows/win32/api/shellapi/ns-shellapi-notifyicondataw) 限制标题和正文长度，截断不留下半个 UTF-16 代理对；正文只包含文件名，不包含完整路径。

托盘终止回调不含独立通知 ID，因此原生端同时只保留一条活动通知，结束前不替换任务。撤回保留旧 ID 直至终止回调，忽略迟到点击；缺少回调时宁可保持繁忙，也不把旧点击对应到新任务。Explorer 重建时如果仍有活动通知，本会话停止通知，重启程序后恢复。它是运行中应用的系统提示，不承诺通知中心长期保留或关闭后的冷启动激活。

点击通知先恢复窗口，再按本机记录 ID 切换设置、清除方向筛选、定位分页并展开详情；已清理记录显示明确提示，不按文件名猜测或自动打开文件。应用会话持有设置与调度，重试网络复用同一实例；退出先停止调度、撤回提示，再关闭传输和历史。通知接口不可用或失败不改变真实传输结果，设置中显示中文状态。

单实例阅读顺序：`AppBootstrap._restoreSession → WindowsDesktopHost.claimInstance → SingleInstance.Claim → FlutterWindow.ShowRequestedWindow`。取得实际数据目录后，先由原生协调窗口所有权，再获取身份文件锁并恢复业务数据。发现已有实例时仅激活它，当前进程不读取身份、创建托盘或启动 HTTP；首帧显示由启动决定控制，成功转交不闪现第二个窗口或数据错误页。读取目录失败等错误仍会主动显示窗口。

`SingleInstance` 按当前用户 SID、会话内 `Local` 命名空间、本机卷 GUID 和目录文件 ID 识别同一数据目录；保留目录句柄避免所有者存活期间 ID 被回收。命名互斥体实际处于可获取或已遗弃状态才接管，不凭对象已存在就判断仍有活动实例。窗口属性用于查找对应实例，注册消息只发送激活命令，不传文件路径；等待最长 5 秒，正在退出、尚未发布窗口或无响应均可重试，不强行解除身份锁。退出先标记关闭，直到原生窗口销毁才释放协调所有权。

参考 [Windows 互斥体](https://learn.microsoft.com/en-us/windows/win32/api/synchapi/nf-synchapi-createmutexw)、[目录文件 ID](https://learn.microsoft.com/en-us/windows/win32/api/winbase/ns-winbase-file_id_info) 与 [有界消息发送](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-sendmessagetimeoutw)。本机卷及目录标识不可读取时显示错误，不猜测对应关系；网络重定向应用数据目录和特殊文件系统未验证。缺少新方法的旧 runner 保留身份锁回退，升级后需完整退出并重启新程序，不能靠热重载更新原生逻辑。此处的目录协调不代表 5.6 的源文件身份与替换竞态已经解决。

Windows 托盘阅读顺序：`windows/runner/desktop_tray → flutter_window → WindowsDesktopHost → DesktopLifecycle → AppBootstrap._shutdown`。原生层管理通知区图标、显示 / 隐藏和菜单，通道只传递退出及托盘可用性；Dart 合并重复退出，等待会话收束后回复 `completeExit`，原生层再投递销毁窗口消息。普通关闭仅在托盘可用时隐藏，保持同一 Flutter 引擎、HTTP 和下载服务；托盘失败则保留正常关闭行为，Explorer 重建失败时主动显示窗口。

设置页和托盘的“退出程序”共用清理入口。启动中退出先等待恢复流程清理，网络重试中退出等待替换流程停止；随后按现有顺序等待运行时、下载 / 更新任务、历史、订阅、共享清单及身份锁。清理开始后只显示退出页，失败显示中文提示并允许重试，不返回已关闭的业务模型；原生退出命令失败时复用已完成的业务清理。清理成功前不销毁窗口，页面销毁不取消已经接纳的退出。系统强杀、注销、休眠及恢复归 8.4，本增量不承诺处理这些系统事件。

原生通知区实现参考 [Windows 通知区说明](https://learn.microsoft.com/en-us/windows/win32/shell/notification-area) 与 [Shell_NotifyIcon](https://learn.microsoft.com/en-us/windows/win32/api/shellapi/nf-shellapi-shell_notifyiconw)，Windows 通道参考 [Flutter 平台通道](https://docs.flutter.dev/platform-integration/platform-channels)。新增 `test/windows` 独立 CMake / CTest 项目，使用隐藏宿主窗口及通知区替身验证消息，不修改真实 Explorer，不依赖 Flutter 插件；它不包含在 `flutter test` 的 Dart 测试计数中。

传输历史阅读顺序：`TransferRecord → TransferHistoryRepository → FileContentSender / FileDownloadService → AppBootstrap`。模型定义记录含义，仓库串行保存，收发服务报告本机观察结果，启动层恢复同一终端的记录并在收发服务退出后关闭历史。网络重试只替换运行时，不新建历史仓库。

查询入口为设置中的 `TransferHistoryPanel`，由 `TransferHistoryViewModel` 保存方向筛选和页码，订阅会话历史变化。详情展开显示完整任务 / 尝试 / 来源身份、请求区段、计数完整性、结果、时间、耗时及本机位置；时间转换为系统本地时间，仅展示时转换，不修改 UTC 存储。

清理流程：`捕获当前筛选所有页的已结束记录 ID → 显示数量并确认 → removeFinished → 唯一写入器保存排除这些 ID 的快照 → 成功后移除内存条目及释放预算`。等待确认或写入期间的新记录、原先活动但后来结束的记录均保留；失败不发布删除，普通补写也不暗中重试删除。清理不访问用户文件、备份、断点或订阅，关闭页面不打断仓库已经接纳的保存。所有历史持久化继续共用唯一写入器，退出等待已接纳的清理。

`taskId` 表示一次逻辑下载，`attemptId` 表示一次内容请求；每条本机记录另有独立 `id`，远端重用自报标识也不会覆盖旧条目。自动重试在循环外确定任务号，检查点 v4 及新版任务意图保存任务号；检查点还保存 `staging`，避免覆盖流程的中间文件被统计成最终保存。读旧检查点仍兼容 v1 / v2 / v3，没有旧关联号时不猜测历史对应关系。

接收计数是本次响应流实际观察的字节，发送计数是交给响应流的字节，不含已保留的本地前缀；缓冲、重试及取消可能让双方计数不同，不能直接相加当成有效文件大小。HTTP 请求结束、内部副本校验、最终提交和恢复核验分别记录；只有最终保存动作计入 `isFileSaved`。时间保存 UTC，耗时使用单调计时；重启发现未结束记录时标为“结束状态未知”，不伪造结束时间和完整计数。

历史保存至 `transfer_history.json`（v1），采用最多一个写入和一份待保存快照；失败保留内存和中文告警，不让磁盘等待阻塞数据传输。上限为 10000 条 / 16 MiB，预留记录结束字段空间，到上限保留全部旧记录并暂停新增；损坏或其他本机身份的记录只读保留，不覆盖为空。退出尽力排空，写入持续失败时不承诺历史已持久化；实际传输结果保持独立。设置页已接入查询及告警展示，查询模型订阅仓库变化，按开始时间及记录 ID 稳定倒序，每页 10 条，筛选回首页，清理后校正页码。

| 入口或模块 | 功能和目的 |
| --- | --- |
| `lib/main.dart`、`app/app.dart` | 启动 Flutter，设置应用主题和启动页 |
| `app/app_bootstrap.dart` | 获取身份锁、恢复本机清单、准备网络、创建运行时，处理重试和退出 |
| `app/app_runtime.dart` | 持有 HTTP、发布器、发现器及发现记录管理器，统一管理生命周期 |
| `app/transfer_notifications.dart` | 根据真实历史结果调度通知、抑制重试和重复事件、处理点击定位 |
| `core/ports/notification_host.dart`、`platform/windows_notification_host.dart` | 通知端口及独立 Windows 通道，不把发送失败变成传输失败 |
| `features/settings/notification_settings.dart`、`notification_settings_panel.dart` | 持久开关、保存错误和紧凑设置控件 |
| `storage/notification_settings_json_store.dart` | 有界 JSON 存储，默认关闭、损坏保护和原子替换 |
| `app/desktop_lifecycle.dart`、`core/ports/desktop_host.dart` | 合并显式退出，等待业务清理，隔离桌面外壳接口 |
| `platform/windows_desktop_host.dart` | Windows 方法通道适配，接收托盘退出与可用性变化 |
| `windows/runner/desktop_tray.*` | 原生托盘、中文菜单、窗口隐藏 / 恢复、Explorer 重建与最终销毁 |
| `windows/runner/single_instance.*` | 数据目录所有权、已有窗口激活、关闭状态及遗弃互斥体恢复 |
| `core/discovery/` | 核验候选地址，隔离旧结果，按终端 ID 合并多条服务记录 |
| `features/workspace/terminal_selection_view_model.dart` | 保存终端选择，处理改名、换址及记录消失后的回退 |
| `features/workspace/remote_files_view_model.dart` | 加载选中终端的共享清单，隔离快速切换和地址变化后的迟到响应 |
| `core/sharing/shared_files_repository.dart` | 分配共享身份，去重和串行保存，保存成功后才更新内存 |
| `core/models/source_file_snapshot.dart` | 实际字节内容版本、检查元数据与中文错误分类，独立于登记版本 |
| `core/sharing/source_file_inspector.dart`、`shared_source_inspector.dart` | 分块只读检查、取消和共享登记有效性 |
| `core/sharing/shared_sources_service.dart` | 应用级有界检查调度，检查结果保存后对外标为可用，关闭时取消并等写入完成 |
| `core/ports/source_file_access.dart`、`platform/local_source_file_access.dart` | 隔离文件读取接口与桌面文件系统实现，保证句柄清理 |
| `core/models/file_subscription.dart`、`core/subscriptions/` | 订阅资料与按来源 / 共享 ID 去重的仓库，持久化成功后广播快照 |
| `features/workspace/subscriptions_view_model.dart` | 订阅与取消的保存状态、中文错误及仓库变化通知 |
| `features/workspace/subscription_sources_view_model.dart` | 有界核对订阅来源，隔离换址与失联后的旧结果，不改写登记版本 |
| `storage/` | JSON 持久化、旧清单升级及身份文件锁 |
| `core/protocol/` | 终端资料与共享清单 DTO、HTTP 服务和有界请求客户端 |
| `core/transfer/file_content_sender.dart` | 按登记 ID、版本和摘要发送，读取边界核对撤销，校验后正常结束响应 |
| `core/ports/source_file_watcher.dart`、`platform/local_source_file_watcher.dart` | 已登记源文件的父目录监听、元数据扫描与关闭清理，只向核心返回共享 ID |
| `core/transfer/file_download_service.dart`、`byte_range.dart` | 重读清单、校验前缀、顺序区段与整文件；协调暂停、恢复和提交 |
| `core/models/transfer_record.dart` | 本机收发观察记录，区分内容请求、内部接收副本、最终保存及恢复核验 |
| `core/transfer/transfer_history_repository.dart` | 关联任务与尝试，合并异步写入，容量保护、恢复中断标记和中文告警 |
| `features/settings/transfer_history_view_model.dart` | 按收发方向筛选、倒序分页、实时更新和按确认快照清理 |
| `features/settings/transfer_history_panel.dart` | 设置页历史列表、详情、中文异常及清理确认，适配窄屏和放大文字 |
| `core/ports/transfer_history_store.dart`、`storage/transfer_history_json_store.dart` | 独立历史存储接口及有界 JSON 快照，损坏保留、不自动删旧记录 |
| `core/models/local_copy.dart`、`core/transfer/local_copies_repository.dart` | 保存接收时的路径、来源版本、大小与摘要，同版本多路径各有基线 |
| `core/ports/local_copies_store.dart`、`storage/local_copies_json_store.dart` | 本地副本基线的持久化接口和有界 JSON 读写 |
| `core/transfer/local_copy_inspector.dart` | 只读重算整文件摘要，区分内容一致、修改、删除、无法检查和检查期间变化 |
| `features/workspace/widgets/subscription_update_dialog.dart` | 对照新旧资料与本地检查，提供暂缓、新版另存、暂停、继续、登记重试及取消 |
| `core/models/subscription_update.dart`、`core/subscriptions/subscription_updates_repository.dart` | 保存旧订阅快照、明确选择的新版及目标位置，独立于旧订阅和接收进度 |
| `core/ports/subscription_updates_store.dart`、`storage/subscription_updates_json_store.dart` | 新版任务意图的有界 JSON 存储，正式启动时恢复，损坏拒绝覆盖 |
| `core/models/file_replacement.dart`、`core/ports/file_replacement_service.dart` | 运行内覆盖确认、持久化磁盘意图和文件替换接口，恢复记录不代表覆盖许可 |
| `platform/windows_file_replacement.dart` | Windows 原路径替换、保留旧文件备份、核验结果和无覆盖恢复缺失目标 |
| `features/workspace/subscription_update_actions.dart` | 下载模型的同库扩展，复用运行槽及接收服务，协调新版另存、恢复和成功后的订阅登记 |
| `core/transfer/download_task_queue.dart` | 单运行槽、最多 8 项等待、身份去重、公平调度与等待项撤销 |
| `core/transfer/download_storage_error.dart` | 磁盘、权限、占用等错误类型及发生阶段，中文提示与诊断码分开 |
| `core/ports/download_disk_space.dart`、`platform/windows_download_disk_space.dart` | 查询当前用户可用空间，为首次接收、续传及另存检查容量 |
| `platform/windows_download_storage.dart` | 按 Windows 系统码转换文件操作错误，不依赖本地化字符串 |
| `core/transfer/download_checkpoint.dart`、`core/ports/download_checkpoints_store.dart`、`storage/download_checkpoints_json_store.dart` | 保存来源身份、内容版本、实际偏移及临时目录引用，隔离检查点模型与 JSON 格式 |
| `core/ports/download_target.dart`、`platform/local_download_target.dart` | 临时写入和校验后提交，Windows 原子移动且拒绝覆盖已有目标 |
| `features/workspace/downloads_view_model.dart`、`platform/download_location_picker.dart` | 会话内单任务、用户选定保存路径、实际字节进度、暂停 / 继续 / 取消 |
| `platform/` | 文件选择、Windows 网卡查询和 DNS-SD 发现 / 发布适配 |
| `features/workspace/widgets/` | 桌面和窄屏终端选择、共享文件行、远端清单及桌面拖放 |

启动流程：`main → NetPouchApp → AppBootstrap → AppRuntime`。

发现流程：`WindowsPeerDiscovery → PeerRegistry → PeerResolver → 已核验快照 → AppShell → 工作区`。

浏览流程：`终端选择 → RemoteFilesViewModel → SharedCatalogClient → 对方 /v1/shares → RemoteSharedFilesPanel`。

本机共享流程：`文件选择或拖放 → FileSelectionService → WorkspaceViewModel → SharedFilesRepository → SharedFilesStore`。HTTP 清单读取仓库最新的已提交状态，通过 DTO 过滤掉本机路径。

订阅流程：`远端文件行 → SubscriptionsViewModel → SubscriptionsRepository → SubscriptionsJsonStore`。启动在身份锁下恢复，网络重试复用仓库，退出等待写入后释放锁。来源核对经 `SubscriptionSourcesViewModel → RemoteFilesViewModel → SharedCatalogClient` 进行，与持久订阅分开；来源失联不删除订阅。

源文件检查流程：`AppRuntime → SharedSourcesService → SharedSourceInspector → 当前共享 ID 和登记令牌 → SourceFileInspector → LocalSourceFileAccess`。检查后在共享仓库的保存队列中核对登记并提交大小 / 摘要 / 登记版本；仅派生更新保留登记令牌，撤销及重新登记仍令旧结果失效。界面监听仓库与检查服务变化，HTTP 清单读取最近检查状态；保存失败不标为可用。

内容版本采用字节数与 SHA-256，登记版本仍为不透明 UUID。共享存储 v3 增加摘要，兼容读取 v1 / v2；旧记录第一次建立基线且大小不变时保留登记版本，之后内容变化才换号。失效清单记录显式标为不可用，已有订阅不被删除或误判为停止共享。检查由启动、添加、手动刷新，以及运行时的源文件事件或元数据变化触发。

下载流程：`订阅行主动点击 → DownloadsViewModel → 保存对话框 → FileDownloadService → 重读来源清单 → 内容接口 → DownloadTarget 临时文件 → 完整校验 → 提交`。提供方由 `AppRuntime → FileContentSender → 已登记 ID 对应的只读文件` 发送。完整响应两侧独立计算整文件摘要；Range 只发送指定区段，由接收方合并后计算完整摘要，失败不提交目标。

`AppSession` 持有下载模型，网络重试复用、页面切换不取消。正式启动在同一应用数据目录接入 `download_checkpoints.json`；暂停、部分网络中断及正常退出保存已刷新偏移、来源摘要和前缀摘要。重启先验证规范化父目录、随机临时 ID、归属标记、文件类型与前缀，核验通过后截去未确认尾部；恢复为暂停状态，不自动请求来源。文件缺失或检查不通过保留错误记录，取消时不删除无法确认归属的文件。继续前重读清单并验证前缀，发送 `Range: bytes=偏移-`；完整 200 或错误区段不追加。完整断点直接重新校验提交。提交前先保存完整检查点，提交成功后撤销记录；删除记录失败时，下次启动核验目标大小和摘要后识别为已完成，绝不覆盖目标。检查点损坏不覆盖，启动显示重试；保存失败保留运行内断点并提示中文原因。

当前最多 8 个暂停任务。正常退出保留未完成内容，取消才清理；完整收发历史由独立历史仓库持久保存。首次内容请求前保存零偏移；接收中按新增 8 MiB 或收到数据时达到 2 秒间隔保存，先刷新内容再更新记录。`checkpoint_digest.dart` 以固定 64 KiB 分块增量计算链式摘要，快照最多哈希一个未满块，不重读旧前缀，最终提交仍校验完整 SHA-256。v2 检查点显式保存摘要算法，v1 缺少算法时按旧完整前缀 SHA-256 读取。检查点写入失败中止接收并保留运行内进度及旧持久记录；异常退出最多回到最近成功保存的偏移。不扫描删除未知临时目录。Windows 已有实际接收子进程强制终止恢复测试，移动端只验证布局，保存适配仍待平台章节。

当前仍未实现原生文件身份锁和完整在线超时策略。订阅不代表已下载，登记版本不是内容摘要，监听及文件探测也不提供原子快照；实际传输独立核对大小与 SHA-256。真实双机发现和互访仍需联调，回环 HTTP 测试不能代替真实网络验证。

保存重试由 `FileDownloadService.saveCompleted` 单独处理，不访问来源清单或网络。只有整文件及实际磁盘 SHA-256 校验通过才记录 `readyToSave`；v3 检查点新增该字段，v1 / v2 缺失时默认未校验，不以 100% 进度代替校验结果。提交失败保留待保存任务，`DownloadsViewModel.save` 接通重试与另存，来源离线也能操作。另存顺序是读取旧内容、写入新目录临时文件、核验新副本、保存新检查点、发布新引用、清理旧临时文件、提交新目标；写入或记录保存失败保留旧内容。发布后提交失败则保留新引用，重启仍可重试；取消只清理临时内容和记录，已有最终目标始终保留。窄屏保存操作使用换行布局，取消选择器或关闭后迟到的选择不提交文件。

`DownloadsViewModel` 通过 `DownloadTaskQueue` 串行执行下载、选择器和本地保存，最多 1 项运行加 8 项等待；同来源与共享 ID 去重，新任务不能抢过已有等待项。等待项只保存本次请求，选择器轮到时才打开；暂停会移出队列，取消还会清理该任务的已有断点，关闭撤销全部等待项。`AppBootstrap` 将已核验终端资料更新给模型，开始及重试时按 ID 获取当前地址，来源消失不继续使用旧地址。连接 / HTTP 流 / 空闲超时错误最多自动重试两次，默认退避 1 秒、2 秒，沿用保存路径并询问传输服务是否有断点；退避可被暂停、取消和退出立即打断。版本、校验及存储错误不重试；iOS / iPadOS 来源连接中断不自动继续，仍提示保持前台。来源上线或网络重试只更新资料，不自动排入用户暂停及重启恢复的任务。

容量检查通过保存工厂的可选 `DownloadCapacityGuard` 能力执行。Windows 在独立隔离区调用 `GetDiskFreeSpaceEx`，取当前用户可用字节，不取全卷总容量；下载前检查完整大小，续传检查剩余量，另存检查完整副本，同位置提交只需元数据余量，默认额外保留 1 MiB。检查先于创建新临时文件及内容请求，但不预留磁盘空间；实际读写、刷新、检查点和提交失败仍按系统码分类。存储异常继承 `DownloadException`，不会进入网络退避重试。写入或读取故障先关闭句柄，保留已有检查点，核验其前缀后截去未确认尾部；若暂时无法恢复磁盘或权限，只保留记录和中文原因，不删除未知路径。恢复前缀过程中收到取消仍会撤销任务，不能把任务重新留在暂停列表。检查点自身保存失败保留旧记录与运行内进度，并提示当前不能依赖重启恢复最新进度。

源文件变化流程：`LocalSourceFileWatcher → 共享 ID 集合 → SharedSourcesService 立即失效旧检查 → 250 毫秒事件合并 → 重新读取内容 → 仓库保存并核对代次 → 公开新版本`。监听父目录而不是仅监听文件句柄，可识别编辑器替换；最多 64 个目录监听，撤销中的句柄也计入上限，其他路径由每 2 秒串行元数据扫描兜底。扫描不重复计算内容摘要，不保证发现同大小且时间戳也未变化的所有漏失事件。

同一共享检查串行、全局最多两个；新事件使正在读取或排队的旧检查失效，手动刷新等待最新一轮完成。仓库在保存前后都核对检查代次，已进入存储写入的候选缓存可能完成，但不会发布到内存或可用清单；重启仍重新校验。`readToken` 标识当前读取授权，发送端除登记版本和摘要外还核对此代次；文件重新通过检查也不能恢复旧连接。退出立即取消检查，随后关闭监听、元数据轮询和已开始的存储操作。订阅端通过刷新或下载前重读清单发现更新，不改写旧订阅，也不自动拼接新版本；完整更新交互在后续章节。

本地副本流程：`提交成功 → FileDownloadService._finish → LocalCopiesRepository.record → LocalCopiesJsonStore → 撤销完整断点`。基线失败不改变实际保存成功的事实，保留完整检查点，下次启动核验已提交文件后补记基线再清理。独立基线保留同一版本的多个另存路径，最近路径用于订阅行展示；不是完整传输历史。串行写盘成功才发布，损坏、未知版本、重复记录和超限文件拒绝恢复，不根据当前磁盘内容反向建立原始摘要。

本地检查流程：`订阅行检查按钮 → DownloadsViewModel → LocalCopyInspector → SourceFileInspector → LocalSourceFileAccess`。最多同时检查两个本地文件，固定块只读计算整文件 SHA-256；同长度、同修改时间的修改也可识别。检查结果不写回基线，重启先显示未检查；另存后的旧基线结果不能成为新路径的结论。退出协作取消，等已开始的读取释放句柄；取消不是内容一致。结果只描述本次检查，不是原子快照，7.3 覆盖前必须再次确认目标状态。没有可信基线的旧下载不自动补建。

更新对照流程：`来源有更新 → 查看更新 → 刷新来源 + 检查本地副本 → SubscriptionUpdateDialog → 用户选择`。`SubscriptionSourcesViewModel` 只缓存已订阅文件的展示资料，`latestUpdate` 拒绝不再订阅、不可用、失败、检查中和没有新版的状态。暂缓只在本次会话匹配当前订阅版本与新版的版本、名称、大小、摘要，相同新版刷新保留，资料变化重新提醒；提交选择仍核对当前展示对象。弹窗持续监听状态，来源撤销、消失或订阅改变后禁用旧选择。`localCopyPath` 返回检查对应的已提交路径，不能拿暂停下载目标当作已下载副本。查看、关闭和暂缓不操作文件或订阅。

新版另存流程：`用户明确选择另存 → 共用 DownloadTaskQueue → 选择新位置 → 持久保存 SubscriptionUpdate → FileDownloadService 接收指定新版 → 完整校验与不覆盖提交 → 重读已保存文件并保存基线 → SubscriptionsRepository.acceptUpdate → 撤销更新意图`。旧订阅在成功提交前始终保留；普通下载不会抢占同一文件的更新任务。`subscription_update_actions.dart` 是下载模型的 `part`，复用队列、取消令牌和重试逻辑，展示状态与旧版本的 `_states` 分开，通过模型实例派发通知。

更新意图最多 8 条 / 1 MiB，包含旧登记快照、新版完整资料及用户选择的绝对路径，不保存 IP 或覆盖许可。接收前先落盘，检查点仍按原来源 / 共享 / 版本保存。重启只恢复任务；继续固定原选版本，来源又更新时不能混用版本。旧订阅登记使用本次运行的注册令牌与对象核对，撤销后重新加入同一对象也会换令牌；跨重启按保存的旧登记快照核对。新版文件已保存但基线或订阅写入失败时，保留意图并显示重试登记，重试前重新读取真实文件，不重复请求来源；目标发生变化时保留旧订阅并拒绝登记。

已提交结果必须匹配本任务的目标路径，不能借用先前取消任务的其他路径。目标冲突后另选位置，先更新意图再迁移已校验内容；重启仍知道用户选定的位置。取消仅撤销更新意图及确认归属的未完成临时文件，已提交文件始终保留；即使基线失败留下完整检查点，也撤销该恢复记录。退出暂停接收及本地检查，等待已开始的意图、取消和订阅保存，未返回的原生选择器不阻塞退出；订阅保存已开始时成功结果不回滚。

覆盖流程：`原路径只读摘要 → 显示本地修改并确认 → 同卷专用目录接收新版 → 完整校验 → 持久化 started 与覆盖前摘要 → 再次核对原文件内容、元数据及订阅令牌 → ReplaceFileW(target, incoming, previous) → 核验新目标 → 保存最终基线、收束旧接收记录 → 更新订阅`。`ReplacementApproval` 只在内存中保留完整确认快照；持久化的 `FileReplacement` 包含目标、规范化父目录、随机 ID、提交意图与恢复摘要。任务清单写 v2、读 v1 / v2，v1 不接受覆盖字段，旧程序不能把覆盖接收位置误当作普通另存结果。

专用目录为 `.netpouch-replace-UUID`，归属标记为 `owner`，接收结果为 `incoming`，旧文件备份为 `previous`，`replacement.json` 保存原路径与恢复摘要。清理仅限归属明确的空目录，所有已保存内容和备份均保留，不递归删除用户目录。备份不自动清理，其后续展示与清理策略由历史模块继续处理。

Windows 实现依据 [ReplaceFileW 官方说明](https://learn.microsoft.com/windows/win32/api/winbase/nf-winbase-replacefilew)。1177 部分失败可能已把旧文件改名到备份；只有原路径缺失且备份内容匹配恢复摘要时，才使用 `MoveFileEx(flags=0)` 无覆盖恢复。其他文件占据目标、备份变化或恢复失败时停止并报告备份位置。重启识别已提交结果需要持久提交意图、备份存在、新版接收结果已移走及最终目标摘要匹配，不只比较目标摘要；尚未完成的覆盖必须重新确认，成功结果仅补登记。取消已开始的覆盖会提示保留文件，不自动回滚已有修改。

`FileDownloadService.acceptReplacementReceipt` 在最终路径基线保存后撤销原接收位置的完整检查点，并更新完成结果，避免基线失败后恢复出一个已不存在的接收副本。覆盖或恢复都会清除旧路径的内存检查结论。退出等待磁盘检查与准备，用户停留的确认弹窗不阻塞退出。路径探测和最终摘要检查仍不是原子条件交换，最后窗口内的并发修改可能进入备份，因此不自动删除备份；5.6 的原生文件身份限制仍未解决。
