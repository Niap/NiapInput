# Niap输入法 (NiapInput)

打中文拼音、实时预览并输出自然地道英文的 macOS 原生离线输入法。

## 核心能力

- **全离线内置翻译**：内置 `llama-server`（Metal GPU 加速）+ 腾讯 **Hy-MT3 1.8B (Q4_K_M)** 专用翻译模型，不依赖网络与外部 API。
- **雾凇拼音内核**：内置 `librime 1.19.0` + `rime-ice`（雾凇拼音），整句组词准确率高，预编译词库秒开。
- **整句缓冲 + 实时英文预览**：
  - 正常打拼音、按 `Space` / `1-5` 选词组句，中文留在浮窗缓冲；
  - 停顿约 `220ms` 后浮窗下方自动实时预览地道英文；
  - 按 **`Enter`** 直接上屏英文（预览已就绪时 0ms 秒出）；
  - 按 **`Shift + Enter`** 直接上屏原中文；
  - 按 **`Esc`** 取消当前拼音或清空整句缓冲。
- **快捷键与风格**：
  - 轻按 **`Shift`**：快速在「中→英」和「英文直出 (ABC)」间切换；
  - **`Ctrl + Shift + M`**：在「中→英 / 纯中文 / 英文直出」三模式间循环切换；
  - 菜单栏支持切换英文风格（自然地道 / 日常口语 / 专业正式 / 简洁精炼）。

## 构建与安装（macOS）

前置依赖：Xcode Command Line Tools、`brew install llama.cpp`。

```bash
# 1. 拉取 librime、雾凇拼音词库及本地 Hy-MT3 1.8B 模型（模型不会提交到 Git）
./scripts/setup.sh

# 2. 编译打包自包含的 build/NiapInput.app
./scripts/build.sh

# 3. 安装到 ~/Library/Input Methods/NiapInput.app 并注册启用
./scripts/install.sh
```

> 海外网络拉取模型如更偏好 HuggingFace，可使用 `USE_HUGGINGFACE=1 ./scripts/setup.sh`。

安装后在「系统设置 → 键盘 → 输入法 → 编辑 → +」中添加 **Niap输入法 / NiapInput** 即可使用。
运行日志位于 `~/Library/Logs/NiapInput/`。
