# Aturan lint zapret-id. Dipakai tests/Lint.Tests.ps1.
@{
    Severity = @('Error', 'Warning', 'Information')

    Rules    = @{
        PSUseSingularNouns = @{
            Enable        = $true
            # 'Dns' singkatan, bukan jamak (Enable-ZidSecureDns). 'Data' & 'Windows' = default PSSA.
            NounAllowList = @('Data', 'Windows', 'Dns')
        }
    }
}
