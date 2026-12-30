# Run by run.ps1 on Windows, as a user without rights over the computer: fetches Blood, llvm-mingw and Godot into that user's
# own folder, builds libraries, and plays. Goes on after a failure, since each step says more. For the PowerShell that comes
# with Windows, 5.1, so it holds only ASCII.
param([string]$In)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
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

function Hash([string]$file) { if (Test-Path $file) { (Get-FileHash $file).Hash.Substring(0, 12) } else { 'missing' } }

try {
    $me = [Security.Principal.WindowsIdentity]::GetCurrent()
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
    $installed = Invoke-Program 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $installer, '-ArchivePath', $blood_zip, '-ChecksumsPath', $sums, '-InstallRoot', $blood_folder, '-NoPathUpdate', '-SkipDoctor')
    Step 'unpack Blood with its installer' $installed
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
    $library = @('--emit', 'cdylib')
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

    # ---- A game. `play` stands for Play in the editor, which starts the same program with the same folder.
    Copy-Item "$In\repository" $game -Recurse
    $examples = "$game\examples"
    $project = "$examples\hello_gdblood\godot_project"
    $dll = "$project\bin\hello_gdblood.dll"
    $source = "$examples\hello_gdblood\hello_spinner.blood"
    New-Item -ItemType Directory -Force "$project\bin", "$project\.godot" | Out-Null
    [IO.File]::WriteAllText("$project\.godot\extension_list.cfg", "res://hello_gdblood.gdextension`n")
    [IO.File]::AppendAllText("$project\hello_gdblood.gdextension", "windows.debug.x86_64 = `"res://bin/hello_gdblood.dll`"`nwindows.release.x86_64 = `"res://bin/hello_gdblood.dll`"`n")

    function Build([string[]]$kind) { Invoke-Program $blood (@('build', 'hello_gdblood') + $kind + $library + @('-o', $dll)) 900 $examples }
    function Play { Invoke-Program $console @('--headless', '--path', $project, '--quit-after', '100000') 120 }
    # Changes the one line that the game prints at its start.
    function Change([string]$to) {
        $text = [IO.File]::ReadAllText($source)
        $new = [regex]::Replace($text, 'print_godot\("[^"]*"\)', "print_godot(`"$to`")")
        if ($new -eq $text) { throw 'the line to change is not there' }
        [IO.File]::WriteAllText($source, $new)
    }

    $quick = @('--dev', '--opt=1')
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

    # ---- With an editor open, which holds the library.
    $editor = Start-Process $godot -ArgumentList "--headless --editor --path `"$project`" --log-file `"$home_folder\logs\editor.log`"" -NoNewWindow -PassThru -RedirectStandardOutput "$home_folder\logs\editor.out" -RedirectStandardError "$home_folder\logs\editor.err"
    try {
        $holds = $false
        for ($i = 0; $i -lt 60 -and -not $holds -and -not $editor.HasExited; $i++) {
            Start-Sleep 1
            $editor.Refresh()
            # Windows refuses the list while a program is still starting.
            try { $holds = @($editor.Modules | Where-Object { $_.FileName -eq $dll }).Count -gt 0 } catch { }
        }
        if ($holds) { Note 'the editor holds the library' 'yes' } else { Fail 'the editor holds the library' }
        Start-Sleep 5
        Change 'this is version four'
        $before = Hash $dll
        See 'build onto the library that the editor holds' (Build $quick)
        Note 'and the library is then' "$before before, $(Hash $dll) after"

        $aside = "$dll.old-1"
        try { Move-Item $dll $aside; Note 'rename the held library' 'ok' } catch { Fail "rename the held library: $_" }
        Step 'build with the old one aside' (Build $quick)
        Step 'play the new one while the editor holds the old one' (Play) 'this is version four'
        $editor.Refresh()
        if ($editor.HasExited) { Fail 'the editor is still there' } else { Note 'the editor is still there' 'yes' }
        try { Remove-Item $aside; Note 'delete the old one while it is held' 'ok' } catch { Note 'delete the old one while it is held' 'refused' }

        # Again, because the name aside may be taken and the new library is held by nobody.
        Change 'this is version five'
        Step 'build once more with the editor open' (Build $quick)
        Step 'play that' (Play) 'this is version five'
    } finally {
        if (-not $editor.HasExited) { & taskkill.exe /T /F /PID $editor.Id | Out-Null; $editor.WaitForExit(10000) | Out-Null }
        Get-Content "$home_folder\logs\editor.out", "$home_folder\logs\editor.err" -ErrorAction SilentlyContinue | Select-Object -Last 15 | ForEach-Object { Say "  editor: $_" }
    }
    Start-Sleep 2
    try { Get-ChildItem "$project\bin" -Filter '*.old-*' | Remove-Item; Note 'delete the old one after the editor' 'ok' } catch { Fail 'delete the old one after the editor' }

    # ---- The `gdblood` command, which is a Blood program. Its launcher is bash.
    $command = "$home_folder\gdblood.exe"
    See 'build the gdblood command' (Invoke-Program $blood @('build', 'gdblood_cli.main', '-o', $command) 900 "$game\pkg\gdblood_cli")
    if (Test-Path $command) { See 'start the gdblood command' (Invoke-Program $command @('--help') 60 $examples) }
} catch {
    Fail "stopped: $_ $($_.ScriptStackTrace)"
}

Say ''
Say 'SUMMARY'
$script:table | ForEach-Object { Say "  $_" }
exit $script:failed
