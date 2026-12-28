# Exercise install, update, relaunch and uninstall only in a disposable CI profile.
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Use a fresh GitHub-hosted Windows runner to test the production AppId.'
}
$windows = (Resolve-Path "$PSScriptRoot\..\..\build\windows").Path
$setup = Get-Item "$windows\installer\MeetingSummary-Setup-x64.exe"
$install = Join-Path $env:LOCALAPPDATA 'Programs\MeetingSummary'
$registration = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\top.rayleighlin.MeetingSummary_is1'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'MeetingSummary.lnk'
$staging = Join-Path ([IO.Path]::GetTempPath()) 'meeting-summary-updates'
foreach ($path in $registration, $install, $shortcut, $staging) {
    if (Test-Path -LiteralPath $path) { throw "Expected a clean profile, found $path" }
}

$tests = "$windows\installer-tests"
cmake -S $PSScriptRoot -B $tests -A x64
if ($LASTEXITCODE) { throw 'Could not configure installer tests.' }
cmake --build $tests --config Release
if ($LASTEXITCODE) { throw 'Could not build installer tests.' }

$silent = '/SP- /VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
$process = Start-Process $setup.FullName $silent -PassThru -Wait
if ($process.ExitCode) { throw "Clean install failed with $($process.ExitCode)" }
foreach ($path in $registration, $shortcut, "$install\meeting_summary.exe", "$install\flutter_windows.dll",
         "$install\data\app.so", "$install\msvcp140.dll", "$install\vcruntime140.dll", "$install\vcruntime140_1.dll") {
    if (!(Test-Path -LiteralPath $path)) { throw "Missing after installation: $path" }
}

# File identity is part of the Windows voiceprint unlock binding.
$fileId = fsutil file queryfileid $install
if ($LASTEXITCODE) { throw 'Could not read the installation directory ID.' }
$sentinel = "$install\synthetic-user-data.txt"
Set-Content -LiteralPath $sentinel -Value 'preserve me'
$mutex = [Threading.Mutex]::new($false, 'MeetingSummary.App.Running')
try {
    $busy = Start-Process $setup.FullName $silent -PassThru -Wait
    if (!$busy.ExitCode) { throw 'Setup ignored a running instance.' }
} finally {
    $mutex.Dispose()
}

$null = New-Item -ItemType Directory $staging
$update = Join-Path $staging $setup.Name
Copy-Item -LiteralPath $setup.FullName -Destination $update
$sha = (Get-FileHash $update -Algorithm SHA256).Hash.ToLowerInvariant()
$info = $setup.VersionInfo
$name = "$($info.FileMajorPart).$($info.FileMinorPart).$($info.FileBuildPart)"
& "$tests\Release\installer_test.exe" $update $sha $name $info.FilePrivatePart
if ($LASTEXITCODE) { throw 'The native updater test failed.' }

$deadline = [DateTime]::UtcNow.AddMinutes(2)
do {
    Start-Sleep -Milliseconds 500
    $app = Get-Process meeting_summary -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq "$install\meeting_summary.exe" -and $_.MainWindowHandle }
} until ($app -or [DateTime]::UtcNow -gt $deadline)
if (!$app) { throw 'Upgrade did not open the installed Flutter window.' }
if (!$app.CloseMainWindow() -or !$app.WaitForExit(30000)) { throw 'The updated app did not close normally.' }
if ((fsutil file queryfileid $install) -ne $fileId -or (Get-Content $sentinel) -ne 'preserve me') {
    throw 'Upgrade replaced the application directory or lost user data.'
}
$uninstall = Start-Process "$install\unins000.exe" $silent -PassThru -Wait
if ($uninstall.ExitCode -or (Test-Path $registration) -or (Test-Path $shortcut) -or
    (Test-Path "$install\meeting_summary.exe") -or (Get-Content $sentinel) -ne 'preserve me') {
    throw 'Uninstall failed to preserve user data or remove installed components.'
}
Write-Host 'Installer, native verification, upgrade, restart and uninstall passed.'
