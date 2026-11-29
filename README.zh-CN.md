<p align="center">
  <img src="Ledger/Assets.xcassets/AppIcon.appiconset/icon-1024.png" alt="Ledger X 图标" width="96">
</p>

<h1 align="center">Ledger X</h1>

<p align="center"><a href="README.md">English</a> | 简体中文</p>

<p align="center">
  <b>把 Beancount 装进口袋的原生 iOS 记账 App</b><br>
  随手记账，看懂收支；账本始终是你自己的纯文本文件
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17%2B-1f6f4a?style=flat-square" alt="iOS 17+">
  <img src="https://img.shields.io/badge/iPhone%20%C2%B7%20iPad-1f6f4a?style=flat-square" alt="iPhone 与 iPad">
  <img src="https://img.shields.io/badge/SwiftUI-%E5%8E%9F%E7%94%9F-1f6f4a?style=flat-square" alt="原生 SwiftUI">
  <img src="https://img.shields.io/badge/Beancount-%E7%BA%AF%E6%96%87%E6%9C%AC-1f6f4a?style=flat-square" alt="Beancount 纯文本">
  <img src="https://img.shields.io/badge/%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87%20%2F%20English-1f6f4a?style=flat-square" alt="简体中文与 English">
</p>

<p align="center">
  <img src="docs/promo/hero.png" alt="Ledger X：口袋里的 Beancount" width="100%">
</p>

买完咖啡记一笔，月底看看钱花在哪，出差回来把垫付和回款对上——这些都能在手机上完成。账本仍是可读可改的 Beancount 纯文本，电脑上的 Fava、编辑器和 Git 照常使用。

## 界面一览

<p align="center">
  <img src="docs/promo/gallery.png" alt="记一笔、概览、明细与月历、账户、报表" width="100%">
</p>

## 能做什么

| | |
| --- | --- |
| ✍️ **随手记账** | 分类点选、计算器键盘；外币、换汇与手续费分开记清；草稿、复制、退款、多分录与源文本编辑 |
| 📊 **看懂变化** | 月度收支、明细搜索与月历，分类与商户统计，预算、年度回顾和现金流预测 |
| 🏦 **核对账户** | 余额核对、信用卡账单与还款、投资持仓，以及报销、备用金、个人往来和订阅 |
| 🧾 **整理资料** | 导入 CSV / XLSX 账单并查重，关联票据 |
| 🔐 **账本自己保管** | 本机文件夹、GitHub、GitLab、Gitea / Forgejo、WebDAV；多账本切换，离线先存，同步状态可查 |
| 🌗 **用得顺手** | 深色模式、12 种主题色、大字体、中英文、隐藏金额、面容 ID / 触控 ID、提醒 |

**[看图文介绍，逐项了解每个功能 →](docs/promo/introduction.md)**

## 安装

Ledger X 通过 IPA 源安装：在 SideStore、AltStore 或 Zeus 等工具里添加下面任一地址，用你自己的 Apple ID 签名（不经 App Store / TestFlight）。国内网络建议用镜像，安装包也会经镜像下载。镜像由第三方代理（gh-proxy.com）转发，信任程度低于 GitHub 直连；能直连时优先用 GitHub 地址。两种源里每个版本都带着安装包的 SHA256（与 Release 页面和发布说明里的一致），安装工具会据此核对下载的安装包。

用免费 Apple ID 签名的 App 每 7 天到期，到期后打不开。在 SideStore / AltStore 里刷新（Refresh）即可继续用，账本、草稿和设置都留在手机上，不会丢；保持刷新工具在后台自动刷新，就不用手动处理。

**开发版**：与改动相关的测试通过后才发布。发布说明列出实际验证范围。手机验收这一版之后，才在同一源码上做完整测试，并把同一个安装包转为正式版

```text
GitHub  https://raw.githubusercontent.com/iskerwin/ledger-x/ipa/dev.json
镜像    https://gh-proxy.com/https://raw.githubusercontent.com/iskerwin/ledger-x/ipa/mirror/dev.json
```

**正式版**：手机验收过的那个开发版安装包，版本号和构建号不变

```text
GitHub  https://raw.githubusercontent.com/iskerwin/ledger-x/ipa/release.json
镜像    https://gh-proxy.com/https://raw.githubusercontent.com/iskerwin/ledger-x/ipa/mirror/release.json
```

**Mac 版**：安装或更新到最新正式版都运行这一条（要求 macOS 14 及以上，安装包未经 Apple 公证）；开发版和预览包的 Mac 版在对应发布页的附件里

```sh
curl -fL https://github.com/iskerwin/ledger-x/releases/download/mac/LedgerMac.zip -o /tmp/LedgerMac.zip && ditto -x -k /tmp/LedgerMac.zip /Applications && open "/Applications/Ledger X.app"
```

每个版本的更新内容与验证记录见 [Releases](https://github.com/iskerwin/ledger-x/releases)。

## 先用演示账本试一遍

打开 App 选 **「先看看演示账本」**，不用注册、不用 Token、不用准备仓库，离线就能体验完整功能（数据均为虚构，修改只留在本机）。准备好记自己的账时，选 **「复制为我的空账本」** 保留账户与分类，或 **「在本机新建空账本」**，也可以连接自己的存储服务。

## 参与开发

[开发手册](docs/development/README.md) · [更新记录](CHANGELOG.md) · 问题反馈请用 [Issues](https://github.com/iskerwin/ledger-x/issues)

提 PR 前先读开发手册的 [02 记账与数据规范](docs/development/02-记账与数据规范.md)、[03 技术架构](docs/development/03-技术架构与代码导航.md) 和 [04 云端测试与发布](docs/development/04-云端测试与发布.md)。一件事一个 PR；本机运行 `uv run tools/ship.py check`，合并前「Ledger CI / gate」须通过且已同步最新 main；界面或交互改动先发预览包确认。PR 模板列出了 CHANGELOG、英文翻译、使用指南和手机验收清单的要求。只用虚构数据，不要提交真实账单或账号。

## 许可证

[MIT](LICENSE)

<sub>截图使用虚构演示数据。公开反馈时请不要上传真实账单、账号或交易编号。</sub>
