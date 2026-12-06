# 用 cloudflared 临时隧道安全地把本机网页分享给同学

> 目标：不改项目代码、不买域名、不配企业 IdP，只用 `cloudflared` 一条命令，
> 让**指定邮箱的人**才能打开你电脑上的页面。
>
> 适用版本：本文所有现象在 `cloudflared 2026.12.0` 上实测。该参数属于较新的"受保护快速隧道"能力，
> 旧版本可能没有，先按 §0 检查再继续。

---

## 0. 先确认你的 cloudflared 支持这个功能

```powershell
cloudflared --version
cloudflared tunnel --help | Select-String "allowed-mail"
```

期望看到：

```
--allowed-mail value    Email addresses or wildcard domains allowed to access a protected Quick Tunnel.
```

看不到这一行 = 版本太旧，换新版再继续。本文所有现象都在 `2026.12.0` 上实测过。

---

## 1. 两种场景，先分清

| | 静态页面（纯 HTML/CSS/JS） | 带后端服务（本项目 FastAPI） |
|---|---|---|
| 本地起什么 | `python -m http.server` / `npx serve` | `uvicorn app.main:app` |
| 隧道指向 | `http://127.0.0.1:8080` | `http://127.0.0.1:8000` |
| 风险面 | 只泄露文件内容，能力=只读 | **接口全权限**：能查、能改、能删 |
| 谁适合 | 一次性的演示页、静态报表 | 演示交互功能（如本项目的提取/导入） |
| 邮箱闸门 | 够用 | 必要但不充分，还要加"数据隔离"（见 §4） |

---

## 2. 静态页面：最短命令

### 2.1 在**只含演示文件**的目录起静态服务

```powershell
cd D:\demo\page            # 只放要给人看的东西
python -m http.server 8080 --bind 127.0.0.1
```

* `--bind 127.0.0.1` 很关键：只监听回环地址，局域网里的其他人扫不到这个端口；
* **不要**在 `C:\Users\你` 这类目录起服务，`http.server` 会列目录，等于把整台机器的文件树挂出去。

### 2.2 开受保护的隧道

```powershell
cloudflared tunnel --url http://127.0.0.1:8080 --allowed-mail classmate@qq.com --no-autoupdate
```

多人就重复写，或用逗号：

```powershell
cloudflared tunnel --url http://127.0.0.1:8080 `
  --allowed-mail classmate@qq.com,teacher@example.edu.cn
```

整班同学用同一个学校域名，可以用通配（按官方帮助，支持通配域）：

```powershell
cloudflared tunnel --url http://127.0.0.1:8080 --allowed-mail "*@sdnu.edu.cn"
```

> 通配等于"这个域下任意邮箱都能进"，只在学校域可信时用。

### 2.3 把链接发给同学

隧道启动后会打印（实测）：

```
|  Your protected quick Tunnel has been created! Visit it at:
|  https://atmosphere-chem-coleman-advance.trycloudflare.com
|  Authentication: One-Time PIN (using Cloudflare Access)
|  Allowed recipients: 1 address
```

同学打开链接 → 跳到 Cloudflare 的登录页（标题 `Sign in ・ Cloudflare Access`，一个邮箱输入框 + `Send`）
→ 填**你允许的那个邮箱** → 收一次性验证码 → 填进去 → 才能看到页面。

**更好的选择**：如果只是"给人看一份静态页面"，其实不必开隧道。
丢到 GitHub Pages / Cloudflare Pages，零成本、不占用你电脑、关机也能看，安全性天然更高。
隧道只在你需要"现场演示、随时改随时看"时才划算。

---

## 3. 带后端服务（以本项目为例）

### 3.1 让后端只听本机

```powershell
cd schedule-extract\backend
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8000
```

原来用 `--host 0.0.0.0` 是为了手机 App 直连；**演示时改回 `127.0.0.1`**，
隧道是从你本机连出去的，不需要对外监听。

### 3.2 开受保护隧道（同一条命令）

```powershell
cloudflared tunnel --url http://127.0.0.1:8000 --allowed-mail classmate@qq.com --no-autoupdate
```

### 3.3 关键：演示用**独立数据库**，别指向你的真实数据

邮箱闸门只回答"谁能进来"，不回答"进来之后能干什么"。
本项目后端没有账号体系，通过验证的人拿到的是**全部接口权限**（含批量删除）。

所以演示时另起一个进程，指向空库：

```powershell
$db = "C:\Users\win11\Documents\deepseek-harness\default-workspace\.tools\demo\demo.db"
New-Item -ItemType Directory -Force (Split-Path $db) | Out-Null
$env:DATABASE_URL = "sqlite:///$($db.Replace('\','/'))"
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8010
```

```powershell
cloudflared tunnel --url http://127.0.0.1:8010 --allowed-mail classmate@qq.com --no-autoupdate
```

这样：同学能完整试用"粘贴文本 → 识别 → 导入课表"，**但你的 217 条日程一行都碰不到**；
你可以事先在那个空库里放两三条假数据，让演示看起来有内容。

---

## 3.5 备选：不用邮箱验证码，改用应用内密码门禁（推荐给"手机打不开登录页"的情况）

Cloudflare Access 的一次性验证码要跨域往返取 cookie，**在微信/QQ 内置浏览器里经常过不去**，
表现为：扫码或点链接后卡在登录页、或者输了邮箱收不到码、或者登录后又被打回登录页。
隧道日志会反复出现：

```
WRN HTTP request authorization failed before origin selection
    error="verify authentication-state cookie: request contains 0 authentication-state cookies, expected one"
```

这种情况不必死磕邮箱，换成后端自带的密码门禁即可（同源 cookie，任何浏览器都通）：

```powershell
# 1) 启动后端时给一个访问密码（留空 = 不启用，行为和以前完全一样）
$env:GATE_PASSWORD = "换成一个长一点的密码"
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8010

# 2) 隧道不带 --allowed-mail，直接指向后端
cloudflared tunnel --url http://127.0.0.1:8010 --no-autoupdate
```

门禁行为：

| 请求 | 结果 |
| --- | --- |
| 浏览器打开 `/` | `303 → /__gate?next=/`，一个极简密码页 |
| 输错密码 | 页面提示"密码不正确"；连续 5 次错锁 5 分钟 |
| 输对密码 | 写入 HttpOnly cookie（7 天），回到原页面 |
| `/api/*` 未通过 | `401 {"detail":"需要访问密码"}`（不会返回半截 HTML） |
| `/api/health` | 放行，方便探活 |
| 改密码 | 重启后端即可，旧 cookie 自动失效（cookie 值是密码派生的 HMAC） |

取舍：密码是"共享口令"，谁拿到都能进；邮箱验证码能区分到人（但当前场景用不上）。
要更严就两个一起开：`--allowed-mail` + `GATE_PASSWORD`，两道门都过才行。

---

## 4. 风险清单（先看这里再决定开不开）

### 认证面

| 风险 | 说明 | 缓解 |
|---|---|---|
| 闸门只在 HTTP 层 | 未登录请求得到的是 `302 → https://login.trycloudflare.com/authorize?...`，**不是 401 JSON**。脚本/curl 会拿到登录页 HTML，不是报错 | 只用浏览器访问；API 自动化别走这条隧道 |
| 第三方客户端进不来 | Flutter App、Postman 不会做 OTP 登录，拿不到 Cookie | 演示只给浏览器；App 走局域网 IP |
| 会话有有效期 | 同学登录后 Cookie 在有效期内可反复访问，你**无法单独踢掉某个人** | 演示结束直接关隧道；需要精细控制就用 Zero Trust 面板删应用 |
| 邮箱写错=白名单形同虚设 | `--allowed-mail` 拼错、或对方用别名邮箱，会一直卡在登录页 | 先自己用一个邮箱走一遍完整流程 |
| 通配域放大面 | `*@xx.edu.cn` 表示该域任意邮箱都能进 | 只在可信域使用，能列全就列全 |

### 数据面

| 风险 | 说明 | 缓解 |
|---|---|---|
| 登录后=全权限 | 本项目后端无鉴权，能改能删 | 演示库与真实库分开（§3.3）；演示完关隧道 |
| 上传内容进你电脑 | 文件解析在本机进行 | 演示机不放敏感文件；`max_upload_bytes` 默认 8 MB |
| `/docs` 暴露接口清单 | FastAPI 自带 Swagger | 演示无所谓；介意就临时用 `--host` 只绑本机 + 不分享 `/docs` |
| 隧道 URL 外泄 | URL 本身被转发到群里也不致命，因为还有邮箱闸门 | 但别把"允许邮箱"写成通配 |

### 运维面

| 现象 | 原因 | 处理 |
|---|---|---|
| `quick tunnel provisioning failed with status 429` | 免费快速隧道被限流 | 等几分钟重试 |
| `context deadline exceeded`（请求 api.trycloudflare.com） | 该接口时通时不通（本机实测多次碰到） | 重试循环，或换网络 |
| `DialContext error: dial tcp ...:7844: i/o timeout` | 出网封了 7844/TCP | 用默认 QUIC；若 QUIC 也不行再加 `--protocol http2` |
| 打开一直是登录页打转 | Cookie 被浏览器隐私设置拦了 | 换无痕窗口/允许第三方 Cookie 再试 |
| 电脑休眠 | 隧道随进程一起挂 | 演示期间关休眠 |

**两条硬约束**：

1. 隧道进程一停，链接立即失效（同学刷新会看到 Cloudflare 错误页）；
2. 每次重启都是**新域名**，要重新发链接——所以别把 URL 印在 PPT 里。

---

## 5. 演示结束：确认真的关干净

```powershell
Get-Process cloudflared -ErrorAction SilentlyContinue | Stop-Process
Get-Process cloudflared -ErrorAction SilentlyContinue    # 应该没有输出
```

后端也一起停：

```powershell
Get-Process python -ErrorAction SilentlyContinue | Stop-Process
```

验证外部确实打不开（会返回 530 / 1033 一类错误）：

```powershell
curl.exe --ssl-no-revoke -sS -o NUL -w "%{http_code}`n" https://你的域名.trycloudflare.com/
```

---

## 6. 一句话总结

* **只要静态页** → 优先 Pages，不要开隧道；
* **要演示后端** → `--allowed-mail` 挡人 + **独立空库**挡数据，两件事都要做；
* 演示结束 → 关进程、确认公网打不开，别让它挂着过夜。

---

## 7. 附录：本机实操记录（可照着复现）

演示实例 = 8010 端口 + `.tools\demo\demo.db`，真实实例 8000 不动。

```powershell
# 1) 演示库（每次重建，保证干净）
$demo = "C:\Users\win11\Documents\deepseek-harness\default-workspace\.tools\demo"
New-Item -ItemType Directory -Force $demo | Out-Null
$env:DATABASE_URL = "sqlite:///$($demo.Replace('\','/'))/demo.db"
cd schedule-extract\backend
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8010

# 2) 预置几条示例日程（走接口，不写 SQL）
#    POST /api/schedules/bulk  {"items":[...]}

# 3) 受保护隧道指向演示实例
cloudflared tunnel --url http://127.0.0.1:8010 --allowed-mail 你的邮箱@qq.com --no-autoupdate
```

实测结果：

| 检查 | 结果 |
|---|---|
| 未登录访问 `/` | `302 → https://login.trycloudflare.com/authorize?hostname=…` |
| 未登录访问 `/api/schedules` | 同样 302（**不是 401 JSON**，这一点会影响脚本与 App） |
| 8010 演示库 | 7 条示例，真实库 `keyword=演示` → 0 条 |
| 8000 真实库 | 217 条，全程未出现在公网 |

**同学第一次进来是空课表**——这是空间码机制的必然结果（每人一个独立空间）。
想让他们看到预置示例，让他们点顶栏「空间码」→ 输入 `default` → 切换。

> 多个同学只看不写：把所有邮箱一次写进白名单
> `--allowed-mail a@qq.com,b@qq.com,c@qq.com`。
> **别让所有人共用同一个邮箱**——验证码只会发到那一个信箱，你得逐个转发，很麻烦。