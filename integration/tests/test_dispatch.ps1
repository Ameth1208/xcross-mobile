#requires -Version 5.1
<#
Exercise the actual patched CLI functions without loading its UI or invoking
GitHub, winget, Apple authentication, or a physical device. Run with an exact
v1.5.4 checkout after applying integrate_xcm.py to it:

pwsh -NoProfile -File integration/tests/test_dispatch.ps1 -CliScript PATH/windows-cli.ps1
#>
param([Parameter(Mandatory=$true)][string]$CliScript)
$ErrorActionPreference = 'Stop'
$tokens = $null; $errors = $null
$tree = [System.Management.Automation.Language.Parser]::ParseFile($CliScript, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw 'The patched CLI does not parse.' }
$wanted = @('Test-XCrossMobileProject','Get-ProjectKind','Select-Project','Invoke-ProjectCommand',
    'Test-ProjectEnvironment','Initialize-Xcm','Invoke-XcmCommand','Invoke-MobileCommand')
$functions = @($tree.FindAll({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $wanted
}, $true))
if ($functions.Count -ne $wanted.Count) { throw 'Required integration functions are missing or duplicated.' }

$temporary = Join-Path ([IO.Path]::GetTempPath()) ('xcm-dispatch-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temporary | Out-Null
$moduleFolder = Join-Path $temporary 'cli'
New-Item -ItemType Directory -Path $moduleFolder | Out-Null
$definitions = Join-Path $moduleFolder 'definitions.ps1'
[IO.File]::WriteAllText($definitions, (($functions | ForEach-Object { $_.Extent.Text }) -join "`n`n"), [Text.Encoding]::UTF8)
foreach ($name in @('mobile_build.py','mobile_workflow.py','windows-cli.ps1')) {
    [IO.File]::WriteAllText((Join-Path $moduleFolder $name), '# fixture; never executed')
}
. $definitions

$script:Settings = @{ FlutterProject=''; SetupWorkflow='' }
$script:ProjectOverride = ''
$script:Calls = @()
$script:PreparePython = $false
$script:LegacyDeps = $false
$script:Limitation = $false
$script:ToolResult = $true
$script:LastFailure = ''
$script:Assertions = 0
function Save-Settings { }
function Msg([string]$En,[string]$Es) { return $Es }
function Write-Title([string]$Text) { }
function Write-Warn([string]$Text) { }
function Write-Fail([string]$Text) { $script:LastFailure = $Text }
function Get-IpaPython { return @{Tool='fixture-python';Prefix=@('-3')} }
function Get-MobileBuildPython {
    param([switch]$Install)
    $script:PreparePython = [bool]$Install
    return (Get-IpaPython)
}
function Invoke-InteractiveTool([string]$Tool,[string[]]$Arguments) {
    $script:Calls += @{Tool=$Tool;Arguments=$Arguments}
    return $script:ToolResult
}
function Invoke-Tool([string]$Tool,[string[]]$Arguments) { return (Invoke-InteractiveTool $Tool $Arguments) }
function Invoke-XtoolCommand([string[]]$Arguments) { return (Invoke-InteractiveTool 'xtool' $Arguments) }
function Invoke-IpaCommand([string[]]$Arguments) { return (Invoke-InteractiveTool 'ipa' $Arguments) }
function Show-XcodeLimitation { $script:Limitation = $true }
function Install-Dependencies { $script:LegacyDeps = $true; return $true }
function Test-Tool([string]$Name) { return $true }
function Test-XcrossSavedIdentity { return $true }
function Test-IpaEnvironment { return (Invoke-InteractiveTool 'ipa-doctor' @()) }

function Assert-True([bool]$Condition,[string]$Message) {
    $script:Assertions++
    if (-not $Condition) { throw $Message }
}
function Assert-LastCall([string]$Tool,[string[]]$Arguments) {
    Assert-True ($script:Calls.Count -gt 0) 'No backend was called.'
    $actual = $script:Calls[-1]
    Assert-True ($actual.Tool -ceq $Tool) ('Unexpected backend: ' + $actual.Tool)
    $expectedJson = ConvertTo-Json -InputObject @($Arguments) -Compress
    $actualJson = ConvertTo-Json -InputObject @($actual.Arguments) -Compress
    Assert-True ($actualJson -ceq $expectedJson) ("Unexpected arguments.`nExpected: $expectedJson`nActual: $actualJson")
}
function Write-Marker([string]$Directory,[object]$Value) {
    $json = ConvertTo-Json -InputObject $Value -Depth 8 -Compress
    [IO.File]::WriteAllText((Join-Path $Directory 'xcross-project.json'), $json, [Text.Encoding]::UTF8)
}

try {
    $project = Join-Path $temporary 'Mobile space & [literal]'
    New-Item -ItemType Directory -Path $project | Out-Null
    [IO.File]::WriteAllText((Join-Path $project 'Package.swift'), '// fixture')
    [IO.File]::WriteAllText((Join-Path $project 'xtool.yml'), 'version: 1')
    $marker = @{schema=1;name='XCross Mobile';bundleIdentifier='com.xcross.mobile';buildBackend='xtool-local'}
    Write-Marker $project $marker
    Assert-True (Test-XCrossMobileProject $project) 'Exact project marker was not recognized.'
    foreach ($invalid in @(
        @{schema='1';name='XCross Mobile';bundleIdentifier='com.xcross.mobile';buildBackend='xtool-local'},
        @{schema=$true;name='XCross Mobile';bundleIdentifier='com.xcross.mobile';buildBackend='xtool-local'},
        @{schema=1;name='xcross mobile';bundleIdentifier='com.xcross.mobile';buildBackend='xtool-local'},
        @{schema=1;name='XCross Mobile';bundleIdentifier='com.other.app';buildBackend='xtool-local'},
        @{schema=1;Name='XCross Mobile';bundleIdentifier='com.xcross.mobile';buildBackend='xtool-local'},
        @{schema=1;name='XCross Mobile';bundleIdentifier='com.xcross.mobile'},
        @{schema=1;name='XCross Mobile';bundleIdentifier='com.xcross.mobile';buildBackend='github-actions'}
    )) {
        Write-Marker $project $invalid
        Assert-True (-not (Test-XCrossMobileProject $project)) 'An altered marker was accepted.'
    }
    Write-Marker $project @($marker)
    Assert-True (-not (Test-XCrossMobileProject $project)) 'A JSON array was accepted as the marker object.'
    Write-Marker $project $marker
    Push-Location -LiteralPath $project
    try {
        $buildHelper = Join-Path $moduleFolder 'mobile_build.py'
        $installHelper = Join-Path $moduleFolder 'mobile_workflow.py'
        $cli = Join-Path $moduleFolder 'windows-cli.ps1'
        $output = Join-Path $project 'build & result'
        $flags = @('--project',$project,'--configuration','release','--distro','Ubuntu-24.04','--output-dir',$output)
        Assert-True (Invoke-ProjectCommand -Operation build -Arguments $flags) 'xcm build failed to dispatch.'
        Assert-LastCall 'fixture-python' (@('-3',$buildHelper,'build') + $flags)
        Assert-True (-not $script:PreparePython) 'Build requested automatic Python installation.'
        Assert-True (Invoke-XcmCommand -Verb build) 'Default-project build failed.'
        Assert-LastCall 'fixture-python' @('-3',$buildHelper,'build','--project',$project)
        Assert-True (Invoke-XcmCommand -Verb deps) 'Project dependency setup failed.'
        Assert-LastCall 'fixture-python' @('-3',$buildHelper,'deps','--project',$project,'--install')
        Assert-True $script:PreparePython 'Explicit dependency installation did not allow Python bootstrap.'
        Assert-True (-not $script:LegacyDeps) 'Mobile deps used the legacy Swift/SDK installer.'
        Assert-True (Invoke-XcmCommand -Verb doctor) 'Project doctor failed.'
        Assert-LastCall 'fixture-python' @('-3',$buildHelper,'doctor','--project',$project)
        Assert-True (-not $script:PreparePython) 'Doctor requested automatic Python installation.'
        Assert-True (Invoke-XcmCommand -Verb init) 'Project init failed.'
        Assert-LastCall 'fixture-python' @('-3',$buildHelper,'deps','--project',$project,'--install')
        Assert-True (Invoke-XcmCommand -Verb init -Arguments @('--check')) 'Init check failed.'
        Assert-LastCall 'fixture-python' @('-3',$buildHelper,'doctor','--project',$project)
        Assert-True (Invoke-XcmCommand -Verb mobile -Arguments @('build-doctor','--distro','Ubuntu-24.04')) 'Mobile build doctor failed.'
        Assert-LastCall 'fixture-python' @('-3',$buildHelper,'doctor','--distro','Ubuntu-24.04','--project',$project)
        Assert-True (Invoke-XcmCommand -Verb mobile -Arguments @('deps')) 'Read-only mobile deps failed.'
        Assert-LastCall 'fixture-python' @('-3',$buildHelper,'deps','--project',$project)
        Assert-True (-not $script:PreparePython) 'Read-only deps requested automatic Python installation.'
        Assert-True (Invoke-XcmCommand -Verb mobile -Arguments @('setup','odd & app.ipa')) 'USB setup failed to dispatch.'
        Assert-LastCall 'fixture-python' @('-3',$installHelper,'--xcm-script',$cli,'setup','odd & app.ipa')
        Assert-True (Invoke-XcmCommand -Verb init -Arguments @('ipa')) 'Explicit IPA init changed behavior.'
        Assert-LastCall 'ipa-doctor' @()
        $before = $script:Calls.Count
        Assert-True (-not (Invoke-ProjectCommand -Operation run)) 'Mobile run must not combine build and install.'
        Assert-True ($script:Calls.Count -eq $before) 'Mobile run invoked an external backend.'
        $script:ToolResult = $false
        Assert-True (-not (Invoke-ProjectCommand -Operation build)) 'Backend failure was reported as success.'
        $script:ToolResult = $true
    }
    finally { Pop-Location }

    $other = Join-Path $temporary 'other-xcode'
    New-Item -ItemType Directory -Path (Join-Path $other 'Other.xcodeproj') -Force | Out-Null
    $before = $script:Calls.Count
    Assert-True (-not (Invoke-ProjectCommand -Operation build -Arguments @('--project',$other))) 'Unmarked Xcode project reached the Mobile local backend.'
    Assert-True ($script:Calls.Count -eq $before) 'Foreign Xcode project invoked an external backend.'
    Assert-True $script:Limitation 'Existing Xcode limitation disappeared.'
    Push-Location -LiteralPath $other
    try {
        Assert-True (Invoke-XcmCommand -Verb deps) 'Other project dependencies failed.'
        Assert-True $script:LegacyDeps 'Other project dependencies no longer use the original backend.'
        Assert-True (Invoke-XcmCommand -Verb mobile -Arguments @('build','--help')) 'Build help tried to select a project.'
        Assert-LastCall 'fixture-python' @('-3',$buildHelper,'build','--help')
    }
    finally { Pop-Location }

    foreach ($kind in @('xtool','swift','flutter')) {
        $folder = Join-Path $temporary $kind
        New-Item -ItemType Directory -Path $folder | Out-Null
        if ($kind -eq 'flutter') { [IO.File]::WriteAllText((Join-Path $folder 'pubspec.yaml'), 'name: fixture') }
        else { [IO.File]::WriteAllText((Join-Path $folder 'Package.swift'), '// fixture') }
        if ($kind -eq 'xtool') { [IO.File]::WriteAllText((Join-Path $folder 'xtool.yml'), 'fixture: true') }
        Assert-True (Invoke-ProjectCommand -Operation build -Arguments @('--project',$folder)) ('Original project dispatch failed: ' + $kind)
        if ($kind -eq 'xtool') { Assert-LastCall 'xtool' @('build','--project',$folder) }
        elseif ($kind -eq 'swift') { Assert-LastCall 'swift' @('build','--package-path',$folder) }
        else { Assert-LastCall 'ipa' @('build') }
    }
    Write-Output ("PASS: $script:Assertions assertions; no network, credentials, installs or device calls.")
}
finally {
    Remove-Item -LiteralPath $temporary -Recurse -Force
}
