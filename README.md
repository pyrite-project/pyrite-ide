<div align="center">

# <image src="assets/icons/app_icon.webp" height="30" width="30"/> PyriteIDE

<a href="https://github.com/pyrite-project/pyrite-ide/blob/main/LICENSE">
<img src="https://img.shields.io/badge/license-AGPL-green?style=for-the-badge&labelColor=333333&color=4CAF50" alt="License"/>
</a>
<a href="https://github.com/pyrite-project/pyrite-ide/stargazers">
<img src="https://img.shields.io/github/stars/pyrite-project/pyrite-ide.svg?style=for-the-badge&logo=github&labelColor=333333&color=FFD700" alt="GitHub Stars"/>
</a>
<a href="https://flutter.dev">
<img src="https://img.shields.io/badge/Platform-Flutter-02569B?style=for-the-badge&logo=flutter&logoColor=white" alt="Platform"/>
</a>



一个现代化，强大，且跨平台的 MicroPython IDE
A modern and powerful MicroPython IDE designed for cross-platform use


#### [官方网站](https://pyrite.flowecho.org) | [Release 下载](https://github.com/pyrite-project/pyrite-ide/releases)

#### [QQ 用户交流群 Pyrite Project #1](https://qm.qq.com/q/hQviIqr0gU)


![banner](assets/docs/banner.webp)

</div>

PyriteIDE 将本地项目、MicroPython 开发板与日常开发工具整合进同一个工作区：从编写代码、连接设备，到同步文件、运行脚本与管理版本，无需在多个工具之间反复切换。

## 主要特性

1. **编辑器与语言服务** — 多标签编辑、会话恢复、可配置 LSP，以及面向不同开发板组合的 MicroPython Stubs Layers。
2. **完整的设备工作流** — 通过 USB 串口连接 REPL，在编辑器中运行或中断脚本，并在本地与开发板之间上传、下载文件；覆盖冲突会在执行前确认。
3. **内置 Git 工作区** — 查看状态与差异、暂存更改、创建提交、管理分支和历史记录，并完成 Pull / Push 等常用操作。
4. **可控的插件系统** — 使用内置 Python Runtime 运行 UI、Service 与 Data 插件，支持 PYRIX 安装、权限声明与监控，以及主题、语言包和 Stubs 等数据贡献。
5. **响应式跨平台体验** — 桌面端提供本地终端与串口能力，Android 侧针对 USB 串口和开发板文件操作优化布局。

## 项目类型

在“本地项目”下方查看项目名（未设置时显示根目录名）。点击名称可以查看和复制完整路径，右侧的“⋮”打开项目操作菜单。本地文件树各级均为目录优先，组内按所选方式排序。设备文件树保持独立的排序规则。

“新建项目”可以创建目录；已有的普通文件夹可以通过“初始化当前目录”补齐项目文件。新建普通文件夹只创建目录。IDE 只检查工作区根目录，优先读取 `project.toml`，不会因为打开目录就自动写入配置。清单识别失败时，IDE 会提示原因并按普通文件夹显示，仍可编辑和使用 Git。项目同步和项目内脚本试跑会暂停，避免意外扩大同步范围。选择“修复项目配置”查看原因，保存修复后 IDE 会重新识别。

在“项目设置”里修改项目名不会重命名目录。MPy 项目还可修改设备源码根和入口脚本。保存时只更新涉及的字段；清单有未保存编辑或在弹窗打开后被外部修改时，请先处理冲突再重试。

例如，要编辑整个仓库、只同步 `src/` 到开发板，在仓库根目录放置 `project.toml`：

```toml
kind = "mpy"
name = "循迹小车"

[device]
root = "src"
entry = "main.py"
```

- **MPy**：`root` 默认 `"."`，`entry` 相对于它，默认 `"main.py"`。使用工作区内的相对路径，不支持越界或链接映射。项目同步始终将设备源码根映射到板端 `/`，例如 `src/lib/a.py` ↔ `/lib/a.py`，与设备文件树当前选中的目录无关。`.pyrsyncignore` 仍放在工作区根，规则写作 `src/lib/a.py`，在双向预览中默认不勾选。预览时可以重新勾选软忽略的文件；项目清单、Git 控制文件与 `.pyrsyncignore` 不参与 MPy 同步。手动上传、下载仍以手动选择的目标为准。
- **试跑**：`Ctrl/Cmd+R` 软复位后运行当前编辑内容，不会保存、上传依赖或改为运行 `entry`。启用切换脚本目录时，按同一源码根映射工作目录。设备根以外的项目脚本不能试跑。依赖修改后，先保存并显式同步。
- **Plugin**：`kind = "plugin"`。在“项目设置”中可修改插件名称、ID 和版本，写入 `plugin.toml`。只有 `plugin.toml` 的旧目录可选择“迁移到新版项目格式”，新增独立项目清单并按需补充忽略规则，不改插件声明或源码，也不会升级 Manifest。打开项目不会安装或执行插件。
- **Exploration**：`kind = "exp"`。在新建弹窗中点击灰色的 Exploration 五次可解锁本次创建，只生成最小项目清单。Exploration 和插件项目都可编辑，但不提供整仓设备同步和项目脚本板端试跑。
- **本地状态**：MPy 项目手动连接串口成功后，将端口偏好记录在 `.pyrite/device.json`，下次只提示扫描到的对应端口，不自动切换或连接；全局自动重连设置独立。`project.toml` 应随源码提交，`/.pyrite/` 应由 Git 忽略；该目录不参与 IDE 的设备传输，也不要加入分发包。手建项目首次保存偏好时，必要的忽略规则只写到私有目录内。若记录已被 Git 跟踪，IDE 会提示并跳过保存，不会修改索引。

清单无效时仍可编辑；修复后保存或刷新文件树即可重新识别。关闭项目保留已打开的编辑标签。

## 支持平台

项目的 GitHub Actions 会在 `v*` 标签发布时构建以下目标：

| 平台 | 发布产物 | 主要能力 |
| --- | --- | --- |
| Windows (Windows10 1607及更新版本) | ZIP | 桌面终端、USB 串口、完整工作区 |
| macOS | App ZIP | 桌面终端、USB 串口、完整工作区 |
| Linux | tar.gz | 桌面终端、USB 串口、完整工作区 |
| Android | 分 ABI APK | 移动布局、USB 串口、开发板文件 |

普通用户下载对应的文件解压或安装即可使用。

Linux 平台需提前安装 libmpv-dev 和 mpv：

```bash
# Debian/Ubuntu系
sudo apt install libmpv-dev mpv
# Arch系
sudo pacman -S mpv
# Fedora
sudo dnf install mpv
# openSUSE
sudo zypper install mpv
```

## 快速开始

### 下载发行版

前往 [Releases](https://github.com/pyrite-project/pyrite-ide/releases)，下载与你的平台对应的构建产物并解压或安装。

### 从源码构建

准备好 Git、Flutter `3.44.4` 及目标平台所需的开发工具。原生组件的构建还需要 Rust 工具链。

```bash
git clone --recursive https://github.com/pyrite-project/pyrite-ide.git
cd pyrite-ide
flutter pub get
```

若仓库不是通过 `--recursive` 克隆，请先执行：

```bash
git submodule update --init --recursive
```

首先请设置 `SERIOUS_PYTHON_SITE_PACKAGES` 环境变量，请将 `...` 处替换为项目根目录：

```bash
export SERIOUS_PYTHON_SITE_PACKAGES=".../assets/python_runtime_boot"
```

针对你的**目标平台**，打包 `python_runtime_boot.zip`，这里以 `Linux` 为例：

```bash
dart run serious_python:main package "assets/python_runtime_boot" --platform Linux --asset "assets/python_runtime_boot.zip" --verbose
```

Linux 平台需提前安装 libmpv-dev 和 mpv：

```bash
# Debian/Ubuntu系
sudo apt install libmpv-dev mpv
# Arch系
sudo pacman -S mpv
# Fedora
sudo dnf install mpv
# openSUSE
sudo zypper install mpv
```

运行命令开始编译：

```bash
flutter build linux --release --verbose
```

其中的 `--release` 和 `--verbose` 均为可选参数，须特别注意，若目标平台为 `Android` 或 `MacOS`，须传入 `--no-tree-shake-icons` 参数

## 插件开发

PyriteIDE 插件以 PYRIX 分发，并通过 `plugin.toml` 声明类型、平台与权限：

| 类型 | 适用场景 |
| --- | --- |
| `ui` | 页面、控件与用户交互 |
| `service` | 后台任务、设备监听与同步服务 |
| `data` | 主题、语言包与 MicroPython Stubs |

插件运行时、生命周期、SDK API、权限模型、组件树与打包方式见 [插件开发文档](PLUGIN_DEVELOPMENT.md)。

## 参与开发

欢迎通过 [Issues](https://github.com/pyrite-project/pyrite-ide/issues) 报告问题或提出建议，也欢迎提交 Pull Request。提交前请运行：

```bash
dart format .
flutter analyze --no-fatal-infos lib test
flutter test
```

项目中没有引入 Riverpod 注解或路由生成器，推荐使用传统写法：

## 开源许可

PyriteIDE 基于 [GNU Affero General Public License v3.0](./LICENSE) 开源。
