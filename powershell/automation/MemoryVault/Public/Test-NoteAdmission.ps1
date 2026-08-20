function Test-NoteAdmission {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [ValidateSet('portable','work')][string]$ExpectedScope
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "ADMISSION_PATH_MISSING: $Path"
    }

    $allowedKeys = @('id','type','title','scope','status','created','source_session',
                     'validated_by','confidence','supersedes','tags')
    $requiredSections = @('Decision','Rejected','Deciding constraint','Invalidated if','Evidence')
    $allowedTypes = @('decision','observation','pattern','episode')

    $violations = [System.Collections.Generic.List[string]]::new()
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding utf8
    $id = $null; $type = $null; $scope = $null

    $fm = [regex]::Match($raw, '(?s)\A---\r?\n(.*?)\r?\n---\r?\n')
    if (-not $fm.Success) {
        $violations.Add('NO_FRONTMATTER')
    } else {
        $seen = [System.Collections.Generic.List[string]]::new()
        foreach ($line in ($fm.Groups[1].Value -split '\r?\n')) {
            if ($line.Trim().Length -eq 0) { continue }
            $kv = [regex]::Match($line, '^([A-Za-z_]+):\s*(.*)$')
            if (-not $kv.Success) { $violations.Add("FRONTMATTER_MALFORMED_LINE"); continue }
            $key = $kv.Groups[1].Value
            $val = $kv.Groups[2].Value.Trim()
            if ($allowedKeys -notcontains $key) { $violations.Add("FRONTMATTER_UNKNOWN_KEY:$key") }
            if ($seen -contains $key) { $violations.Add("FRONTMATTER_DUPLICATE_KEY:$key") }
            $seen.Add($key)
            switch ($key) {
                'id'    { $id = $val }
                'type'  { $type = $val }
                'scope' { $scope = $val }
            }
        }
        foreach ($k in $allowedKeys) {
            if ($seen -notcontains $k) { $violations.Add("FRONTMATTER_MISSING_KEY:$k") }
        }
    }

    if ($type -and ($allowedTypes -notcontains $type)) { $violations.Add("TYPE_NOT_ALLOWED:$type") }
    if ($id -and ($id -notmatch '^mem-\d{4}-\d{2}-\d{2}-[a-z0-9-]+$')) { $violations.Add("ID_MALFORMED:$id") }

    if ($ExpectedScope -and $scope -and ($scope -ne $ExpectedScope)) {
        $violations.Add('SCOPE_MISMATCH')
    }

    $fileName = [IO.Path]::GetFileNameWithoutExtension($Path)
    $prefix = ($fileName -split '--')[0]
    if ($type -and $prefix -ne $type) { $violations.Add('FILENAME_TYPE_MISMATCH') }

    $positions = @()
    foreach ($section in $requiredSections) {
        $m = [regex]::Match($raw, "(?m)^##\s+$([regex]::Escape($section))\s*$")
        if (-not $m.Success) { $violations.Add("MISSING_SECTION:$section") } else { $positions += $m.Index }
    }
    if ($positions.Count -eq $requiredSections.Count) {
        for ($i = 1; $i -lt $positions.Count; $i++) {
            if ($positions[$i] -lt $positions[$i - 1]) { $violations.Add('SECTIONS_OUT_OF_ORDER'); break }
        }
    }

    return [pscustomobject]@{
        Path         = $Path
        IsAdmissible = ($violations.Count -eq 0)
        Id           = $id
        Type         = $type
        Scope        = $scope
        Violations   = @($violations)
    }
}
