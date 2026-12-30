# What build_on_pc.ps1 and play_on_pc.ps1 share, for a user without rights over the computer. PowerShell 5.1, so only ASCII.

# Whoever started this may have left another PowerShell's modules and another user's folders in the variables.
$env:PSModulePath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\Modules;$env:ProgramFiles\WindowsPowerShell\Modules"
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$me = [Security.Principal.WindowsIdentity]::GetCurrent()
$profile_folder = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$($me.User.Value)").ProfileImagePath
$env:USERPROFILE = $profile_folder
$env:USERNAME = ($me.Name -split '\\')[-1]
$env:HOMEDRIVE = $profile_folder.Substring(0, 2)
$env:HOMEPATH = $profile_folder.Substring(2)
$env:APPDATA = "$profile_folder\AppData\Roaming"
$env:LOCALAPPDATA = "$profile_folder\AppData\Local"
$env:TEMP = "$env:LOCALAPPDATA\Temp"
$env:TMP = $env:TEMP
New-Item -ItemType Directory -Force $env:TEMP | Out-Null
$home_folder = Join-Path $env:LOCALAPPDATA 'gdblood_try'
$downloads = "$home_folder\downloads"
$script:failed = 0
$script:table = @()
New-Item -ItemType Directory -Force $downloads, "$home_folder\logs" | Out-Null

# Only what every Windows has, whatever the computer adds.
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
$known = 'ALLUSERSPROFILE', 'APPDATA', 'COMPUTERNAME', 'ComSpec', 'HOMEDRIVE', 'HOMEPATH', 'LOCALAPPDATA', 'NUMBER_OF_PROCESSORS', 'OS',
    'PATH', 'PATHEXT', 'PROCESSOR_ARCHITECTURE', 'PROCESSOR_IDENTIFIER', 'ProgramData', 'ProgramFiles', 'ProgramFiles(x86)',
    'PSModulePath', 'PUBLIC', 'SystemDrive', 'SystemRoot', 'TEMP', 'TMP', 'USERDOMAIN', 'USERNAME', 'USERPROFILE', 'windir'
Get-ChildItem env: | Where-Object { $known -notcontains $_.Name } | ForEach-Object { Remove-Item "env:$($_.Name)" -ErrorAction SilentlyContinue }

function Say([string]$text) { Write-Host $text }
function Note([string]$what, [string]$value) { $script:table += ('{0,-62} {1}' -f $what, $value) }
function Fail([string]$what) { $script:failed = 1; Say "FAILED: $what"; Note $what 'FAILED' }

# Starts a program and returns its exit code, its output and the seconds. 124 if it took too long; its children end with it.
function Invoke-Program([string]$program, [string[]]$arguments, [int]$limit = 600, [string]$in = $home_folder) {
    $out = [IO.Path]::GetTempFileName(); $err = [IO.Path]::GetTempFileName()
    # A line for Windows, which the program takes apart.
    $line = ($arguments | ForEach-Object { if ($_ -match '[\s]') { '"' + $_ + '"' } else { $_ } }) -join ' '
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $process = Start-Process $program -ArgumentList $line -WorkingDirectory $in -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    $null = $process.Handle  # Without this there is no exit code later.
    $code = 124
    if ($process.WaitForExit($limit * 1000)) { $process.WaitForExit(); $code = $process.ExitCode } else { & taskkill.exe /T /F /PID $process.Id | Out-Null }
    $seconds = [math]::Round($watch.Elapsed.TotalSeconds, 1)
    $text = (@(Get-Content $out -Encoding UTF8 -ErrorAction SilentlyContinue) + @(Get-Content $err -Encoding UTF8 -ErrorAction SilentlyContinue)) -join "`n"
    Remove-Item $out, $err -ErrorAction SilentlyContinue
    [pscustomobject]@{ Code = $code; Text = $text; Seconds = $seconds }
}

function Show($result, [int]$lines = 40) {
    $all = $result.Text -split "`n"
    if ($all.Count -gt $lines) { Say "  ... $($all.Count - $lines) lines before" }
    $all | Select-Object -Last $lines | ForEach-Object { Say "  $_" }
}

# A step that has to go well. Returns the seconds, or nothing.
function Step([string]$what, $result, [string]$wanted = '') {
    $good = $result.Code -eq 0 -and (-not $wanted -or $result.Text.Contains($wanted))
    Say ("{0} ({1}, {2} s): {3}" -f $(if ($good) { 'ok' } else { 'not ok' }), $result.Code, $result.Seconds, $what)
    if ($good) { Show $result 6; Note $what "$($result.Seconds) s" } else { Show $result 60; Fail $what }
}

# A step that nobody knows the end of.
function See([string]$what, $result) {
    Say "seen ($($result.Code), $($result.Seconds) s): $what"
    Show $result 25
    Note $what "ended with $($result.Code)"
}

function Size([string]$folder) {
    $sum = (Get-ChildItem $folder -Recurse -Force -File | Measure-Object Length -Sum).Sum
    '{0:N0} MB' -f ($sum / 1MB)
}

function Fetch([string]$url, [string]$sum) {
    $file = Join-Path $downloads ($url -split '/')[-1]
    $result = Invoke-Program 'curl.exe' @('-fsSL', '--retry', '5', '--retry-all-errors', '-o', $file, $url)
    if ($result.Code -ne 0) { Show $result; throw "cannot fetch $url" }
    if ((Get-FileHash $file -Algorithm SHA256).Hash -ne $sum) { throw "$url is not the file it should be" }
    Note "fetch $(Split-Path $file -Leaf)" ('{0:N0} MB, {1} s' -f ((Get-Item $file).Length / 1MB), $result.Seconds)
    $file
}

# Blood with this llvm-mingw, and caches that nothing has used yet.
function Set-Fresh([string]$mingw, [string]$name) {
    $env:BLOOD_CC = "$home_folder\gdblood-clang.exe"
    $env:GDBLOOD_LLVM_MINGW = $mingw
    $env:BLOOD_WIN_DIRECT_LLD = '0'
    $env:BLOOD_CACHE_DIR = "$home_folder\cache_$name"
    New-Item -ItemType Directory -Force $env:BLOOD_CACHE_DIR | Out-Null
}

# Copies the files of the smallest llvm-mingw, or with `-All` every header and library for x86-64 as well.
function Copy-Mingw([string]$from, [string]$to, [switch]$All) {
    foreach ($file in Get-Content "$In\windows_native\smallest_llvm_mingw.txt") {
        $target = Join-Path $to $file
        New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
        Copy-Item (Join-Path $from $file) $target
    }
    # The one called `clang.exe` in the original only starts this one.
    Move-Item "$to\bin\clang-23.exe" "$to\bin\clang.exe"
    if ($All) {
        Copy-Item "$from\include\*" "$to\include" -Recurse -Force -Exclude 'c++'
        Copy-Item "$from\x86_64-w64-mingw32\lib\*" "$to\x86_64-w64-mingw32\lib" -Force
        Copy-Item "$from\lib\clang\23\include\*" "$to\lib\clang\23\include" -Recurse -Force
    }
}

# Unpacks Blood, and gives the files the times that the archive has for them, in its order. Returns how many have one.
function Expand-Blood([string]$zip, [string]$to) {
    New-Item -ItemType Directory -Force $to | Out-Null
    & tar.exe -xf $zip -C $to
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($zip)
    $timed = @($archive.Entries | Where-Object { $_.FullName -match '^share/blood/std-store/k2-std/[0-9a-fA-F]+/proofs/.*[^/]$' } | ForEach-Object { $_.FullName })
    $archive.Dispose()
    $ticks = [IO.File]::ReadAllBytes("$to\.blood-proof-mtimes")
    if ($ticks.Length -ne 8 * $timed.Count) { Fail 'the times in the archive are for other files'; return 0 }
    for ($i = 0; $i -lt $timed.Count; $i++) { [IO.File]::SetLastWriteTimeUtc((Join-Path $to $timed[$i]), [DateTime]::new([BitConverter]::ToInt64($ticks, 8 * $i), [DateTimeKind]::Utc)) }
    $timed.Count
}
