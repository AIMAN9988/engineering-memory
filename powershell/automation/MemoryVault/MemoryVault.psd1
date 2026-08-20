@{
    RootModule        = 'MemoryVault.psm1'
    ModuleVersion     = '1.0.0'
    GUID              = '6f4a2c1e-9d3b-4e77-9a21-5c8f0b7d2e10'
    Author            = 'memory-vault'
    Description       = 'Safety-controlled memory vault write and backup toolkit.'
    PowerShellVersion = '7.0'
    FunctionsToExport = @(
        'Resolve-MemoryVault','Test-MemoryVaultIsGenuineLink','Test-HydrationState','Test-NoteAdmission',
        'Test-ScopeCompliance','Test-CredentialSafety','Initialize-VaultRepository','Invoke-ScopeCommit',
        'New-MemoryNote','Write-BackupEvent','Get-BackupStatus','Restore-MemoryVault',
        'Select-GitCountLine','Select-GitRemoteHead'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
