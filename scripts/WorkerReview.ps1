#Requires -Version 7.0
# Main Codex only. The Worker never writes this decision.
[CmdletBinding()]
param(
    [Parameter(Mandatory, ParameterSetName='record')]
    [ValidatePattern('^\d{8}T\d{9}Z-[0-9a-f]{8}\z')][string]$RunId,
    [Parameter(Mandatory, ParameterSetName='record')]
    [ValidateSet('passed','failed','needs-review')][string]$Decision,
    [Parameter(Mandatory, ParameterSetName='record')]
    [ValidateLength(1,1000)][ValidateScript({ $_.Trim().Length -gt 0 })][string]$Evidence,
    [Parameter(ParameterSetName='record')][ValidateRange(0,100000)][int]$ReworkCount,
    [Parameter(ParameterSetName='record')][ValidateRange(0,100000)][int]$MainAgentInterventions,
    [Parameter(Mandatory, ParameterSetName='report')][switch]$Report,
    [Parameter(ParameterSetName='report')][ValidateRange(0,1000000000)][decimal]$CachedPerMillion,
    [Parameter(ParameterSetName='report')][ValidateRange(0,1000000000)][decimal]$UncachedPerMillion,
    [Parameter(ParameterSetName='report')][ValidateRange(0,1000000000)][decimal]$OutputPerMillion,
    [string]$RunRoot
)
$ErrorActionPreference = 'Stop'
if (!$RunRoot) {
    $root = if ($env:CODEX_DEEPSEEK_WORKER_ROOT) { $env:CODEX_DEEPSEEK_WORKER_ROOT }
            else { Join-Path $env:LOCALAPPDATA 'CodexDeepSeekWorker' }
    $RunRoot = Join-Path $root 'runs'
}
$RunRoot = [IO.Path]::GetFullPath($RunRoot)

function Read-RunStatus([string]$Id) {
    $dir = Get-Item -LiteralPath (Join-Path $RunRoot $Id)
    if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Invalid run directory.' }
    $status = Get-Content -LiteralPath (Join-Path $dir.FullName 'status.json') -Raw | ConvertFrom-Json
    if ($status.run_id -cne $Id) { throw 'Run ID mismatch.' }
    return $status
}

if ($PSCmdlet.ParameterSetName -eq 'record') {
    $status = Read-RunStatus $RunId
    $dir = Join-Path $RunRoot $RunId
    if ($status.runner_state -notin 'completed','failed','timed_out','interrupted') { throw 'Run has no terminal status.' }
    if ($Decision -eq 'passed') {
        if ($status.runner_state -ne 'completed' -or !$status.evidence_complete -or $status.acceptance_evidence_missing) {
            throw 'Cannot pass without completed execution and required evidence.'
        }
        if ($status.sandbox -eq 'workspace-write' -and (!$status.changed_files -or !$status.acceptance_required)) {
            throw 'Write acceptance requires changes and a declared command check.'
        }
        if ($status.acceptance_required) {
            $bundle = Get-Content -LiteralPath (Join-Path $dir 'commands.json') -Raw | ConvertFrom-Json
            if ($bundle.acceptance.Count -ne $status.acceptance_required -or $bundle.acceptance_evidence_missing) {
                throw 'Incomplete command evidence.'
            }
            foreach ($check in $bundle.acceptance) {
                if ($check.status -ne 'completed' -or $check.exit_code -ne 0) { throw 'Unsuccessful acceptance command.' }
            }
        }
    }
    $json = [ordered]@{
        run_id=$RunId; reviewed_at_utc=[datetime]::UtcNow.ToString('o'); decision=$Decision.ToLowerInvariant()
        evidence=$Evidence; rework_count=$ReworkCount; main_agent_interventions=$MainAgentInterventions
    } | ConvertTo-Json
    $tmp = Join-Path $dir ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::WriteAllText($tmp, $json)
        [IO.File]::Move($tmp, (Join-Path $dir 'acceptance.json'))
    }
    finally { [IO.File]::Delete($tmp) }
    $json
    return
}

$rates = @('CachedPerMillion','UncachedPerMillion','OutputPerMillion' | Where-Object { $PSBoundParameters.ContainsKey($_) })
if ($rates.Count -in 1,2) { throw 'Supply all three per-million rates or none.' }

# Count all attempts in the numerator, including unreviewed and failed work.
function Measure-Runs([array]$Rows) {
    $sum = [ordered]@{total=$Rows.Count; passed=0; failed=0; needs_review=0; unreviewed=0; missing_usage=0
        input_tokens=0L; cached_input_tokens=0L; output_tokens=0L; reasoning_output_tokens=0L
        duration_seconds=0.0; rework_count=0; main_agent_interventions=0; cache_hit_ratio=$null; tokens_per_pass=$null}
    foreach ($row in $Rows) {
        $st = $row.status
        $review = $row.review
        if (!$st.usage) { $sum.missing_usage++ }
        foreach ($name in 'input_tokens','cached_input_tokens','output_tokens','reasoning_output_tokens') {
            $sum[$name] += [long]$st.usage.$name
        }
        $sum.duration_seconds += $st.duration_seconds
        $sum.rework_count += $review.rework_count
        $sum.main_agent_interventions += $review.main_agent_interventions
        switch ($review.decision) {
            'passed' { $sum.passed++ }
            'failed' { $sum.failed++ }
            'needs-review' { $sum.needs_review++ }
            default { $sum.unreviewed++ }
        }
    }
    $sum.uncached_input_tokens = $sum.input_tokens - $sum.cached_input_tokens
    if ($sum.input_tokens) { $sum.cache_hit_ratio = [math]::Round($sum.cached_input_tokens / $sum.input_tokens, 6) }
    if ($sum.passed -and !$sum.missing_usage) {
        $sum.tokens_per_pass = [math]::Round(($sum.input_tokens + $sum.output_tokens) / $sum.passed, 2)
    }
    if ($rates.Count -eq 3 -and !$sum.missing_usage) {
        $cost = ($sum.cached_input_tokens * $CachedPerMillion + $sum.uncached_input_tokens * $UncachedPerMillion +
            $sum.output_tokens * $OutputPerMillion) / 1000000
        $sum.estimated_cost = [math]::Round([decimal]$cost, 9)
        $sum.estimated_cost_per_pass = if ($sum.passed) { [math]::Round([decimal]$cost / $sum.passed, 9) }
    }
    return $sum
}

$skipped = 0
$rows = @(foreach ($dir in Get-ChildItem -LiteralPath $RunRoot -Directory) {
    if ($dir.Name -cnotmatch '^\d{8}T\d{9}Z-[0-9a-f]{8}$') { continue }
    try {
        $st = Read-RunStatus $dir.Name
        if ($st.runner_state -notin 'completed','failed','timed_out','interrupted') { continue }
        $path = Join-Path $dir.FullName 'acceptance.json'
        $review = if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json }
        if ($review -and $review.run_id -cne $dir.Name) { throw 'Review ID mismatch.' }
        [pscustomobject]@{status=$st; review=$review; task_type=$st.task_type; effort=$st.reasoning_effort}
    }
    catch { $skipped++ }
})
$result = Measure-Runs $rows
$result.skipped_invalid = $skipped
$result.groups = @(foreach ($group in $rows | Group-Object task_type, effort) {
    $stats = Measure-Runs $group.Group
    $stats.task_type = $group.Group[0].task_type
    $stats.reasoning_effort = $group.Group[0].effort
    $stats
})
$result | ConvertTo-Json -Depth 5
