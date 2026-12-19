function Read-SharedUtf8Lines {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$Attempts = 25,
        [int]$DelayMilliseconds = 200
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
    $lastError = $null
    for ($attempt = 0; $attempt -lt $Attempts; $attempt++) {
        try {
            $stream = [System.IO.FileStream]::new(
                $Path,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Read,
                [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
            try {
                $reader = [System.IO.StreamReader]::new($stream, [System.Text.UTF8Encoding]::new($false), $true)
                try { $text = $reader.ReadToEnd() }
                finally { $reader.Dispose() }
            }
            finally { $stream.Dispose() }
            if ([string]::IsNullOrEmpty($text)) { return @() }
            return @($text -split '\r?\n')
        }
        catch [System.IO.IOException] {
            $lastError = $_.Exception
            if ($attempt + 1 -lt $Attempts) { Start-Sleep -Milliseconds $DelayMilliseconds }
        }
    }
    throw "Could not read event stream after a bounded retry: $($lastError.Message)"
}

# First visible CLI item, not the provider's time-to-first-token. Never log content.
function Wait-WorkerFirstItem {
    param($Child, [string]$EventsPath, [datetime]$StartUtc, [int]$TimeoutSeconds)
    try {
        $stream = [IO.File]::Open($EventsPath, 'Open', 'Read', 'ReadWrite,Delete')
        try {
            $reader = [IO.StreamReader]::new($stream)
            $prefix = ''
            do {
                $prefix += $reader.ReadToEnd()
                if ($prefix -match '"type"\s*:\s*"item\.(started|completed)"') {
                    return [long]([datetime]::UtcNow - $StartUtc).TotalMilliseconds
                }
                if ($prefix.Length -gt 65536 -or $Child.HasExited) { break }
                $left = [int]($TimeoutSeconds * 1000 - ([datetime]::UtcNow - $StartUtc).TotalMilliseconds)
                if ($left -le 0) { break }
                [void]$Child.WaitForExit([Math]::Min(200, $left))
            } while ($true)
        }
        finally { $stream.Dispose() }
    }
    catch [IO.IOException] { return $null }
}

function Get-EventEvidence {
    param([string]$EventsPath, [string]$ProbeToken)
    $commands = [Collections.Generic.List[object]]::new()
    $probes = @()
    $parseErrors = $outputChars = $tools = 0
    $usage = [ordered]@{ turns=0; input_tokens=0L; cached_input_tokens=0L; uncached_input_tokens=0L
        output_tokens=0L; reasoning_output_tokens=0L; cache_write_input_tokens=0L; cache_hit_ratio=$null }
    foreach ($line in (Read-SharedUtf8Lines -Path $EventsPath)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $event = $line | ConvertFrom-Json -ErrorAction Stop
            if ($event.type -eq 'item.completed' -and $null -ne $event.item) {
                $item = $event.item
                if ($item.type -in 'command_execution','file_change','mcp_tool_call','web_search','collab_tool_call') { $tools++ }
                if ($item.type -ne 'command_execution') { continue }
                $text = [string]($item.command -join ' ')
                $outputChars += ([string]$item.aggregated_output).Length
                $commands.Add([pscustomobject]@{
                    sequence = $commands.Count + 1
                    command = $text
                    exit_code = if ($null -ne $item.exit_code) { [int]$item.exit_code }
                    status = [string]$item.status
                })
                if ($ProbeToken -and ([string]$item.aggregated_output).Contains($ProbeToken)) {
                    $probes += @{exit_code=$item.exit_code; output=$ProbeToken}
                }
            }
            # Each completed CLI turn already includes every model request in that turn.
            if ($event.type -eq 'turn.completed' -and $null -ne $event.usage) {
                $u = $event.usage
                $usage.turns++
                foreach ($field in 'input_tokens','cached_input_tokens','output_tokens','reasoning_output_tokens','cache_write_input_tokens') {
                    $usage[$field] += [long]$u.$field
                }
            }
        }
        catch { $parseErrors++ }
    }
    $usage.uncached_input_tokens = $usage.input_tokens - $usage.cached_input_tokens
    if ($usage.input_tokens -gt 0) { $usage.cache_hit_ratio = [math]::Round($usage.cached_input_tokens / $usage.input_tokens, 6) }
    return [pscustomobject]@{
        Commands = $commands.ToArray()
        Usage = if ($usage.turns) { $usage }
        ProbeCommands = $probes
        ParseErrors = $parseErrors
        OutputChars = $outputChars
        ToolItems = $tools
    }
}

function ConvertTo-CommandRecord {
    param($Item)
    $text = $Item.command
    $length = $text.Length
    $hash = Get-Sha256Text -Text $text
    if ($length -gt 500) {
        $end = if ([char]::IsHighSurrogate($text[496])) { 496 } else { 497 }
        $text = $text.Substring(0, $end) + '...'
    }
    return [ordered]@{
        sequence = $Item.sequence; command = $text; exit_code = $Item.exit_code; status = $Item.status
        original_length = $length; text_truncated = ($length -gt 500); sha256 = $hash
    }
}

function New-CommandEvidence {
    param([array]$Commands, [string[]]$Required)
    $ok = @($Commands | Where-Object { $_.exit_code -eq 0 })
    $failed = @($Commands | Where-Object { $null -ne $_.exit_code -and $_.exit_code -ne 0 })
    $tail = @(@($ok | Select-Object -Last 50) + @($failed | Select-Object -Last 20) |
        Sort-Object sequence | ForEach-Object { ConvertTo-CommandRecord $_ })
    $missing = $false
    $proof = @(
        foreach ($selector in $Required) {
            # Last literal match against the full command. A later failure supersedes a pass.
            $match = $Commands | Where-Object { $_.command.Contains($selector, [StringComparison]::Ordinal) } | Select-Object -Last 1
            if (!$match -or $match.exit_code -ne 0 -or $match.status -ne 'completed') { $missing = $true }
            $entry = if ($match) { ConvertTo-CommandRecord $match } else { [ordered]@{sequence=$null} }
            $entry.selector_sha256 = Get-Sha256Text $selector
            $entry
        }
    )
    $clipped = @($Commands | Where-Object { $_.command.Length -gt 500 }).Count -gt 0
    $dropped = $tail.Count -lt $Commands.Count
    return [ordered]@{
        total=$Commands.Count; succeeded=$ok.Count; failed=$failed.Count
        truncated=($clipped -or $dropped); text_truncated=$clipped; list_truncated=$dropped
        commands=$tail; acceptance=$proof; acceptance_evidence_missing=$missing
    }
}
