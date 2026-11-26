# ComfyUI 图形控制台 / ComfyUI Console Launcher

[![](https://img.shields.io/badge/powered_by-dsh-4D6BFE?style=flat-square&logo=deepseek&logoColor=white)](https://github.com/deepseek-ai/deepseek-harness)
[![version](https://img.shields.io/github/v/release/NethielChou/comfyui-console-launcher?style=flat-square)](https://github.com/NethielChou/comfyui-console-launcher/releases)

**中文** · [English](README.en.md)

一个给 [ComfyUI](https://github.com/comfyanonymous/ComfyUI) 用的桌面控制面板：**把黑色命令行窗口藏到后台**，用按钮启动 / 停止 / 重启服务、打开网页、看日志，并支持"低显存模式"。

零第三方依赖 —— 只用 Windows 自带的 **PowerShell 5.1 + WPF**。

![运行中](screenshots/running.png)

---

## 它解决什么问题

ComfyUI 的官方启动脚本会留下一个黑乎乎的命令行窗口：

- 关掉窗口 = 服务跟着停，容易误关；
- 想看日志得在最前面翻滚动条；
- 换"低显存模式"得手改 bat；
- 不知道服务到底起没起来，只能反复刷新浏览器。

这个控制台把命令行窗口完全隐藏，用一个深色面板接管所有操作。

## 功能

| 功能 | 说明 |
|---|---|
| 隐藏后台启动 | 服务在隐藏的 cmd 里跑，看不到黑窗，关面板不影响服务 |
| 启停重启 | 一键启动 / 停止 / 重启，自动清理残留进程 |
| 就绪检测 | 轮询 `127.0.0.1:8188` 是否 Listen，最长等 300 秒，带读秒进度条 |
| 低显存模式 | 下拉切换 `--lowvram`，选择会记住 |
| 实时日志 | 每 3 秒刷新最后 28 行，INFO/WARN/ERROR 分级着色 |
| 显存监控 | 自动读 `nvidia-smi`，带进度条 |
| 队列显示 | 实时显示运行中 / 排队任务数 |
| 打开网页 | 一键打开 `http://127.0.0.1:8188` |
| 命令行模式 | `-Action start/stop/restart/status/open/log`，可脚本化 |

### 三个安全能力

1. **停服前检查队列** —— 有任务在跑 / 排队时弹窗二次确认，避免误杀正在出图的任务。
2. **单实例保护** —— 双击多次不会开出一堆面板，第二次会激活已有窗口。
3. **外部实例提示** —— 检测到服务是被别的方式启动的（日志不可见），顶部显示琥珀色提示条，点"重启接管"即可接管。

## 界面

| 未启动 | 低显存模式 |
|---|---|
| ![未启动](screenshots/stopped.png) | ![低显存](screenshots/lowvram.png) |

| 队列确认 | 外部实例提示 |
|---|---|
| ![队列确认](screenshots/queue-confirm.png) | ![外部实例](screenshots/external-banner.png) |

## 环境要求

- Windows 10 / 11
- Windows PowerShell 5.1（系统自带）
- 一个能正常启动的 ComfyUI（通常带 `main\run_nvidia_gpu.bat` 或类似启动脚本）

## 安装

1. 下载本仓库的 `ComfyUI控制台.ps1` 和 `ComfyUI控制台.bat`
   （或从 [Releases](https://github.com/NethielChou/comfyui-console-launcher/releases) 下载 `ComfyUI-Console.ps1` / `ComfyUI-Console.bat`，附件用英文名只为跨平台下载兼容，可自行改回中文名）
2. 放到 **ComfyUI 根目录**（即包含 `main\run_nvidia_gpu.bat` 的那一层）

目录结构应该像这样：

```
你的 ComfyUI\
├── main\
│   └── run_nvidia_gpu.bat      ← 你的原启动脚本（不改动）
├── ComfyUI控制台.ps1            ← 放这里
└── ComfyUI控制台.bat            ← 放这里
```

3. 双击 `ComfyUI控制台.bat`

### 配置输出目录（可选）

控制台会按这个优先级找你的输出目录：

1. `logs\console_config.txt` 里的 `output_dir=`
2. 从 `main\run_nvidia_gpu.bat` 的 `--output-directory` 参数自动解析（支持 `%VAR%` 变量）
3. 回退到 `main\ComfyUI\output`

要手动指定，新建 `logs\console_config.txt`：

```ini
output_dir=D:\MyComfyOutput
```

### 低显存模式说明

首次使用低显存模式时，控制台会自动生成 `main\run_nvidia_gpu_lowvram.bat` —— 它是你原启动脚本的副本，**只在 python 启动行多加一个 `--lowvram`**。

原 `run_nvidia_gpu.bat` 不会被改动。

## 命令行模式

```powershell
# 查看状态（只读，安全）
powershell -NoProfile -ExecutionPolicy Bypass -File "ComfyUI控制台.ps1" -Action status

# 启动 / 停止 / 重启
... -Action start   -Mode normal
... -Action start   -Mode lowvram
... -Action restart -Mode lowvram
... -Action stop

# 打开网页 / 看日志
... -Action open
... -Action log
```

输出带机器可读行，方便脚本判断：

```
port8188=True
pid=19704
mode=lowvram
url=http://127.0.0.1:8188
output=Z:\...\ComfyUI-成品
log=E:\...\logs\comfyui_console.log
```

退出码：成功 `0`，失败 `1`。

## 常见问题

**双击没反应 / 一闪而过？**
先确认 `.ps1` 和 `.bat` 在同一层，且这个目录里有 `main\run_nvidia_gpu.bat`。

**显示"当前由旧入口启动"？**
说明服务是被别的脚本启动的，日志不在控制台里。点面板上的"重启接管"即可。

**启动超时？**
点"看日志"查看 `logs\comfyui_console.log` 最后几十行。常见原因：模型/节点加载失败、显存不足、端口被占用。如果是大模型，试试低显存模式。

**关掉面板后服务还在跑吗？**
在。面板只是 UI，关掉不影响服务。要停服务请点"停止服务"。

**日志文件位置**：`logs\comfyui_console.log`（超过 50MB 会在下次启动前轮转为 `.old`）

## 实现说明

- **UI**：WPF / XAML，深色主题，高 DPI 感知，`DispatcherTimer` 1 秒轮询，长任务不阻塞界面
- **后台**：隐藏 `cmd.exe` 执行启动脚本，输出重定向到日志；`< nul` 让脚本末尾的 `pause` 立即结束
- **日志解码**：ComfyUI 输出是 UTF-8、bat 里的中文是 GBK，同一文件混合编码 —— 逐行嗅探编码解码，并清理 ANSI 颜色码
- **就绪判断**：以 `127.0.0.1:8188` 处于 Listen 为唯一标准

## 已知限制

- 仅支持 Windows（依赖 PowerShell 5.1 + WPF）
- 端口固定 8188（ComfyUI 默认）
- 日志轮转只在启动前检查，服务运行中不切割
- 未做长时间 soak test

## 许可证

[MIT](LICENSE)

---

> 与 ComfyUI 官方无关，这是一个独立的外壳工具。