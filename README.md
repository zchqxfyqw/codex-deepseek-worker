# Codex DeepSeek Worker

Codex DeepSeek Worker is a Windows PowerShell wrapper that lets a main Codex CLI instance delegate bounded, well-scoped tasks to a separate DeepSeek V4.1 Flash worker session. It is a community integration for [Codex CLI](https://github.com/openai/codex), not an OpenAI or DeepSeek product.

## 中文简介

`$deepseek-worker` 是一个显式调用的 Codex Skill：主 Codex 负责理解目标、划定权限和最终验收，DeepSeek V4.1 Flash 通过独立 Codex CLI 进程完成边界明确的检索、编码、测试和自审，再返回紧凑、可核验的证据包。它适合把大量常规执行交给成本较低的模型，同时保留 Codex 的工作区、沙箱、Git 归因和质量把关能力。

它不会修改 Codex Desktop 的默认模型，也不会静默回退到 OpenAI 或其他 Provider。默认只读、工具禁网、会话不持久化；写入和联网必须按任务明确授权。生产写入、数据库迁移、部署、凭据和重大安全决策仍由主 Codex 直接处理。

常用调用：

```text
$deepseek-worker 使用 quota-first 完整完成这个有边界的任务：自行检索、实现、测试、纠错和自审；主 Codex 只验收紧凑证据。范围：……；验收：……。
```

### v0.4.0

默认推理强度调整为 `high`。小型只读任务可以使用 `-Lightweight`，独立复核可以使用 `-BlindReview`。主控可以单独记录验收结果，按任务类型和推理强度汇总用量。参见[中文说明](README.zh-CN.md)、[验证记录](docs/verification.md)和[更新日志](CHANGELOG.md)。

## Problem

Main Codex sessions are convenient for open-ended work, but every turn consumes model quota. A bounded task such as "read this module and list the risks", "implement this one change", or "run the offline tests and summarize" does not need to consume premium main-model context. This project runs those tasks in a separate, cheaper worker session and returns compact runner evidence plus a short model summary that the main session can verify instead of repeating the work.

The runner is intentionally not a general-purpose remote agent. It does not call DeepSeek automatically, does not change the main Codex default model, and does not widen permissions. A `completed` runner state means execution completed, not that task acceptance passed. Optional `-ResultFile` and `-RunRoot` paths must be outside the coordinated worktree so Runner artifacts cannot become project changes.

## Architecture

```text
main Codex CLI
  |
  +-- skill/deepseek-worker (concise invocation instructions)
  |
  +-- codex-deepseek-exec.ps1  (runner: coordination, artifacts, timeout, diff)
        |
        +-- codex-deepseek.ps1 (launcher: fixed profile/model/provider, key via env)
              |
              +-- codex exec (separate child Codex CLI process)
```

The install layout is:

```text
%LOCALAPPDATA%\CodexDeepSeekWorker\     runner scripts, key file, model catalog, run artifacts
$CODEX_HOME\skills\deepseek-worker\     SKILL.md, agents/openai.yaml
$CODEX_HOME\deepseek-worker.config.toml transparent reference profile (does not touch config.toml)
```

`CODEX_HOME` defaults to `%USERPROFILE%\.codex` when unset. `CODEX_DEEPSEEK_WORKER_ROOT` can override the install root for testing or custom layouts.
`CODEX_DEEPSEEK_KEY_FILE` can point to an existing restricted key file without placing the key value in an environment variable or command line.

## Trust Boundary

- The worker session defaults to `read-only`, no network, and `--ephemeral`. `implement` tasks opt into `workspace-write`; network stays off unless the caller explicitly passes `-AllowNetwork`.
- The worker shares `CODEX_HOME` so Codex reuses one Windows sandbox state, but runs through a dedicated `deepseek-worker` profile. The launcher strips thread and permission environment hooks; pins the provider, model, approvals, and disabled features at CLI priority; and discovers conventional `[mcp_servers.<name>]` declarations in user/project config so those servers are disabled for the child invocation.
- The runner records Git before/after state and attributes newly changed files separately from files that were already dirty. Touching a pre-existing dirty file is a review warning, not by itself a failed run.
- Production writes, deployments, database or schema migrations, credentials, destructive operations, and material security decisions remain under the main Codex agent's direct authorization and review.
- Process exit, timeout, cleanup, and Git hard boundaries determine `runner_state`. Command evidence is a Runner fact used by the main Codex for task acceptance, but an intermediate failed command does not alone rewrite a successful process state. `summary.txt` is a non-authoritative model summary and may use plain text or Markdown.

"No network" controls tools started inside the Worker sandbox. The prompt and selected repository context are necessarily sent to the configured DeepSeek API; do not delegate secrets or data that policy forbids sending to that provider.

## Verified Compatibility

The 2026-12-19 verification targets Windows, PowerShell 7, Codex CLI `0.147.0`, the `deepseek-flash` alias (DeepSeek V4.1 Flash) and Runner contract 4. See the [verification record](docs/verification.md) for the scope of the text-only checks.

DeepSeek now documents native [Responses API support](https://api-docs.deepseek.com/guides/responses_api/). Provider support does not replace this integration's live smoke tests after model or CLI changes.

## Quick Start

Prerequisites:

- Windows with a non-Store PowerShell 7 installation (MSI recommended; portable builds can use `CODEX_DEEPSEEK_PWSH_PATH`)
- Git available on `PATH`
- Codex CLI available as `codex` on `PATH` (verified with `0.147.0`; other versions produce a warning and should pass `-WorkspaceProbe`), or `CODEX_DEEPSEEK_CODEX_PATH` set to the CLI you want to use
- A DeepSeek API key

Install from a local clone:

```powershell
pwsh ./scripts/Install-DeepSeekWorker.ps1 -WhatIf
pwsh ./scripts/Install-DeepSeekWorker.ps1
pwsh "$env:LOCALAPPDATA\CodexDeepSeekWorker\Set-DeepSeekKey.ps1"
```

The installer does not call the network and never accepts a key on the command line. `Set-DeepSeekKey.ps1` prompts with a masked `Read-Host -AsSecureString` and writes a restricted-ACL key file.

For a reproducible install, download the versioned ZIP and `SHA256SUMS.txt` from the [v0.4.0 release](../../releases/tag/v0.4.0), verify the checksum, extract it, and run the same installer commands from the extracted directory. Avoid installing from a floating branch when reproducibility matters.

Check health and plan a run:

```powershell
pwsh "$env:LOCALAPPDATA\CodexDeepSeekWorker\codex-deepseek-exec.ps1" -Doctor
pwsh "$env:LOCALAPPDATA\CodexDeepSeekWorker\codex-deepseek-exec.ps1" -Workdir . -Prompt "Review src for error handling gaps." -Mode audit -DryRun
```

After a Codex upgrade, or when diagnosing `Access denied`, run one real no-network workspace probe:

```powershell
pwsh "$env:LOCALAPPDATA\CodexDeepSeekWorker\codex-deepseek-exec.ps1" -Workdir . -WorkspaceProbe
```

The installed Worker profile uses Codex's preferred `elevated` Windows sandbox for reliable workspace writes. This may require the one-time native sandbox setup, but it does not mean running Codex itself as administrator. The probe creates, reads, and deletes one uniquely named temporary file at the worktree root; it never repairs ACLs automatically.

The skill is installed at `$CODEX_HOME\skills\deepseek-worker` and triggers only when explicitly named as `$deepseek-worker` or when the user explicitly asks for the configured DeepSeek worker.

## Typical Prompts

Audit:

```text
Use $deepseek-worker for this bounded review. Workdir: the current repo.
Audit src/worker.go for unhandled errors and unsafe path handling.
Return a compact findings list; do not edit files.
```

Implement:

```text
Use $deepseek-worker for this bounded change. Workdir: the current repo.
Implement the retry removal described in issue #42, keep changes within src/,
and run the offline unit tests for that package.
```

Quota-first:

```text
Use $deepseek-worker for this bounded task in quota-first mode. Workdir: the current repo.
Discover the relevant code, implement the small API change, run the offline tests,
and return the compact evidence bundle so the main session can review instead of redoing it.
```

## Modes

| Mode | Sandbox | Purpose |
| --- | --- | --- |
| `audit` | `read-only` (default) | Inspect, analyze, review. No file changes. |
| `implement` | `workspace-write` | Complete a bounded change and its relevant verification. |
| `quota-first` | caller-chosen | Own discovery, implementation, tests, and self-review; return a compact evidence bundle. |

Mode defaults from sandbox: `read-only` implies `audit`; `workspace-write` implies `implement` unless `-Mode` is given.

### Effort and verification

- Use `-Lightweight` for a short read-only audit with a bounded excerpt or a single targeted read. It defaults to `low`. Standard runs default to `high`. Set `-ReasoningEffort low|high|max` explicitly when appropriate.
- Use `-BlindReview` for a separate audit of the original requirement without prior conclusions. Both templates require `-Mode audit -Sandbox read-only`. Pick one per run.
- Use `-TaskType` for a stable label such as `regression`. For writes, specify the standalone check in the prompt and pass a unique, case-sensitive literal using `-AcceptanceCommand`. The last matching full command wins. A match can include a quoted string or file read, so verify what actually ran. Prefer `'& ./verify.ps1'` over just a filename.

From a PowerShell 7 session in a disposable Git fixture with that check, capture the run and inspect the evidence.

```powershell
$worker = Join-Path $env:LOCALAPPDATA 'CodexDeepSeekWorker'
$run = & "$worker\codex-deepseek-exec.ps1" -Workdir . -Mode implement -Sandbox workspace-write `
    -TaskType regression -Prompt 'Fix the inclusive threshold in Delivery.ps1 only. Then run & ./verify.ps1 alone.' `
    -AcceptanceCommand '& ./verify.ps1' | ConvertFrom-Json
$run | Select-Object run_id, runner_state, usage, artifact_path
```

Read the five compact files and check the change independently. Only after verification, the main agent can record a single final decision per run.

```powershell
& "$worker\WorkerReview.ps1" -RunId $run.run_id -Decision passed -Evidence 'Scoped diff checked and five tests rerun' -ReworkCount 0 -MainAgentInterventions 0
& "$worker\WorkerReview.ps1" -Report
```

Choose `passed`, `failed` or `needs-review`. The review is separate from `status.json`. A write pass requires a change and a declared, successful command. No result is inferred from the summary. For custom run locations pass the same `-RunRoot`. Use only non-sensitive review notes.

## Concurrency Boundary

Independent worktrees can run in parallel. The runner uses a per-Git-root named mutex plus a process registration keyed by PID and process start time. A `workspace-write` run excludes every other Worker run in the same worktree; a `read-only` run conflicts with an active `workspace-write` run. There is no same-worktree bypass. Use separate Git worktrees when parallel writes are intentional.

The registration registry lives under the system temp directory. `-Doctor` reports stale registrations without mutating them; a real run removes stale entries while holding the coordination guard.

## Quota Saving Rationale

In `quota-first`, the Worker owns discovery, implementation, relevant tests, correction, and self-review for the bounded task. The main session reads the compact bundle first and does not repeat evidence-backed exploration. Low-risk work normally needs only the compact result; medium-risk work adds targeted diff/test review; production, security, credentials, migrations, deployments, and destructive work remain under direct main-agent authorization and verification.

This saves premium-model context only when the main session does not redo the same work. It may intentionally spend more DeepSeek tokens to finish and self-correct within one run. Usage evidence separates cached input, uncached input, output, reasoning output, duration, and command counts so cost and speed can be evaluated independently rather than by raw token totals alone.

`WorkerReview.ps1 -Report` groups terminal runs by task type and effort. It divides total measured tokens across attempts by the number of passes. Missing usage suppresses per-pass figures for the affected group. To estimate costs, supply all three unit prices in the same currency using `-CachedPerMillion`, `-UncachedPerMillion` and `-OutputPerMillion`. This excludes main-model cost and provider discounts. Historical rates can vary. See [measurement notes](docs/verification.md).

## Hard Limits and Failure Behavior

- The complete Worker process tree is held in a Windows Job Object. Default timeout is 45 minutes (2700 seconds); timeout or runner cleanup terminates descendants before artifact collection.
- In `quota-first`, the default budget is 45 minutes. The Runner reserves a bounded closeout window (five minutes at the default) for deterministic checks and a concise summary; caller-selected shorter budgets use a proportionally shorter closeout window.
- The runner requires PowerShell 7, rejects `WindowsApps` Store aliases, prepends the verified runtime to the child `PATH`, and reports the selected path/version in `-Doctor` and run artifacts.
- There is no automatic retry.
- Failed checks may be diagnosed and rerun inside the same Worker session. A failed whole run stops: the skill does not automatically redispatch, switch provider, weaken permissions, or make the main agent redo the task.
- There is no silent model or provider fallback: the dedicated profile supplies the complete DeepSeek provider, Responses wire format, and model catalog, while the launcher pins the profile, model ID, approval policy, disabled feature settings, and discovered MCP disables at CLI priority. It rejects caller attempts to override those boundaries.
- The prompt is passed via stdin, is not persisted after the run, and never contains the API key.
- Key material is read from a file and injected through the `DEEPSEEK_API_KEY` environment variable, never through argv, prompts, artifacts, or logs.

## Limitations

- The runner scripts are Windows-focused (PowerShell process launch, `taskkill` process-tree termination, NTFS ACL handling).
- The public templates are verified against a specific Codex CLI and DeepSeek model version; later versions may change config or protocol behavior.
- The worker has no automatic quota budgeting; users control how much work is delegated.
- `summary.txt` is a model-authored aid, not the result authority; the main session should rely on Runner facts and review risk-relevant evidence.
- A failed or timed-out run with workspace changes is marked `unverified_partial_changes`. `-ResultFile` still receives the Runner's terminal envelope, but the run is not automatically retried, committed, or moved to another worktree. The Worker leaves Git staging and commits to the main Codex.
- The launcher disables conventional section-based MCP declarations, including Desktop servers declared in those sections. A deliberately unusual or future configuration source is not a cryptographic isolation boundary; review `-DryRun`, `-Doctor`, and release smoke-test logs after changing Codex configuration or version.
- The installer does not add the install directory to `PATH`; call scripts by full path.

## Upgrade and Uninstall

Upgrade from a newer clone:

```powershell
pwsh ./scripts/Install-DeepSeekWorker.ps1 -Force
```

`-Force` performs a staged upgrade, records hashes in `installed-manifest.json`, and preserves the replaced managed files in a timestamped manual-rollback backup under the install root. Failed installation transactions attempt automatic rollback; a successful upgrade leaves the backup for manual recovery. The key and run history are not part of the managed-file replacement set. When using custom `CODEX_HOME`, worker root, or portable PowerShell paths, set the same environment variables during upgrade and uninstall.

The Skill always invokes the current installed Runner by exact path. If an older release left a product-owned `%APPDATA%\npm\codex-deepseek-exec.ps1`, a `-Force` upgrade backs it up and replaces it with a thin forwarder. An unrecognized script at that path is never overwritten.

Uninstall:

```powershell
pwsh "$env:LOCALAPPDATA\CodexDeepSeekWorker\Uninstall-DeepSeekWorker.ps1" -WhatIf
pwsh "$env:LOCALAPPDATA\CodexDeepSeekWorker\Uninstall-DeepSeekWorker.ps1" -RemoveKeyFile -RemoveProfileConfig -RemoveRunArtifacts
```

By default the key file, per-profile config, backups, and run artifacts are kept. Use the corresponding switches only when you intentionally want to delete them. Because the profile remains managed state, reinstall after a default uninstall with `-Force`, or uninstall with `-RemoveProfileConfig` when a clean reinstall is intended.

## Security

See [SECURITY.md](SECURITY.md) for reporting and the trust model. See [docs/trust-boundary.md](docs/trust-boundary.md) for a detailed boundary walkthrough.
For maintainers, [docs/publication-kit.md](docs/publication-kit.md) contains the proposed GitHub description, topics, release notes, announcement copy, and publication checklist.

## Repository Layout

```text
scripts/                 launcher, runner, installer, key config, uninstaller
config/                  per-profile TOML template and model catalog template
skill/deepseek-worker/   skill package (SKILL.md, agents/openai.yaml)
docs/                    architecture, trust boundary, verification details
tests/                   offline static tests and CI entry point
.github/                 CI workflow, issue templates, PR template
```

## Disclaimer

This project is provided as-is, without warranty, and is not affiliated with, endorsed by, or sponsored by OpenAI or DeepSeek. Use at your own risk. Verify model availability, pricing, data handling, and API terms before production use.
