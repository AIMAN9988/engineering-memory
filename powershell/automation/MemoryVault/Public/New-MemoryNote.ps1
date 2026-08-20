function New-MemoryNote {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TierPath,
        [Parameter(Mandatory)][ValidateSet('decision','observation','pattern','episode')][string]$Type,
        [Parameter(Mandatory)][string]$Slug,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Content
    )

    if (-not (Test-Path -LiteralPath $TierPath -PathType Container)) {
        throw "TIER_PATH_MISSING: $TierPath"
    }
    if ($Slug -notmatch '^[a-z0-9]+(-[a-z0-9]+)*$') { throw "SLUG_MALFORMED: $Slug" }
    if ($Id -notmatch '^mem-\d{4}-\d{2}-\d{2}-[a-z0-9-]+$') { throw "ID_MALFORMED: $Id" }

    # Suffix selection, id derivation, content rewrite, and CreateNew form one retry unit.
    # IOException from the stream constructor means a concurrent writer claimed the name first;
    # advance to the next suffix and recompute all three before retrying.
    $maxRetries   = 100
    $attempt      = 0
    $stamp        = $null
    $suffix       = $null
    $collided     = $false
    $fileName     = $null
    $target       = $null
    $finalId      = $null
    $finalContent = $null
    $bytes        = $null
    $stream       = $null

    while ($true) {
        if ($attempt -gt $maxRetries) {
            throw "FILE_CREATE_EXHAUSTED: cannot create unique file for slug '$Slug' in '$TierPath' after $maxRetries retries"
        }

        if ($attempt -eq 0) {
            $collided = $false
            $suffix   = $null
            $fileName = "$Type--$Slug.md"
        } elseif ($attempt -eq 1) {
            $collided = $true
            $stamp    = (Get-Date).ToString('yyyyMMdd-HHmmss')
            $suffix   = $stamp
            $fileName = "$Type--$Slug--$stamp.md"
        } else {
            $collided = $true
            $suffix   = "$stamp-$($attempt - 1)"
            $fileName = "$Type--$Slug--$suffix.md"
        }

        $target       = Join-Path $TierPath $fileName
        $finalId      = if ($collided) { "$Id--$suffix" } else { $Id }
        $finalContent = if ($collided) {
            $Content -replace ('(?m)^(id:\s+)' + [regex]::Escape($Id) + '\s*$'), ('${1}' + $finalId)
        } else { $Content }
        $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($finalContent)

        # Scan before opening the stream: if $finalId is already claimed by a different file,
        # throw immediately without creating anything.  Files at $target are excluded: if $target
        # already exists (same-slug collision), FileMode.CreateNew will throw IOException and
        # trigger the retry with a new timestamped $finalId; the exclusion prevents that
        # collision from being mis-reported as an id conflict.
        $existingIds = @(
            foreach ($mdFile in (Get-ChildItem -LiteralPath $TierPath -Filter '*.md' -File)) {
                if ($mdFile.FullName -eq $target) { continue }
                $filePath = $mdFile.FullName
                try {
                    $fileText = Get-Content -LiteralPath $filePath -Raw -Encoding utf8
                } catch {
                    throw "ID_SCAN_UNREADABLE: $filePath - $($_.Exception.Message)"
                }
                if ($null -ne $fileText) {
                    $m = [regex]::Match($fileText, '(?m)^id:\s+(\S+)\s*$')
                    if ($m.Success) { $m.Groups[1].Value }
                }
            }
        )
        if ($existingIds -contains $finalId) { throw "ID_ALREADY_PRESENT: $finalId" }

        try {
            $stream = [System.IO.FileStream]::new(
                $target,
                [System.IO.FileMode]::CreateNew,
                [System.IO.FileAccess]::Write,
                [System.IO.FileShare]::None
            )
            break
        } catch [System.IO.IOException] {
            $attempt++
        }
    }

    try {
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
    } finally {
        $stream.Dispose()
    }

    $hash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash

    return [pscustomobject]@{
        Path     = $target
        FileName = $fileName
        Id       = $finalId
        Collided = $collided
        ByteHash = $hash
    }
}
