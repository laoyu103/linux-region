# 🌐 Linux Region

Linux Region Environment Switcher — Linux 区域环境一键切换工具，适用于 Debian、Ubuntu 及其衍生系统，包括 WSL。

## 支持区域

| 区域 | 参数 | 时区 | Locale |
| --- | --- | --- | --- |
| 🇺🇸 美国（洛杉矶） | `us` | `America/Los_Angeles` | `en_US.UTF-8` |
| 🇯🇵 日本（东京） | `jp` | `Asia/Tokyo` | `ja_JP.UTF-8` |
| 🇨🇳 中国（上海） | `cn` | `Asia/Shanghai` | `zh_CN.UTF-8` |

## 一键执行

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/laoyu103/linux-region/main/switch-region.sh)
```

直接指定区域：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/laoyu103/linux-region/main/switch-region.sh) us
bash <(curl -fsSL https://raw.githubusercontent.com/laoyu103/linux-region/main/switch-region.sh) jp
bash <(curl -fsSL https://raw.githubusercontent.com/laoyu103/linux-region/main/switch-region.sh) cn
```

## 本地执行（推荐先审查代码）

```bash
curl -fsSL https://raw.githubusercontent.com/laoyu103/linux-region/main/switch-region.sh -o switch-region.sh
bash -n switch-region.sh
less switch-region.sh
bash switch-region.sh
```

## Claude 环境检测

体验 `dev` 分支的交互菜单：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/laoyu103/linux-region/dev/switch-region.sh)
```

选择 `[4] 🤖 Claude AI 环境检测` 即可查看完整报告，按 Enter 返回主菜单。

检测采用并发请求和**流式输出**：脚本启动后先显示本机环境；每个独立网络检测任务完成时立即打印对应结果，慢速 DNS 或 IP 信誉接口不会挡住其他已完成项目。最终再打印综合结论。即使 stdout 被重定向，也尽量实时刷新；并发任务只由主线程输出，避免文字交错。

Windows/WSL 终端可能把国旗 Emoji 显示为 `U S`、`J P`、`C N`。脚本在 WSL 中会自动将国旗替换成 🗽、🗾、🐼 等更易显示的图标；其他 Linux 环境默认使用国旗。可以通过 `REGION_ICON_STYLE=flags|symbols|ascii` 手动切换样式，例如 `REGION_ICON_STYLE=ascii bash switch-region.sh`，兼容不支持 Emoji 的终端。报告用彩色刻度条显示第三方网段评分，并列出出口、风险标记、服务响应、DNS 和系统环境的对照结果。设置 `NO_COLOR=1` 可输出纯文本。

本地只打印一次报告：

```bash
bash switch-region.sh check
```

检测使用 `curl` 和 `python3`，普通用户即可运行。报告分别显示 Claude、Cloudflare 和国内站点 IPIP.NET 看到的出口，向 ip.net.coffee 查询 Claude 出口的归属、ASN、网段信誉分和风险标签。如果风险接口返回同网段的另一个地址，报告会单独列出。查询失败或字段缺失时显示“未知”。

Claude 网页和 API 各自显示 HTTP 状态与请求耗时。API 探测不携带凭据，`401` 表示请求已到达服务并被要求认证。服务整体及组件状态来自 ip.net.coffee 的状态摘要。

DNS 检测使用 `getent` 解析本次生成的随机子域名，并查询权威端观测到的递归解析器出口。报告同时列出 `/etc/resolv.conf` 的 DNS 地址、随机域名解析结果和常见的 `198.18.0.0/15` Fake-IP 线索。WSL 的 `10.255.255.254` 会标注为 DNS Tunneling 转发地址，而不是误认为真实上游 DNS。若观察到中国解析器，会提示结合分流策略核实，但不会仅凭国家不同直接判为“DNS 泄漏”。

**重要：** `getent` 走系统 DNS 解析链路，不会读取 `HTTP_PROXY` / `HTTPS_PROXY`；脚本中的 `curl` 网络探测则通常遵循代理环境变量（也可能被 `NO_PROXY` 豁免）。即使系统 DNS 获得 Fake-IP，也不能单独证明没有上游查询；即使权威端观察到异国或中国的递归 DNS，也不等于 Claude 的代理连接泄漏 DNS。因此脚本会明确标注“仅凭本检测无法判定”，如需确认 DNS 请求是否绕过预期路径，应结合抓包或代理客户端的 DNS 日志。系统环境一栏列出时区、UTC 偏移、Locale、编码和 WSL 环境。UDP 和浏览器 WebRTC 标为“未测”。

## 功能

- 中文提示、Emoji 国旗、彩色菜单（支持 NO_COLOR）。
- 自动 sudo 提权，支持 Bash 进程替换方式执行。
- 按需安装 locales 和 tzdata，重复切换无需反复安装。
- 设置系统时区和默认 Locale，保留英文命令提示（LC_MESSAGES）。
- 支持无 systemd 环境，自动识别 WSL 并提示重启。

## 生效与验证

普通 Linux 退出并重新登录终端；WSL 在 Windows PowerShell 中执行 `wsl --shutdown`（会停止所有运行中的 WSL 实例），然后重新进入。

```bash
locale
date
```

## 注意事项

- 切换系统区域需要 root 或 sudo 权限；首次安装依赖需要网络。
- 不修改 Windows 配置、网络出口 IP、DNS 或代理，也不调整系统 UTC 时钟。
- 用户 shell 配置中的 LANG、LC_ALL、TZ 等变量可能覆盖系统默认值；WSL 时区同步也可能覆盖手动设置。
- 美国默认使用洛杉矶时区，随夏令时变化。
- Emoji 显示依赖终端字体。系统包管理器输出不保证为中文。
- 远程执行会信任仓库中的脚本，请先审查代码。脚本没有经过所有发行版的实际系统测试。
