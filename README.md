# SFCookie — 顺丰速运 APP CK (sessionId) 捕获插件

一个 iOS 注入插件（Theos Tweak，纯 Objective-C runtime swizzling）。注入「顺丰速运」APP 后，
界面出现一个可拖动的红色 **SF 悬浮球**：
点悬浮球打开面板 → 点「**开始获取**」进入监听 → 去「我的 → 积分/去签到」触发请求 →
捕获到的完整 CK 串（`sessionId=…; _login_mobile_=…; _login_user_id_=…`）显示在独立的 **「已获取 CK」框** 里（右上角「**复制**」按钮一键复制），
**运行日志** 只记录过程信息（开始监听、捕获提示等）。

- 注入目标：顺丰速运（bundle id `com.sf-express.waybillcn`）
- 适用环境：**TrollStore + TrollFools 注入**（免越狱）；越狱设备装 deb 也可用
- 不依赖 MobileSubstrate / ElleKit 运行时（纯 ObjC runtime hook，TrollStore 环境直接能跑）
- 纯本地：不联网、不上传，只读自己账号的请求

## 文件说明

| 文件 | 作用 |
| --- | --- |
| `SFCookie.m` | 主源码：hook 网络请求 + 悬浮球面板（开始获取 / 运行日志 / 复制按钮） |
| `SFCookie.plist` | 注入过滤（只注入 bundle id `com.sf-express.waybillcn`） |
| `Makefile` / `control` | Theos 打包配置 |
| `.github/workflows/build.yml` | GitHub Actions 云编译（自动出包） |

## 已编译好的成品（直接用，不用自己编译）

本目录已附带交叉编译好的产物（arm64 · iOS 15 及以上 · Mach-O dylib · ad-hoc 签名，已校验文件头；iOS 14 不支持）：

- `SFCookie.dylib` —— TrollFools 注入用（arm64 单架构，arm64e 设备向下兼容可加载）
- `com.sfck.sfcookie_1.0.0_iphoneos-arm.deb` —— 标准 deb 包（TrollFools 也支持导入 deb 提取 dylib）

**直接跳到「二、安装（TrollStore + TrollFools）」**。想从源码重编再看下面的「一、构建」。

## 一、构建（GitHub Actions 云编译）

1. 在 GitHub 新建一个**空仓库**（例如 `sfcookie-tweak`，公开/私有都行）
2. 把本目录所有文件推到仓库，**注意 `.github/workflows/build.yml` 也要在**
   - 网页方式：仓库页 → `Add file` → `Upload files` → 把本目录里的文件/文件夹整个拖进去 → `Commit changes`
   - 或 git 命令行：

     ```bash
     cd sfcookie-tweak
     git init && git add -A && git commit -m "init"
     git remote add origin https://github.com/<你的用户名>/sfcookie-tweak.git
     git push -u origin HEAD
     ```
3. 打开仓库的 **Actions** 标签页 → 等 `Build SFCookie` 跑完（约 3–6 分钟）
4. 点进本次运行 → 页面底部 **Artifacts** → 下载 `SFCookie.zip` → 解压得到：
   - `SFCookie.dylib` —— TrollFools 注入用
   - `com.sfck.sfcookie_1.0.0_iphoneos-arm.deb` —— 备用（越狱设备可装）

## 二、安装（TrollStore + TrollFools）

1. 手机已装 **TrollStore**；用 TrollStore 安装 **TrollFools**
   （TrollFools 的 GitHub Releases 下载 `.tipa`，在 TrollStore 里打开安装）
2. 把 `SFCookie.dylib` 传到手机（隔空投送 / 微信文件传输 → 存到「文件」App）
3. 打开 **TrollFools** → 应用列表里点「顺丰速运」→ **注入** → 选择 `SFCookie.dylib`（或 .deb）
4. 打开顺丰 APP（若闪退见下方排查）→ 界面上会出现一个红色 **CK 悬浮球**（可拖动）
5. 点悬浮球 → 面板里点 **「开始获取」**（状态变为「监听中…」，CK 框清空为等待态）
6. 点击顺丰页面上的 **「积分 / 去签到 / 会员中心」** 入口（H5 加载即触发捕获）
7. 捕获成功后 `sessionId=...` 显示在 **「已获取 CK」独立框** 里 → 点框右上角 **「复制」** 按钮（运行日志同步记录提示）
8. 打开 CK 管家（`npm run dev` 后 http://localhost:9520）→ 顺丰 CK 管理 → 添加 CK → 粘贴保存

## 捕获原理（以真机抓包为准）

顺丰 APP 的 `sessionId` 来自内嵌 H5（**WKWebView**）的 Cookie：
- 43 条发往 `mcs-mimp-web.sf-express.com` 的请求都带 `Cookie: sessionId=…; _login_mobile_=…; _login_user_id_=…`
- Cookie 由服务端 `Set-Cookie` 下发（全 `HttpOnly`，JS `document.cookie` 读不到）
- WKWebView 的请求不走 `NSURLSession`，Cookie 也不在 `NSHTTPCookieStorage`

所以主截取途径是**读取 WebView 的 Cookie 存储**：
- 手动点「开始获取」后**不立即出 ck**（清空 CK 框进入等待，无任何轮询）；之后两种触发时机：
  - 点击顺丰 H5 入口（积分 / 去签到 / 会员中心…）：hook `WKWebView -loadRequest:`，
    加载 `sf-express.com` 域页面时立即调 `WKWebsiteDataStore.httpCookieStore getAllCookies:`
    （default / nonPersistent / 界面 WKWebView 实例的 dataStore 都查）
  - WebView Cookie 变化：`WKHTTPCookieStoreObserver` 的 `cookiesDidChangeInCookieStore:` 事件回调
- 查询结果筛出 `sf-express.com` 域的 `sessionId` / `_login_mobile_` / `_login_user_id_`
  拼成与抓包一致的整串（键名匹配大小写不敏感；`sessionId` 缺失时用同值的 `JSESSIONID` 兜底）；
  捕获到一条立即自动停止监听（armed=NO）
- 同时保留 `NSURLSession` `dataTaskWithRequest:` 系列与 `NSMutableURLRequest setValue:forHTTPHeaderField:`
  的 hook（覆盖原生请求路径）
- 只有点了「开始获取」才会记录（监听状态）；捕获到一条后自动停止监听，再抓一次重新点「开始获取」
- 悬浮球/面板挂在独立的 overlay `UIWindow` 上（层级 Normal+1000）；根视图是 `SFPassthroughView`，
  只有球/面板接收触摸，其余区域的触摸全部透传给 APP（不影响 APP 自身操作）
- 悬浮球可拖动，松手自动贴边（按屏幕中线靠左/靠右吸附）；初始位置在右侧贴边

## 排查

| 现象 | 处理 |
| --- | --- |
| 没有悬浮球 | 强杀顺丰重开；用 Console.app 看日志是否有 `[SFCookie] loaded` 与 `overlay window created` |
| 点了「开始获取」CK 框没出现内容 | 确认状态是「监听中…」；确保顺丰 APP 已登录，进 H5 页「我的 → 积分/去签到」触发一次请求（cookie 变化后事件回调会自动捕获） |
| 注入后顺丰闪退 | TrollFools 里移除注入即恢复；说明该版本 app 可能检测注入 |
| CK 能拿到但过期 | 正常，顺丰 sessionId 通常 1–2 天过期，重进「积分」页再抓一次即可 |

## 卸载

TrollFools → 顺丰速运 → 移除注入 → 杀掉顺丰 APP 重开。

## 声明

仅供个人学习研究使用：只处理你自己账号、你自己设备上的登录凭据，不联网、不上传任何数据。
请遵守顺丰速运用户协议，不要高频请求。
