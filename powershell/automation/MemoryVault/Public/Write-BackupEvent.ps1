function Write-BackupEvent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LogPath,
        [Parameter(Mandatory)][hashtable]$Event
    )

    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

    $record = [ordered]@{ timestamp = (Get-Date).ToString('o') }
    foreach ($k in $Event.Keys) { $record[$k] = $Event[$k] }
    $line = ($record | ConvertTo-Json -Depth 5 -Compress) + "`n"

    $dir = [IO.Path]::GetDirectoryName($LogPath)
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $maxAttempts = 5
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        try {
            [System.IO.File]::AppendAllText($LogPath, $line, $utf8NoBom)
            return
        }
        catch [System.IO.IOException] {
            if ($attempt -ge $maxAttempts) {
                throw "EVENT_LOG_WRITE_FAILED: $($_.Exception.Message)"
            }
            Start-Sleep -Milliseconds (50 * $attempt)
        }
    }
}
