param(
    [string]$Serial,
    [string]$AndroidSdkRoot = (Join-Path $env:LOCALAPPDATA 'Android/Sdk')
)

# Read-only inspection of the installed app. No conversation data is collected.
$ErrorActionPreference = 'Stop'
$adbPath = Join-Path $AndroidSdkRoot 'platform-tools/adb.exe'
if (-not (Test-Path -LiteralPath $adbPath)) {
    throw "ADB introuvable : $adbPath"
}

$deviceList = @(& $adbPath devices -l)
if ($LASTEXITCODE -ne 0) { throw 'Impossible de consulter les appareils ADB.' }
$connectedDevices = @($deviceList | Where-Object { $_ -match '^\S+\s+device(?:\s|$)' })
if (-not $Serial) {
    if ($connectedDevices.Count -eq 0) {
        Write-Output 'Aucun Android autorise. Brancher le telephone, activer le debogage USB et accepter cet ordinateur.'
        $deviceList | Where-Object { $_ -match '\s(unauthorized|offline)(?:\s|$)' } | Write-Output
        exit 2
    }
    if ($connectedDevices.Count -gt 1) { throw 'Plusieurs appareils : preciser -Serial.' }
    $Serial = ($connectedDevices[0] -split '\s+')[0]
}

function Invoke-DeviceAdb {
    param([string[]]$AdbArguments)
    $output = @(& $adbPath -s $Serial @AdbArguments)
    if ($LASTEXITCODE -ne 0) { throw "ADB a echoue : $($AdbArguments -join ' ')" }
    return $output
}

$packageName = 'com.openai.chatgpt'
$packagePaths = @(Invoke-DeviceAdb -AdbArguments @('shell', 'pm', 'path', $packageName))
$baseApkLine = $packagePaths | Where-Object { $_ -match '^package:.*/base\.apk\s*$' } | Select-Object -First 1
if (-not $baseApkLine) { throw "Application $packageName introuvable sur cet appareil." }
$remoteApk = ($baseApkLine -replace '^package:', '').Trim()

$buildToolsRoot = Join-Path $AndroidSdkRoot 'build-tools'
$aaptTool = Get-ChildItem -LiteralPath $buildToolsRoot -Directory |
    Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'aapt2.exe') } |
    Sort-Object { [version](($_.Name -split '-')[0]) } -Descending |
    Select-Object -First 1
if (-not $aaptTool) { throw 'aapt2 introuvable dans le SDK Android.' }
$aaptPath = Join-Path $aaptTool.FullName 'aapt2.exe'

$workspaceRoot = Split-Path -Parent $PSScriptRoot
$outputDirectory = Join-Path $workspaceRoot 'build/voice-trial'
New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
$apkPath = Join-Path $outputDirectory 'chatgpt-base.apk'
Invoke-DeviceAdb -AdbArguments @('pull', $remoteApk, $apkPath) | Out-Null

function Export-ApkXml {
    param([string]$EntryName, [string]$OutputName)
    $xmlDump = @(& $aaptPath dump xmltree --file $EntryName $apkPath)
    if ($LASTEXITCODE -ne 0) { throw "Lecture XML impossible : $EntryName" }
    $xmlDump | Set-Content -LiteralPath (Join-Path $outputDirectory $OutputName) -Encoding UTF8
    return $xmlDump
}

$manifest = @(Export-ApkXml -EntryName 'AndroidManifest.xml' -OutputName 'manifest.txt')
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [System.IO.Compression.ZipFile]::OpenRead($apkPath)
try {
    $shortcutEntries = @($archive.Entries |
        Where-Object { $_.FullName -match '^res/xml[^/]*/[^/]*(shortcut|voice)[^/]*\.xml$' } |
        ForEach-Object { $_.FullName })
} finally {
    $archive.Dispose()
}

foreach ($entryName in $shortcutEntries) {
    $outputName = ($entryName -replace '[^a-zA-Z0-9_.-]', '_') + '.txt'
    Export-ApkXml -EntryName $entryName -OutputName $outputName | Out-Null
}

# Resource references let us locate shortcut XML even when its filename was obfuscated.
$resources = @(& $aaptPath dump resources $apkPath)
if ($LASTEXITCODE -ne 0) { throw 'Lecture des ressources impossible.' }
$resources | Set-Content -LiteralPath (Join-Path $outputDirectory 'resources.txt') -Encoding UTF8
$manifest | Select-String -Pattern 'app.shortcuts|voice|VOICE|ASSIST|exported|versionName' -Context 1, 2 |
    Out-String -Width 220 | Set-Content -LiteralPath (Join-Path $outputDirectory 'summary.txt') -Encoding UTF8

Write-Output "Diagnostic local termine : $outputDirectory"
Write-Output "Fichiers XML de raccourcis/voix identifies : $($shortcutEntries.Count)"
Write-Output 'Aucun lancement ChatGPT effectue. Verifier les intents et les activites exportees avant le premier essai.'
