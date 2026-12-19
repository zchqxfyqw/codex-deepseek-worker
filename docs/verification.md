# Verification

## v0.4.0 on 2026-12-19

Windows, portable PowerShell 7.6.4, Codex CLI `0.147.0`, `deepseek-flash` (DeepSeek V4.1 Flash), [Responses API](https://api-docs.deepseek.com/guides/responses_api/), Runner contract `4`. The model alias and CLI behavior can change. Tests used text, local files and no network access for worker tools. The CLI still contacts the provider.

## Offline checks

Run `pwsh -NoProfile -File ./tests/run-tests.ps1`. The 25 local checks passed. The suite uses a fake CLI to test installer and rollback behavior, a portable runtime override, command routing, timeout cleanup, Git boundaries and review gates. A 510-character command and 100-command history exercise independent truncation flags. Two simulated turn events verify usage addition. Review tests cover missing work, failed commands, failed runs, duplicate decisions and caller-supplied prices.

## Reproducing the input spike

Keep the source fixed at `4878c2e` in a disposable checkout. Ask for one PowerShell read of `release-manifest.json`, `docs/verification.md` and `CHANGELOG.md`. Compare model, CLI and contract in under 80 words. Keep effort at `max` for the first comparison. The two checked runs read the same 13,777 characters. Only the installed worker changes. Record `turn.completed.usage` once per completed turn.

| Run | Commands | Input | Cached | Uncached | Output | Reasoning within output | Seconds |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Original audit | 1 | 94,914 | 46,464 | 48,450 | 2,619 | 2,331 | 17.375 |
| Old repeat | 1 | 94,266 | 90,496 | 3,770 | 2,345 | 2,087 | 16.496 |
| v0.4.0 max | 1 | 14,300 | 8,192 | 6,108 | 1,791 | 1,499 | 11.204 |
| v0.4.0 lightweight low | 1 | 14,182 | 5,632 | 8,550 | 1,643 | 1,370 | 10.454 |

Both new runs identified the outdated model and version, matched the CLI and contract, and left the checkout unchanged. The max repeat used 84.8% fewer input tokens. Its uncached input increased compared with the unusually warm old repeat. This is a single-machine observation, with no claim about billing or future cache hits.

### Controls

| Max effort, minimal response | Old input | v0.4.0 input |
| --- | ---: | ---: |
| Return a marker without tools | 7,693 or 44,793 | 4,891 |
| Print a marker in one command | 89,753 | 9,918 |
| Print two markers in sequential calls | 134,827 | 15,048 |

- On this CLI, specifying `-c` before and after `exec` caused the subcommand list to replace top-level overrides. A loopback experiment with dummy credentials observed the loss of a test environment-key override. The old routing allowed extra tool descriptions into requests. The launcher now sends all overrides at one level and disables both multi-agent feature flags.
- With the local configuration, a synthetic loopback provider saw 12 top-level tool entries shrink to 5. Serialized tool definitions shrank from 43,582 to 6,305 characters. These are JSON characters. They do not identify the provider's exact token allocation.
- The loopback returned 42 input tokens per response. Two requests in one CLI turn produced 84 in the final usage. The model sees context when choosing a command and again when reading its result. Repeated context explains why a tiny command can be expensive. Actual request counts can vary with batching. Neither command count nor turn count measures provider requests exactly.
- Cached tokens are included in input. Reasoning is included in output. Compare total, uncached, and reasoning separately. No real keys, prompts, project contents, or full provider payloads are needed for a synthetic replay.

## Isolated real write and independent review

A PowerShell delivery rule used `-gt 99` for a free-delivery threshold of 99 inclusive. A pre-run check failed at 99. The high-effort Worker changed only `Delivery.ps1` to `-ge 99`. Its seventh command invoked `& ./verify.ps1` separately and exited zero. The main agent inspected the one-line diff and independently passed five cases. Input was 30,536, including 24,960 cached. Output was 2,033 and duration was 15.494 seconds.

An independent read-only reviewer received the rule and the two files without the earlier diagnosis. It reported the boundary behavior and identified a missing pickup case at 99. The main agent verified that case separately. Input was 10,443 and output was 680. These runs exercised the installed v0.4.0 runner from `3131b56`. Subsequent reporting and documentation updates do not change the model requests.

## Release Checklist

- Run `pwsh ./tests/run-tests.ps1` and confirm exit code 0.
- Confirm no tracked file contains a machine-specific absolute path or secret.
- Confirm `skill/deepseek-worker` contains only `SKILL.md` and `agents/openai.yaml`.
- Confirm the installer dry-run creates no files.
- Review the pinned GitHub Action SHA before publishing the workflow.
- Perform one real read-only and one isolated temporary-repository write smoke test with DeepSeek V4.1 Flash; do not use a production repository.
- Update `CHANGELOG.md` for user-visible changes.
