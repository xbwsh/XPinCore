# XPinCore

[v0.0.10](https://github.com/xbwsh/XPinCore/releases/tag/v0.0.10) 配套 [XPinPerfTest v0.0.16](https://github.com/xbwsh/XPinPerfTest/releases/tag/v0.0.16) 和 [XPinChargeTest v0.0.11](https://github.com/xbwsh/XPinChargeTest/releases/tag/v0.0.11)。两款应用都内置核心库，使用时无需单独安装。

鸿蒙连接由 `HarmonyClient` 统一核对设备身份、选择无线地址和管理本应用建立的 HDC 通道。查找可以更新已有设备的地址，连接仍由用户手动发起。只有明确确认 USB 转无线时才允许尝试切换调试端口。`HarmonyBatteryObservation` 保留设备采样时间，延迟到达的电量按实测时间排列。缺失、过期或身份不符的数据不会当作新读数。

历史版本 [v0.0.9](https://github.com/xbwsh/XPinCore/releases/tag/v0.0.9) 配套 [XPinPerfTest v0.0.15](https://github.com/xbwsh/XPinPerfTest/releases/tag/v0.0.15) 和 [XPinChargeTest v0.0.10](https://github.com/xbwsh/XPinChargeTest/releases/tag/v0.0.10)。

历史版本 [v0.0.8](https://github.com/xbwsh/XPinCore/releases/tag/v0.0.8) 配套 [XPinPerfTest v0.0.14](https://github.com/xbwsh/XPinPerfTest/releases/tag/v0.0.14) 和 [XPinChargeTest v0.0.9](https://github.com/xbwsh/XPinChargeTest/releases/tag/v0.0.9)。

历史版本 [v0.0.7](https://github.com/xbwsh/XPinCore/releases/tag/v0.0.7) 配套 [XPinPerfTest v0.0.13](https://github.com/xbwsh/XPinPerfTest/releases/tag/v0.0.13) 和 [XPinChargeTest v0.0.8](https://github.com/xbwsh/XPinChargeTest/releases/tag/v0.0.8)，包含共享调试服务启动器、支持指定 HDC 路径的设备发现接口、连接状态协调和采样质量组件。

历史版本 v0.0.6 配套 [XPinChargeTest v0.0.7](https://github.com/xbwsh/XPinChargeTest/releases/tag/v0.0.7) 和 [XPinPerfTest v0.0.12](https://github.com/xbwsh/XPinPerfTest/releases/tag/v0.0.12)。

为 XPin PerfTest 和 XPin ChargeTest 提供 macOS 13+ 公共组件。Swift Package 使用静态链接。Rust 的 Bonjour 源码由两个原生助手分别编译。无需部署共享进程。

## 后台测试和设备发现

CaptureBackground 管理测试期间的窗口隐藏、菜单栏和退出清理。DebugDiscovery 根据本机 USB 调试接口及已有服务决定是否启动 ADB 或 HDC。DiscoveryTasks 在退出前取消当前应用的扫描，保留共享服务。

`ConnectionHistory.sidebarCandidates` 按平台和完整设备标识合并侧栏卡片，保留原始通道供连接和采集使用。只有地址匹配时，历史卡片显示「待核实」，连接前仍需验证身份。手动查找通过 `devices --list-only --models` 在现有 usbmuxd 通道读取 ProductType，机型名称来自 macOS 本机的型号表。后台轮询仍使用轻量列表。

## 本地分析

`AnalysisWorkspace` 管理只读记录快照、可取消的导入队列、多设备选择与用时区间。应用将各自的原始记录转换为 `AnalysisRun`，核心库不访问应用的历史数据库，也不启动采集。旧客户端可以继续使用双标签侧栏。

`AnalysisImport` 读取 CSV、TSV 和 XLSX。工作簿通过系统 unzip 读取指定 XML 成员，按行解析。支持 XPin 精简版和详细版性能报告、逐帧 CSV、旧版电量和 POWER-Z 明细。无需 Excel、Node.js 或服务器。

`AnalysisSummary` 使用真实时间戳和选区内的原始样本，图表为性能而精简的点集不参与统计。空缺和实测零分别处理。整机放电与 USB 输入分开，独立测试不会拼接。运行 `./spm.sh test` 可验证时间跳变、采样段、百分比格式、逐帧 Low、充电节点、功率积分与导入取消。两款客户端的 `./scripts/test.sh` 还会验证本地记录和导出回读。

性能分析使用 `.cpu` 表示整机 CPU，`.appCPU` 表示应用 CPU。每瓦帧率只在选区内实测点或连续段有交集时计算，刷新虚线不算连续采样。充电 CSV 按 USB 端口和采样段分别判断连续性，导入旧表时会提示含混的采样间隔。

## C200 Pro 热像

`ThermalSession` 管理每场测试选用的测温框和采集状态。性能、充电和独立上位机复用本机布局，可同时读取一台 InfiRay C200 Pro。首次启用时需允许相机访问。每帧保留完整温度矩阵和各框统计，分析时可以沿原有测试曲线回看热像。使用和验证方法见 [热像采集与回放](Integration/C200Pro/README.md)。

## 开发分支与正式分支

XPinCore、XPinPerfTest、XPinChargeTest 平时在 `dev` 上开发和验证。GitHub 和 Gitee 的默认分支保留为 `main`。只有明确要求正式发布时才把已验证的改动合入 `main`。用户通过 GitHub 或 Gitee 的正式 Release 更新，推送分支不会发布应用。

将三个仓库放到同一父目录。首次使用或 `xpin.sh` 更新后，在 XPinCore 的 `dev` 分支运行 `./xpin.sh setup`。它将命令复制到本机的 `XPinCore/.git/xpin`，在三个仓库分别设置本地 Git 别名，不改动全局配置。此后可在任一仓库运行下列命令。

| 命令 | 作用 |
| --- | --- |
| `git xpin status` | 查看三个分支、提交、未提交状态及本机应用的渠道和版本 |
| `git xpin main` | 一起切到本地正式分支，已安装的应用保持不变 |
| `git xpin dev` | 一起切回开发分支 |
| `git xpin install` | 从三个本地 `dev` 工作区构建并安装性能版和充电版 |
| `git xpin preview perf` / `git xpin preview charge` | 离线核验本地 `main` 标签对应的发布文件并打开 DMG，供临时试用 |
| `git xpin sync` | 检查三个工作区和远端，只将已提交的 `dev` 同步到 `origin` 和 `gitee`，然后核对提交号 |

切换不会拉取、合并、发布或自动暂存。待切换的仓库有未提交文件时先停止，出现中途失败会尝试恢复已切换的仓库。仅切换单个仓库时可用 `git switch dev` 或 `git switch main`，构建时请核对核心库兼容性。普通 `git push` 仍按仓库原有配置工作。双端同步不强推，网络中断后请核对远端并重试。

临时试用需要对应客户端的 `dist/` 中有原版 DMG、ZIP、摘要与签名四个文件。先结束测试并退出同名应用，再从磁盘映像打开正式版。两个版本沿用同一应用标识和本机记录，请避免同时运行。试用后退出并弹出磁盘映像，再从「应用程序」打开开发版。

正式构建、打包和发布检查客户端的 `main` 分支及干净工作区。核心库需要干净的正式标签，与 `VERSION` 一致。打包还会核对客户端和核心库提交号，发布标签必须指向当前客户端的 `main`。发布脚本不改动已安装的开发版。发布完成后运行 `git xpin dev` 回到日常开发。

## 本地开发

三个分支都在 `dev` 时运行 `./update-dev.sh` 依次构建并安装两款开发版。只更新一款时，在对应应用仓库运行 `./scripts/build-app.sh --sync-dev`。这两种方式均保留已有的 `dist/` 产物，通过 `install-dev.swift` 将校验过的应用同步到 `/Applications`。仅替换标识匹配的开发版。命令遇错停止，已成功安装的应用保留。运行中的应用不会被强制退出，结束测试后重新打开即可。无参数的正式版构建不会安装。需要先单独验证时用 `./scripts/build-app.sh --local-dev`，签名后的开发版保存在本项目的 `.build/Local.noindex/`，已安装的应用和发布产物保持不变。

在「应用程序」中显示为 `XPin PerfTest.app` 和 `XPin ChargeTest.app`。首次安装前请退出旧版，安装器会迁移原来连写的文件名。如果新旧两份同时存在，安装器会保留两份并提示处理。更新 ZIP 内的目录、可执行文件和历史记录路径继续使用原名。独立热像上位机可用 `./Integration/C200Pro/build-host.sh --dev` 安装到 `/Applications/XPin Thermal.app`。

同级放置 XPinCore、XPinPerfTest、XPinChargeTest 三个目录。应用的 scripts/build-app.sh 和 scripts/test.sh 通过 link.sh 使用独立的 SwiftPM 构建目录。Xcode 工程引用同级本地包。spm.sh 在混装旧版私有接口的 Command Line Tools 上使用工具链自带的公开接口，不修改系统文件。

- 在公共库运行 `./Integration/branches.sh`，使用临时仓库验证分支往返、未提交保护、中途失败回退、双端同步和正式发布检查。
- 在公共库运行 `./spm.sh test` 检查地址解析、锁冲突及冷启动。使用 `XPIN_TEST_LAUNCHD=1 ./spm.sh test` 可在 macOS 图形登录会话中额外验证临时模拟服务的启动和清理，不访问手机。
- 运行 bash Integration/lan.sh，在本机以两个独立进程通过真实 Bonjour 测试随机标识的并发采集、独占保护、心跳与停止释放。需要本地网络权限，不访问手机。
- 运行 ./Integration/test.sh。两个独立进程分别链接对应应用的连接代码，以模拟 ADB 和 HDC 轮流验证退出隔离。不会连接手机。
- 在两个应用分别运行 ./scripts/test.sh 和 ./scripts/build-app.sh --dev。应用版本、更新签名及发布流程各自独立。当前使用同级源码，修改后需分别重建才能生效。

构建时在签名前运行 `bash ../XPinCore/version-resource.sh "$app"`，将核心标签和短提交号写入应用的 `Contents/Resources/XPinCoreVersion.plist`。标签之后的提交或存在本地修改时显示 `-dev`，本地修改另作标记。目标版本由 VERSION 指定，仅在对应标签且工作区干净时显示正式版本。没有 Git 元数据时提交号显示「未知」，版本标为开发版。版本弹窗和诊断报告均读取该资源，无需在用户电脑上运行 Git。

## 所有权与数据边界

- WirelessHistoryStore 在同一用户的 `~/Library/Application Support/XPinCore/wireless-v1.json` 中保存已验证的 USB 和无线设备。仅使用过 USB 的设备地址为空，再次插线会保留已有无线地址。按平台和设备标识去重，持锁合并变更并原子替换文件。配对码、断开状态、活动连接和测试数据不共享。断开只对当前应用生效，忘记设备对两边生效。
- AndroidLink 和 WirelessPeer 负责重连时的地址选择和身份校验。查找不会批量连接，历史重连不会重启手机调试服务。LinkPicker、HistoryCard 和连接按钮由两个应用共用。
- 每个 WirelessADBServer 只持有自身实例创建的进程与私有套接字。调用 ADB 命令行前仍须通过 SharedADBCheck.validate 严格核对版本。XPin PerfTest 用 SharedADBCheck.direct 获取协议 39 或 41 的 SharedADBHost，直接查询设备、读取 shell、传输专用文件和访问设备缓存。该接口不会授予在共享端口调用命令行客户端的权限。
- CapturePresence 通过 Bonjour 的 _xpin-cap._udp 在 local. 域内发布每次采集的随机会话标识、带会话盐的设备标识摘要、测试类型、协议版本和心跳序号。只做状态发现，不接受远程操作。每 5 秒更新，接收端按本地时钟在 18 秒后清除失联状态。采集停止或暂停时撤下服务。发现结果未经身份认证，不能用作授权或跨机强一致锁。未收到消息不代表一定空闲。
- DeviceLease 独占操作先读取局域网状态快照。启动头两秒、检测明确不可用或匹配到其他采集时，不重启手机调试服务或移除 HDC 通道。并行读取无需等待状态检测。
- DeviceLease 使用当前用户目录内的文件锁，按设备身份和无线主机区分。多个读者可以共存，切换调试模式、移除自建 HDC 通道需要独占访问。对方使用时保留 HDC 通道，不追踪或强制结束其他进程。进程退出时系统释放锁，锁文件不保存设备标识明文。旧版及第三方应用不参与本协议。
- 应用自行注入 UpdateConfiguration。各自持有公钥、仓库地址、镜像策略、更新目录、独立安装助手及应用标识校验。请勿在公共库加入私钥。
- 共享外观、按钮和状态切换效果。采样时钟、逐帧计算、充电判定、会话数据库和导出均归对应应用管理。

代码提取自 XPinPerfTest 和 XPinChargeTest。许可证见 LICENSE（GPL-3.0-only）。
