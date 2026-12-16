# Build a bootaarch ISO locally on Windows 11 on Arm.
param(
    [ValidateSet('stable', 'rc')]
    [string]$Channel = 'stable',
    [string]$OutputDirectory = (Join-Path $HOME 'Downloads\bootaarch')
)

$ErrorActionPreference = 'Stop'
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
$distros = & wsl.exe --list --quiet | ForEach-Object { ($_ -replace '\x00', '').Trim() }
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
}

$bootstrap = Join-Path $state 'build-wsl.sh'
& curl.exe --fail --location --retry 2 --output $bootstrap "$repo/tools/build-wsl.sh"
if ($LASTEXITCODE -ne 0) { throw 'Could not download the bootaarch build tool.' }

$guest = @('--distribution', $distro, '--user', 'root', '--cd', '/', '--exec')
$linuxBootstrap = (Invoke-Wsl ($guest + @('wslpath', '-u', $bootstrap)) | Out-String).Trim()
$linuxOutput = (Invoke-Wsl ($guest + @('wslpath', '-u', $OutputDirectory)) | Out-String).Trim()
Invoke-Wsl ($guest + @('/bin/bash', $linuxBootstrap, $Channel, $linuxOutput))
Write-Host "Build complete. ISO and checksum: $OutputDirectory"
