# Codex 用量监控

一个完全本地运行的原生 macOS 菜单栏 App，用于查看 Codex 的 Token、上下文占用、对话历史和每周额度。

Codex 用量监控只读取 `~/.codex/sessions/**/*.jsonl`，绝不会修改 Codex 数据。它不调用 OpenAI API，不上传提示词，也不保存对话正文。

## 已实现

- 菜单栏显示每周剩余额度
- 每周额度、已用百分比和重置倒计时
- 当前对话的输入、缓存、输出、推理及总 Token
- 根据最近一次请求输入推算当前上下文占用，不使用累计 Token 冒充上下文
- 今天及最近 7/14/30 天趋势
- 最近对话、缓存效率、长对话及上下文压缩诊断
- 每周额度低于 20% 时发送一次通知
- 增量 JSONL 偏移、文件监听和完整重建
- 本地索引保存在 `~/Library/Application Support/Codex Monitor/`
- 简体中文界面及深色模式

## 运行

需要 macOS 14 或更高版本，以及 Xcode 16 或更高版本。

直接运行开发版：

```sh
swift run CodexMonitor
```

构建可安装的 App：

```sh
./scripts/package_app.sh
open "dist/Codex 用量监控.app"
```

也可以将 `dist/Codex 用量监控.app` 拖入 `/Applications`。安装为普通 `.app` 后，才能使用“登录时启动”。

## 测试

```sh
swift test
```

如果受限终端无法启动 SwiftPM 自带的 Sandbox，可以使用：

```sh
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache" \
CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache" \
swift test --disable-sandbox
```

## 数据准确性

- **真实数据**：Codex 输出的累计 Token 和 10,080 分钟每周额度事件
- **衍生数据**：上下文百分比、缓存比例和使用建议
- **估算数据**：当前版本不提供费用或额度估算
- **不可用**：Codex 没有提供相应字段时明确显示

首次启动会快速读取每个对话的元数据和最新累计快照，因此可以迅速得到准确的对话总量。安装前的每日分布会先归入对话最后活动日；如需重建安装前的精确每日增量，请选择“设置 → 隐私与数据 → 完整重建索引”。

数据结构调研见 [CODEX_DATA_RESEARCH.md](CODEX_DATA_RESEARCH.md)，开发记录见 [PROJECT_ENGINEERING_LOG.md](PROJECT_ENGINEERING_LOG.md)。
