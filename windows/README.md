# Windows 账号配置启动器

需要已安装 Cursor 或 Codex CLI。运行 EXE 后，应用在默认浏览器打开本机账号配置页。添加产品和邮箱标签，然后点「打开配置」。首次使用需要通过 Cursor 自带的登录流程或在对应 Codex 终端运行 `codex login`。

配置写入 Windows 当前用户的应用数据目录。每个 Cursor 配置传入单独的用户数据和扩展目录，每个 Codex CLI 配置使用独立的 CODEX_HOME。已打开的应用会继续运行。退出控制台即可停止本机网页服务。

这是 Windows 原型，当前提供配置启动与隔离。自动识别邮箱、额度、调用记录、退出旧 Cursor 后切号及 Codex 桌面切换待实现或验证。macOS 源码与打包流程沿用原版本。

构建（在本目录执行，需要 Go 1.23 或更新版本）：

```powershell
go test ./...
go build -trimpath -o DuorouAccountSwitcher.exe .
```

跨平台构建请设置 GOOS=windows，GOARCH=amd64 或 arm64。Windows 实机验收需检查 A → B → A 启动后的实际账号和重开后的登录状态，确认默认配置未受影响。
