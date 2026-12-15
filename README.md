# 墨阅 InkReader iOS

墨阅的 iPhone 客户端。

对大多数使用者来说，直接用手机浏览器打开墨阅、再通过「添加到主屏幕」把它放到桌面，就已经是一个够用的 App：界面一致、可在线阅读，也能离线访问已缓存的内容。

本项目面向的是**有离线阅读需求**的场景。它是一个 WKWebView 壳，把前端资源随 App 一起打包，并支持整书正文缓存到本机，因此即使在没有网络的情况下也能打开已缓存的书籍。如果你没有离线阅读的硬性要求，可以只使用上面那种网页方式，无需安装本项目。

连接你在 App 首次启动时填写，只保存在手机本地；源码中不含预设的地址或账号。客户端本身不存书，书架、正文和进度都来自服务端。项目不内置书源或任何内容，只负责连接你自己的书库、提供阅读体验。服务端项目见 [InkReader](https://github.com/Waymon11/InkReader)。

## 功能

- 连接自建墨阅服务器，浏览书架、搜索和阅读。
- 本地 HTTP 代理转发前端请求，支持服务端的流式接口（搜索、整书缓存）。
- 内置前端资源随 App 打包，同时支持从服务端热更新；更新失败时回退到内置版本。
- 阅读页默认沉浸显示，点正文唤出工具栏；支持离线缓存与字体、主题设置。

## 下载

已构建好的未签名 IPA 放在 [Releases](https://github.com/Waymon11/InkReader-ios/releases) 页面，下载 `InkReader.ipa` 即可。未签名 IPA 需要通过 SideStore / AltStore 等自签方式安装到手机，具体步骤见 [安装指南](安装指南.md)。

## 构建

项目用 XcodeGen 管理工程，仓库里不含 `.xcodeproj`。本机构建先安装 XcodeGen，然后：

```bash
xcodegen generate
open InkReader.xcodeproj
```

用 Xcode 选择 iOS 目标编译即可。签名配置按需自行设置。

仓库里的 GitHub Actions 工作流会在每次 push 到 `main` 时自动构建一个未签名的 IPA，作为 Artifact 上传，可从 Actions 运行页面下载。

## 目录

```
InkReader/            应用源码（Swift）
  Services/           网络代理、热更新、配置
  Views/              界面
  WebAssets/          内置前端资源
  Assets.xcassets/    图标
ios-update/           前端热更新清单
project.yml           XcodeGen 配置
```

## 许可

MIT。详见 [LICENSE](LICENSE)。
