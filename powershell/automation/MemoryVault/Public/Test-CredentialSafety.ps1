function Test-CredentialSafety {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$DenylistPath
    )

    if (-not (Test-Path -LiteralPath $DenylistPath -PathType Leaf)) {
        throw "CREDENTIAL_DENYLIST_MISSING: $DenylistPath"
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "CREDLINT_PATH_MISSING: $Path"
    }

    try {
        $denylist = Get-Content -LiteralPath $DenylistPath -Raw -Encoding utf8 | ConvertFrom-Json
    } catch {
        throw "CREDENTIAL_DENYLIST_INVALID_JSON: $DenylistPath"
    }
    $lines = @(Get-Content -LiteralPath $Path -Encoding utf8)
    $matchesFound = [System.Collections.Generic.List[object]]::new()

    for ($i = 0; $i -lt $lines.Count; $i++) {
        foreach ($rule in $denylist.rules) {
            if ([regex]::IsMatch($lines[$i], $rule.pattern)) {
                $matchesFound.Add([pscustomobject]@{
                    RuleId   = $rule.id
                    Category = $rule.category
                    Line     = $i + 1
                })
            }
        }
    }

    return [pscustomobject]@{
        Path             = $Path
        IsCredentialSafe = ($matchesFound.Count -eq 0)
        Matches          = @($matchesFound)
        RuleSetVersion   = [int]$denylist.ruleSetVersion
    }
}
