#requires -Version 5.1
param(
    [string]$IpaPath = '',
    [string]$XcmDirectory = ''
)
$ErrorActionPreference = 'Stop'
try {
    if ($env:OS -ne 'Windows_NT') { throw 'Este asistente requiere Windows.' }
    Add-Type -AssemblyName System.Windows.Forms
    if (-not $IpaPath) {
        $nearby = Join-Path $PSScriptRoot 'XCrossMobile.ipa'
        if (Test-Path -LiteralPath $nearby -PathType Leaf) {
            $IpaPath = $nearby
        } else {
            $picker = New-Object System.Windows.Forms.OpenFileDialog
            $picker.Title = 'Selecciona XCrossMobile.ipa, descargada del workflow de GitHub'
            $picker.Filter = 'Aplicacion iOS (*.ipa)|*.ipa'
            $picker.CheckFileExists = $true
            if ($picker.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
                Write-Host 'Cancelado. No se modifico la instalacion.'
                exit 0
            }
            $IpaPath = $picker.FileName
            $picker.Dispose()
        }
    }
    if (-not (Test-Path -LiteralPath $IpaPath -PathType Leaf)) { throw 'No se encuentra la IPA seleccionada.' }
    $IpaPath = (Resolve-Path -LiteralPath $IpaPath).Path
    if (-not $XcmDirectory) {
        $XcmDirectory = Join-Path $env:LOCALAPPDATA 'Programs\XCrossCLI'
        if (-not (Test-Path -LiteralPath (Join-Path $XcmDirectory 'windows-cli.ps1'))) {
            $folder = New-Object System.Windows.Forms.FolderBrowserDialog
            $folder.Description = 'Selecciona la carpeta de XCross CLI v1.5.4 que contiene windows-cli.ps1'
            if ($folder.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
                Write-Host 'Cancelado. No se modifico la instalacion.'
                exit 0
            }
            $XcmDirectory = $folder.SelectedPath
            $folder.Dispose()
        }
    }
    if (-not (Test-Path -LiteralPath $XcmDirectory -PathType Container)) { throw 'No se encuentra la carpeta de XCross CLI.' }
    $XcmDirectory = (Resolve-Path -LiteralPath $XcmDirectory).Path
    # Match integrate_xcm.py: a checkout root contains the scripts in windows,
    # while the normal global installation contains them directly.
    $checkoutScripts = Join-Path $XcmDirectory 'windows'
    if (Test-Path -LiteralPath (Join-Path $checkoutScripts 'windows-cli.ps1') -PathType Leaf) {
        $XcmDirectory = $checkoutScripts
    }
    $installer = Join-Path $PSScriptRoot 'integration\install-xcm-mobile.ps1'
    $xcmScript = Join-Path $XcmDirectory 'windows-cli.ps1'
    if (-not (Test-Path -LiteralPath $xcmScript -PathType Leaf)) { throw 'La carpeta seleccionada no contiene windows-cli.ps1.' }
    Write-Host 'XCross Mobile - instalacion inicial' -ForegroundColor Cyan
    Write-Host 'Conecta el iPhone por USB, desbloquealo y manten XCross Mobile cerrada.'
    Write-Host 'El asistente puede pedirte iniciar sesion con Apple y emparejar el dispositivo.'
    & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $installer -XcmDirectory $XcmDirectory
    if ($LASTEXITCODE -ne 0) { throw 'La integracion del CLI no pudo completarse. Revisa el mensaje anterior.' }
    # Invoke the selected, patched CLI directly. Its mobile command forwards
    # --xcm-script to Python, avoiding a second PowerShell parameter binder.
    & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $xcmScript mobile setup $IpaPath
    if ($LASTEXITCODE -ne 0) { throw 'La instalacion no pudo verificarse. Revisa el mensaje anterior.' }
    Write-Host ''
    Write-Host 'Instalacion USB verificada. Abre XCross Mobile para completar la configuracion y probar Renovar ahora.' -ForegroundColor Green
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
