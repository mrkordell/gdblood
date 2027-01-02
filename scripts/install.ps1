# One-step Windows (x64) installer for the gdblood toolchain.
# Installs gdblood.exe, gdblood-clang.exe, pinned Blood 0.0.30 (with restored
# std-store proof timestamps), and pinned llvm-mingw into
# %LOCALAPPDATA%\gdblood\tools (Godot editor plugin's default search path).
# Zero Bash, zero Visual Studio, zero administrator rights required.
#
# Compatible with Windows PowerShell 5.1 and PowerShell 7+ (ASCII-only).
#
# Examples:
#   irm https://raw.githubusercontent.com/mrkordell/gdblood/dev/scripts/install.ps1 | iex
#   .\install.ps1 -Version v0.2.0
#   .\install.ps1 -NoPath

[CmdletBinding()]
param(
    [string]$Version = '',
    [string]$ToolsDir = '',
    [switch]$NoPath,
    [switch]$NoSkill,
    [string]$ReleaseBaseUrl = '',
    [string]$BloodBaseUrl = '',
    [string]$MingwBaseUrl = ''
)

# Run inside an isolated scriptblock scope so `irm ... | iex` does not leak
# Set-StrictMode, ErrorActionPreference, helper functions, or variables into
# the caller's interactive PowerShell session.
& {
    param(
        [string]$Version,
        [string]$ToolsDir,
        [switch]$NoPath,
        [switch]$NoSkill,
        [string]$ReleaseBaseUrl,
        [string]$BloodBaseUrl,
        [string]$MingwBaseUrl
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    # Pinned toolchain versions and SHA-256 checksums.
    # Must stay in sync with .github/workflows/release.yml and .github/toolchain.env.
    $BloodVersion = '0.0.30'
    $BloodWindowsSha256 = 'cd2afe5aeeb4a63d72cf7800b27bb349a99b069ddbae7592852778dbf9fddbec'
    $LlvmMingwVersion = '20261215'
    $LlvmMingwWindowsSha256 = '3a8a99a53ba23f48e8f9c41214e3170a97aeb1b0b7d9dd2eb4e2c514669a2797'

    $DefaultReleaseBaseUrl = 'https://github.com/mrkordell/gdblood/releases'
    $DefaultBloodBaseUrl = 'https://github.com/anomalyco/blood/releases/download'
    $DefaultMingwBaseUrl = 'https://github.com/mstorsjo/llvm-mingw/releases/download'

    function Write-Info([string]$Message) {
        Write-Host "[gdblood-install] $Message"
    }

    function Ensure-Tls12 {
        try {
            $tls12 = [Net.SecurityProtocolType]::Tls12
            if (([Net.ServicePointManager]::SecurityProtocol -band $tls12) -eq 0) {
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor $tls12
            }
        } catch {
            # Best effort on older .NET runtimes; curl.exe handles TLS natively.
        }
    }

    function Remove-TreeSafe([string]$Path) {
        if (-not $Path -or -not (Test-Path -LiteralPath $Path)) {
            return
        }
        try {
            $rootItem = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
            if ($rootItem -and ($rootItem.Attributes -band [IO.FileAttributes]::ReadOnly)) {
                $rootItem.Attributes = $rootItem.Attributes -bxor [IO.FileAttributes]::ReadOnly
            }
            Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
                if ($_.Attributes -band [IO.FileAttributes]::ReadOnly) {
                    $_.Attributes = $_.Attributes -bxor [IO.FileAttributes]::ReadOnly
                }
            }
        } catch {
            # Continue to Remove-Item; if locked, Remove-Item throws a clear error.
        }
        Remove-Item -LiteralPath $Path -Recurse -Force
    }

    function Invoke-Download([string]$Url, [string]$OutFile) {
        $parent = Split-Path -Parent $OutFile
        if ($parent) {
            New-Item -ItemType Directory -Force -Path $parent | Out-Null
        }
        $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
        if ($curl) {
            & $curl.Source -fsSL --retry 5 --retry-all-errors -o $OutFile $Url
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to download $Url (curl.exe exited with $LASTEXITCODE)"
            }
            return
        }
        Ensure-Tls12
        Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing
    }

    function Resolve-EffectiveUrl([string]$Url) {
        $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
        if ($curl) {
            $effective = (& $curl.Source -fsSL -o NUL -w '%{url_effective}' $Url)
            if ($LASTEXITCODE -eq 0 -and $effective) {
                return "$effective".Trim()
            }
        }
        Ensure-Tls12
        $request = [Net.HttpWebRequest]::Create($Url)
        $request.AllowAutoRedirect = $true
        $request.UserAgent = 'gdblood-installer'
        $response = $request.GetResponse()
        try {
            return $response.ResponseUri.AbsoluteUri
        } finally {
            $response.Close()
        }
    }

    function Assert-Sha256([string]$Path, [string]$Expected, [string]$Label) {
        if (-not (Test-Path -LiteralPath $Path)) {
            throw "Missing downloaded file for ${Label}: $Path"
        }
        $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
        $wanted = $Expected.Trim().ToLowerInvariant()
        if ($actual -ne $wanted) {
            throw "SHA-256 mismatch for ${Label}: expected $wanted, got $actual"
        }
    }

    function Test-ValidTag([string]$Tag) {
        return ($Tag -match '^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?\z') -and ($Tag -notlike '*..*')
    }

    function Resolve-ReleaseTag([string]$Requested, [string]$BaseUrl, [string]$TempDir) {
        if ($Requested -and ($Requested.ToLowerInvariant() -ne 'latest')) {
            $tag = if ($Requested.StartsWith('v')) { $Requested } else { "v$Requested" }
            if (-not (Test-ValidTag $tag)) {
                throw "Invalid gdblood release version: '$Requested' (expected e.g. v0.2.0 or latest)"
            }
            return $tag
        }

        Write-Info 'Resolving latest gdblood release version...'
        $latestUrl = "$BaseUrl/latest"
        try {
            $effective = Resolve-EffectiveUrl $latestUrl
            if ($effective -match '/tag/([^/?#]+)$') {
                $tag = $Matches[1]
                if (Test-ValidTag $tag) {
                    return $tag
                }
            }
        } catch {
            # Fall back to SHA256SUMS.txt under /latest/download/ below.
        }

        $probeSums = Join-Path $TempDir 'latest-SHA256SUMS.txt'
        Invoke-Download "$BaseUrl/latest/download/SHA256SUMS.txt" $probeSums
        $content = Get-Content -LiteralPath $probeSums -Raw
        if ($content -match '(?m)^[0-9a-fA-F]{64}\s+\*?gdblood-(v[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?)-windows-x64\.zip\r?$') {
            $tag = $Matches[1]
            if (Test-ValidTag $tag) {
                return $tag
            }
        }
        throw "Could not determine the latest gdblood release tag from $BaseUrl"
    }

    function Get-ChecksumFromSumsFile([string]$SumsPath, [string]$AssetName) {
        $escaped = [regex]::Escape($AssetName)
        $pattern = "^([0-9a-fA-F]{64})\s+\*?$escaped\r?$"
        foreach ($line in (Get-Content -LiteralPath $SumsPath)) {
            if ($line -match $pattern) {
                return $Matches[1].ToLowerInvariant()
            }
        }
        throw "Could not find SHA-256 entry for $AssetName in $SumsPath"
    }

    function Expand-ZipArchive([string]$ZipPath, [string]$DestDir) {
        New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
        $tar = Get-Command 'tar.exe' -ErrorAction SilentlyContinue
        if ($tar) {
            & $tar.Source -xf $ZipPath -C $DestDir
            if ($LASTEXITCODE -ne 0) {
                throw "tar.exe failed extracting $ZipPath (exit code $LASTEXITCODE)"
            }
            return
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $DestDir)
    }

    function Restore-BloodProofMtimes([string]$ZipPath, [string]$BloodDir) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::OpenRead($ZipPath)
        try {
            $timed = @($archive.Entries | Where-Object {
                $_.FullName -match '^share/blood/std-store/k2-std/[0-9a-fA-F]+/proofs/.*[^/]$'
            } | ForEach-Object { $_.FullName })
        } finally {
            $archive.Dispose()
        }

        $mtimesPath = Join-Path $BloodDir '.blood-proof-mtimes'
        if (-not (Test-Path -LiteralPath $mtimesPath)) {
            throw "Blood archive is missing .blood-proof-mtimes at $mtimesPath"
        }
        $ticks = [IO.File]::ReadAllBytes($mtimesPath)
        if ($ticks.Length -ne 8 * $timed.Count) {
            throw "Blood archive .blood-proof-mtimes count mismatch ($($ticks.Length) bytes for $($timed.Count) files)"
        }
        for ($i = 0; $i -lt $timed.Count; $i++) {
            $target = Join-Path $BloodDir $timed[$i]
            $utc = [DateTime]::new([BitConverter]::ToInt64($ticks, 8 * $i), [DateTimeKind]::Utc)
            [IO.File]::SetLastWriteTimeUtc($target, $utc)
        }
        Write-Info "Restored $($timed.Count) Blood std-store proof timestamps."
    }

    function Replace-Directory([string]$StageDir, [string]$TargetDir, [string]$BackupDir) {
        if (Test-Path -LiteralPath $TargetDir) {
            Remove-TreeSafe $BackupDir
            try {
                Move-Item -LiteralPath $TargetDir -Destination $BackupDir
            } catch {
                throw "Could not replace $TargetDir (close Godot or running gdblood builds and try again): $_"
            }
        }
        try {
            Move-Item -LiteralPath $StageDir -Destination $TargetDir
        } catch {
            if (Test-Path -LiteralPath $BackupDir) {
                Move-Item -LiteralPath $BackupDir -Destination $TargetDir -ErrorAction SilentlyContinue
            }
            throw "Failed to install into ${TargetDir}: $_"
        }
        if (Test-Path -LiteralPath $BackupDir) {
            Remove-TreeSafe $BackupDir
        }
    }

    function Add-ToUserPath([string[]]$Entries) {
        $currentUserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        $existing = @()
        if ($currentUserPath) {
            $existing = @($currentUserPath -split ';' | Where-Object { $_ -and $_.Trim() -ne '' })
        }
        $normalized = @($existing | ForEach-Object { $_.Trim().TrimEnd('\').ToLowerInvariant() })

        $added = @()
        foreach ($entry in $Entries) {
            if (-not $entry) { continue }
            $clean = $entry.Trim().TrimEnd('\')
            $key = $clean.ToLowerInvariant()
            if ($normalized -notcontains $key) {
                $existing += $clean
                $normalized += $key
                $added += $clean
            }
        }

        if ($added.Count -gt 0) {
            $updated = $existing -join ';'
            [Environment]::SetEnvironmentVariable('Path', $updated, 'User')
            Write-Info "Added to User PATH: $($added -join '; ')"
        } else {
            Write-Info 'User PATH already includes gdblood and Blood.'
        }

        # Also update the current PowerShell session so commands work immediately.
        $sessionParts = @($env:PATH -split ';' | Where-Object { $_ -and $_.Trim() -ne '' })
        $sessionKeys = @($sessionParts | ForEach-Object { $_.Trim().TrimEnd('\').ToLowerInvariant() })
        foreach ($entry in $Entries) {
            if (-not $entry) { continue }
            $clean = $entry.Trim().TrimEnd('\')
            if ($sessionKeys -notcontains $clean.ToLowerInvariant()) {
                $sessionParts = @($clean) + $sessionParts
                $sessionKeys += $clean.ToLowerInvariant()
            }
        }
        $env:PATH = $sessionParts -join ';'
    }

    # ---- Resolve inputs and platform checks ----

    $arch = $env:PROCESSOR_ARCHITECTURE
    if (-not [Environment]::Is64BitOperatingSystem -or ($arch -ne 'AMD64' -and $env:PROCESSOR_ARCHITEW6432 -ne 'AMD64')) {
        throw "Unsupported Windows architecture '$arch'. gdblood currently provides Windows x64 (x86_64) builds."
    }

    if (-not $Version -and $env:GDBLOOD_VERSION) { $Version = $env:GDBLOOD_VERSION }
    if (-not $Version) { $Version = 'latest' }

    if (-not $ToolsDir -and $env:GDBLOOD_TOOLS) { $ToolsDir = $env:GDBLOOD_TOOLS }
    if (-not $ToolsDir) {
        if (-not $env:LOCALAPPDATA) {
            throw 'LOCALAPPDATA is not set; pass -ToolsDir explicitly.'
        }
        $ToolsDir = Join-Path $env:LOCALAPPDATA 'gdblood\tools'
    }

    $skipPath = $NoPath.IsPresent -or ($env:GDBLOOD_NO_PATH -eq '1')

    if (-not $ReleaseBaseUrl -and $env:GDBLOOD_RELEASE_BASE_URL) { $ReleaseBaseUrl = $env:GDBLOOD_RELEASE_BASE_URL }
    if (-not $ReleaseBaseUrl) { $ReleaseBaseUrl = $DefaultReleaseBaseUrl }
    $ReleaseBaseUrl = $ReleaseBaseUrl.TrimEnd('/')

    if (-not $BloodBaseUrl -and $env:GDBLOOD_BLOOD_BASE_URL) { $BloodBaseUrl = $env:GDBLOOD_BLOOD_BASE_URL }
    if (-not $BloodBaseUrl) { $BloodBaseUrl = $DefaultBloodBaseUrl }
    $BloodBaseUrl = $BloodBaseUrl.TrimEnd('/')

    if (-not $MingwBaseUrl -and $env:GDBLOOD_MINGW_BASE_URL) { $MingwBaseUrl = $env:GDBLOOD_MINGW_BASE_URL }
    if (-not $MingwBaseUrl) { $MingwBaseUrl = $DefaultMingwBaseUrl }
    $MingwBaseUrl = $MingwBaseUrl.TrimEnd('/')

    New-Item -ItemType Directory -Force -Path $ToolsDir | Out-Null
    $ToolsDir = (Resolve-Path -LiteralPath $ToolsDir).Path

    $tmpName = ".install-tmp-$PID-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
    $tmpDir = Join-Path $ToolsDir $tmpName
    $downloadsDir = Join-Path $tmpDir 'downloads'
    New-Item -ItemType Directory -Force -Path $downloadsDir | Out-Null

    try {
        $tag = Resolve-ReleaseTag -Requested $Version -BaseUrl $ReleaseBaseUrl -TempDir $tmpDir
        Write-Info "Installing gdblood $tag + Blood $BloodVersion + llvm-mingw $LlvmMingwVersion into $ToolsDir"

        # ---- 1. Download and verify gdblood Windows x64 archive ----
        $gdbloodAsset = "gdblood-$tag-windows-x64.zip"
        $sumsFile = Join-Path $downloadsDir 'SHA256SUMS.txt'
        $gdbloodZip = Join-Path $downloadsDir $gdbloodAsset

        Write-Info "Downloading SHA256SUMS.txt for $tag..."
        Invoke-Download "$ReleaseBaseUrl/download/$tag/SHA256SUMS.txt" $sumsFile
        $gdbloodExpectedSha = Get-ChecksumFromSumsFile -SumsPath $sumsFile -AssetName $gdbloodAsset

        Write-Info "Downloading $gdbloodAsset..."
        Invoke-Download "$ReleaseBaseUrl/download/$tag/$gdbloodAsset" $gdbloodZip
        Assert-Sha256 -Path $gdbloodZip -Expected $gdbloodExpectedSha -Label $gdbloodAsset
        Write-Info "Verified $gdbloodAsset SHA-256."

        $gdbloodExtract = Join-Path $tmpDir 'gdblood-extract'
        Expand-ZipArchive -ZipPath $gdbloodZip -DestDir $gdbloodExtract
        $gdbloodSrc = Join-Path $gdbloodExtract "gdblood-$tag-windows-x64"
        if (-not (Test-Path -LiteralPath (Join-Path $gdbloodSrc 'gdblood.exe'))) {
            if (Test-Path -LiteralPath (Join-Path $gdbloodExtract 'gdblood.exe')) {
                $gdbloodSrc = $gdbloodExtract
            } else {
                throw "Unexpected archive layout in ${gdbloodAsset}: gdblood.exe not found"
            }
        }
        if (-not (Test-Path -LiteralPath (Join-Path $gdbloodSrc 'gdblood-clang.exe'))) {
            throw "Unexpected archive layout in ${gdbloodAsset}: gdblood-clang.exe not found"
        }

        # ---- 2. Download, verify, and unpack pinned Blood 0.0.30 ----
        $bloodDir = Join-Path $ToolsDir 'blood'
        $bloodMarkerPath = Join-Path $bloodDir '.gdblood-installed'
        $bloodMarkerValue = "blood-$BloodVersion-$BloodWindowsSha256"
        $bloodBinCandidate = Join-Path $bloodDir 'bin\blood.exe'
        $bloodRootCandidate = Join-Path $bloodDir 'blood.exe'

        $bloodAlreadyOk = $false
        if ((Test-Path -LiteralPath $bloodMarkerPath) -and ((Test-Path -LiteralPath $bloodBinCandidate) -or (Test-Path -LiteralPath $bloodRootCandidate))) {
            $existingMarker = (Get-Content -LiteralPath $bloodMarkerPath -Raw).Trim()
            if ($existingMarker -eq $bloodMarkerValue) {
                $bloodAlreadyOk = $true
            }
        }

        if ($bloodAlreadyOk) {
            Write-Info "Blood $BloodVersion is already installed and verified; skipping download."
        } else {
            $bloodAsset = "blood-$BloodVersion-windows-x86_64.zip"
            $bloodZip = Join-Path $downloadsDir $bloodAsset
            Write-Info "Downloading $bloodAsset..."
            Invoke-Download "$BloodBaseUrl/v$BloodVersion/$bloodAsset" $bloodZip
            Assert-Sha256 -Path $bloodZip -Expected $BloodWindowsSha256 -Label $bloodAsset
            Write-Info "Verified $bloodAsset SHA-256."

            $bloodStage = Join-Path $tmpDir 'blood-stage'
            Write-Info 'Unpacking Blood and restoring std-store proof timestamps...'
            Expand-ZipArchive -ZipPath $bloodZip -DestDir $bloodStage
            Restore-BloodProofMtimes -ZipPath $bloodZip -BloodDir $bloodStage

            if (-not (Test-Path -LiteralPath (Join-Path $bloodStage 'bin\blood.exe')) -and -not (Test-Path -LiteralPath (Join-Path $bloodStage 'blood.exe'))) {
                throw "blood.exe not found after unpacking $bloodAsset"
            }
            [IO.File]::WriteAllText((Join-Path $bloodStage '.gdblood-installed'), "$bloodMarkerValue`n")
            Replace-Directory -StageDir $bloodStage -TargetDir $bloodDir -BackupDir (Join-Path $tmpDir 'blood-old')
        }

        # ---- 3. Download, verify, and unpack pinned llvm-mingw ----
        $mingwDir = Join-Path $ToolsDir 'llvm-mingw'
        $mingwMarkerPath = Join-Path $mingwDir '.gdblood-installed'
        $mingwMarkerValue = "llvm-mingw-$LlvmMingwVersion-$LlvmMingwWindowsSha256"

        $mingwAlreadyOk = $false
        if ((Test-Path -LiteralPath $mingwMarkerPath) -and (Test-Path -LiteralPath (Join-Path $mingwDir 'bin\clang.exe'))) {
            $existingMarker = (Get-Content -LiteralPath $mingwMarkerPath -Raw).Trim()
            if ($existingMarker -eq $mingwMarkerValue) {
                $mingwAlreadyOk = $true
            }
        }

        if ($mingwAlreadyOk) {
            Write-Info "llvm-mingw $LlvmMingwVersion is already installed and verified; skipping download."
        } else {
            $mingwAsset = "llvm-mingw-$LlvmMingwVersion-ucrt-x86_64.zip"
            $mingwZip = Join-Path $downloadsDir $mingwAsset
            Write-Info "Downloading $mingwAsset..."
            Invoke-Download "$MingwBaseUrl/$LlvmMingwVersion/$mingwAsset" $mingwZip
            Assert-Sha256 -Path $mingwZip -Expected $LlvmMingwWindowsSha256 -Label $mingwAsset
            Write-Info "Verified $mingwAsset SHA-256."

            $mingwExtract = Join-Path $tmpDir 'mingw-extract'
            Write-Info 'Unpacking llvm-mingw...'
            Expand-ZipArchive -ZipPath $mingwZip -DestDir $mingwExtract

            $mingwStage = $null
            if (Test-Path -LiteralPath (Join-Path $mingwExtract 'bin\clang.exe')) {
                $mingwStage = $mingwExtract
            } else {
                $nested = Get-ChildItem -LiteralPath $mingwExtract -Directory -Filter 'llvm-mingw-*' | Select-Object -First 1
                if ($nested -and (Test-Path -LiteralPath (Join-Path $nested.FullName 'bin\clang.exe'))) {
                    $mingwStage = $nested.FullName
                }
            }
            if (-not $mingwStage) {
                throw "llvm-mingw clang.exe not found after unpacking $mingwAsset"
            }
            [IO.File]::WriteAllText((Join-Path $mingwStage '.gdblood-installed'), "$mingwMarkerValue`n")
            Replace-Directory -StageDir $mingwStage -TargetDir $mingwDir -BackupDir (Join-Path $tmpDir 'mingw-old')
        }

        # ---- 4. Install gdblood binaries, addon, and metadata into $ToolsDir ----
        Write-Info "Installing gdblood $tag into $ToolsDir..."
        $topFiles = @('gdblood.exe', 'gdblood-clang.exe', 'LICENSE', 'NOTICE', 'THIRD_PARTY_LICENSES.md', 'COPYING.MinGW-w64-runtime.txt', 'VERSION')
        foreach ($name in $topFiles) {
            $src = Join-Path $gdbloodSrc $name
            if (Test-Path -LiteralPath $src) {
                $dst = Join-Path $ToolsDir $name
                try {
                    if (Test-Path -LiteralPath $dst) {
                        $dstItem = Get-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
                        if ($dstItem -and ($dstItem.Attributes -band [IO.FileAttributes]::ReadOnly)) {
                            $dstItem.Attributes = $dstItem.Attributes -bxor [IO.FileAttributes]::ReadOnly
                        }
                    }
                    Copy-Item -LiteralPath $src -Destination $dst -Force
                } catch {
                    throw "Could not update $name in $ToolsDir (close Godot or running gdblood processes and retry): $_"
                }
            }
        }

        $addonsSrc = Join-Path $gdbloodSrc 'addons'
        if (Test-Path -LiteralPath $addonsSrc) {
            $addonsStage = Join-Path $tmpDir 'addons-stage'
            Copy-Item -LiteralPath $addonsSrc -Destination $addonsStage -Recurse -Force
            Replace-Directory -StageDir $addonsStage -TargetDir (Join-Path $ToolsDir 'addons') -BackupDir (Join-Path $tmpDir 'addons-old')
        }

        $skillsSrc = Join-Path $gdbloodSrc 'skills'
        if (Test-Path -LiteralPath $skillsSrc) {
            $skillsStage = Join-Path $tmpDir 'skills-stage'
            Copy-Item -LiteralPath $skillsSrc -Destination $skillsStage -Recurse -Force
            Replace-Directory -StageDir $skillsStage -TargetDir (Join-Path $ToolsDir 'skills') -BackupDir (Join-Path $tmpDir 'skills-old')
        }

        $skipSkill = $NoSkill.IsPresent -or ($env:GDBLOOD_NO_SKILL -eq '1')
        $bundledSkill = Join-Path (Join-Path $ToolsDir 'skills') 'gdblood'
        $userHome = if ($env:USERPROFILE) { $env:USERPROFILE } elseif ($HOME) { $HOME } else { '' }
        if ((-not $skipSkill) -and $userHome -and (Test-Path -LiteralPath (Join-Path $bundledSkill 'SKILL.md'))) {
            $skillTargets = @(
                (Join-Path (Join-Path (Join-Path $userHome '.agents') 'skills') 'gdblood')
            )
            $claudeRoot = Join-Path $userHome '.claude'
            if (Test-Path -LiteralPath $claudeRoot) {
                $skillTargets += (Join-Path (Join-Path $claudeRoot 'skills') 'gdblood')
            }
            foreach ($skillDst in $skillTargets) {
                $skillParent = Split-Path -Parent $skillDst
                New-Item -ItemType Directory -Force -Path $skillParent | Out-Null
                $nonce = [Guid]::NewGuid().ToString('N')
                $skillStage = Join-Path $skillParent ".gdblood-skill-stage-$nonce"
                $skillBackup = Join-Path $skillParent ".gdblood-skill-old-$nonce"
                try {
                    Copy-Item -LiteralPath $bundledSkill -Destination $skillStage -Recurse -Force
                    Replace-Directory -StageDir $skillStage -TargetDir $skillDst -BackupDir $skillBackup
                    Write-Info "Installed gdblood agent skill into $skillDst"
                } finally {
                    Remove-TreeSafe $skillStage
                    Remove-TreeSafe $skillBackup
                }
            }
        }

        # ---- 5. Update User PATH (unless -NoPath) ----
        $bloodExe = if (Test-Path -LiteralPath $bloodBinCandidate) { $bloodBinCandidate } else { $bloodRootCandidate }
        $bloodBinDir = Split-Path -Parent $bloodExe
        if (-not $skipPath) {
            Add-ToUserPath -Entries @($ToolsDir, $bloodBinDir)
        } else {
            Write-Info 'Skipping PATH update (-NoPath).'
        }

        # ---- 6. Smoke-test installed binaries ----
        $gdbloodExe = Join-Path $ToolsDir 'gdblood.exe'
        $gdbloodClangExe = Join-Path $ToolsDir 'gdblood-clang.exe'

        Write-Info 'Running smoke tests...'
        # Releases before v0.2.0 do not support --version; fall back to --help.
        $prevEap = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $gdbloodVer = (& $gdbloodExe --version 2>&1)
            $gdbloodVerCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevEap
        }
        if ($gdbloodVerCode -eq 0) {
            foreach ($line in $gdbloodVer) { Write-Host "  $line" }
        } else {
            $gdbloodHelp = (& $gdbloodExe --help)
            if ($LASTEXITCODE -ne 0 -or (($gdbloodHelp -join "`n") -notmatch 'Usage: gdblood')) {
                throw "Smoke test failed: $gdbloodExe --version exited with $gdbloodVerCode and --help exited with $LASTEXITCODE"
            }
            Write-Host "  gdblood $tag (verified via --help)"
        }

        $bloodVer = (& $bloodExe --version)
        if ($LASTEXITCODE -ne 0) {
            throw "Smoke test failed: $bloodExe --version exited with $LASTEXITCODE"
        }
        foreach ($line in $bloodVer) { Write-Host "  $line" }

        $prevMingw = $env:GDBLOOD_LLVM_MINGW
        try {
            $env:GDBLOOD_LLVM_MINGW = $mingwDir
            $clangLines = @(& $gdbloodClangExe --version)
            if ($LASTEXITCODE -ne 0) {
                throw "Smoke test failed: $gdbloodClangExe --version exited with $LASTEXITCODE"
            }
            if ($clangLines.Count -gt 0) { Write-Host "  $($clangLines[0])" }
        } finally {
            if ($null -eq $prevMingw) {
                Remove-Item Env:GDBLOOD_LLVM_MINGW -ErrorAction SilentlyContinue
            } else {
                $env:GDBLOOD_LLVM_MINGW = $prevMingw
            }
        }

        Write-Host ''
        Write-Info "gdblood $tag toolchain is ready in $ToolsDir"
        if (-not $env:LOCALAPPDATA -or ($ToolsDir -ne (Join-Path $env:LOCALAPPDATA 'gdblood\tools'))) {
            Write-Host "Note: Custom tools folder used. Set GDBLOOD_TOOLS=$ToolsDir so Godot's editor plugin finds it."
        }
        Write-Host 'Next steps:'
        Write-Host '  1. Create a new Godot + Blood game (no git clone needed):'
        Write-Host '       gdblood new my-game'
        Write-Host '  2. Or add Blood to an existing Godot project:'
        Write-Host '       gdblood add path/to/project'
        Write-Host '  3. Or open any gdblood project in Godot 4.7+ and press Play.'
        if (-not $skipPath) {
            Write-Host '  (Open a new terminal if gdblood/blood is not yet visible in other shells.)'
        }
    } finally {
        Remove-TreeSafe $tmpDir
    }
} -Version $Version -ToolsDir $ToolsDir -NoPath:$NoPath -NoSkill:$NoSkill -ReleaseBaseUrl $ReleaseBaseUrl -BloodBaseUrl $BloodBaseUrl -MingwBaseUrl $MingwBaseUrl
