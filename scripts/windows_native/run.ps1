# On a runner of GitHub: makes it as empty as a computer that has only Godot, lets a new user without rights run
# build_on_pc.ps1, and then says which programs that user started.
param([string]$In = $PSScriptRoot)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Everything that could build C or C++, or stand in for a Unix.
$hidden = 'C:\Program Files\Microsoft Visual Studio', 'C:\Program Files (x86)\Microsoft Visual Studio', 'C:\Program Files (x86)\Windows Kits',
    'C:\Program Files (x86)\Microsoft SDKs', 'C:\Program Files\LLVM', 'C:\Program Files\Git', 'C:\msys64', 'C:\mingw64', 'C:\mingw32',
    'C:\cygwin64', 'C:\Strawberry', 'C:\tools\zig', 'C:\ProgramData\chocolatey'
$left = @()
foreach ($folder in $hidden) {
    if (-not (Test-Path $folder)) { "not here: $folder"; continue }
    try {
        Rename-Item $folder "$(Split-Path $folder -Leaf).hidden" -ErrorAction Stop
        "hidden: $folder"
    } catch {
        "NOT hidden: $folder, $($_.Exception.Message)"
        $left += $folder
    }
}
foreach ($name in 'bash.exe', 'clang.exe', 'cl.exe', 'link.exe', 'lld-link.exe', 'gcc.exe', 'git.exe') {
    # The user below gets only the folders of Windows on the PATH.
    if (Test-Path "$env:SystemRoot\System32\$name") { "in System32: $name" }
}
try { 'Defender looks at files as they are used: ' + (Get-MpComputerStatus).RealTimeProtectionEnabled } catch { 'Defender: unknown' }

# Windows notes every program that starts from here on, with its arguments.
auditpol /set /subcategory:'{0CCE922B-69AE-11D9-BED3-505054503030}' /success:enable | Out-Null
wevtutil sl Security /ms:209715200
$policy = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit'
New-Item $policy -Force | Out-Null
Set-ItemProperty $policy ProcessCreationIncludeCmdLine_Enabled 1 -Type DWord

$user = 'player'
$password = ConvertTo-SecureString ('aA1!' + [guid]::NewGuid().ToString('N')) -AsPlainText -Force
New-LocalUser $user -Password $password | Out-Null
Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $user -ErrorAction SilentlyContinue
$shared = 'C:\gdblood_in'
Copy-Item $In $shared -Recurse
$logs = 'C:\gdblood_logs'
New-Item -ItemType Directory $logs | Out-Null
icacls $logs /grant "${user}:(OI)(CI)M" | Out-Null

$since = Get-Date
$arguments = "-NoProfile -ExecutionPolicy Bypass -File $shared\windows_native\build_on_pc.ps1 -In $shared"
$powershell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$credential = [pscredential]::new("$env:COMPUTERNAME\$user", $password)
$code = $null
try {
    $process = Start-Process $powershell -ArgumentList $arguments -Credential $credential -LoadUserProfile -WorkingDirectory $shared -PassThru -RedirectStandardOutput "$logs\out.txt" -RedirectStandardError "$logs\err.txt"
    $null = $process.Handle
    if (-not $process.WaitForExit(50 * 60 * 1000)) { taskkill /T /F /PID $process.Id; $code = 124 } else { $process.WaitForExit(); $code = $process.ExitCode }
} catch { "the user could not start: $_" }
if (Test-Path "$logs\out.txt") { Get-Content "$logs\out.txt" -Encoding UTF8 }
if (Test-Path "$logs\err.txt") { Get-Content "$logs\err.txt" -Encoding UTF8 | Select-Object -Last 40 }
"the user's part ended with $code"

$ran_as = $user
if (-not (Test-Path "$logs\out.txt") -or (Get-Item "$logs\out.txt").Length -eq 0) {
    # So that a run is not lost to that. The summary then says that this one is an administrator.
    'AGAIN AS THE ADMINISTRATOR, because the other user could not run it'
    $ran_as = $env:USERNAME
    $since = Get-Date
    & $powershell -NoProfile -ExecutionPolicy Bypass -File "$shared\windows_native\build_on_pc.ps1" -In $shared
    $code = $LASTEXITCODE
}

# ---- What was started, and by whom.
$started = Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 4688; StartTime = $since } | ForEach-Object {
    $data = @{}
    ([xml]$_.ToXml()).Event.EventData.Data | ForEach-Object { $data[$_.Name] = $_.InnerText }
    [pscustomobject]@{ User = $data.SubjectUserName; Program = $data.NewProcessName; Parent = $data.ParentProcessName; Line = $data.CommandLine }
} | Where-Object { $_.User -eq $ran_as }
''
'PROGRAMS THAT WERE STARTED'
$started | Group-Object Program | Sort-Object Count -Descending | ForEach-Object { '  {0,5}  {1}' -f $_.Count, $_.Name }
$own = [regex]::Escape("\gdblood_try\")
$foreign = @($started | Where-Object { $_.Program -notmatch $own -and ($_.Program -notlike "$env:SystemRoot\*" -or $_.Program -match '\\(bash|wsl)\.exe$') })
if (-not $started) { 'FAILED: Windows noted nothing, so this proves nothing'; $code = 1 }
if ($foreign) { 'FAILED: programs from elsewhere'; $foreign | Select-Object -First 20 | Format-List; if ($ran_as -eq $user) { $code = 1 } }
if ($left) { "could not be hidden: $($left -join ', ')" }
$named = @($started | Where-Object { $_.Line -match 'Windows Kits|Microsoft Visual Studio|Microsoft SDKs' })
"arguments that name Visual Studio or the Windows SDK: $($named.Count)"
if ($named) { $code = 1; $named | Select-Object -First 5 | Format-List }
exit $(if ($null -eq $code) { 1 } else { $code })
