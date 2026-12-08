# 后台反馈入口补部署

日期：2026-12-08。唯一工作目录：`D:\dev\ai-project\nikon-camera`。

## 原因与修复

线上 `admin/support-records.js` 已经包含反馈列表、分页和诊断附件下载，App 反馈提交与后台查询路由也已存在。但 `admin/index.html` 缺少「问题反馈」导航，`admin/app.js` 没有导入并挂载反馈页面，因此后台无法进入该列表。

本次把仓库中已完成的三个静态文件部署到当前生产镜像：`admin/index.html`、`admin/app.js`、`admin/support.css`。增加后台入口、页面路由及窄屏导航布局；模块文件本身没有变。反馈内容、联系方式、提交时间可在列表查看，带诊断的反馈可点击「下载诊断报告」。管理员登录要求保留。

- 入口：<https://admin.huevia.cc/preset-library/admin/#feedback>，现有页面需完整刷新。
- 之前漏部署的入口与路由已补上，历史反馈无需重新提交。
- 没有数据库迁移、反馈数据改写、App 包上传或 App 版本发布。

## 证据

- 10 项本地 Node 测试通过；92 个 JavaScript 模块语法/源码检查通过。
- 新增 `scripts/verify-feedback-live.mjs`，检查实际 HTML 导航、主入口导入与路由、列表及诊断模块、样式、后台未登录隔离、App 空反馈校验。部署前准确检出入口缺失，部署后正式后台 6 项检查通过，见 `admin-live.json`。
- 生产容器中，用短生命周期回环测试实例复用真实 Postgres 数据和路由，验证 1 条既有反馈与 1 份诊断可读取。会话夹具仅存在于该实例内存，没有修改生产鉴权或会话，也没有创建反馈，见 `data-verification.json`。未使用已过期的本地管理员 Cookie 绕过真实后台登录。
- 生产服务器全部服务端文件、其余后台资源、环境文件保持原字节；部署前后既有反馈记录指纹保持一致。`deploy.log` 保存摘要，不保存反馈正文、联系方式或附件内容。
- 正式官网旧后台地址返回 302，目标为正式后台；官网目录返回 200；App 空反馈提交返回 400 / `INVALID_FEEDBACK`，不产生反馈。检查脚本应对最终后台域名运行，不应对会跳转的官网后台别名运行。

## 部署与回退

- 旧镜像：`huevia-self-hosted:support-inbox-36498e0d559c75d5`
- 新镜像：`huevia-self-hosted:feedback-admin-3a3088b9bf66ad86`
- 生产备份目录：`/opt/huevia-production/.feedback-admin-3a3088b9bf66ad86`
- 备份 `compose.before`、旧镜像、环境与文件校验摘要均保留。
- 第一轮因服务器本机 HTTPS 探测失败自动恢复旧镜像。随后使用容器真实 HTTP 服务校验；切换 API 容器后重建现有 Caddy 容器，使代理使用新的服务连接，再从公网复核 TLS、后台入口和 App 接口。代理配置没有改动。后续切换或回退该部署时，需要同步刷新代理容器并复核公网，不能只验证容器内请求。
- 成功部署调用：`inv-bc61jvggh2`；代理刷新：`inv-bc61n6078f`；生产只读数据验证：`inv-dc61rn0pak`。

复核命令：

```powershell
node scripts/verify-feedback-live.mjs --report ../.tooling/feedback-admin-20261208/admin-live.json
node --test test/feedback-deployment.test.mjs test/admin-support-records.test.mjs test/support-inbox.test.mjs
```

复核脚本不提交有效反馈、不打印反馈内容、不读取管理员凭据。新增部署测试会拒绝“仅上传反馈模块但漏掉导航或页面路由”的组合。
