#requires -Version 5.1
param(
    [string]$XcmDirectory = '',
    [switch]$Check
)
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'La instalacion global de XCross CLI requiere Windows.' }

function Find-IntegrationPython {
    foreach ($name in @('py','python')) {
        if (-not (Get-Command $name -ErrorAction SilentlyContinue)) { continue }
        $prefix = @()
        if ($name -eq 'py') { $prefix = @('-3') }
        try {
            $checkArgs = $prefix + @('-c', 'import sys; raise SystemExit(0 if sys.version_info >= (3, 10) else 1)')
            & $name @checkArgs *> $null
            if ($LASTEXITCODE -eq 0) { return @{ Tool=$name; Prefix=$prefix } }
        }
        catch { }
    }
    return $null
}

$python = Find-IntegrationPython
if (-not $python) {
    if ($Check) { throw 'La comprobacion requiere Python 3.10+. Ejecuta el instalador sin -Check para preparar Python; -Check no instala nada.' }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw 'No hay Python 3.10+ ni winget. Instala Python desde https://www.python.org/downloads/windows/ (activa Add Python to PATH), abre otra terminal y repite este instalador.'
    }
    Write-Host 'Instalando Python 3.13 para integrar XCross Mobile...' -ForegroundColor Cyan
    & winget install --id Python.Python.3.13 --exact --source winget --scope user --accept-source-agreements --accept-package-agreements --disable-interactivity
    if ($LASTEXITCODE -ne 0) { throw 'No se pudo instalar Python. Revisa el error de winget y vuelve a ejecutar este instalador.' }
    $paths = @()
    foreach ($scope in @('Machine','User')) {
        $value = [Environment]::GetEnvironmentVariable('Path', $scope)
        if ($value) { $paths += ($value -split ';') }
    }
    $paths += ($env:PATH -split ';')
    $env:PATH = (($paths | Where-Object { $_ -and $_.Trim() } | Select-Object -Unique) -join ';')
    $python = Find-IntegrationPython
    if (-not $python) { throw 'Python se instalo, pero no se encuentra en esta terminal. Abre otra terminal y repite el instalador.' }
}

$helper = Join-Path $PSScriptRoot 'integrate_xcm.py'
$arguments = @($python.Prefix) + @($helper)
if ($XcmDirectory) { $arguments += @('--target', $XcmDirectory) }
if ($Check) { $arguments += '--check' }
& $python.Tool @arguments
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
if (-not $Check) {
    Write-Host 'XCross Mobile 0.2.0 integrada. Build local en este PC: xcm deps; xcm build.' -ForegroundColor Cyan
    Write-Host 'Con la IPA compilada: xcm mobile setup .\dist\XCrossMobile.ipa' -ForegroundColor Cyan
}
