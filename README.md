# po0 省/市白名单一键脚本

这个项目用于在 po0 服务器上按中国地区 IP 段限制入站访问：只有交互选择的省份或城市可以访问服务器，其他来源访问任意端口都会被拒绝。

默认情况下，脚本只托管 `INPUT` 链；如果你希望连端口转发一起受限，可以在执行时加上 `--with-forward`，让 `FORWARD` 链一起进入白名单控制。

## Debian 12 一键安装

普通网络环境：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/linxiao2723/po0-region-whitelist/main/bootstrap.sh)
```

脚本会把完整项目安装到 `/opt/po0-region-whitelist`，然后进入省/市、自定义 IP/CIDR 的交互选择。

### po0 封禁出站 80/443

po0 默认封禁常用端口时，直连 GitHub 的 `curl` 无法工作，需要先让下载过程走一个未被封禁端口上的 HTTP 代理：

```bash
PROXY='http://用户名:密码@代理IP:代理端口'
export http_proxy="${PROXY}"
export https_proxy="${PROXY}"
export HTTP_PROXY="${PROXY}"
export HTTPS_PROXY="${PROXY}"
export PO0_HTTP_PROXY="${PROXY}"

bash <(curl -fsSL https://raw.githubusercontent.com/linxiao2723/po0-region-whitelist/main/bootstrap.sh)
```

`bootstrap.sh` 会继续把该代理传给 root 安装过程，因此依赖安装时的 `apt` 也可以通过同一个代理访问软件源。

完成后如需取消当前 Shell 的代理：

```bash
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY PO0_HTTP_PROXY
```

如果代理不需要账号密码：

```bash
PROXY='http://代理IP:代理端口'
```

同时限制转发流量：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/linxiao2723/po0-region-whitelist/main/bootstrap.sh) --with-forward
```

### 完全离线安装

在能访问 GitHub 的电脑下载 Release 中的 `tar.gz`，然后通过 SSH/SCP 上传到 po0：

```bash
scp po0-region-whitelist-v1.0.1.tar.gz root@PO0_IP:/root/
```

在 po0 上解压运行：

```bash
cd /root
tar -xzf po0-region-whitelist-v1.0.1.tar.gz
cd po0-region-whitelist
sudo bash install.sh dry-run
sudo bash install.sh apply
```

## 文件

- `bootstrap.sh`：从 GitHub 下载完整项目并启动安装
- `install.sh`：服务器上运行的一键脚本
- `data/regions.json`：省市索引
- `data/regions/*.txt`：本地 CIDR 段
- `tools/region_tool.py`：本地数据解析和命令生成工具
- `vendor/ipipfree.ipdb`：本地 ipdb 参考文件

## 使用

正式运行：

```bash
sudo bash install.sh apply
```

应用时额外放行指定 IP/CIDR：

```bash
sudo bash install.sh apply \
  --allow-ip 198.51.100.88 \
  --allow-ip 203.0.113.0/24
```

如果还需要限制端口转发：

```bash
sudo bash install.sh apply --with-forward
```

脚本会直接列出所有省份，例如 `1.北京市`、`19.广东省`。选择省份后会继续列出该省全部城市，例如 `1.广州市`、`3.深圳市`。你可以输入编号，也可以直接输入名称；多个选择用空格、英文逗号、中文逗号或顿号分隔。

查看状态：

```bash
sudo bash install.sh status
```

清除规则：

```bash
sudo bash install.sh clear
```

## 自定义 IP/CIDR

省/市白名单应用完成后，可以随时增加自定义放行项，不需要重新选择地区：

```bash
sudo bash install.sh allow-ip 198.51.100.88
sudo bash install.sh allow-ip 203.0.113.0/24 192.0.2.10
```

查看自定义放行项：

```bash
sudo bash install.sh list-ip
```

删除自定义放行项：

```bash
sudo bash install.sh remove-ip 198.51.100.88
```

单个 IPv4 会统一保存成 `/32`，例如 `198.51.100.88/32`。当前版本只支持 IPv4；输入 IPv6 会直接拒绝。

自定义项保存在：

```text
/var/lib/po0_region_whitelist/custom_allow.txt
```

开机恢复服务会动态读取该文件，因此后续使用 `allow-ip` 或 `remove-ip` 后不需要重新生成 systemd 服务。

## 行为说明

- `apply` 会使用 `ipset swap` 原子更新白名单，避免二次应用时先清空再重建。
- 默认会安装 `po0-region-whitelist.service`，让规则在重启后自动恢复。
- 自定义 IP/CIDR 会独立持久保存，重新应用省/市白名单时不会丢失。
- 如果只想改当前运行态、不写入开机恢复服务，可使用：

```bash
sudo bash install.sh apply --no-persist
```

## 安全提示

`apply` 会拒绝所有未命中白名单的入站流量，包括 SSH。脚本会检测当前 SSH 客户端 IP，并询问是否加入本次白名单，建议保留默认 `Y`。

脚本运行时不访问外网。若服务器缺少 `iptables` 或 `ipset`，会自动使用系统默认软件源安装依赖。

## 重新准备本地数据

在有外网的机器上运行：

```bash
python tools/prepare_data.py --ipdb /path/to/ipipfree.ipdb
```

然后把整个目录复制到服务器即可。
