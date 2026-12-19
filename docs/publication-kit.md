# Publication kit

## Codex DeepSeek Worker v0.4.0

A Windows PowerShell 7 runner and explicit Codex skill for bounded tasks with DeepSeek V4.1 Flash. This community integration keeps execution, task acceptance, and usage reporting separate.

## 发布说明

v0.4.0 修复了 Codex CLI 0.147.0 下配置覆盖失效的问题，减少了重复输入。默认推理强度调整为 `high`，保留 `max`，新增轻量只读审计和独立盲审。主控可以核对命令、记录验收、按任务类型汇总用量。完整对照和限制见[验证记录](verification.md)。

## Release checklist

1. Confirm the tracked tree is clean, versions agree, offline checks pass, and isolated real tasks have evidence.
2. Run `pwsh -NoProfile -File ./scripts/New-ReleasePackage.ps1` from the intended commit. Inspect the ZIP and `SHA256SUMS.txt`. Install the extracted ZIP and check `-Doctor` and source provenance.
3. Verify the pushed commit, Windows CI result, and tag target. Attach the versioned ZIP and checksum file. Download both and compare hashes.
4. Keep local run artifacts, configuration, secrets, and machine paths out of public notes.
