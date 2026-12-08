# notebook-ssh-tunnel

**一条命令，给会回收的 Notebook 容器开一个能从外网直连的 SSH。**
One command to get external SSH access into an ephemeral notebook container.

很多在线 Notebook / 训练容器（GitCode Notebook、Colab 类平台等）只有网页终端：
没有入站网络、定时回收、终端难用。这个脚本在容器里起一个用户态 sshd（只监听
127.0.0.1），再用 [frp](https://github.com/fatedier/frp) 把它穿透到你的 frp
服务器上 — 之后就能用自己电脑的 ssh 直连容器，scp/rsync 传文件也都行。

Ephemeral notebook containers usually offer only a web terminal: no inbound
network, timed recycling, painful copy-paste. This script starts a userspace
sshd on loopback inside the container and exposes it through your own frp
server, so you can `ssh` in from your own machine.

## 快速开始 / Quick start

```bash
git clone https://github.com/p20796911-droid/notebook-ssh-tunnel.git
cd notebook-ssh-tunnel
cp config.env.example config.env   # 填你的 frp 服务器地址/端口/令牌
bash deploy.sh
```

脚本跑完会打印连接命令，形如：

```bash
ssh -i <你的私钥> -p <REMOTE_PORT> <容器用户>@<frp 服务器>
```

## 配置 / Configuration（都在 `config.env`）

| 变量 | 说明 |
|---|---|
| `FRP_SERVER_ADDR` / `FRP_SERVER_PORT` | 你的 frp 服务器地址和端口（必填） |
| `REMOTE_PORT` | frp 服务器上对外开放的 SSH 端口（必填） |
| `FRP_TOKEN` / `FRP_USER` | frp 服务的令牌 / 账号标识（按需） |
| `PROXY_NAME` | 隧道名，随意 |
| `SSH_PORT` | 容器内 sshd 端口，默认 6666，仅监听 127.0.0.1 |
| `SSH_USER` | 登录用户名，默认当前用户 |
| `SSH_AUTH_MODE` | `key`（默认）/ `password` / `both` |
| `SSH_PUBKEY` | 你的公钥；留空则脚本自动生成一对并把私钥打印一次 |
| `SSH_PASSWORD` | 密码登录的密码（密码模式需要容器内 root/sudo） |
| `FRP_VERSION` | frp 版本，默认 0.72.0 |

## 说明 / Notes

- **无 root 也能跑**（密钥模式）：sshd 和 frpc 都是用户态进程，所有文件放在
  `$HOME/.notebook-ssh`（`WORK_DIR` 可改），不改系统配置。
- **容器连不上 GitHub 时**：把 `frpc` 二进制放到脚本同目录，脚本会优先用它，
  不走下载。
- **幂等**：容器回收后重开，重新 `bash deploy.sh` 即可恢复隧道。
- **停止**：`bash stop.sh`。
- **安全**：sshd 只绑 127.0.0.1，外网入口只有 frp 服务器上的 `REMOTE_PORT`；
  默认禁密码、仅密钥。`config.env` 已被 `.gitignore` 排除，别把真实令牌提交进
  任何仓库。

## License

MIT
