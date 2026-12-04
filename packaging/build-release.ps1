[CmdletBinding()]
param(
    [ValidateSet('All', 'Android', 'Windows')]
    [string] $Platform = 'All',
    [string] $Flutter = 'flutter',
    [string] $Inno = '',
    [string] $Jdk = $env:JAVA_HOME,
    [string] $OutputDirectory
)

$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$release = if ($OutputDirectory) {
    $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
} else {
    Join-Path $project 'release'
}

function Invoke-Checked {
    param([string] $Program, [string[]] $Arguments)
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program exited with code $LASTEXITCODE."
    }
}

function Get-ApkSigningDigests {
    param([string] $Signer, [string] $Apk)
    $report = & $Signer verify --print-certs $Apk
    if ($LASTEXITCODE -ne 0) { throw "Unable to verify APK signature: $Apk" }
    $signerLine = '^(?:Signer #\d+|V\d+(?:\.\d+)? Signer(?: #\d+)?:)\s+certificate SHA-256 digest:\s+([a-fA-F0-9]{64})\s*$'
    $digests = foreach ($line in $report) {
        if ($line -match $signerLine) {
            $Matches[1].ToLowerInvariant()
        }
    }
    if (!$digests) { throw "No signer certificate digest found for $Apk" }
    return ($digests | Sort-Object -Unique) -join ','
}

function Publish-Artifact {
    param([string] $Source, [string] $Name, [string] $AndroidSigner)
    $lock = [Threading.Mutex]::new($false, 'Local\SoluneBridgeRelease')
    $locked = $false
    try {
        try {
            $locked = $lock.WaitOne([TimeSpan]::FromSeconds(60))
        } catch [Threading.AbandonedMutexException] {
            $locked = $true
        }
        if (!$locked) { throw 'Timed out waiting to publish the release files.' }
        $destination = Join-Path $release $Name
        if ($AndroidSigner -and (Test-Path -LiteralPath $destination)) {
            $previousDigests = Get-ApkSigningDigests $AndroidSigner $destination
            if ((Get-ApkSigningDigests $AndroidSigner $Source) -ne $previousDigests) {
                throw 'The new APK uses a different signing certificate. Restore the release key or use a separate output directory for a test build.'
            }
        }
        Copy-Item -LiteralPath $Source -Destination $destination -Force
        $artifacts = foreach ($filename in @('SoluneBridge.apk', 'SoluneBridge-Setup.exe', 'SoluneBridge-Windows-x64.zip')) {
            $item = Join-Path $release $filename
            if (Test-Path -LiteralPath $item) {
                $hash = Get-FileHash -Algorithm SHA256 -LiteralPath $item
                "$($hash.Hash.ToLowerInvariant())  $filename"
            }
        }
        $artifacts | Set-Content -Encoding ascii -LiteralPath (Join-Path $release 'SHA256SUMS.txt')
    } finally {
        if ($locked) { $lock.ReleaseMutex() }
        $lock.Dispose()
    }
}

function Find-AndroidSigner {
    $sdk = $env:ANDROID_HOME
    if (!$sdk) { $sdk = $env:ANDROID_SDK_ROOT }
    if (!$sdk) { $sdk = Join-Path $env:LOCALAPPDATA 'Android/Sdk' }
    $signer = Get-ChildItem (Join-Path $sdk 'build-tools') -Directory |
        Where-Object { $_.Name -match '^\d+\.\d+\.\d+$' } |
        Sort-Object { [version] $_.Name } -Descending |
        ForEach-Object { Join-Path $_.FullName 'apksigner.bat' } |
        Where-Object { Test-Path -LiteralPath $_ } |
        Select-Object -First 1
    if (!$signer) { throw 'Android SDK build tools with apksigner are required.' }
    return $signer
}

function Initialize-Key {
    if ($env:SOLUNE_KEYSTORE -or $env:SOLUNE_KEY_PASSWORD) {
        if (!$env:SOLUNE_KEYSTORE -or !$env:SOLUNE_KEY_PASSWORD) {
            throw 'Set both SOLUNE_KEYSTORE and SOLUNE_KEY_PASSWORD to use your existing signing key.'
        }
        return
    }
    $keyDir = Join-Path $env:LOCALAPPDATA 'SoluneBridgeSigning'
    $keyFile = Join-Path $keyDir 'solune-bridge.p12'
    $passwordFile = Join-Path $keyDir 'password.xml'
    if ((Test-Path -LiteralPath (Join-Path $release 'SoluneBridge.apk')) -and
        (!(Test-Path -LiteralPath $keyFile) -or !(Test-Path -LiteralPath $passwordFile))) {
        throw 'Restore the key for the existing APK or use a separate output directory for a test build.'
    }
    [void] (New-Item -ItemType Directory -Force -Path $keyDir)
    if (!(Test-Path -LiteralPath $keyFile) -and !(Test-Path -LiteralPath $passwordFile)) {
        $random = [Security.Cryptography.RandomNumberGenerator]::Create()
        $bytes = [byte[]]::new(36)
        $random.GetBytes($bytes)
        $random.Dispose()
        $password = [Convert]::ToBase64String($bytes)
        $env:SOLUNE_KEY_PASSWORD = $password
        $keytool = if ($env:JAVA_HOME) { Join-Path $env:JAVA_HOME 'bin/keytool.exe' } else { 'keytool.exe' }
        $temporary = Join-Path $keyDir ('signing-' + [guid]::NewGuid().ToString('N') + '.p12')
        Invoke-Checked $keytool @('-genkeypair', '-keystore', $temporary, '-storetype', 'PKCS12',
            '-alias', 'solune-bridge', '-keyalg', 'RSA', '-keysize', '3072', '-validity', '10000',
            '-dname', 'CN=Solune Bridge, O=Solune', '-storepass:env', 'SOLUNE_KEY_PASSWORD', '-noprompt')
        ConvertTo-SecureString $password -AsPlainText -Force | Export-Clixml -LiteralPath $passwordFile
        Move-Item -LiteralPath $temporary -Destination $keyFile
    }
    if (!(Test-Path -LiteralPath $keyFile) -or !(Test-Path -LiteralPath $passwordFile)) {
        throw 'Restore the original signing key and password. Updates require the same key.'
    }
    $secret = Import-Clixml -LiteralPath $passwordFile
    $env:SOLUNE_KEY_PASSWORD = [Net.NetworkCredential]::new('', $secret).Password
    $env:SOLUNE_KEYSTORE = $keyFile
}

$previousJdk = $env:JAVA_HOME
$previousKey = $env:SOLUNE_KEYSTORE
$previousPassword = $env:SOLUNE_KEY_PASSWORD
Push-Location $project
try {
    if ($Jdk) { $env:JAVA_HOME = $Jdk }
    [void] (New-Item -ItemType Directory -Force -Path $release)
    if ($Platform -in @('All', 'Android')) {
        Initialize-Key
        $signer = Find-AndroidSigner
        Invoke-Checked $Flutter @('--no-version-check', 'build', 'apk', '--release', '--target-platform=android-arm64,android-x64,android-arm')
        $apk = Join-Path $project 'build/app/outputs/flutter-apk/app-release.apk'
        Invoke-Checked $signer @('verify', '--verbose', $apk)
        Publish-Artifact $apk 'SoluneBridge.apk' $signer
    }
    if ($Platform -in @('All', 'Windows')) {
        if (!$Inno) {
            $Inno = @(
                (Join-Path $env:LOCALAPPDATA 'Programs/Inno Setup 6/ISCC.exe'),
                (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6/ISCC.exe'),
                (Join-Path $env:ProgramFiles 'Inno Setup 7/ISCC.exe')
            ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        }
        if (!$Inno) { throw 'Install Inno Setup or pass the path to ISCC.exe as -Inno.' }
        $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
        $vc = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if (!$vc) { throw 'Install the Visual Studio C++ desktop toolchain.' }
        $crt = Get-ChildItem (Join-Path $vc 'VC/Redist/MSVC') -Directory |
            Where-Object { $_.Name -match '^\d+\.\d+\.\d+$' } | Sort-Object { [version] $_.Name } -Descending |
            ForEach-Object { Join-Path $_.FullName 'x64/Microsoft.VC143.CRT' } |
            Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if (!$crt) { throw 'The Visual C++ app-local redistributable files are missing.' }
        Invoke-Checked $Flutter @('--no-version-check', 'build', 'windows', '--release')
        $bundle = Join-Path $project 'build/windows/x64/runner/Release'
        foreach ($required in @('SoluneBridge.exe', 'flutter_windows.dll', 'data/icudtl.dat', 'data/app.so')) {
            if (!(Test-Path -LiteralPath (Join-Path $bundle $required))) {
                throw "Missing Windows release file: $required"
            }
        }
        $portable = Join-Path $project ('build/windows-package-' + [guid]::NewGuid().ToString('N'))
        $buildDirectory = (Resolve-Path -LiteralPath (Join-Path $project 'build')).Path
        $versionLine = Select-String -Path 'pubspec.yaml' -Pattern '^version:\s+([0-9.]+)'
        $version = $versionLine.Matches[0].Groups[1].Value
        $installerOutput = Join-Path $project 'build/installer'
        [void] (New-Item -ItemType Directory -Force -Path $installerOutput)
        $archive = Join-Path $installerOutput 'SoluneBridge-Windows-x64.zip'
        [void] (New-Item -ItemType Directory -Path $portable)
        $portable = (Resolve-Path -LiteralPath $portable).Path
        if ((Split-Path -Parent $portable) -ne $buildDirectory) {
            throw 'The Windows staging directory must be inside the build directory.'
        }
        try {
            Copy-Item -Path (Join-Path $bundle '*') -Destination $portable -Recurse -Force
            Copy-Item -Path (Join-Path $crt '*.dll') -Destination $portable -Force
            Invoke-Checked $Inno @("/DBundle=$portable", "/DReleaseDir=$installerOutput", "/DAppVersion=$version",
                (Join-Path $PSScriptRoot 'setup.iss'))
            Compress-Archive -Path (Join-Path $portable '*') -DestinationPath $archive -Force
            Publish-Artifact (Join-Path $installerOutput 'SoluneBridge-Setup.exe') 'SoluneBridge-Setup.exe'
            Publish-Artifact $archive 'SoluneBridge-Windows-x64.zip'
        } finally {
            Remove-Item -LiteralPath $portable -Recurse -Force
        }
    }
} finally {
    $env:JAVA_HOME = $previousJdk
    $env:SOLUNE_KEYSTORE = $previousKey
    $env:SOLUNE_KEY_PASSWORD = $previousPassword
    Pop-Location
}
