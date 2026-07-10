# new-api-freebsd

为 [QuantumNous/new-api](https://github.com/QuantumNous/new-api) 自动交叉编译 **FreeBSD/amd64** 二进制的构建器仓库，专供 serv00 等 FreeBSD 环境使用。

## 为什么需要它

new-api 后端用 `go:embed` 内嵌前端，升级必须先编译前端。但官方 2026-06 后把前端工具链换成 **rsbuild/rspack（Rust 原生）**，而 rspack/swc/bun 都**没有 FreeBSD 原生二进制**，官方 releases 也**不提供 FreeBSD 版**。因此 new-api 无法在 serv00 本机构建或升级。

本仓库让 GitHub Actions 在 **Linux runner** 上完成构建（那里 bun/rspack 都正常），再用 Go 交叉编译产出 FreeBSD 单文件二进制并发布 release，服务器端只需下载替换即可。思路与 `Sub2API-Freebsd` 一致。

## 工作原理

```
GitHub Actions (每6h / 手动)
  └─ 查上游最新 release tag
     └─ 已构建过? → 跳过
     └─ 新版本?   → clone 上游源码到该 tag
                   → bun 构建前端 default + classic
                   → CGO_ENABLED=0 GOOS=freebsd GOARCH=amd64 go build（embed 前端）
                   → 打包 new-api_<ver>_freebsd_amd64.tar.gz + checksums.txt
                   → 在本仓库发布同名 tag 的 release

serv00 服务器 (crontab 每6h)
  └─ server/update_newapi.sh
     └─ 查本仓库最新 release → 版本相同? 跳过
     └─ 新版本? → 备份二进制+DB → 下载 → 校验sha256 → pm2停
                → 替换二进制 → pm2重启 → 校验端口44517
                → 失败自动回滚到旧二进制+旧DB
```

## 部署（服务器端）

1. 把 `server/update_newapi.sh` 放到服务器 `~/newapi-src/`，把脚本里的 `__REPO__` 换成 `你的用户名/new-api-freebsd`。
2. `chmod +x ~/newapi-src/update_newapi.sh`
3. 加一条 crontab（与保活任务并存）：
   ```
   23 */6 * * * /bin/sh /usr/home/abcx/newapi-src/update_newapi.sh >/dev/null 2>&1
   ```
4. 首次可手动跑一次验证：`sh ~/newapi-src/update_newapi.sh; tail ~/newapi-src/update.log`

## 触发首次构建

Actions 页面 → **Build FreeBSD binary** → **Run workflow**（可留空用上游最新版，或填指定 tag）。
