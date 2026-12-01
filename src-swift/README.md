# 个人工作台 · SwiftUI 原生版（v0.6.8）

纯 SwiftUI 原生界面，**零 HTML / CSS / JS**。界面图标全部由 `Path` 矢量绘制；
唯一的外部素材是设备头像（OpenMoji SVG，构建期取回、随包离线）。

## 交付物

- `dist/个人工作台.app`（ad-hoc 签名，x86_64，Intel Mac 双击运行）
- `dist/个人工作台_0.6.8_x64.dmg`（含 Applications 拖拽链接）
- 安装到本机：`bash scripts/build_swift_app.sh release --install` → 替换 `/Applications` 旧版并去 quarantine

## 核心特性

- **微信式三栏**：左功能栏 / 中会话列表 / 右聊天窗，私聊 + 局域网群；分隔条可拖拽调宽。
- **macOS 26 视觉**：运行时探测 `NSGlassEffectView` 使用原生 Liquid Glass（旧系统回退 `NSVisualEffectView`）；
  隐藏标题栏 + 全高侧边栏 + 三栏分层底色；跟随浅色/深色/强调色/降低透明度设置。
- **矢量图标**：`Icons.swift` 中 30+ 图标全部为贝塞尔路径，随尺寸自适应缩放。
- **设备独立头像**：`device_id` 经 FNV-1a 哈希稳定映射到 25 枚 OpenMoji 头像之一；群聊用矢量标记。
- **设备信息对齐展示**：设置页标签定宽、值等宽可选中复制，展示设备 ID / 名称 / 局域网地址 / 端口 / 版本。
- **启动即联网**：打开 App 自动拉起内嵌 Rust server → 自动注册 mDNS `_workbench._tcp.local.` → 监听 `127.0.0.1:8787` + LAN IP。
- **键盘优先**：`↵` 发送、`⌃↵` 换行、`⌘1–⌘4` 切页、`⌃⌘E` 系统表情面板。
- **表情面板**：6 分类 + 最近使用，点击在光标处插入。
- **离线可读**：天气/黄历先读本地缓存立即上屏，再后台刷新；设置页可一键清除缓存。
- **聊天附件**：图片自动压到 1 MB 内直接内嵌发送；文件走 10 MB 上限（超出提示改用「文件快传」）；气泡内可直接下载。
- **消息加密**：设置页开启后正文用 AES-256-GCM（口令派生密钥）加密，密文前缀 `ENC1:`，两端口令一致才可解密。
- **通知三层**：系统通知（点按跳会话）+ 应用内浮条（前台非当前会话）+ Dock 角标未读数。
- **备忘录**：两列瀑布流便签，本地 `memos.json` 落盘，支持置顶/编辑/删除。
- **文件快传**：收件箱支持列表 / 图标双视图，可逐项删除（服务端 `DELETE /api/files/{id}`）。
- **天气精确到县**：内置 3,237 条行政区划离线索引（`assets/china-places.json`），「换地区」搜区县名即可，落到 `省·市·区县`。
- **古诗句库**：100 句名句随机作会话列表副标题。
- **待办归档**：完成的待办自动进「已归档」折叠区，可恢复 / 删除 / 清空。
- **小程序可排序**：宫格与列表双视图，管理面板可拖动排序、眼睛控制显隐、一键恢复默认。
- **内置阅读器 / 看图器**：只在聊天、文件快传里点文件时弹出——点聊天里的文本气泡直接进阅读器（编码自动探测 UTF-8/GB18030/UTF-16、字号行距可调），点图片气泡进看图器（捏合缩放、双击放大、拖拽平移、方向键翻页、缩略条）。小程序里不再有阅读器/看图入口。
- **天气位置**：会话列表里天气胶囊在「聊天」标题右侧、诗句上方；聊天区标题不再挂天气；小程序里的天气页已移除。
- **日期 + 黄历**：诗句下方显示当天日期，点开浮窗给农历、干支、节气、宜忌、冲煞，按天落盘缓存（小程序里的「黄历宜忌」页已删除，入口只保留在日期徽章上）。
- **待办日历**：待办上方 `‹ 年月 ›` 可切月/年，当天有未完成待办的日期**红字 + 红点**；点某天即筛选列表，未完成可归档。进页面先用内存快照渲染（启动时预热），不会先闪一下空白再出数据。
- **订阅（深色内容流 · 登录会话 · 本地缓存 · 独立阅读器）**：粘作者主页/分享链接 → 关注 → 抓作品 → 网格聚合，支持 **B 站 / 抖音 / 小红书 / 酷安**。界面按抖音网页版的内容流重排：2×2 平台卡（登录状态 + 作者/作品数）、作者列表、底部缓存条，右栏是频道胶囊（全部 / 四家，带条数）+ 16:9 大封面卡片（播放量、时长、两行标题、@作者·时间）。点卡片进阅读器：视频 `AVPlayerLayer`、图集缩放翻页、文字排版。
- **订阅登录**：小红书 / 抖音在应用内网页登录，`WKHTTPCookieStoreObserver` 自动捕获会话并落盘，抓取时共享同一存储；B 站走**扫码**（本地生成二维码，不占 WebView），酷安走**独立**网页面板（与前三家完全隔离）。日志明确区分「已登录 / 未登录 / 受限」，不靠 cookie 数量猜（小红书访客也有 `web_session`，按页面 `user_id` 探测；酷安登录页会给访客种 `SESSID`，改手动确认）。
- **订阅主题**：跟随系统外观——浅色白底、深色沉浸底；文字全部按 `Color.primary` 分级，不再写死深色。
- **B 站播放器**：DASH 画质菜单（同 qn 优先 avc1）、`AVMutableComposition` 合成音视频轨、静音 + 音量滑杆、倍速、无边框全屏（Esc 退出）、播不出来自动退回 mp4 线路。
- **统一阅读器 + 外部源（v0.6.8）**：所有平台（含新加入的 `.external` 外部源）共用同一条阅读器链路 —— `FeedReaderOverlay → FeedReaderSheet → FeedReaderModel.resolve → FeedMediaPlan` 通用路由（直链视频 / 图集 / 文字 / 外链自动分流），新平台接入只需产出 `FeedItem`。订阅页新增「导入源」（RSS 图标）：JSON 文件或粘贴导入，同名源重复导入 = 整组替换；源编写规范与组件调用说明见 `docs/外部订阅源规范.md`。验收钩子 `--import-source=<路径>`。
- **视频控制栏悬浮化（v0.6.8）**：控制栏（进度条 / 音量 / 倍速 / 画质 / 全屏）改为**悬浮覆盖**在画面上（底部渐变遮罩 + `onDark` 白色控件，参考腾讯视频 / 优酷），显隐只动画遮罩，播放区始终占满媒体高度，不挤压不改变画面；媒体卡高度不再预留控制条。
- **展示尺寸随分辨率 / DPI（v0.6.8）**：`standardBox` 按主屏可视区（0.68×0.74）与 `backingScaleFactor`（1x 屏 ×0.9）计算标准框，再与主窗口取交。
- **AI 设置右栏化（v0.6.8）**：AI 配置面板从悬浮弹窗改为**通讯录右侧栏展示**（`store.aiEditing` 驱动）；聊天页「AI 设置」按钮跳转通讯录打开；「+」只造**草稿**（`beginAICreation`），点「保存并加入通讯录」才写库，取消即丢弃 —— 未保存不出现半成品条目。
- **会话置顶 / 删除（v0.6.8）**：会话列表（群聊 / 私聊 / AI）右键「置顶 / 取消置顶」「删除会话」；置顶持久化并排序最前；删除二次确认，AI 会话删除只清聊天记录不删 AI 本体。
- **图标修复（v0.6.8）**：SVG 图标栅格化从 24pt 提到 128pt（大图缩小，任何显示尺寸都锐利）；酷安弃用手绘 K，改用**官方 logo 位图**（绿底白丝带「圆环连 V」，base64 内嵌随包离线）+ 圆角裁切。
- **小红书头像（v0.6.8）**：资料页头像提取补 `userInfo.imageb` 字段并加 DOM 兜底（`sns-avatar` CDN 特征），http 升 https。
- **多 AI 助手（v0.6.7）**：AI 从单个配置升级为多 AI（`ai.profiles`，旧 `ai.config` 首次启动自动迁移）。通讯录右上角改成「+」：点击即建一条 AI 并打开设置面板，可添加任意多个 AI，全部保存在通讯录「智能」分组；**单击** AI 条目打开设置、**双击**打开聊天（`exclusively` 手势，双击优先）。每个 AI 有独立会话（`ai:<profileId>`）、独立头像配色与聊天记录，聊天列表里直接出现各 AI 的会话条目，条目 hover 提示「单击设置 · 双击聊天」。配置项：名称 / API 地址 / Key / 模型 / 系统提示词，测试连接走 `/models` 不耗 tokens，Key 只存本机。
- **阅读器媒体自适应（v0.6.7）**：阅读器卡片不再是固定 1020×660，而是按媒体真实宽高比计算卡片尺寸（未知比例时保持默认版式，比例已知后收紧；极端长图/全景限制在 0.62–3.4 区间内）。视频额外预留控件条高度，横屏 16:9 与竖屏 9:16 都完整呈现不裁切；酷安帖子走单栏阅读版式（正文可读宽度优先）。
- **登录入口收进设置页（v0.6.7）**：订阅页不再放登录面板入口（平台卡点击即按平台筛选，右键保留刷新/验证等操作），登录/换号/退出统一收进 设置 → 内容与账号，每行平台展示登录状态徽标 + 重新登录 / 退出按钮。
- **酷安帖子排版对齐官网（v0.6.7）**：点开酷安帖子先抓详情页（标题 / 作者头像与等级 / 日期 / 设备 / 正文段落 / 整组图片 / 点赞），按官网单栏 ~660px 版式渲染：作者头部 → 大标题 → 段落正文 → 通栏原图（点图看大图可缩放）→ 互动统计行 → 底部「复制链接 / 原文 / 评论」条，视觉层级与 coolapk.com 一致。
- **阅读器 v0.6.6**：视频按原片宽高比留位（读 AVTrack naturalSize，竖屏/横屏/方形都不裁不变形）；点视频区可隐藏/唤回控制栏，播放中 4 秒无操作自动收起。抖音按 aweme_type 识别图集/实况（不再当播不动的视频），单视频直链解析前注入登录 cookie 并识别验证码页。小红书笔记走本地震读器：拦截笔记详情接口拿整组图片与视频直链，AVPlayer/图集直出（网页兜底仅登录后最后手段）。订阅平台图标换成真实品牌字形（simple-icons CC0：B站/小红书/抖音，酷安手绘 K），SVG 经 NSImage 矢量渲染。
- **AI 助手（v0.6.6）**：通讯录右上角「AI 设置」接入任意 OpenAI 兼容服务（默认 DeepSeek），配置地址/Key/模型/人设提示词，可一键测试连接（/models 不耗 tokens）；通讯录新增「AI 助手」会话，聊天流式回复（SSE），记录本地保存最近 200 条，会话右上角同样有设置入口。
- **阅读器浮层（v0.6.5）**：作品阅读器改成主窗口内的浮层卡片（不再用 AppKit sheet），尺寸按窗口实时算，四家共用同一套顶栏与「关闭」按钮（Esc 同效）。视频区控件条固定占位：可拖动进度条、音量、倍速、画质、全屏，窗口缩到最小也不裁切；小红书笔记页默认只显示内容（隐藏评论 / 点赞 / 收藏 / 输入条），可在底部切回完整页面。
- **酷安只读精选**：不再有登录入口，内置「酷安编辑精选」作者，抓 `coolapk.com/editorChoice` 的 20 条（标题 / 作者 / 日期 / 设备 / 正文 / 多图 / 点赞）。
- **抖音风控自救**：撞上「验证码中间页」时，订阅页提示条把「重试」换成「去验证」，开可见窗口滑一次即可恢复；抓取前会把登录 cookie 灌进离屏 WebView。
- **不再弹「未设定用来打开 URL」**：`WebScheme` 拦掉平台页面自己跳的 App scheme（`snssdk1128://` 等）。
- **单实例单窗口**：重复启动只激活已有窗口，不会叠出第二个；离屏 WebView 的宿主窗口不进窗口菜单 / 调度中心。
- **设置分类**：一级页只留外观开关，其余按功能进 6 个二级页（内容与账号 / 聊天 / 安全与隐私 / 定位与天气 / 数据与存储 / 本机与关于）。
- **订阅缓存**：作品清单与封面图落盘到 `Application Support/cn.workbench.swift/feeds/`，12 小时内新鲜、3 天后过期；抓取失败保留旧条目并标「显示缓存」，封面走「内存 → 磁盘 → 网络」三级，断网也有图。界面显示「缓存 68 条 · 139 MB · 4 天前」，可一键清理（不动天气黄历）。
- **资源监控（固定卡片高度）**：CPU / GPU / 内存 / 磁盘每秒采样，环形进度 + 磁盘读写速率（IOBlockStorageDriver 差值）+ 近 90 秒带坐标轴曲线（CPU/内存双线 + 磁盘读写面积图）+ 各组件温度（AppleSMC，机型不暴露时降级为热压力状态）。

## 首次运行（ad-hoc 签名）

如果 macOS 提示"无法打开，因为来自身份不明的开发者"：

```bash
xattr -cr "/Applications/个人工作台.app"
```

## 自行编译

```bash
bash scripts/build_swift_app.sh                 # debug
bash scripts/build_swift_app.sh release         # release
bash scripts/build_swift_app.sh release --install   # 并安装到 /Applications
```

前置：Swift 6.1.2（Xcode 命令行工具）+ Rust stable（cargo 在 `~/.cargo/bin`）。
注意：本环境 SwiftPM 需 `--disable-sandbox`，脚本已内置。

## 目录结构

```
src-swift/
  Package.swift
  Sources/WorkbenchApp/
    WorkbenchApp.swift      # @main 入口、窗口样式、菜单快捷键
    Theme.swift             # 尺寸/颜色令牌、卡片样式、开发期启动参数
    Glass.swift             # NSGlassEffectView / NSVisualEffectView 玻璃层 + 窗口外观
    Avatars.swift           # 头像素材库 + 设备头像视图
    Icons.swift             # 全矢量图标
    Models.swift            # 协议镜像模型（对应 Rust protocol crate）
    APIClient.swift         # HTTP + tus 上传 + SHA-256
    WebSocketClient.swift   # WS 帧分发 + 重连
    BackendService.swift    # Rust server 进程生命周期
    Store.swift             # 全局状态
    CacheStore.swift        # 本地磁盘缓存（天气/黄历）
    MessageInput.swift      # NSTextView 输入框（回车发送 / Ctrl+回车换行）
    EmojiPicker.swift       # 表情面板
    Attachments.swift       # 选文件/存文件面板 + 10 MB 校验 + 图片压缩
    MessageCrypto.swift     # AES-256-GCM 加解密（ENC1: 前缀）
    Notifications.swift     # 系统通知 + 通知点击跳转
    MemoStore.swift         # 备忘录本地存储
    Poetry.swift            # 首页副标题随机古诗词
    ContentView.swift       # 三栏容器 + 功能栏 + 列表 + 前台浮条
    DetailView.swift        # 聊天窗 + 消息气泡（文本/图片/文件）+ 通讯录详情
    MiniApps.swift          # 四个小程序页（待办/文件快传/备忘录/资源监控）+ 待办内存快照
    TodoCalendar.swift      # 待办上方的年月日历（标红日期 + 筛选）
    ChatHeader.swift        # 会话列表头部（天气胶囊/诗句/日期徽章）与黄历浮窗
    MiniLayout.swift        # 小程序排序 / 显隐 / 列表视图偏好
    PlaceIndex.swift        # 离线行政区划索引（精确到区县）
    Viewers.swift           # 内置文本阅读器 + 图片查看器
    Feeds.swift             # 订阅模型 + 仓库层（四平台 / 关注 / 抓取调度 / 缓存状态）
    FeedsBilibili.swift     # B 站：wbi 搜索 + 空间投稿 + playurl 直链 + card 资料
    FeedsViews.swift        # 订阅页：平台卡、作者列表、频道胶囊、16:9 卡片网格
    FeedCache.swift         # 订阅本地缓存：作品清单 + 封面图 + 新鲜度/体积统计
    PlatformLogin.swift     # 四平台登录：具名 WebView 存储、cookie 判定、B 站扫码
    LoginViews.swift        # 登录面板：网页登录 / B 站二维码 / 平台登录徽标
    FeedReader.swift        # 独立阅读器：视频 / 图集 / 文字按 media 动态切换
    DouyinWeb.swift         # 抖音抓取：离屏 WKWebView 借页面签名，拦作品接口响应
    SocialWeb.swift         # 小红书（SSR+DOM）与酷安（567 风控降级）抓取
    ResourceMonitor.swift   # CPU/GPU/内存/磁盘采样、读写速率、SMC 温度与图表
    SettingsView.swift      # 设置页（身份 / 显示 / 定位与天气 / 作者订阅 / 聊天 / 通知 / 备份 / 加密 / 缓存 / 关于）
```

## 开发期调试参数

仅用于逐页截图验收，生产不设置即为默认行为：

```bash
./dist/个人工作台.app/Contents/MacOS/个人工作台 --tab=settings
./dist/个人工作台.app/Contents/MacOS/个人工作台 --tab=mini --mini=monitor
./dist/个人工作台.app/Contents/MacOS/个人工作台 --win=1240x920      # 指定初始窗口尺寸
./dist/个人工作台.app/Contents/MacOS/个人工作台 --open-text=/tmp/a.txt   # 打开内置阅读器
./dist/个人工作台.app/Contents/MacOS/个人工作台 --open-image=/tmp/a.png  # 打开内置看图器
./dist/个人工作台.app/Contents/MacOS/个人工作台 --place-picker      # 天气页展开「换地区」
./dist/个人工作台.app/Contents/MacOS/个人工作台 --mini-manage       # 展开小程序管理面板
./dist/个人工作台.app/Contents/MacOS/个人工作台 --archive-open      # 展开待办归档区
./dist/个人工作台.app/Contents/MacOS/个人工作台 --place-test=西湖区   # 打印离线索引命中结果
./dist/个人工作台.app/Contents/MacOS/个人工作台 --reader-follow=bilibili:946974      # 关注并抓作品，打印条数
./dist/个人工作台.app/Contents/MacOS/个人工作台 --reader-follow=douyin:<短链或主页>
./dist/个人工作台.app/Contents/MacOS/个人工作台 --reader-follow=xiaohongshu:<xhslink 或主页>
./dist/个人工作台.app/Contents/MacOS/个人工作台 --reader-follow=coolapk:2274701
./dist/个人工作台.app/Contents/MacOS/个人工作台 --reader-test=<bilibili|douyin|xiaohongshu|coolapk>  # 直接打开该平台第一条作品的阅读器（核对浮层布局）
./dist/个人工作台.app/Contents/MacOS/个人工作台 --ai-test=<问题>       # 打开 AI 会话发一句话（需先用 defaults write 写入 ai.config）
./dist/个人工作台.app/Contents/MacOS/个人工作台 --xhs-test=<xhslink 或主页>  # 小红书：抓主页 + 笔记，打日志
./dist/个人工作台.app/Contents/MacOS/个人工作台 --coolapk-test=<UID 或主页>  # 酷安：抓昵称，标注风控
./dist/个人工作台.app/Contents/MacOS/个人工作台 --douyin-test=<短链>   # 抖音：解析 sec_uid + 抓作品，打日志
./dist/个人工作台.app/Contents/MacOS/个人工作台 --douyin-follow=<短链> # 抖音：直接关注并落到网格
./dist/个人工作台.app/Contents/MacOS/个人工作台 --emoji              # 启动即展开表情面板
./dist/个人工作台.app/Contents/MacOS/个人工作台 --clear-cache        # 清空缓存并在日志报告释放体积
```

> 环境变量等价写法：`WB_TAB=mini WB_MINI=todo`（带连字符的钩子只能走命令行参数）。
> 注：macOS 26 上 `open --args` 传参不可靠，验收请直接调用 `.app/Contents/MacOS/` 里的二进制。

后端代码位于 `src-tauri/src/`，无界面入口为 `src-tauri/src/bin/server.rs`。
契约见 `docs/api-contract.md`（v1.1 冻结）；第三方素材署名见 `docs/THIRD_PARTY_LICENSES.md`。
