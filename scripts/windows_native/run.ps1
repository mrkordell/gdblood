# On a runner of GitHub: makes it as empty as a computer that has only Godot, lets a new user without rights run
# build_on_pc.ps1 or play_on_pc.ps1, and then says which programs that user started.
param([string]$In = $PSScriptRoot, [string]$Script = 'build_on_pc.ps1')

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

$credential = [pscredential]::new("$env:COMPUTERNAME\$user", $password)
$powershell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$script:is_player = $true

# Runs the script, prints what it says, and returns its exit code and the number of its process.
function Invoke-Player([string]$more, [int]$minutes) {
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File $shared\windows_native\$Script -In $shared $more"
    $who = if ($script:is_player) { @{ Credential = $credential; LoadUserProfile = $true } } else { @{} }
    Remove-Item "$logs\*.txt" -ErrorAction SilentlyContinue
    try {
        $process = Start-Process $powershell -ArgumentList $arguments @who -WorkingDirectory $shared -PassThru -RedirectStandardOutput "$logs\out.txt" -RedirectStandardError "$logs\err.txt"
    } catch { Write-Host "could not start: $_"; return @{ Code = 1; Id = 0; Said = '' } }
    $null = $process.Handle
    $code = 124
    if ($process.WaitForExit($minutes * 60000)) { $process.WaitForExit(); $code = $process.ExitCode } else { taskkill /T /F /PID $process.Id | Out-Null }
    Get-Content "$logs\out.txt" -Encoding UTF8 | Out-Host
    Get-Content "$logs\err.txt" -Encoding UTF8 | Select-Object -Last 40 | Out-Host
    Write-Host "that ended with $code"
    @{ Code = $code; Id = $process.Id; Said = (Get-Content "$logs\out.txt" -Raw) }
}

$since = Get-Date
$main = Invoke-Player '' 45
if ($main.Said -notmatch 'SUMMARY') {
    # So that a run is not lost to that.
    'FAILED: the user without rights could not run it. AGAIN AS THE ADMINISTRATOR'
    $script:is_player = $false
    $since = Get-Date
    $main = Invoke-Player '' 45
}
$code = if ($script:is_player -and $main.Said -match 'administrator: False') { $main.Code } else { 1 }

# ---- What was started, and by whom.
# Only what our process started, itself or through others. Windows uses the number of a program that has ended again.
$ours = [Collections.Generic.HashSet[string]]::new()
[void]$ours.Add('0x{0:x}' -f $main.Id)
$started = @(Get-WinEvent -Oldest -FilterHashtable @{ LogName = 'Security'; Id = 4688; StartTime = $since } | ForEach-Object {
    $data = @{}
    ([xml]$_.ToXml()).Event.EventData.Data | ForEach-Object { $data[$_.Name] = $_.InnerText }
    if ($ours.Contains($data.ProcessId)) {
        [void]$ours.Add($data.NewProcessId)
        [pscustomobject]@{ User = $data.SubjectUserName; Program = $data.NewProcessName; Parent = $data.ParentProcessName; Line = $data.CommandLine }
    } elseif ($data.NewProcessId -ne ('0x{0:x}' -f $main.Id)) { [void]$ours.Remove($data.NewProcessId) }
})
''
'PROGRAMS THAT WERE STARTED'
$started | Group-Object Program | Sort-Object Count -Descending | ForEach-Object { '  {0,5}  {1}' -f $_.Count, $_.Name }
$own = '\\(gdblood_try|gdblood\\tools)\\'
$foreign = @($started | Where-Object { $_.Program -notmatch $own -and ($_.Program -notlike "$env:SystemRoot\*" -or $_.Program -match '\\(bash|wsl)\.exe$') })
if (-not $started) { 'FAILED: Windows noted nothing, so this proves nothing'; $code = 1 }
if ($foreign) { 'FAILED: programs from elsewhere'; $foreign | Select-Object -First 20 | Format-List; $code = 1 }
if ($left) { "could not be hidden: $($left -join ', ')" }
$named = @($started | Where-Object { $_.Line -match 'Windows Kits|Microsoft Visual Studio|Microsoft SDKs' })
"arguments that name Visual Studio or the Windows SDK: $($named.Count)"
if ($named) { $code = 1; $named | Select-Object -First 5 | Format-List }
"users: $(($started | ForEach-Object { $_.User } | Sort-Object -Unique) -join ', ')"

if ($main.Said -match 'nothing was built') { exit 1 }

# ---- The same builds without and with Windows' virus scanner, which looks at every file and program. This only informs.
''
'TIMES WITHOUT DEFENDER'
$null = Invoke-Player '-Times off' 15
try {
    $before = Get-MpPreference
    "Defender leaves out: $($before.ExclusionPath -join ', ')"
    if ($before.ExclusionPath) { Remove-MpPreference -ExclusionPath $before.ExclusionPath }
    if ($before.ExclusionProcess) { Remove-MpPreference -ExclusionProcess $before.ExclusionProcess }
    Set-MpPreference -DisableRealtimeMonitoring $false
    for ($i = 0; $i -lt 60 -and -not (Get-MpComputerStatus).RealTimeProtectionEnabled; $i++) { Start-Sleep 1 }
    $is_on = (Get-MpComputerStatus).RealTimeProtectionEnabled
} catch { "Defender cannot be turned on: $_"; $is_on = $false }
if ($is_on) {
    'TIMES WITH DEFENDER'
    $null = Invoke-Player '-Times on' 25
} else { 'Defender stays off, so there are no times with it' }
exit $code
