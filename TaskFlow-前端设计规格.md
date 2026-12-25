# TaskFlow 前端设计规格（实现基准）

> 版本：v1.0 ｜ 状态：网页端 v21 + 移动端 v1 均已用户定稿
> 用途：本文件是后续实现 agent 的**唯一前端落地基准**。凡涉及页面结构、组件、配色、圆角、动效参数、交互语义，一律以本文件为准；产品功能边界与业务规则以 `TaskFlow-功能设计.md` 为准，技术栈以 `agent.md` 为准。
> 配套高保真原型（可直接打开对照像素与手感）：
> - 网页端：`TaskFlow-前端原型.html`
> - 移动端：`TaskFlow-移动端原型.html`
> 视觉风格：**Apple Liquid Glass（液体玻璃）**，全站统一，禁止自调近似色。

---

## 0. 实现总则（先读）

1. **像素与手感对齐原型**：原型是单文件原生 JS 演示，实现时按技术栈重写为组件，但**视觉令牌、布局尺寸、动效曲线/时长、交互语义必须 1:1 还原**。
2. **配色零偏差**：只允许使用第 1 节列出的苹果官方精确色值，不得自行调亮/调暗/改饱和度。历史上所有自调近似色均已被用户否决。
3. **动效三条铁律**：
   - 位移一律用 `translate3d` + `will-change:transform`（GPU 合成），**禁止逐帧改 height/top/left 做位移动画**。
   - 带 `fill:"forwards"` 的动画在 `onfinish` 里必须 `cancel()` 再清理样式，避免透明残留/跳变。
   - **推入/切页落地后不得重播内容淡入**（已可见内容归零再淡入会产生「闪一下」）。内容淡入只在「首次进入 / Tab 点按」时播。
4. **无障碍**：所有顺序淡入与标题滚动在 `prefers-reduced-motion: reduce` 下直接跳过，瞬时呈现。
5. **权限**：前端隐藏/置灰无权限按钮仅为体验，安全边界在后端（见功能设计 §2.2）。
6. **字体与图标**：字体走镜像 `https://miaoda.feishu.cn/fonts/css2?family=Inter:wght@400;500;600;700&family=Noto+Sans+SC:wght@400;500;700&display=swap`；Logo 用托管 URL，`onerror` 回退本地 `assets/taskflow-logo.jpg`。

---

## 1. 设计令牌（两端共用，CSS 变量原样落地）

### 1.1 苹果官方色板（强制，禁改）

| 语义 | 变量 | 亮色值 | 暗色变体（如需深色模式） |
|---|---|---|---|
| 主色/蓝 | `--primary` | `#007AFF` | `#0A84FF` |
| 成功/绿 | `--success` | `#34C759` | `#30D158` |
| 警告/橙 | `--warning` | `#FF9500` | `#FF9F0A` |
| 危险/红 | `--danger` | `#FF3B30` | `#FF453A` |
| 紫 | — | `#AF52DE` | `#BF5AF2` |
| 青 | — | `#32ADE6` | `#64D2FF` |
| 中性/灰 | `--info` | `#8E8E93` | — |
| 棕 | — | `#A2845E` | — |

文本与背景灰阶（苹果官网灰）：

| 变量 | 值 | 用途 |
|---|---|---|
| `--text-main` | `#1D1D1F` | 主标题/正文 |
| `--text-regular` | `#424245` | 常规文字/导航 |
| `--text-secondary` | `#6E6E73` | 次要说明 |
| `--text-placeholder` | `#86868B` | 占位/最弱 |
| 页面底色 | `#F5F5F7` | body / 屏幕底 |
| `--border` | `rgba(0,0,0,.08)` | 输入框边 |
| `--border-light` | `rgba(0,0,0,.06)` | 发丝分隔 |
| `--border-lighter` | `rgba(0,0,0,.05)` | 更弱分隔 |

> 主色浅底 `--primary-light: rgba(0,122,255,.12)`。标签/状态浅底统一用「主色 + 透明度」配方（见 §2）。

### 1.2 玻璃材质变量（原样复制）

```css
--noise: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='160' height='160'%3E%3Cfilter id='n'%3E%3CfeTurbulence type='fractalNoise' baseFrequency='0.9' numOctaves='2' stitchTiles='stitch'/%3E%3CfeColorMatrix type='saturate' values='0'/%3E%3C/filter%3E%3Crect width='160' height='160' filter='url(%23n)' opacity='0.05'/%3E%3C/svg%3E");
--glass:        var(--noise), linear-gradient(135deg, rgba(255,255,255,.82), rgba(255,255,255,.64));
--glass-strong: var(--noise), linear-gradient(135deg, rgba(255,255,255,.90), rgba(255,255,255,.74));
--glass-thin:   var(--noise), linear-gradient(rgba(255,255,255,.5), rgba(255,255,255,.5));
--glass-border: rgba(255,255,255,.7);
--blur: blur(28px) saturate(1.8);
--shadow:    0 8px 32px rgba(31,38,61,.09), inset 0 1px 0 rgba(255,255,255,.85);
--shadow-lg: 0 16px 48px rgba(31,38,61,.16), inset 0 1px 0 rgba(255,255,255,.9);
--ease: cubic-bezier(.32,.72,.35,1);   /* 主曲线：切页/推入/pill */
```

- 玻璃面板配方：`background:var(--glass); backdrop-filter:var(--blur); -webkit-backdrop-filter:var(--blur); border:1px solid var(--glass-border); box-shadow:var(--shadow);`
- `--noise` 是 5% 磨砂颗粒（feTurbulence），叠在玻璃渐变之上，**不可省略**，否则玻璃发「塑料」。
- 强调渐变按钮：`linear-gradient(180deg,#0A84FF,#007AFF)`，阴影 `0 6px 18px rgba(0,122,255,.35), inset 0 1px 0 rgba(255,255,255,.4)`。
- 头像渐变（160deg，亮→主）：蓝 `#0A84FF→#007AFF`、绿 `#30D158→#34C759`、橙 `#FF9F0A→#FF9500`、紫 `#BF5AF2→#AF52DE`、红 `#FF453A→#FF3B30`、青 `#64D2FF→#32ADE6`。

### 1.3 同心圆角体系（强制层级）

| 层级 | 圆角 | 应用 |
|---|---|---|
| 外框 | **28px** | 网页侧边栏 / 顶栏 / 任务详情抽屉 / 登录卡 |
| 容器 | **24px** | 看板列 / 项目卡（网页）/ 面板 / 移动 Tab Bar |
| 内容卡 | **16px** | 我的任务行 / 通知项 / 移动玻璃卡 / 移动项目卡 |
| 列内卡 | **14px** | 看板卡片 kcard（= 24 − 10 内边距，保持同心） |
| 输入框 | **12px** | input / textarea |
| 按钮/标签/ pill | **999px** | 全胶囊 |

> 规则：内层圆角 = 外层圆角 − 内外间距，保证同心圆弧。移动手机壳屏幕 46px、外壳 58px 属设备造型，单列。

### 1.4 字体

```css
font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", "PingFang SC", "Noto Sans SC", "Microsoft YaHei", sans-serif;
```
- 基准字号 14px；`-webkit-font-smoothing:antialiased`。
- 字重：标题 700、强调 600、常规 500、正文 400。大标题 letter-spacing 负值（−.3~−.5px）营造苹味。
- 图标：内联 SVG 线性图标，`stroke:currentColor; fill:none; stroke-width:1.7; stroke-linecap/linejoin:round`。网页 17px、移动 22px。

### 1.5 流动光斑背景（两端 body::before / 屏幕底）

固定定位 `inset:-20%`（移动屏幕 `inset:-30%`），多层 radial-gradient 彩色光斑（蓝 .15 / 紫 .11 / 红 .07 / 青 .12，中心绿 .05），`animation: drift 36s ease-in-out infinite alternate`，`will-change:transform`。光斑要**淡、推四角**，不得抢内容。

---

## 2. 通用组件规格

| 组件 | 关键规格 |
|---|---|
| **按钮 .btn** | 胶囊 999px，玻璃底，padding 8px 18px，hover 上浮 1px + 变主色，active `scale(.98)`。主按钮 `.btn-primary` 用强调渐变 + 白字。危险 `.btn-danger-plain` 红浅底，hover 实心红。文字按钮 `.btn-text` 无边框主色。 |
| **标签 .tag** | 12px/500，padding 4px 10px，胶囊。底色配方：蓝 `rgba(0,122,255,.12)`、绿 `rgba(52,199,89,.14)`、橙 `rgba(255,149,0,.15)`、红 `rgba(255,59,48,.13)`、灰 `rgba(142,142,147,.15)`，文字用对应主色。 |
| **头像 .avatar** | 圆形，昵称首字 + 渐变底色（§1.2），28px（网页）/26px（移动）/68px 大。叠放 `.avatar-stack` 左移 −8px、2px 白边。在线点 `.online-dot::after` 右下 8px 绿点白边。 |
| **输入 .input** | 圆角 12px，`rgba(255,255,255,.62)` 底，focus 主色边 + `0 0 0 3.5px rgba(0,122,255,.18)` 光环。 |
| **优先级 .prio** | 紧急 `#FF3B30`/700、高 `#FF3B30`、中 `#FF9500`、低 `#8E8E93`。 |
| **状态 pill .status-pill** | 待办灰 `sp-todo`、进行中蓝 `sp-doing`、已完成绿 `sp-done`，浅底主色字。 |
| **分段控件 .seg / .board-seg** | 灰底 `rgba(118,118,128,.13)` + 白边，胶囊，padding 3px。**白色高亮做成可滑动 pill**（绝对定位，`transition:transform .32s var(--ease), width .32s`），按钮透明、选中只改字重/字色。详见 §4.6 / §5.6。 |
| **进度条 .progress** | 高 5px，灰底，绿色渐变填充。 |
| **玻璃卡 .card / .glass-card** | 网页容器 24px / 移动内容卡 16px，玻璃配方。 |

---

## 3. 网页端 · 布局框架

- **悬浮玻璃侧边栏** `.sidenav`：`fixed; left:16px; top:16px; bottom:16px; width:224px(--nav-w)`，圆角 28px，玻璃。品牌区 padding 22px 24px 18px（**左上品牌留足白**）。导航项 14px/500，圆角 14px，选中主色/600。
- **导航高亮块** `.nav-indicator`：绝对定位滑块，`transition:transform .42s var(--ease), height .42s, opacity .2s`，随选中项 `translateY(offsetTop)` + `height=offsetHeight`（差分滑动，非瞬移）。`resize` 时重算。
- **悬浮顶栏** `.topbar`：`fixed; left:calc(224px + 32px); right:16px; top:16px; height:56px(--topbar-h)`，圆角 28px。含页面标题（16px/700）、搜索框（240px 胶囊）、通知铃铛（未读红 badge）、头像菜单。
- **主内容** `.main`：`margin-left:calc(224px + 32px); padding:calc(56px + 36px) 24px 40px 8px`。
- **防抖动**：`html{scrollbar-gutter:stable}`，避免滚动条出没导致顶栏宽度抖动。
- 导航分组标题 `.nav-section` 11px/600 大写灰；管理后台项仅系统管理员可见。

---

## 4. 网页端 · 路由、页面与动效

### 4.1 路由（hash）

- 入口 `#/login`；登录后 `#/my`。`go(v)` 写 `location.hash="#/"+v`，`hashchange` 触发 `render()`。
- 页面顺序数组（滚轮翻页依据）：
  `navOrder = ["my","projects","board","settings","notifications","ai","profile","admin"]`
- 标题映射 `titles`：my=我的任务、projects=项目、board=期末大作业·看板、settings=期末大作业·设置、notifications=通知中心、ai=AI 协作问答、profile=个人中心、admin=管理后台。
- 非法 hash 回退 `my`。`board` 与 `settings` 共用导航高亮（同属一个项目）。

### 4.2 页面清单与结构（对照功能设计 §3.1）

| 路由 | 页面 | 关键结构 |
|---|---|---|
| login | 登录/注册 | 410px 玻璃卡（圆角 28），Logo+标题，登录/注册表单切换，7 天免登录勾选 |
| my | 我的任务（默认首页） | 顶部「我负责的/我创建的」切换；分组：已逾期(红,展开)/今天到期(橙)/本周/以后·无截止(折叠)；行 `.task-row` 含标题、项目 chip、优先级、相对截止、子任务进度、评论数、**行内状态下拉**；底部「最近完成」 |
| projects | 项目列表 | 项目卡 `.proj-card`（名/负责人/成员头像≤5/进度条/我的未完成数）+ 新建卡 `.proj-new`；搜索；进行中/已归档切换 |
| board | 看板 | 三列 `.bcol`（列头名+数量），卡片 `.kcard`，列底「+添加任务」`.col-add`，已完成列「查看更早」`.col-more`；顶部工具栏 `.board-toolbar`（负责人/标签/优先级/截止筛选 + 搜索 + 在线头像） |
| settings | 项目设置 | Tab：基本信息/成员/标签/危险操作；面板 `.panel` |
| notifications | 通知中心 | Tab 全部/未读/@我的；通知项 `.notif-item`；全部已读 |
| ai | AI 协作问答 | 范围提示 `.ai-scope`、消息 `.ai-msg`、快捷 chips `.ai-chips`、输入 `.ai-input`（窄范围任务拆解，不自动附带项目私有数据） |
| profile | 个人中心 | 资料/修改密码面板 |
| admin | 管理后台 | 概览数字 `.stat-card` + Tab（用户管理/项目总览） |
| — | 任务详情 | **右侧抽屉** `.drawer`（圆角 28）+ 遮罩 `.drawer-mask`，不跳转、看板保持可见 |

### 4.3 切页动效（整页贯穿一屏）

`scrollSwitch(prev,next,dir,startPrev,startNext)`：
- 视口高 `visH = max(innerHeight − 108, 320)`；舞台 `#view-stage` 临时 `height=visH; overflow:hidden`。
- 旧页 `translate3d(0, pFrom, 0) → (0, −visH*dir, 0)`；新页 `(0, visH*dir, 0) → (0,0,0)`。**长页面也只贯穿一个视口高**，避免飞驰。
- 时长按剩余距离折算：`d = clamp(round(360*|Δ|/visH), 180, 360)`，曲线 `var(--ease)`，`fill:forwards`。
- **连切续滑**：若 `pending` 未结束，用 `getTy(el)`（`DOMMatrixReadOnly(transform).m42`）读当前位移作为起点，`finishPending()` 取消旧动画再续滑，绝不回到 0 重跳。
- 结束 `Promise.all([a1.finished,a2.finished]) → finishPending()`：cancel 动画 + 复原 position/width/willChange + 还原舞台高度。
- 方向 `dir`：目标在 navOrder 中索引 ≥ 旧页 → +1（向下切），否则 −1。

### 4.4 内容顺序淡入（苹果官网式）

`staggerIn(view,key)`：按 `staggerSel[key]` 选元素，过滤不可见，按「行（top/28 取整）→ 列（left）」排序，逐个 `opacity 0→1 + translate3d(0,22px→0)`，`duration:600, delay:min(i*65,1100), easing:cubic-bezier(0.22,0.61,0.36,1), fill:backwards`。切页前 `cancelStagger()`。`prefers-reduced-motion` 跳过。

各页选择器（原样）：
```
my:           .mytask-head, .group-head, .task-row
projects:     .mytask-head, .proj-card, .proj-new
board:        .board-head, .board-toolbar, .bcol-head, .kcard, .col-add, .col-more
settings:     .board-head, .settings-tabs, .panel
notifications:.mytask-head, .notif-item
ai:           .ai-scope, .ai-msg, .ai-chips, .ai-input
profile:      .panel
admin:        .stat-card, .settings-tabs, .card
```

### 4.5 顶栏标题滚动 + 抽屉

- **标题滚动** `setTitle(txt,dir)`：先 cancel 上一动画 + token 防竞态；滚出 `opacity1→0 + translateY(−10*dir)` 140ms ease-in forwards → onfinish 换文字 → 滚入 `translateY(10*dir)→0` 280ms。文字相同则不动。
- **抽屉** `openDrawer()`：遮罩 display block + `opacity 0→1` 400ms，`.drawer.open`（transform 滑入，GPU）；`closeDrawer()` 反向。**抽屉打开时滚轮只滚抽屉**。
- **撤销 toast** `.undo-toast`：移卡后显示「已移到 X · 撤销」，5s 自动隐藏。
- **行内状态下拉** `.task-row .status-select`：`click`/`mousedown` 均 `stopPropagation()`，防止冒泡误触整行「打开详情抽屉」。

### 4.6 滚轮交互语义（用户多轮锁定，强制）

`window.addEventListener("wheel", …, {passive:true})`：
1. 登录态（app-frame 隐藏）或**抽屉打开** → 不接管（抽屉内正常滚）。
2. **内容区内**（`#view-stage.contains(target)` 且无 pending）：能滚就滚——`dy>0` 且未到底、或 `dy<0` 且未到顶 → 清零累积、交给原生滚动；**滚不动（到边/不满一屏）才翻页**。
3. **内容区外** → 直接翻页。
4. **pending（切页动画进行中）** → 一律按翻页处理。
5. 累积阈值 **40**（低于 Windows 单格滚动量 100），**无冷却**；`wheelAcc` 200ms 无事件清零；超阈值按 navOrder 前/后一页 `go()`，边界拦截。
6. 到边判定容差 2px：`atTop = scrollY<=2`，`atBottom = innerHeight+scrollY >= scrollHeight−2`。

---

## 5. 移动端 · 壳、导航与页面

### 5.1 设备壳与屏幕

- 手机壳 `.phone`：414×872，`#111`，圆角 58px，padding 12px。
- 屏幕 `.screen`：圆角 46px，`overflow:hidden`，底 `#F5F5F7` + 四角氛围光斑（`::before`）。
- 灵动岛 `.island` 120×34 顶部居中；状态栏 `.statusbar` 高 54px；Home 条 `.home-bar` 底部。
- 视图 `.m-view`：`absolute inset:0; overflow-y:auto; padding:64px 16px 110px`，**自带不透明氛围底**（四角 radial-gradient + `#F5F5F7`），保证切页/推入全程遮蔽无叠影。`touch-action:pan-y`。

### 5.2 导航架构（栈式）

- `stack` 数组管理页面栈；Tab 页为栈底，详情/看板为推入页。
- **底部 Tab Bar** `.tabbar`：`absolute left:10 right:10 bottom:20 height:64`，圆角 24，玻璃 strong。四 Tab：`m-my`(我的任务) / `m-projects`(项目) / `m-notifications`(通知,未读红点) / `m-profile`(我的)。选中主色，active `scale(.94)`。
- Tab 顺序：`tabOrder = ["m-my","m-projects","m-notifications","m-profile"]`。
- **推入页** `.m-view.pushed`：`padding-top:0; padding-bottom:44px; box-shadow:-14px 0 36px rgba(20,24,40,.22)`（前缘投影）。内部 `.has-navbar{padding-top:112px}` 给固定导航栏让位（导航栏 `top:54 height:46`，底 100，内容 112 → 12px 净距）。**推入页 padding-top 必须为 0**，否则与 has-navbar 叠加产生顶部大空白。

### 5.3 页面清单（对照功能设计 §3.2）

| id | 页面 | 说明 |
|---|---|---|
| m-login | 登录/注册 | 居中玻璃表单 |
| m-my | 我的任务 | 分组（逾期红/今天橙/本周/以后折叠），任务卡 `.m-task` 可左右滑改状态，顶部「我负责的/我创建的」分段 |
| m-projects | 项目 | 项目卡 `.proj-card`（进度条/成员头像），点按 push 看板 |
| m-board | 项目看板 | 三段式固定布局（§5.6），分段切列 + 卡片滑改状态 + 右上筛选抽屉 |
| m-task | 任务详情 | 独立页（push），标题/状态分段/负责人/截止/优先级/子任务/评论；状态按钮改状态 |
| m-notifications | 通知 | 通知项 `.notif-item`，未读红点 |
| m-profile | 我的 | 资料/修改密码/服务器地址(开发)/退出登录，菜单组 `.menu-group` |

### 5.4 推入 / 返回动效

- `push(id)`：新页 `translateX(100%→0)`，旧页 `translateX(0→−22%) + brightness(1→.92)`，**340ms** `var(--ease)` forwards。`onfinish`：cancel 两动画 + 移除旧页 active + 清 zIndex；**若目标是 m-board 则 `movePill(curCol)`**。**不重播 stagger**。
- `pop()`：反向，**320ms**。新页（下层）`−22%→0 + brightness.92→1`，旧页 `0→100%`。
- `openTask()` = `push("m-task")`。
- `goTab(id,dir)`（点按 Tab）：`stack=[id]; show(id)`，方向滑入 `opacity.4→1 + translateX(dir*56→0)` **280ms** + `stagger`。

### 5.5 内容淡入

`stagger(view)`：选 `.group-head,.swipe-wrap,.proj-card,.notif-item,.d-sec,.seg,.board-seg,.profile-head,.menu-group,.big-title,.d-title-edit`，过滤可见，`opacity0→1 + translate3d(0,16px→0)`，`duration:480, delay:min(i*45,700), fill:backwards`。`prefers-reduced-motion` 跳过。**仅 Tab 点按/首进播放，推入落地不播**。

### 5.6 看板（m-board）三段式 + 切列动效

**固定布局**（标准 iOS：顶导航固定 / 中间滚动 / 底栏固定）：
```css
#m-board{overflow:hidden; padding:0;}
#m-board .has-navbar{position:absolute; top:0; left:0; right:0; bottom:66px; overflow-y:auto; padding:112px 16px 18px;}
.quick-add{position:absolute; left:0; right:0; bottom:0; height:66px; z-index:55; 玻璃strong; border-top:1px solid rgba(0,0,0,.06);}
```
- 顶部 `.navbar`（返回「项目」+ 标题 + 右上筛选按钮）固定。
- 中部 `.board-seg`（待办/进行中/已完成 + 数量）+ 提示 + `#board-list`（`.swipe-wrap` 包 `.kcard`）独立滚动。
- **底部快速添加栏固定**：输入框（回车创建，负责人默认自己，可连续添加）+ 圆形「＋」按钮。`quickAdd()` 新建卡淡入 380ms。

**切列动效** `switchCol(col)`：
- 白色 pill `movePill(col)`：`width=按钮offsetWidth; transform=translateX(按钮offsetLeft)`，`transition .32s var(--ease)`（滑动非瞬移）。
- 内容 directional 滑动：旧列 `translateX(0→−dir*48) + opacity1→0` **150ms ease-in** → onfinish 切换 display → 新列 `translateX(dir*48→0) + opacity0→1` **230ms var(--ease)**。`dir` 按 cols 索引差。
- 卡片间距统一：`.swipe-wrap{margin-bottom:12px}` + `.swipe-wrap .kcard{margin-bottom:0}`（消除双重边距）。

### 5.7 手势分区（强制，两套手势按起点区分）

**A. 页面级左右划** `bindPageSwipe(view,onSwipe)`（空白处起手）：
- 起手排除 `.swipeable, button, input, textarea, select, .seg, .board-seg, .navbar, .quick-add, .f-chip`。
- 方向锁定：位移 >10px 时判 `horiz = |mx|>|my|`；横向拖动阻力 `dx*0.3` 跟手。
- 松手：`|dx|>70` 触发 `onSwipe(dir, dx*0.3)`；否则回弹 `transform .3s`。
- **Tab 互切** `swipeTab` → `swipeTransition(from,to,dir,startOffset)`：**连续翻页**——旧页从当前拖拽位移续滑到 `−dir*屏宽`，新页从 `dir*屏宽→0`，**300ms** `var(--ease)`，`pagerBusy` 防重入。旧页顺向滑出 + 新页整幅滑入，一气呵成。
- **看板列互切**：`bindPageSwipe(m-board)` → `switchCol`（返回 false，视图回弹，内容走 §5.6 滑动）。

**B. 卡片左右滑改状态** `bindSwipe(el)`（卡片上起手）：
- 方向锁定阈值 8px；`moved` 标记（>8px）+ capture 阶段 click `stopPropagation/preventDefault`，**防拖后误触进详情**。
- 状态序 `order=["todo","doing","done"]`；**左滑=下一状态，右滑=上一状态**；到边界阻力 `dx*0.25`。
- 滑动露出底层动作条 `.swipe-action.next`(蓝,右对齐)/`.prev`(绿,左对齐)，透明度随 `|dx|/90` 渐显。
- 松手阈值 **90px**：达标改状态 + `paintStatus` + toast「已移到 X · 撤销」（**5s 可撤销** `undoMove`）；跨列时卡片 260ms 滑出隐藏 + `updateCounts`。未达标回弹。
- 点卡片（无 moved）= `openTask()` 进详情。

### 5.8 筛选抽屉 / 详情状态 / toast

- 筛选：右上按钮 `openFilter()` → 遮罩 + `.filter-panel.open`（右侧 280px，`right:-290→0`，`transition .34s var(--ease)`，blur40 saturate1.9）；`.f-chip` 点按 toggle。
- 详情状态分段 `setTaskStatus(btn,s)`：切换选中 + toast。
- toast `.m-toast`：普通 2.2s、带撤销 5s。

---

## 6. 业务交互映射（实现时对照功能设计）

| 交互 | 规格落点 | 功能设计依据 |
|---|---|---|
| 改状态可撤销 | 网页 undo-toast 5s / 移动 toast 5s | §4.5 |
| 拖到已完成子任务未勾完 | 弹确认「还有 N 项未完成，仍然完成？」 | §4.5 |
| 已完成列折叠 | 默认近 14 天 + 「查看更早」 | §4.5 |
| 行内改状态防误触 | stopPropagation（网页）/ moved 标记（移动） | §4.2/§4.5 |
| 实时高亮 | 他人改的卡片闪烁 1s + 角标「张三 刚刚」；在线头像 | §4.5/§6 |
| 编辑冲突 | 后保存方提示「张三刚刚修改」，刷新但保留未保存输入 | §4.6 |
| 详情字段失焦自动保存 | 无独立保存按钮 | §4.6 |
| 通知未读 | 铃铛/Tab 红点，>99 显示 99+，点击跳转标已读 | §4.8 |
| 权限置灰 | 无权限拖动禁止光标 + 提示；按钮隐藏/置灰 | §2.2/§4.5 |
| 删除二次确认 | 删任务/移除成员/删项目输名确认 | §4.3/§4.4/§4.6 |

> 实时事件（TASK_MOVED / COMMENT_ADDED / PRESENCE 等）走 `/ws` JSON，先持久化后广播；前端按事件刷新对应卡片/详情/在线头像。详见功能设计 §6 与 `TaskFlow-API-v1与数据库基线.md`。

---

## 7. 实现注意事项（踩坑清单）

1. **推入页必须不透明**：`.m-view` 自带氛围底，否则推入时与下层叠影。
2. **动画 cancel 防闪/防残留**：forwards 动画 onfinish 必 cancel；标题滚动用 token 防竞态；通知项/任务行/卡片/项目卡的 `transition` 只收窄到 `box-shadow,border-color`，**不要写全属性 transition**（会截胡 WAAPI 取消时的透明度跳变，产生乱淡出）。
3. **推入落地不重播 stagger**（移动 push / 网页切页落地同理），否则「闪一下」。
4. **滚轮阈值 40 < 系统单格 100，无冷却**；连切用 getTy 续滑。
5. **长页面切页只贯穿一个视口高**（visH），不要按整页高度算时长。
6. **看板顶部间距**：pushed padding-top=0 + has-navbar 112，勿双重叠加。
7. **同心圆角**：内层 = 外层 − 间距（kcard 14 = 列 24 − 10）。
8. **配色零偏差**：只用 §1 官方色，禁自调。
9. **GPU 位移**：translate3d + will-change，禁逐帧改 height。
10. **字体镜像 + Logo onerror 回退**；`scrollbar-gutter:stable` 防顶栏抖。
11. **prefers-reduced-motion** 下跳过淡入/标题滚动。
12. 网页用 Vue3 + Vue Router + Pinia + Element Plus + Vite 重写，但**覆盖 Element Plus 默认主题为本文令牌**（圆角/主色/玻璃），保持与原型一致；移动用 uni-app Vue3，手势用 `@touchstart/move/end` 或 movable 还原阈值与阻力。

---

## 8. 验收清单（逐条对照原型）

- [ ] 全站配色与 §1 完全一致，无自调色；玻璃含 5% 磨砂颗粒。
- [ ] 圆角层级符合 §1.3 同心体系。
- [ ] 网页：滚轮区内能滚就滚、滚不动翻页、区外直接翻页、抽屉只滚抽屉；阈值 40 无冷却；连切续滑无回跳。
- [ ] 网页：切页整页贯穿一屏、长页不飞驰；内容上→下左→右顺序淡入；导航高亮差分滑动；标题随方向滚动无消失。
- [ ] 网页：任务详情右抽屉不跳转；行内状态下拉不误触开抽屉；移卡撤销 5s。
- [ ] 移动：推入 340/返回 320 无叠影无落地闪；Tab 左右划连续翻页 300ms 衔接。
- [ ] 移动：看板白色 pill 滑动切列 + 内容 directional 滑动；底部添加栏固定；卡片左进右退阈值 90、撤销 5s、拖后不误触。
- [ ] 移动：空白处左右划切 Tab/切列，卡片上左右划改状态，两套手势按起点区分。
- [ ] 两端 `prefers-reduced-motion` 降级正确。
- [ ] 功能映射 §6 全部落地，权限置灰、二次确认、实时高亮、冲突提示齐全。

---

## 9. 页面布局详解（逐页像素级排布）

> 本节给出每个页面/模块的**元素顺序、尺寸、间距、对齐**，数值取自原型实测 CSS。实现时按此排布；未注明单位的数字均为 px。玻璃配方统一见 §1.2。

### 9.1 网页端

**登录/注册 `#view-login`**
- 整屏 flex 居中。卡片 `.login-card` 宽 **410**，padding **44 40**，圆角 **28**，玻璃 strong + shadow-lg，顶部 30% 高白色高光渐变。
- 顺序：Logo 行（img 40×40 圆角 12 + h1「TaskFlow」25/700，居中，mb8）→ 副标题 13 灰 mb30 → 表单。
- 登录表单：用户名 field → 密码 field（field mb18，label 13/500 mb7，input 全宽）→ login-row（左「7 天免登录」勾选 / 右「失败 5 次锁定」12 灰，mb22）→ 登录按钮（全宽胶囊 padding12 15/600）→ 切换注册 13 mt20 → 底部提示 12 mt16。
- 注册表单：用户名/昵称/密码/确认密码 4 field → 注册并登录 → 返回登录。

**我的任务 `#view-my`**
- 头 `.mytask-head`：flex gap14 mb18 = 分段「我负责的/我创建的」+ 灰字「跨项目汇总·未完成 N」+ 「＋新建任务」主按钮（margin-left:auto）。
- 分组 `.group` mb16；组头 `.group-head` flex gap8 padding8/6 14/600 = 色点 8 + 组名 + 计数 pill `.cnt`（12 灰白底）+ 箭头（ml auto）。逾期组头红 `#FF3B30`、今天组头橙 `#FF9500`。
- 任务行 `.task-row`：flex gap12，玻璃圆角 **16**，padding **13 18**，mb **9**，hover 上浮 1.5。元素左→右：
  1. 标题 `.t-title` 14/500 flex1 单行省略；
  2. 项目 chip `.proj-chip`（色点+项目名，12 白底胶囊 padding4/11）；
  3. 优先级 `.prio`；
  4. 元信息 `.t-meta` gap12 12 灰（相对截止[逾期红/临期橙] + ☑进度 + 💬评论数）；
  5. 行内状态下拉 `.status-select`（胶囊 12，**click/mousedown stopPropagation**）。
- 「以后/无截止」「最近完成」组默认折叠（group-body display:none，点组头展开并逐行淡入 55ms）；最近完成行 opacity.65 + 标题删除线 + 已完成绿标签。

**项目列表 `#view-projects`**
- 头：分段「进行中/已归档」+ 搜索框 200 + 「＋新建项目」（ml auto）。
- 网格 `.proj-grid`：`grid auto-fill minmax(300,1fr)` gap **18**。
- 项目卡 `.proj-card`：玻璃圆角 **24** padding **22**，hover 上浮 3 + shadow-lg。内部：h3（色点 10 + 项目名 16/700，mb7）→ 描述 13 灰 mb14（高 18 截断）→ 负责人 12 灰 mb12 → 成员头像叠放（≤5）→ 进度条 `.progress` 高 6 绿渐变（margin10/7）→ 底行 `.p-foot`（左「已完成 X/Y」/ 右橙标签「我的未完成 N」）。
- 新建卡 `.proj-new`：虚线边 1.5 圆角 24，min-height **190**，居中「＋」30 + 文案。

**看板 `#view-board`**
- 头 `.board-head` flex gap14 mb14 wrap：h2（色点 12 + 项目名 19/700）+ Tab 分段「看板/统计(P1)/设置」+ 在线 `.presence`（ml auto，「正在查看」+ 在线头像叠放 + 「N 人在线」）。
- 工具栏 `.board-toolbar`：玻璃圆角 **16** padding **10 14** mb16 wrap = 筛选按钮 `.filter-btn`（只看我的[选中蓝渐变]/负责人▾/标签▾/优先级▾/截止▾）+ 「已筛选·清除」橙 12 + 搜索 200（ml auto）。
- 三列 `.board-cols`：`grid repeat(3,1fr)` gap **16** align-start。
- 列 `.bcol`：玻璃 thin 圆角 **24** padding **10** min-height **420**。列头 `.bcol-head` 14/700（色点[待办灰/进行中蓝/已完成绿] + 列名 + 计数 pill）padding4/6/12。
- 卡片 `.kcard`：玻璃 strong 圆角 **14** padding **13 15** mb **10**，hover 上浮 2。内部：
  1. `.k-tags` mb8 wrap（标签若干 + 优先级 ml auto）；
  2. `.k-title` 14/600 两行截断 mb10；
  3. `.k-meta` gap10 12 灰（☑进度[全完成绿] + 💬 + 📅截止[逾期红/临期橙] + 头像叠放 ml auto，≤3 其余 +N）；
  4. 实时角标 `.just-now`「张三 刚刚移动」蓝 pill（他人修改时）；`.flash` 高亮动画 1.2s（蓝环→常态）。
- 列底 `.col-add`「＋添加任务」（全宽左对齐 13）；已完成列另有 `.col-more`「查看更早（近 14 天）」。
- 底部说明 12 灰 + 撤销演示按钮。撤销条 `.undo-toast` fixed bottom **34** 居中，深色玻璃胶囊。

**项目设置 `#view-settings`**
- 头 h2「项目名·设置」+ Tab「看板/设置」。
- 设置 Tab `.settings-tabs`（基本信息/成员/标签/危险操作[红]）。
- 面板 `.panel`：玻璃圆角 24 padding **26** max-width **780**。h3 15/700 mb18；表单行 `.form-row`（label 宽 **90** + input max **320**，mb16）；项目颜色 `.color-dots` 6 色圆点 26（选中描边+放大 1.08）；分隔 `.hr` margin24。
- 成员行 `.member-row`（头像+昵称+@用户名+角色 pill[ml auto]+操作按钮）；添加成员输入 280 + 添加 + 邀请链接(P1)。
- 标签区：标签 pill + 新建标签。危险区 `.danger-zone` 红浅底圆角 16 padding18（归档行 / 删除行[需输项目名]，虚线分隔）。

**通知中心 `#view-notifications`**
- 头：Tab `.notif-tabs`（全部/未读 N/@我的 N，选中蓝渐变胶囊）+ 「全部已读」（ml auto）。
- 通知项 `.notif-item`：玻璃圆角 **16** padding **14 18** mb **9**，flex gap12 align-start。元素：未读点 `.n-dot` 8 红（已读透明）→ 头像 → 正文 `.n-body` flex1 13/1.6（加粗人名 + 文案 + 项目名 12 灰）→ 时间 `.n-time` 12 灰。未读项左边框 3 主色。底部说明 12。

**AI 协作问答 `#view-ai`**
- 容器 `.ai-wrap` max-width **820** 居中，flex 纵向，高 `calc(100vh − 56 − 80)`。
- 范围提示 `.ai-scope` 橙浅底圆角 14 padding10/15 mb14。
- 消息区 `.ai-msgs` flex1 滚动；消息 `.ai-msg` gap10 mb18，气泡 max78% 圆角 20 padding13/17 13/1.7：bot 玻璃 strong 左上圆角 6；me 蓝渐变白字右对齐右上圆角 6。
- 快捷 chips `.ai-chips`（玻璃胶囊 12）→ 输入 `.ai-input`（胶囊输入 flex1 + 发送主按钮）。

**个人中心 `#view-profile`**
- 面板 `.panel` max780：h3「个人资料」→ 头像行（avatar-lg **68** + 昵称 16/700 + @用户名说明 12）→ 昵称表单行（input + 保存）→ hr → h3「修改密码」（旧/新/确认 3 行 + 确认修改 + 提示「其他设备失效」）→ hr → 退出登录危险按钮。

**管理后台 `#view-admin`**
- 概览 `.admin-stats` grid3 gap16 mb20：统计卡 `.stat-card` padding22 居中（数字 30/700 蓝渐变字 + 标签 13 灰）。
- Tab「用户管理/项目总览(只读)」→ 卡 padding20（搜索 260 + 搜索按钮 → 表格 `.table`：用户名/昵称/注册时间/最近登录/参与项目/状态 pill/操作[重置密码+停用/启用]，行 hover 白底）→ 说明 12。

**任务详情抽屉 `.drawer`**
- fixed top **10** right **10** bottom **10** 宽 **524**，圆角 **28**，blur40 saturate1.9，shadow −12 0 48；初始 `translateX(100%+24)`，`.open` 归零，`.46s var(--ease)`。遮罩 `.drawer-mask` 全屏 rgba(20,24,38,.28)+blur3。
- 头 `.drawer-head` padding22/24/14 下边框：标题 `.d-title` 17/700 flex1 + 操作 `.d-ops`（🔗复制 / ⋯更多 / ✕关闭，icon-btn 胶囊）。
- 体 `.drawer-body` flex1 滚动 padding18/24/24：
  - 提示 12 灰 mb14（失焦自动保存/冲突保留输入）；
  - 字段 `.d-field` flex mb14（label 宽 **76** 灰 + val flex1）：状态[下拉]/负责人[头像叠放+＋+「2/5 仅限成员」]/截止时间[红标签]/优先级/标签[+＋]/描述[13/1.7 链接主色]；
  - 子任务 `.d-sec-title` 14/700（「2/5·最多 20·拖动排序」）+ `.check-item`（勾选 16 + 文字，完成删除线灰）+ `.check-add`；
  - 评论 `.d-sec-title` + `.comment`（头像 + c-body：c-head 人名 13/时间 12 + c-text 气泡圆角 16 左上 5 + c-ops 回复/编辑/删除）+ `.comment-input`（头像 + textarea 高 66 圆角 16）+ 发送右对齐。
- 脚 `.drawer-foot` 上边框 padding12/24 12 灰（创建人/时间 + 最后修改 + 更多操作说明）。

### 9.2 移动端

**登录 `#m-login`**：居中 `.login-box`，Logo 56 圆角 15 → h1 26/700 → 副标题 13 → 输入框（mb12，全宽圆角 12）→ 免登录行 12 → 主按钮全宽胶囊 padding13 16/600 → 切换注册。

**我的任务 `#m-my`**
- 大标题 `.big-title` 30/700（margin6/2/14）→ 分段「我负责的/我创建的」→ 手势提示 11。
- 分组：组头 `.group-head` 13/700（色点+组名+计数 pill）；逾期红/今天橙。
- 任务卡 `.swipe-wrap` mb **12** 圆角 16 overflow hidden，底层左右动作条（next 蓝右对齐 / prev 绿左对齐 / done-act 绿）+ 卡 `.m-task` 玻璃 strong 圆角 **16** padding **13 15** gap7：
  - `.t-top`：标题 15/600 flex1 + 优先级；
  - `.t-meta` 11.5 灰：项目 chip + 相对截止[逾期红/临期橙] + ☑进度 + 💬 + 状态 pill（ml auto）。
- 底部提示「以后/无截止 N · 最近完成 N（点击展开）」。

**项目 `#m-projects`**：大标题 flex1 + 右上扫码按钮(P1) → 分段「进行中/已归档」→ 项目卡 `.proj-card` 玻璃圆角 16 padding **17** mb12（h3 16/700 色点 10 + 描述 12[含负责人] + 头像叠放 + 进度条高 5 + 底行 11.5）→ 提示「仅查看成员，管理用网页端」。

**看板 `#m-board`**（三段式，见 §5.6 CSS）
- 顶导航固定：返回「项目」+ 标题 + 右上筛选。
- 滚动区（bottom66，padding112/16/18）：分段 `.board-seg`（滑动白 pill + 待办/进行中/已完成 + 数量）→ 提示 → `#board-list`。
- 卡片 `.swipe-wrap` mb12 + `.kcard` 玻璃 strong 圆角 **14** padding **13 15**：`.k-tags` mb7（标签 + 优先级 ml auto）→ `.k-title` 14.5/600 两行截断 mb8 → `.k-meta` 11.5（☑[全完成绿] + 💬 + 截止 + 头像叠放 ml auto / 待指派灰标签）。
- 底部固定快速添加栏 66：胶囊输入 flex1 + 圆形「＋」44。

**任务详情 `#m-task`**（推入独立页）
- 顶导航：返回「看板」+「任务详情」+ ⋯。
- 内容（has-navbar padding112）：标题 `.d-title-edit` 19/700 mb12 → 状态分段 `#task-status-seg`（待办/进行中/已完成）→ 多个玻璃卡 `.d-sec` 圆角 16 padding **15 16** mb12：
  - 字段卡：`.d-field` flex space-between padding9/0 下边框（label 13 灰 + val + › chev）：负责人[头像+2/5+›]/截止时间[红标签+›]/优先级[+›]/标签[仅查看]；
  - 描述卡（h4 13/700 + 正文 13/1.65）；
  - 子任务卡（h4「子任务·2/5」+ check-item 勾选 18）；
  - 评论卡（h4 + comment 气泡圆角 14 左上 4 + comment-input 胶囊 + 发送）；
  - 脚注 `.d-foot` 11 居中（创建/修改 + 「可编辑：标题/截止/优先级/负责人」）。

**通知 `#m-notifications`**：大标题「通知」→ 分段「全部/未读 N/@我的 N」→ 通知项 `.notif-item` 玻璃圆角 16 padding **13 15** mb9（未读点 7 红 + 头像 26 + 正文 13/1.55 + 时间 11；未读左边框 3 主色）→ 提示「顶部横幅·30 天清理」。

**我的 `#m-profile`**：大标题「我的」→ 头部卡 `.profile-head`（avatar-lg **64** + 昵称 19/700 + @说明 12）→ 菜单组 `.menu-group` 玻璃圆角 16（菜单行 `.menu-row` padding14/16 15px：彩色图标 28 圆角 8 + 文字 + ›/值；个人资料/修改密码/服务器地址[开发]）→ 独立危险组「退出登录」红居中 → 版本脚注 11。

**筛选抽屉 `.filter-panel`**：右侧宽 **280**，blur40，padding70/20/30，`right:-290→0` `.34s`；分组 h4 13/700 + 筛选 chip `.f-chip`（选中蓝渐变）：只看我的/待指派/负责人/标签/优先级/截止 → 完成主按钮 → 提示「本地保存」。

**底部 Tab Bar `.tabbar`**：left10 right10 bottom20 高 **64** 圆角 **24** 玻璃 strong；4 项均分，每项纵向（图标 22 + 文字 10.5），选中主色，通知项右上红 badge；active scale.94。

**Toast `.m-toast`**：bottom **100** 水平居中，深色玻璃胶囊 rgba(28,28,30,.82)+blur24，13 白字，撤销链接蓝 `#0A84FF`；show 时上浮归位。

---

> 本规格由已定稿原型逆向整理，参数均取自原型实测代码。实现中如发现原型与功能设计冲突，以用户最新决定 → `status.md` → 功能设计为序裁决，并回报后再改。