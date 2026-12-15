# po0 地区白名单

在 SSH 里按省市放行 IPv4 入站连接，也可以单独添加 IP 或 CIDR。默认限制本机入站和 TCP 转发（包括端口映射）。所有地区网段都随包提供。

```text
  po0  /  地区白名单  /  IPv4
  ──────────────────────────────────────
  规则范围  入站 + TCP 转发
  开机恢复  开

  ◆  地区规则
  [1] 预览配置      [2] 应用配置
  [3] 查看状态

  ◆  自定义放行
  [4] 查看列表
  [5] 添加 IP       [6] 移除 IP

  ◆  本次配置选项
  [F] 转发范围      [P] 切换开机恢复

  ──────────────────────────────────────
  [C] 清除规则    [H] 帮助    [0] 退出
  › 选择操作：
```

## 单文件启动：`./po0`

在有源码的电脑运行 `bash tools/build_po0.sh`，把生成的 `dist/po0` 上传到 HTTPS 文件站。服务器只需首次下载，替换下方地址后执行：

```bash
curl -q -fsSL --max-redirs 0 'https://files.example.com:2096/po0' -o po0 && chmod +x po0 && ./po0
```

以后在同一目录执行 `./po0` 即可。单文件包含菜单和地区数据，运行时解压到临时目录，退出时清理。也可以直接运行 `./po0 dry-run` 或 `./po0 status --brief`。需要 Bash、Python 3、tar 和 coreutils；应用规则还需 iptables、ipset。默认不自动安装依赖。

## po0：通过非标 HTTPS 端口安装完整项目

适用于不能直连 GitHub、但可连接自有 HTTPS 文件站的服务器。安装时需要 Bash、curl、tar、Python 3；实际应用规则还需要 `iptables` 和 `ipset`，开机恢复使用 `systemd`。以下以 Debian 12 为例。

**在可联网电脑上**，把 `bootstrap.sh` 和 `po0-region-whitelist.tar.gz` 放到同一个 HTTPS 目录。已有配套文件可直接上传；从源码打包则在仓库根目录运行：

```bash
mkdir -p dist
git archive --format=tar.gz --prefix=po0-region-whitelist/ -o dist/po0-region-whitelist.tar.gz HEAD
git show HEAD:bootstrap.sh > dist/bootstrap.sh
(cd dist && sha256sum bootstrap.sh po0-region-whitelist.tar.gz > SHA256SUMS)
```

**在 po0 上**，把第一行换成实际可访问的目录（含端口）。以下使用 root 运行：

```bash
export PO0_BASE_URL='https://files.example.com:10443/po0'
curl -q -fsSL --max-redirs 0 --proto '=https' "${PO0_BASE_URL}/bootstrap.sh" -o bootstrap.sh &&
  bash bootstrap.sh
```

启动脚本会从相同目录下载 `po0-region-whitelist.tar.gz`，安装到 `/opt/po0-region-whitelist` 后打开中文菜单。文件站应直接返回文件，不要跳转到 GitHub 或其他端口。再次打开菜单无需下载：

```bash
bash /opt/po0-region-whitelist/quick_start.sh
```

| 可选环境变量 | 用途 |
| --- | --- |
| `PO0_ARCHIVE_URL` | 指定压缩包完整 HTTPS 地址，优先于 `PO0_BASE_URL`，适合自定义文件名。 |
| `PO0_SHA256` | 指定可信来源提供的压缩包 SHA-256，解压前核验，失败则停止。 |
| `PO0_DEST` | 指定安装目录，默认 `/opt/po0-region-whitelist`。 |
| `PO0_AUTO_INSTALL` | 自定义地址安装和直接打开菜单时默认 `0`，不访问系统软件源。已有可用软件源或代理时可设为 `1`，允许缺依赖时自动安装。 |
| `NO_COLOR` | 设为 `1` 关闭彩色显示。 |

地址变量只影响项目文件下载。缺少 `iptables`、`ipset` 时请事先离线安装，或配置可用的软件源。`1` 预览和 `dry-run` 无需这两个命令。

## 其他安装方式

### 离线上传

将本地包上传到服务器，SSH 端口不是 22 时在 `scp` 后加 `-P 端口`：

```bash
scp po0-region-whitelist.tar.gz root@PO0_IP:/root/
```

在服务器执行：

```bash
cd /root
tar -xzf po0-region-whitelist.tar.gz
cd po0-region-whitelist
bash quick_start.sh
```

### 直连 GitHub 或已有 HTTP 代理

仅在可以访问 GitHub 时使用。需要代理可先执行 `export PO0_HTTP_PROXY='http://代理IP:端口'` 和 `export https_proxy="$PO0_HTTP_PROXY"`，让首次下载和后续安装都走代理。使用此方式时，请先取消之前的 `PO0_BASE_URL`、`PO0_ARCHIVE_URL` 和 `PO0_SHA256`。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/linxiao2723/po0-region-whitelist/main/bootstrap.sh)
```

不带参数打开菜单；`bash bootstrap.sh apply --with-forward` 进入应用向导。旧用法 `bash bootstrap.sh --with-forward` 同样有效。

## 菜单操作

1. 按 `1` 预览或 `2` 配置。省份可输入 `广东 上海` 或 `19,9`。广东城市输入 `广州、深圳` 或 `1 3`；`0` 代表全省。直辖市自动选择全市。
2. 核对当前 SSH 来源地址，回车默认放行。额外 IPv4 / CIDR 可用空格、逗号、顿号分隔，留空跳过。
3. 核对地区、去重后的地区网段数和放行项。`b` 返回重选，`q` 取消。预览中按 `d` 查看完整命令。应用需输入大写 `YES`，输错时保留选择并重新确认。菜单清除需输入 `CLEAR`，清除会同时删除自定义放行项和恢复服务。

`F`、`P` 只切换本次菜单中后续配置的选项，不立即改动系统。`P` 关闭时跳过写入开机恢复，不会移除已经安装的旧恢复服务。按 `3` 查看当前系统状态。颜色和列数随终端调整；重定向 `bash install.sh dry-run > rules.sh` 只会保存命令，交互提示仍显示在终端。

### TCP 转发拦截

下载新版后要重新按 `2` 应用，原有规则才会更新。按 `F` 选择以下范围，三种模式都继续限制本机 IPv4 入站：

| 选项 | 命令行参数 | 白名单外的 IPv4 转发 |
| --- | --- | --- |
| 1 仅 TCP（默认） | `--tcp-forward` | 丢弃新 TCP 连接，UDP 等沿用系统策略 |
| 2 全部协议 | `--with-forward` | 所有协议都按源地址限制 |
| 3 不限制转发 | `--no-forward` | 仅保留本机入站限制，适合沿用旧版默认行为 |

转发按 `mangle/FORWARD` 中看到的源 IP 判断，覆盖路由转发和 DNAT 映射。规则双向生效，容器或内网机器借本机向外新建连接时，也需要放行相应源地址。已建立和关联连接不受新增拦截影响。白名单内的转发仍要通过原有防火墙策略。用户态代理在本机接收连接时由 `INPUT` 处理。

按 `3` 查看当前转发模式和丢包计数。验证时从白名单外重新连接实际的 IPv4 TCP 映射端口，再检查计数，Ping 不能验证 TCP 转发拦截。

## 文件

- `bootstrap.sh`：从自定义 HTTPS 地址或 GitHub 下载项目并启动安装
- `quick_start.sh`：中文 SSH 菜单
- `install.sh`：配置向导与命令行管理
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

如果还要限制 UDP 等其他协议的转发：

```bash
sudo bash install.sh apply --with-forward
```

查看状态：

```bash
sudo bash install.sh status
```

直接清除规则（命令行不再二次确认）：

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

`apply` 会拒绝未命中白名单的新建 IPv4 入站连接，包括 SSH。脚本会检测当前 SSH 客户端 IP，并询问是否加入本次白名单，建议保留默认 `Y`。

地区选择使用本地数据。直接运行 `install.sh apply` 时默认允许自动安装缺少的防火墙依赖；离线使用请设置 `PO0_AUTO_INSTALL=0`。

## 重新准备本地数据

在有外网的机器上运行：

```bash
python tools/prepare_data.py --ipdb /path/to/ipipfree.ipdb
```

然后把整个目录复制到服务器即可。
