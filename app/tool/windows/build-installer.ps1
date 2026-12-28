# Run in app/ after flutter build windows --release on a Windows x64 builder.
$ErrorActionPreference = 'Stop'
$windows = Join-Path $PSScriptRoot '..\..\build\windows'
$release = (Resolve-Path "$windows\x64\runner\Release").Path
$output = (New-Item -ItemType Directory -Force "$windows\installer").FullName
$prereqs = (New-Item -ItemType Directory -Force "$windows\prerequisites").FullName

$compiler = Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'
if (!(Test-Path $compiler)) {
    $compiler = (Get-Command ISCC.exe -ErrorAction Stop).Source
}
$version = (Get-Item "$release\meeting_summary.exe").VersionInfo
$name = "$($version.FileMajorPart).$($version.FileMinorPart).$($version.FileBuildPart)"
$build = $version.FilePrivatePart
if ($build -lt 1) { throw 'An installer requires a positive build number.' }
foreach ($file in 'flutter_windows.dll', 'data\app.so', 'data\icudtl.dat', 'data\flutter_assets') {
    if (!(Test-Path -LiteralPath "$release\$file")) { throw "Missing Flutter output: $file" }
}

# Ship the x64 CRT app-locally, so a clean user account needs no machine-wide install.
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'Visual Studio with the MSVC x64 toolset is required.' }
$redist = Get-ChildItem "$vs\VC\Redist\MSVC" -Directory |
    Where-Object Name -Match '^\d+(\.\d+){2,3}$' |
    Sort-Object { [version]$_.Name } -Descending |
    Select-Object -First 1
$crt = (Get-Item "$($redist.FullName)\x64\Microsoft.VC*.CRT" | Select-Object -First 1).FullName
foreach ($file in 'vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll') {
    if (!(Test-Path -LiteralPath "$crt\$file")) { throw "Missing VS x64 runtime: $file" }
}

# Package Microsoft's signed Evergreen bootstrapper, never a download from the
# update manifest. Setup runs it only on machines without the WebView2 runtime.
$bootstrap = "$prereqs\MicrosoftEdgeWebview2Setup.exe"
Invoke-WebRequest 'https://go.microsoft.com/fwlink/p/?LinkId=2124703' -OutFile $bootstrap
$signature = Get-AuthenticodeSignature -LiteralPath $bootstrap
if ($signature.Status -ne 'Valid' -or
    $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
    throw 'WebView2 bootstrapper did not pass Microsoft Authenticode verification.'
}
$digest = (Get-FileHash -LiteralPath $bootstrap -Algorithm SHA256).Hash
& $compiler /Qp "/DReleaseDir=$release" "/DCrtDir=$crt" "/DBootstrap=$bootstrap" "/DBootstrapHash=$digest" `
    "/DAppSemVer=$name" "/DAppBuild=$build" "/O$output" "$PSScriptRoot\MeetingSummary.iss"
if ($LASTEXITCODE -ne 0) { throw "Inno Setup exited with $LASTEXITCODE" }
$installer = Get-Item "$output\MeetingSummary-Setup-x64.exe"
$info = $installer.VersionInfo
if ("$($info.FileMajorPart).$($info.FileMinorPart).$($info.FileBuildPart).$($info.FilePrivatePart)" -ne "$name.$build") {
    throw 'Setup and runner versions differ.'
}
Write-Host "Created $($installer.FullName) for $name+$build"
