# Run by run.ps1 on Windows, as a user without rights over the computer: fetches Blood, llvm-mingw and Godot into that user's
# own folder, builds libraries, and plays. Goes on after a failure, since each step says more. For the PowerShell that comes
# with Windows, 5.1, so it holds only ASCII.
#
# With -Times it only builds again, with empty caches and what an earlier call has fetched.
param([string]$In, [string]$Times = '')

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
$game = "$home_folder\game"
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

function Set-Game([string]$folder) {
    $script:game = $folder
    $script:examples = "$folder\examples"
    $script:project = "$examples\hello_gdblood\godot_project"
    $script:dll = "$project\bin\hello_gdblood.dll"
    $script:source = "$examples\hello_gdblood\hello_spinner.blood"
}

function New-Game([string]$folder) {
    Copy-Item "$In\repository" $folder -Recurse
    Set-Game $folder
    New-Item -ItemType Directory -Force "$project\bin", "$project\.godot" | Out-Null
    [IO.File]::WriteAllText("$project\.godot\extension_list.cfg", "res://hello_gdblood.gdextension`n")
    [IO.File]::AppendAllText("$project\hello_gdblood.gdextension", "windows.debug.x86_64 = `"res://bin/hello_gdblood.dll`"`nwindows.release.x86_64 = `"res://bin/hello_gdblood.dll`"`n")
    # A game that goes on until somebody ends it.
    [IO.File]::WriteAllText("$project\idle.tscn", "[gd_scene format=3]`n`n[node name=`"Idle`" type=`"Node`"]`n")
}

$library = @('--emit', 'cdylib')
$quick = @('--dev', '--opt=1')
function Build([string[]]$kind) { Invoke-Program "$home_folder\blood\bin\blood.exe" (@('build', 'hello_gdblood') + $kind + $library + @('-o', $dll)) 900 $examples }
# Stands for Play in the editor, which starts the same program with the same folder.
function Play { Invoke-Program "$home_folder\Godot_v4.7.2-stable_win64_console.exe" @('--headless', '--path', $project, '--quit-after', '100000') 120 }
# Changes the one line that the game prints at its start.
function Change([string]$to) {
    $text = [IO.File]::ReadAllText($source)
    $new = [regex]::Replace($text, 'print_godot\("[^"]*"\)', "print_godot(`"$to`")")
    if ($new -eq $text) { throw 'the line to change is not there' }
    [IO.File]::WriteAllText($source, $new)
}

# Starts a Godot that stays, and returns it once it has a library whose name ends in `hello_gdblood.dll`.
function Start-Holder([string]$what, [string]$arguments) {
    $holder = Start-Process "$home_folder\Godot_v4.7.2-stable_win64.exe" -ArgumentList "--headless --path `"$project`" $arguments" -NoNewWindow -PassThru -RedirectStandardOutput "$home_folder\logs\holder.out" -RedirectStandardError "$home_folder\logs\holder.err"
    $null = $holder.Handle
    $held = @()
    for ($i = 0; $i -lt 60 -and -not $held -and -not $holder.HasExited; $i++) {
        Start-Sleep 1
        $holder.Refresh()
        # Windows refuses the list while a program is still starting.
        try { $held = @($holder.Modules | Where-Object { $_.FileName -like '*hello_gdblood.dll' } | ForEach-Object { $_.FileName }) } catch { }
    }
    if ($held) { Note "$what holds" (Split-Path $held[0] -Leaf) } else { Fail "$what holds the library" }
    Start-Sleep 3
    $holder
}

function Stop-Holder($holder) {
    if (-not $holder.HasExited) { & taskkill.exe /T /F /PID $holder.Id | Out-Null; $holder.WaitForExit(10000) | Out-Null }
    Get-Content "$home_folder\logs\holder.out", "$home_folder\logs\holder.err" -ErrorAction SilentlyContinue | Where-Object { $_ -match 'ERROR|WARN|gdblood' } | Select-Object -Last 15 | ForEach-Object { Say "  holder: $_" }
    Start-Sleep 1
}

function Remove-Noted([string]$what, [string]$file) {
    try { Remove-Item $file -Force; Note $what 'ok' } catch { Note $what 'refused' }
}

function Hash([string]$file) { if (Test-Path $file) { (Get-FileHash $file).Hash.Substring(0, 12) } else { 'missing' } }

if ($Times) {
    try {
        Set-Fresh "$home_folder\mingw_all" "times_$Times"
        New-Game "$home_folder\game_$Times"
        Step "$Times`: quick build, first" (Build $quick)
        Step "$Times`: play" (Play) 'GDBLOOD_VERIFY_PASS'
        Step "$Times`: quick build, nothing changed" (Build $quick)
        Change 'this is version two'
        Step "$Times`: quick build, one line changed" (Build $quick)
        Step "$Times`: play the change" (Play) 'this is version two'
        Step "$Times`: release build, first" (Build @('--release'))
        Change 'this is version three'
        Step "$Times`: release build, one line changed" (Build @('--release'))
    } catch { Fail "stopped: $_ $($_.ScriptStackTrace)" }
    Say 'SUMMARY'
    $script:table | ForEach-Object { Say "  $_" }
    exit $script:failed
}

try {
    $admin = ([Security.Principal.WindowsPrincipal]$me).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Say "user $($me.Name), administrator: $admin, processors: $env:NUMBER_OF_PROCESSORS, PowerShell $($PSVersionTable.PSVersion)"
    Note 'administrator' "$admin"

    # ---- What a person would have to have, and we fetch.
    $blood_zip = Fetch 'https://github.com/anomalyco/blood/releases/download/v0.0.26/blood-0.0.26-windows-x86_64.zip' '99ce754484151e748bb0a02d67c5e2889c25ba56f1b1a805a28bc4d96d3f3cbb'
    $installer = Fetch 'https://raw.githubusercontent.com/anomalyco/blood/v0.0.26/tools/install/install.ps1' '1c80c4dfb0140b60b75ca2821d3651321e045806b4325b7913be9db40be9d156'
    $mingw_zip = Fetch 'https://github.com/mstorsjo/llvm-mingw/releases/download/20261215/llvm-mingw-20261215-ucrt-x86_64.zip' '3a8a99a53ba23f48e8f9c41214e3170a97aeb1b0b7d9dd2eb4e2c514669a2797'
    $godot_zip = Fetch 'https://github.com/godotengine/godot/releases/download/4.7.2-stable/Godot_v4.7.2-stable_win64.exe.zip' '731980f9608d61333e5baf54a2ef17210acc7a538446c0cb9969f002aca1e953'

    # Blood's own installer, because the archive keeps the times of some files beside them, and Blood checks those.
    $sums = "$downloads\SHA256SUMS.txt"
    [IO.File]::WriteAllText($sums, "99ce754484151e748bb0a02d67c5e2889c25ba56f1b1a805a28bc4d96d3f3cbb  blood-0.0.26-windows-x86_64.zip`n")
    $blood_folder = "$home_folder\blood"
    $began = [DateTime]::UtcNow
    $installed = Invoke-Program 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $installer, '-ArchivePath', $blood_zip, '-ChecksumsPath', $sums, '-InstallRoot', $blood_folder, '-NoPathUpdate', '-SkipDoctor')
    Step 'unpack Blood with its installer' $installed
    # Moved files keep the time at which they were made, so these say when it unpacked.
    $made = @(Get-ChildItem $blood_folder -Recurse -Force -File -ErrorAction SilentlyContinue | ForEach-Object { $_.CreationTimeUtc } | Sort-Object)
    if ($made) { Note 'of that: before, during and after unpacking' ('{0:N1} s, {1:N1} s, {2:N1} s' -f ($made[0] - $began).TotalSeconds, ($made[-1] - $made[0]).TotalSeconds, ($installed.Seconds - ($made[-1] - $began).TotalSeconds)) }

    # The same by hand: unpack, and give the files the times that the archive has for them, in the order of the archive.
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $by_hand = "$home_folder\blood_by_hand"
    New-Item -ItemType Directory -Force $by_hand | Out-Null
    & tar.exe -xf $blood_zip -C $by_hand
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($blood_zip)
    $timed = @($archive.Entries | Where-Object { $_.FullName -match '^share/blood/std-store/k2-std/[0-9a-fA-F]+/proofs/.*[^/]$' } | ForEach-Object { $_.FullName })
    $archive.Dispose()
    $ticks = [IO.File]::ReadAllBytes("$by_hand\.blood-proof-mtimes")
    if ($ticks.Length -ne 8 * $timed.Count) { Fail 'the times in the archive are for other files' }
    for ($i = 0; $i -lt $timed.Count; $i++) { [IO.File]::SetLastWriteTimeUtc((Join-Path $by_hand $timed[$i]), [DateTime]::new([BitConverter]::ToInt64($ticks, 8 * $i), [DateTimeKind]::Utc)) }
    Note 'unpack Blood by hand' ('{0:N1} s, {1} files with a time' -f $watch.Elapsed.TotalSeconds, $timed.Count)
    if (-not (Test-Path "$blood_folder\bin\blood.exe")) {
        New-Item -ItemType Directory -Force $blood_folder | Out-Null
        Step 'unpack Blood with tar instead' (Invoke-Program 'tar.exe' @('-xf', $blood_zip, '-C', $blood_folder))
    }
    $blood = "$blood_folder\bin\blood.exe"
    Step 'unpack llvm-mingw' (Invoke-Program 'tar.exe' @('-xf', $mingw_zip, '-C', $home_folder))
    $mingw = (Get-ChildItem $home_folder -Directory -Filter 'llvm-mingw-*').FullName
    Step 'unpack Godot' (Invoke-Program 'tar.exe' @('-xf', $godot_zip, '-C', $home_folder))
    $godot = "$home_folder\Godot_v4.7.2-stable_win64.exe"
    $console = "$home_folder\Godot_v4.7.2-stable_win64_console.exe"
    Note 'size of Blood on the disk' (Size $blood_folder)
    Note 'size of llvm-mingw on the disk' (Size $mingw)

    Step 'Blood starts' (Invoke-Program $blood @('--version'))
    $clang = "$home_folder\gdblood-clang.exe"
    Step 'our program for BLOOD_CC' (Invoke-Program "$mingw\bin\clang.exe" @('-std=c11', '-Wall', '-Wextra', '-Werror', '-Os', '-municode', "$In\windows_native\gdblood_clang.c", '-o', $clang))

    # ---- The smallest library. First without our program, to see what Blood says.
    $small = "$home_folder\small"
    Copy-Item "$In\windows_check" $small -Recurse
    See 'Blood with no Clang at all' (Invoke-Program $blood (@('build', 'trap') + $library + @('-o', "$small\none.dll")) 300 $small)
    $env:BLOOD_CC = "$mingw\bin\clang.exe"
    See 'Blood with llvm-mingw as it is' (Invoke-Program $blood (@('build', 'trap') + $library + @('-o', "$small\bare.dll")) 300 $small)
    [IO.File]::WriteAllText("$home_folder\batch-clang.cmd", "@`"$mingw\bin\clang.exe`" %*`r`n")
    $env:BLOOD_CC = "$home_folder\batch-clang.cmd"
    See 'Blood with a batch file' (Invoke-Program $blood (@('build', 'trap') + $library + @('-o', "$small\batch.dll")) 300 $small)

    $env:BLOOD_CC = $clang
    $env:GDBLOOD_LLVM_MINGW = $mingw
    $env:BLOOD_WIN_DIRECT_LLD = '0'
    Step 'build the smallest library' (Invoke-Program $blood (@('build', 'trap') + $library + @('-o', "$small\trap.dll")) 300 $small)
    Step 'build the program that tries it' (Invoke-Program "$mingw\bin\clang.exe" @('-std=c11', '-O1', "$small\host.c", '-o', "$small\host.exe"))
    Step 'the smallest library works' (Invoke-Program "$small\host.exe" @("$small\trap.dll") 120)
    $odd = "$home_folder\a folder with $([char]0xE9) and $([char]0x142)"
    Copy-Item "$In\windows_check" $odd -Recurse
    See 'build it in a folder with a space and other letters' (Invoke-Program $blood (@('build', 'trap') + $library + @('-o', "$odd\trap.dll")) 300 $odd)

    # What Blood does in a second folder of its own shows whether the unpacking by hand was right.
    $env:BLOOD_CACHE_DIR = "$home_folder\cache_by_hand"
    New-Item -ItemType Directory -Force $env:BLOOD_CACHE_DIR | Out-Null
    Step 'build with the Blood that was unpacked by hand' (Invoke-Program "$by_hand\bin\blood.exe" (@('build', 'trap') + $library + @('-o', "$small\by_hand.dll")) 300 $small)
    Remove-Item env:BLOOD_CACHE_DIR

    # ---- A game.
    New-Game "$home_folder\game"
    Step 'quick build, first' (Build $quick)
    Step 'quick build, nothing changed' (Build $quick)
    Step 'import' (Invoke-Program $console @('--headless', '--import', '--path', $project) 180)
    Step 'play' (Play) 'GDBLOOD_VERIFY_PASS'
    Change 'this is version two'
    Step 'quick build, one line changed' (Build $quick)
    Step 'play the change' (Play) 'this is version two'
    Step 'release build, first' (Build @('--release'))
    Step 'play the release build' (Play) 'GDBLOOD_VERIFY_PASS'
    Change 'this is version three'
    Step 'release build, one line changed' (Build @('--release'))
    Note 'the library needs' ((Invoke-Program "$mingw\bin\llvm-readobj.exe" @('--coff-imports', $dll)).Text -split "`n" | Where-Object { $_ -match '^\s*Name: (.*)' } | ForEach-Object { $Matches[1] } | Sort-Object -Unique | Out-String).Replace("`r`n", ' ')

    # ---- With an editor open. Godot's source says that an editor loads a copy, `~hello_gdblood.dll`, for the sake of builds.
    $editor = Start-Holder 'an editor' '--editor'
    try {
        Change 'this is version four'
        Step 'build while an editor is open' (Build $quick)
        Step 'play that' (Play) 'this is version four'
        Remove-Noted "delete the editor's copy while it runs" "$project\bin\~hello_gdblood.dll"
        See 'import while an editor is open' (Invoke-Program $console @('--headless', '--import', '--path', $project) 180)
        See 'a second editor on the same project' (Invoke-Program $console @('--headless', '--editor', '--path', $project, '--quit-after', '300') 180)
        $editor.Refresh()
        if ($editor.HasExited) { Fail 'the editor is still there' } else { Note 'the editor is still there' 'yes' }
    } finally { Stop-Holder $editor }
    See 'an editor that ends by itself' (Invoke-Program $console @('--headless', '--editor', '--path', $project, '--quit-after', '300') 180)
    Note 'files beside the library after that' ((Get-ChildItem "$project\bin" -Force | ForEach-Object { $_.Name }) -join ' ')

    # ---- With a game running, which loads the library itself.
    $running = Start-Holder 'a running game' 'res://idle.tscn'
    try {
        Change 'this is version five'
        $before = Hash $dll
        See 'build while a game runs' (Build $quick)
        Note 'the library before and after' "$before $(Hash $dll)"
        $aside = "$dll.old-1"
        try { Move-Item $dll $aside; Note 'rename the held library' 'ok' } catch { Fail "rename the held library: $_" }
        Step 'build with the old one renamed' (Build $quick)
        Step 'play the new one while the old one runs' (Play) 'this is version five'
        Remove-Noted 'delete the renamed one while it runs' $aside
        $running.Refresh()
        if ($running.HasExited) { Fail 'the game is still there' } else { Note 'the game is still there' 'yes' }
    } finally { Stop-Holder $running }
    if (Test-Path "$dll.old-1") { Remove-Noted 'delete the renamed one after the game' "$dll.old-1" }

    # ---- How little of llvm-mingw is enough.
    foreach ($all in $false, $true) {
        $name = if ($all) { 'mingw_all' } else { 'mingw_smallest' }
        Copy-Mingw $mingw "$home_folder\$name" -All:$all
        Set-Fresh "$home_folder\$name" $name
        Note "size of $name" (Size "$home_folder\$name")
        Step "$name`: quick build with empty caches" (Build $quick)
        Step "$name`: release build with empty caches" (Build @('--release'))
        Step "$name`: play" (Play) 'GDBLOOD_VERIFY_PASS'
    }

    # ---- The `gdblood` command, which is a Blood program. Its launcher is bash.
    $command = "$home_folder\gdblood.exe"
    See 'build the gdblood command' (Invoke-Program $blood @('build', 'gdblood_cli.main', '-o', $command) 900 "$script:game\pkg\gdblood_cli")
    if (Test-Path $command) { See 'start the gdblood command' (Invoke-Program $command @('--help') 60 $examples) }
} catch {
    Fail "stopped: $_ $($_.ScriptStackTrace)"
}

Say ''
Say 'SUMMARY'
$script:table | ForEach-Object { Say "  $_" }
exit $script:failed
