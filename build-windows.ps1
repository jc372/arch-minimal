# Build a bootaarch ISO locally on Windows 11 on Arm.
param(
    [ValidateSet('stable', 'rc')]
    [string]$Channel = 'stable',
    [string]$OutputDirectory = (Join-Path $HOME 'Downloads\bootaarch')
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
if ((Get-CimInstance Win32_Processor | Select-Object -First 1).Architecture -ne 12) {
    throw 'The bootaarch builder requires Windows on Arm (ARM64).'
}
if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    throw 'Install WSL first with wsl --install --no-distribution, then restart Windows.'
}

function Invoke-Wsl([string[]]$ArgumentList) {
    & wsl.exe @ArgumentList
    if ($LASTEXITCODE -ne 0) {
        throw "WSL exited with code $LASTEXITCODE. Review the output above."
    }
}

$distro = 'bootaarch-build'
$state = Join-Path $env:LOCALAPPDATA 'bootaarch-build'
$instance = Join-Path $state 'wsl'
$archive = Join-Path $state 'ArchLinuxARM-aarch64.tar.gz'
$marker = Join-Path $state 'imported'
$repo = 'https://raw.githubusercontent.com/thinhammer/bootaarch/main'
$expectedHash = '42a4eeaa038994ffd31fa173256ef2f0ef511358eeb41b9ea1f8626391b9b319'
$archiveUrl = 'https://ca.us.mirror.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz'

New-Item -ItemType Directory -Force -Path $state, $OutputDirectory | Out-Null
$OutputDirectory = (Resolve-Path -LiteralPath $OutputDirectory).Path
$distros = Invoke-Wsl @('--list', '--quiet') | ForEach-Object { ($_ -replace '\x00', '').Trim() }
if ($distros -notcontains $distro) {
    if (-not (Test-Path -LiteralPath $archive)) {
        Write-Host 'Downloading the Arch Linux ARM filesystem (about 830 MB).'
        $partial = "$archive.partial"
        & curl.exe --fail --location --retry 2 --output $partial $archiveUrl
        if ($LASTEXITCODE -ne 0) { throw 'Could not download the Arch Linux ARM filesystem.' }
        Move-Item -LiteralPath $partial -Destination $archive
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expectedHash) {
        throw "The Arch Linux ARM archive failed SHA-256 verification: $archive"
    }
    Write-Host 'Importing a dedicated Arch Linux ARM WSL 2 environment.'
    New-Item -ItemType Directory -Force -Path $instance | Out-Null
    $tarPath = Join-Path $state 'ArchLinuxARM-aarch64.tar'
    $source = [IO.File]::OpenRead($archive)
    try {
        $gzip = [IO.Compression.GzipStream]::new($source, [IO.Compression.CompressionMode]::Decompress)
        try {
            $tar = [IO.File]::Create($tarPath)
            try { $gzip.CopyTo($tar) } finally { $tar.Dispose() }
        } finally { $gzip.Dispose() }
        Invoke-Wsl @('--import', $distro, $instance, $tarPath, '--version', '2')
    } finally {
        $source.Dispose()
        if (Test-Path -LiteralPath $tarPath) { Remove-Item -LiteralPath $tarPath }
    }
    New-Item -ItemType File -Force -Path $marker | Out-Null
} elseif (-not (Test-Path -LiteralPath $marker)) {
    throw "A WSL distro named $distro already exists and was not created by this script."
} else {
    Write-Host "Updating the existing $distro WSL environment; keeping its source checkouts and package caches."
}

$bootstrap = Join-Path $state 'build-wsl.sh'
& curl.exe --fail --location --retry 2 --output $bootstrap "$repo/tools/build-wsl.sh"
if ($LASTEXITCODE -ne 0) { throw 'Could not download the bootaarch build tool.' }

$guest = @('--distribution', $distro, '--user', 'root', '--cd', '/', '--exec')
$linuxBootstrap = (Invoke-Wsl ($guest + @('wslpath', '-u', $bootstrap)) | Out-String).Trim()
# Verify inside Linux, then transfer with Windows-native I/O. Do not copy the
# ISO through DrvFs, which produced a checksum mismatch on the first test.
$image = $null
$expected = $null
# Let wsl.exe write straight to the console: piping it through PowerShell garbled the text and staircased the lines.
$buildArgs = $guest + @('/bin/bash', $linuxBootstrap, $Channel, '--build-only') | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }
# Not Start-Process -Wait: that also waits for the wslhost.exe helpers WSL leaves running, so it never returns.
$run = Start-Process -FilePath wsl.exe -ArgumentList $buildArgs -NoNewWindow -PassThru
$null = $run.Handle  # keeps ExitCode readable after the process ends
$run.WaitForExit()
if ($run.ExitCode -ne 0) { throw "The build failed (exit code $($run.ExitCode)). Review the output above." }
$result = (Invoke-Wsl ($guest + @('/bin/cat', '/home/builder/bootaarch/build/last-image')) | Out-String) -replace '\x00', ''
if ($result.Trim() -match '^BOOTAARCH_IMAGE=(bootaarch-[0-9]{8}\.iso) ([0-9a-f]{64})$') {
    $image = $Matches[1]
    $expected = $Matches[2]
}
if (-not $image -or -not $expected) { throw 'The build did not return a verified ISO and SHA-256.' }

$source = Join-Path "\\wsl.localhost\$distro\home\builder\bootaarch\build" $image
$destination = Join-Path $OutputDirectory $image
$checksum = "$destination.sha256"
$token = [Guid]::NewGuid().ToString('N')
$partial = "$destination.$token.partial"
$manifest = "$checksum.$token.partial"

function Publish-VerifiedFile([string]$Temporary, [string]$Final) {
    if ([IO.File]::Exists($Final)) {
        [IO.File]::Replace($Temporary, $Final, [NullString]::Value)
    } else {
        [IO.File]::Move($Temporary, $Final)
    }
}

try {
    $verified = $false
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Write-Host "Copying verified ISO to Windows (attempt $attempt of 3)."
            Copy-Item -LiteralPath $source -Destination $partial -Force -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash -ne $expected) {
                throw 'Copied ISO SHA-256 does not match the verified Linux source.'
            }
            $verified = $true
            break
        } catch {
            Write-Warning $_.Exception.Message
            if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force }
            if ($attempt -lt 3) { Start-Sleep -Seconds 2 }
        }
    }
    if (-not $verified) { throw "ISO transfer failed. The verified source remains at $source" }

    [IO.File]::WriteAllText($manifest, "$expected  $image`n", [Text.Encoding]::ASCII)
    Publish-VerifiedFile $partial $destination
    Publish-VerifiedFile $manifest $checksum
    if ((Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash -ne $expected) {
        throw "Final ISO failed SHA-256 verification: $destination"
    }
    Write-Host "SHA-256 verified: $expected"
    Write-Host "Build complete. ISO and checksum: $OutputDirectory"
} finally {
    foreach ($temporary in @($partial, $manifest)) {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}
