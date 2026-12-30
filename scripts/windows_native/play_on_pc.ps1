# Run by run.ps1 on Windows, as a user without rights over the computer: puts the program `gdblood`, Blood and a compiler into
# one folder, opens the game of play_test.sh in Godot's editor and presses Play there. Nobody runs a command to build. For
# PowerShell 5.1, so it holds only ASCII.
#
# With -Times it only plays again, with empty caches and what an earlier call has fetched.
param([string]$In, [string]$Times = '')

. "$PSScriptRoot\on_pc.ps1"

# Where the plugin looks if nobody names another folder.
$tools = "$env:LOCALAPPDATA\gdblood\tools"
$game_logs = "$env:APPDATA\Godot\app_userdata\Space Race\logs"
$console = "$home_folder\Godot_v4.7.2-stable_win64_console.exe"

# A fresh clone, in a folder with a space in its name.
function New-Clone([string]$name) {
    $script:game = "$home_folder\$name"
    $script:source = "$game\space_race\main.blood"
    $script:library = "$game\godot\bin\space_race.debug.dll"
    Copy-Item "$In\play\space-race" $game -Recurse
    # Before the first scene that says what it is, a game goes on until somebody ends it.
    [IO.File]::WriteAllText("$game\godot\idle.tscn", "[gd_scene format=3]`n`n[node name=`"Idle`" type=`"Node`"]`n")
    $env:BLOOD_CACHE_DIR = "$home_folder\cache $name"
}

function Change([string]$old, [string]$new) {
    $text = [IO.File]::ReadAllText($source)
    if (-not $text.Contains($old)) { throw "the code has no $old" }
    [IO.File]::WriteAllText($source, $text.Replace($old, $new))
}

# Opens the editor, which does these steps and ends. play_test_plugin.gd says what they can be.
function Edit([string[]]$steps, [int]$limit = 900) {
    $env:PLAY_TEST = $steps -join "`n"
    Remove-Item $game_logs -Recurse -Force -ErrorAction SilentlyContinue
    $result = Invoke-Program $console @('--headless', '--path', "$game\godot", '--editor') $limit
    # On Windows a game has no output in common with the editor, but it keeps a file of each time it ran.
    foreach ($log in @(Get-ChildItem $game_logs -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)) { $result.Text += "`n" + [IO.File]::ReadAllText($log.FullName) }
    $result
}

# `$wanted` has a pattern for a line, and how often it has to be there.
function Expect([string]$what, $result, $wanted) {
    Step $what $result
    $wrong = @(foreach ($line in $wanted.Keys) {
        $count = [regex]::Matches($result.Text, "(?m)$line").Count
        if ($count -ne $wanted[$line]) { "$count times instead of $($wanted[$line]): $line" }
    })
    if ($wrong) {
        Show $result 80
        Fail "$what`: $($wrong -join '; ')"
        # Without a library everything after this would fail too, and hide why.
        if (-not (Test-Path $library)) {
            $said = @($result.Text -split "`n" | Where-Object { $_ -match '^gdblood: ' } | ForEach-Object { $_.Trim() } | Select-Object -Unique)
            throw "nothing was built. $($said -join ' | ')"
        }
    }
    # What the builds said about their time.
    $result.Text -split "`n" | Where-Object { $_ -match '^gdblood: (built|up to date)' } | ForEach-Object { Note "  $what" ($_ -replace '^gdblood: ', '' -replace '\s+$', '') }
}

# Starts a program six times. Returns what it said if it failed, and otherwise notes how long each took.
function Measure-Program([string]$what, [string]$program, [string]$words, [bool]$is_silent) {
    $all = @()
    for ($i = 0; $i -lt 6; $i++) {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $start = [Diagnostics.ProcessStartInfo]::new($program, $words)
        $start.UseShellExecute = $false; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
        $process = [Diagnostics.Process]::Start($start)
        $said = $process.StandardError.ReadToEnd() + $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        $all += [int]$watch.Elapsed.TotalMilliseconds
        if ($process.ExitCode -ne 0 -or ($is_silent -and $said)) { Fail "$what`: ended with $($process.ExitCode) and said: $($said.Trim())"; return }
    }
    Note $what "$($all -join ', ') ms"
}

# How long Play waits when nothing has changed: the same command that the plugin gives. The others show what of that is to start
# a program at all.
function Measure-Check([string]$what) {
    Measure-Program $what "$tools\gdblood.exe" "--gdblood `"$game\gdblood`" --while $PID build space_race --if-needed --in `"$game\godot`" --root `"$game`"" $true
    Measure-Program '  a program of Windows' "$env:SystemRoot\System32\whoami.exe" '' $false
    Measure-Program '  gdblood.exe, which only says its commands' "$tools\gdblood.exe" 'help' $false
    Measure-Program '  blood.exe, which only says its version' "$tools\blood\bin\blood.exe" '--version' $false
}

function Get-Ours { @(Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith($tools) }) }

if ($Times) {
    try {
        New-Clone "times $Times"
        Expect "$Times`: the first Play in a clone" (Edit 'play') @{ '^PLAY_TEST plays: true' = 1; '^version-1' = 1 }
        Expect "$Times`: one line changed" (Edit 'change version-1 version-2', 'play') @{ '^version-2' = 1 }
        Measure-Check "$Times`: Play with nothing changed waits"
    } catch { Fail "stopped: $_ $($_.ScriptStackTrace)" }
    Say 'SUMMARY'
    $script:table | ForEach-Object { Say "  $_" }
    exit $script:failed
}

try {
    $admin = ([Security.Principal.WindowsPrincipal]$me).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Say "user $($me.Name), administrator: $admin"
    $blood_zip = Fetch 'https://github.com/anomalyco/blood/releases/download/v0.0.26/blood-0.0.26-windows-x86_64.zip' '99ce754484151e748bb0a02d67c5e2889c25ba56f1b1a805a28bc4d96d3f3cbb'
    $mingw_zip = Fetch 'https://github.com/mstorsjo/llvm-mingw/releases/download/20261215/llvm-mingw-20261215-ucrt-x86_64.zip' '3a8a99a53ba23f48e8f9c41214e3170a97aeb1b0b7d9dd2eb4e2c514669a2797'
    $godot_zip = Fetch 'https://github.com/godotengine/godot/releases/download/4.7.2-stable/Godot_v4.7.2-stable_win64.exe.zip' '731980f9608d61333e5baf54a2ef17210acc7a538446c0cb9969f002aca1e953'
    Step 'unpack llvm-mingw' (Invoke-Program 'tar.exe' @('-xf', $mingw_zip, '-C', $home_folder))
    Step 'unpack Godot' (Invoke-Program 'tar.exe' @('-xf', $godot_zip, '-C', $home_folder))
    $null = Expand-Blood $blood_zip "$tools\blood"
    Copy-Mingw (Get-ChildItem $home_folder -Directory -Filter 'llvm-mingw-*').FullName "$tools\llvm-mingw"
    Copy-Item "$In\tools\*" $tools
    Note 'size of the folder with all that a build needs' (Size $tools)

    # ---- The same as play_test.sh.
    New-Clone 'a first game'
    Change '"version-1"' '7'
    Expect 'the code has a mistake' (Edit 'save res://heroes.tscn', 'play', 'change String(7) String("version-1")', 'play', 'save res://heroes.tscn') @{
        '^PLAY_TEST plays: false' = 1; '^PLAY_TEST plays: true' = 1; '^version-1' = 1; 'gdblood: space_race/main\.blood:\d+:\d+: ' = 2 }
    if ((Get-FileHash "$game\godot\heroes.tscn").Hash -ne (Get-FileHash "$In\play\heroes.tscn").Hash) { Fail 'an editor without the library dropped values from a scene' }
    New-Clone 'a second game'
    Expect 'a fresh clone' (Edit 'save res://heroes.tscn', 'play', 'change version-1 version-2', 'play', 'play') @{
        '^PLAY_TEST plays: true' = 3; '^version-1' = 1; '^version-2' = 2; '^helper has Item' = 3; 'gdblood: built ' = 2 }
    if ((Get-FileHash "$game\godot\heroes.tscn").Hash -ne (Get-FileHash "$In\play\heroes.tscn").Hash) { Fail 'the first save changed a scene' }
    Measure-Check 'Play with nothing changed waits'
    Note 'files beside the library' ((Get-ChildItem "$game\godot\bin" -Force | ForEach-Object { $_.Name }) -join ' ')

    # ---- A game that still runs holds the library.
    $idle = Start-Process "$home_folder\Godot_v4.7.2-stable_win64.exe" -ArgumentList "--headless --path `"$game\godot`" --log-file `"$home_folder\logs\idle.log`" res://idle.tscn" -NoNewWindow -PassThru -RedirectStandardOutput "$home_folder\logs\idle.out" -RedirectStandardError "$home_folder\logs\idle.err"
    $null = $idle.Handle
    Start-Sleep 5
    try {
        Expect 'Play while another game runs' (Edit 'change version-2 version-3', 'play') @{ '^version-3' = 1; '^PLAY_TEST plays: true' = 1 }
        if (-not (Test-Path "$library.old-*")) { Fail 'the held library went aside' }
        if ($idle.HasExited) { Fail 'the other game is still there' }
    } finally { if (-not $idle.HasExited) { & taskkill.exe /T /F /PID $idle.Id | Out-Null } }
    Start-Sleep 2
    Expect 'Play after that game' (Edit 'change version-3 version-4', 'play') @{ '^version-4' = 1 }
    if (Test-Path "$library.old-*") { Fail 'the library that was aside is gone' }

    # ---- An editor that ends in the middle of a build, as in a crash.
    New-Clone 'a third game'
    $env:PLAY_TEST = 'play'
    $editor = Start-Process "$home_folder\Godot_v4.7.2-stable_win64.exe" -ArgumentList "--headless --path `"$game\godot`" --editor" -NoNewWindow -PassThru -RedirectStandardOutput "$home_folder\logs\editor.out" -RedirectStandardError "$home_folder\logs\editor.err"
    $null = $editor.Handle
    for ($i = 0; $i -lt 120 -and -not (Get-Ours | Where-Object { $_.Name -eq 'clang' }); $i++) { Start-Sleep -Milliseconds 500 }
    if (-not (Get-Ours)) { Fail 'the build began' }
    & taskkill.exe /F /PID $editor.Id | Out-Null
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ((Get-Ours) -and $watch.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 200 }
    if (Get-Ours) { Fail "the build ends with the editor: $((Get-Ours | ForEach-Object { $_.Name }) -join ' ')" } else { Note 'the build ended after the editor' ('{0:N1} s' -f $watch.Elapsed.TotalSeconds) }
    Get-Ours | Stop-Process -Force
    Expect 'Play after that' (Edit 'play') @{ '^version-1' = 1 }

    # ---- A game that somebody got with a library and without its Blood code.
    foreach ($name in 'gdblood', 'space_race', 'workspace.blood') { Remove-Item "$game\$name" -Recurse -Force }
    Expect 'Play without the code' (Edit 'play') @{ '^version-1' = 1; 'gdblood: built ' = 0 }
} catch { Fail "stopped: $_ $($_.ScriptStackTrace)" }
Say 'SUMMARY'
$script:table | ForEach-Object { Say "  $_" }
exit $script:failed
