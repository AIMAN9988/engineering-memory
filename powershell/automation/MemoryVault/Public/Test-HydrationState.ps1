function Test-HydrationState {
    [CmdletBinding(DefaultParameterSetName = 'ByAttributes')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'ByAttributes')][int]$Attributes,
        [Parameter(Mandatory, ParameterSetName = 'ByPath')][string]$Path
    )

    $FILE_ATTRIBUTE_OFFLINE               = 0x00001000
    $FILE_ATTRIBUTE_REPARSE_POINT         = 0x00000400
    $FILE_ATTRIBUTE_RECALL_ON_OPEN        = 0x00040000
    $FILE_ATTRIBUTE_PINNED                = 0x00080000
    $FILE_ATTRIBUTE_UNPINNED              = 0x00100000
    $FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS = 0x00400000

    if ($PSCmdlet.ParameterSetName -eq 'ByPath') {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
            throw "HYDRATION_PATH_MISSING: $Path"
        }
        $Attributes = [int](Get-Item -LiteralPath $Path -Force).Attributes
    }

    $blocking = [System.Collections.Generic.List[string]]::new()
    if ($Attributes -band $FILE_ATTRIBUTE_RECALL_ON_OPEN)        { $blocking.Add('RECALL_ON_OPEN') }
    if ($Attributes -band $FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS) { $blocking.Add('RECALL_ON_DATA_ACCESS') }
    if ($Attributes -band $FILE_ATTRIBUTE_OFFLINE)               { $blocking.Add('OFFLINE') }
    if ($Attributes -band $FILE_ATTRIBUTE_UNPINNED)              { $blocking.Add('UNPINNED') }

    return [pscustomobject]@{
        IsLocallyAvailable = ($blocking.Count -eq 0)
        IsPinned           = [bool]($Attributes -band $FILE_ATTRIBUTE_PINNED)
        IsPlaceholder      = [bool]($Attributes -band $FILE_ATTRIBUTE_REPARSE_POINT)
        BlockingFlags      = @($blocking)
        Attributes         = $Attributes
    }
}
