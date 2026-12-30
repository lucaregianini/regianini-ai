# Runs the server in the background whenever this PC is on, even before anyone signs in.
# Run once in an administrator PowerShell:  powershell -ExecutionPolicy Bypass -File windows\install-server.ps1
# Undo:  Unregister-ScheduledTask 'Regianini AI server', 'Regianini AI model', and move Ollama.lnk from %LOCALAPPDATA%\LocalAI back to shell:startup
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$python = Get-ChildItem "$env:LOCALAPPDATA\Programs\Python\Python3*\python.exe" | Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
if (-not $python) { throw 'Install Python 3 from python.org first.' }

# Without administrator rights, without a stored password, and without a window.
$who = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType S4U -RunLevel Limited
$run = New-ScheduledTaskAction -Execute $python -Argument "-B `"$root\server.py`" --log" -WorkingDirectory $root
$again = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 5) # brings it back if it ever stops
$rules = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -Priority 4 # normal; the default reads the disk so slowly that loading the model takes minutes
Register-ScheduledTask 'Regianini AI server' -Principal $who -Action $run -Trigger (New-ScheduledTaskTrigger -AtStartup), $again -Settings $rules -Force | Out-Null

# Ollama runs the model. Its own app only starts it once someone signs in, and would fight over the port, so its shortcut is moved aside.
$ollama = "$env:LOCALAPPDATA\Programs\Ollama\ollama.exe"
if (-not (Test-Path $ollama)) { throw 'Install Ollama from ollama.com first.' }
New-Item -ItemType Directory -Force "$env:LOCALAPPDATA\LocalAI" | Out-Null
$shortcut = "$([Environment]::GetFolderPath('Startup'))\Ollama.lnk"
if (Test-Path $shortcut) { Move-Item $shortcut "$env:LOCALAPPDATA\LocalAI\Ollama.lnk" -Force }
$run = New-ScheduledTaskAction -Execute $ollama -Argument 'serve' -WorkingDirectory (Split-Path $ollama)
Register-ScheduledTask 'Regianini AI model' -Principal $who -Action $run -Trigger (New-ScheduledTaskTrigger -AtStartup), $again -Settings $rules -Force | Out-Null
if (-not (Get-Process ollama -ErrorAction SilentlyContinue)) { Start-ScheduledTask 'Regianini AI model' } # never stops one that is running

# Only this server's ports, only on a private network, only from the home network.
Get-NetFirewallRule -DisplayName 'Local AI Web', 'Regianini AI' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName 'Regianini AI' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 80, 8787, 8788 -Program $python -Profile Private -RemoteAddress LocalSubnet | Out-Null

# Only this account, administrators and Windows itself can read the certificate and the device list.
$data = "$env:LOCALAPPDATA\LocalAI"
New-Item -ItemType Directory -Force $data | Out-Null
icacls $data /inheritance:r /grant:r "${env:USERNAME}:(OI)(CI)F" 'SYSTEM:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' /Q | Out-Null
icacls "$data\*" /reset /T /C /Q | Out-Null # everything inside follows the folder

Start-ScheduledTask 'Regianini AI server'
'Regianini AI starts by itself from now on.'
