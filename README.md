# LaunchNow Local 1.9.3

这是 [AndreaKevinGuo/LaunchNow](https://github.com/AndreaKevinGuo/LaunchNow) 的独立维护分支。感谢原作者和所有贡献者。此次修改基于上游提交 [747f264](https://github.com/AndreaKevinGuo/LaunchNow/commit/747f26440249cd46e05e6711f483a3fde2b78db0)。修改记录见 [NOTICE.md](NOTICE.md)。

## 安装和运行

在 Apple 芯片的 Mac 上使用，独立构建的最低系统版本为 macOS 15。打开本地构建生成的 DMG，把 `LaunchNow Local.app` 拖到“应用程序”，再从那里打开。也可以直接使用构建目录中的 App。运行时不依赖源码或开发工具。构建使用本地临时签名，未经 Apple 公证。

- 在两个图标的间隙松开以插入。拖到图标中心，看到缩略图预览后松开以创建或加入文件夹。
- 在“…”设置中可分别调节拖动动画速度（0.5× 至 2×）和图标让位延迟（0.2 至 2 秒）。默认值是 1× 和 1 秒。
- 跨页拖动按槽位保存。预览和落点都基于本次拖动开始时的布局。扫描与恢复时按应用路径去重，并保留空槽。
- 如需全局捏合手势，请在本版本中单独开启并按系统提示授权。建议避免两个启动器同时监听相同手势。
- 检查更新只查询本分支的 GitHub Releases，不自动安装。此仓库提供源码与构建脚本。

## 本机数据

独立标识为 `io.github.illyaness.LaunchNowLocal`。布局数据库保存在 `~/Library/Application Support/LaunchNow Local/`，设置保存在独立的 macOS 偏好域。不要把这个目录当作源码的构建缓存清理。

首次运行前建议退出预览版。如果还存在预览版的临时数据库，首次启动会复制一份含已提交日志的快照，并沿用已有的动画等设置。此后两个版本独立保存。应用不会自动读取或覆盖上游版的布局。使用设置中的导出功能可以备份布局，导入会先检查备份，再提交新的布局。导出不包含偏好设置或应用程序本身。

## 从源码构建

在项目根目录执行以下命令。独立构建需要已有的 macOS 命令行开发工具和 Python 3，使用 Swift 6.1、macOS 15.5 SDK 验证。构建脚本不下载依赖。

```sh
./Tests/run.sh
./Scripts/build.sh
```

产物是 `dist/LaunchNow Local.app` 和 `dist/LaunchNow-Local-1.9.3-arm64.dmg`。再次构建时可以指定新的输出目录，如 `./Scripts/build.sh ./dist/next`。完整 Xcode 工程和独立构建共用布局逻辑，独立构建使用仓库内的 SwiftData 模型展开脚本和兼容视图。测试细节见 [Tests/README.md](Tests/README.md)。

### 🙏 Acknowledgments

Special thanks to all contributors who helped make LaunchNow better:

- Code improvement and optimization by @dizzycoder1112
- Dutch translation by @OABsoftware
- Russian translation by @Leoxoo
- Bulgarian translation by Трифон Иванов
- Japanese translation by @endianoia
- Korean translation by @D-KoLee
- Italian & Turkish translations by @wd006
- Vietnamese translation by @ornithobiograph

### 📄 License

See the [LICENSE](LICENSE) file for details.
