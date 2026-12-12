#!/usr/bin/env bash
# Installs Azure DevOps Server on a Windows Server VM, from your machine.
#
# Azure DevOps Server runs only on Windows, and onctl -a runs shell scripts
# on Linux, so this script runs here and drives the VM over ssh with
# PowerShell. Make the VM first, for example on the ch provider:
#
#   onctl -p ch create -n ado-server      # ch.os: windows, a Windows Server image
#
# then:
#
#   VM_IP=172.20.0.2 SSH_KEY=~/.ssh/id_ed25519 ./install.sh
#
# What it does: downloads the Azure DevOps Server ISO (or uploads ADO_ISO),
# installs it silently, and configures a basic single server (NewServerBasic:
# SQL Server Express, IIS on port 80, a DefaultCollection) with tfsconfig
# unattend. The configuration runs as SYSTEM from a scheduled task: over a
# key-based ssh login, Windows has no DPAPI master key, and tfsconfig stops
# with "The Data Protection API is not enabled on this machine".
#
# The VM needs about 25 GB free on C: (40 GB images are too small: give the
# disk 80 GB). Takes 15-25 minutes.
set -euo pipefail

: "${VM_IP:?set VM_IP to the address of the Windows VM}"
SSH_USER="${SSH_USER:-Administrator}"
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"
# Azure DevOps Server (the current release, not the RC), from
# https://learn.microsoft.com/azure/devops/server/download/azuredevopsserver
ADO_ISO_URL="${ADO_ISO_URL:-https://go.microsoft.com/fwlink/?LinkId=2330654}"
ADO_ISO="${ADO_ISO:-}"                 # a local ISO to upload instead (air-gapped)
SQLEXPRESS_EXE="${SQLEXPRESS_EXE:-}"   # a local SQLEXPR_x64_ENU.exe to upload (air-gapped)
PUBLIC_URL="${PUBLIC_URL:-http://$VM_IP/}"
DNS_SERVERS="${DNS_SERVERS-1.1.1.1,8.8.8.8}"  # set empty to leave DNS alone
# A local Windows user in Administrators, and so an Azure DevOps Server
# administrator, with a password: the web UI and git authenticate with
# Windows credentials (NTLM), and the image's Administrator has none you know.
ADMIN_USER="${ADMIN_USER:-adoadmin}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-}"     # set it to create ADMIN_USER

ssh_opts=(-i "$SSH_KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
# Reads the whole script from stdin and runs it as one: -Command - would run
# it line by line, which silently breaks here-strings and multi-line blocks.
winps() { ssh "${ssh_opts[@]}" "$SSH_USER@$VM_IP" 'powershell -NoProfile -NonInteractive -Command "iex ([Console]::In.ReadToEnd())"'; }
upload() { scp "${ssh_opts[@]}" "$1" "$SSH_USER@$VM_IP:$2"; }

echo "==> Preparing C:\\ado on $VM_IP"
winps <<EOF
\$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force C:\\ado | Out-Null
if ('$DNS_SERVERS' -ne '') {
  \$if = (Get-NetAdapter | ? Status -eq Up | select -First 1).Name
  Set-DnsClientServerAddress -InterfaceAlias \$if -ServerAddresses ('$DNS_SERVERS' -split ',')
}
# A disk grown on the host (qemu-img resize) leaves its new space after C:.
Update-HostStorageCache
\$max = (Get-PartitionSupportedSize -DriveLetter C).SizeMax
if (\$max -gt (Get-Partition -DriveLetter C).Size + 1GB) { Resize-Partition -DriveLetter C -Size \$max }
\$free = (Get-PSDrive C).Free / 1GB
"C: has {0:N1} GB free" -f \$free
if (\$free -lt 25) {
  throw ("C: needs about 25 GB free for the ISO, the install and SQL Server Express. Grow the disk " +
    "(VM off: qemu-img resize disk.raw 80G). If a Recovery partition sits after C:, remove it first " +
    "(reagentc /disable; Remove-Partition) so C: can grow.")
}
EOF

if [ -n "$ADMIN_PASSWORD" ]; then
  echo "==> Creating local administrator $ADMIN_USER"
  # The password reaches the VM on ssh's stdin, never on a command line.
  winps <<EOF
\$ErrorActionPreference = 'Stop'
\$pw = ConvertTo-SecureString -AsPlainText -Force (@'
$ADMIN_PASSWORD
'@.Trim())
if (Get-LocalUser -Name '$ADMIN_USER' -ErrorAction SilentlyContinue) {
  Set-LocalUser -Name '$ADMIN_USER' -Password \$pw -PasswordNeverExpires \$true
} else {
  New-LocalUser -Name '$ADMIN_USER' -Password \$pw -PasswordNeverExpires | Out-Null
}
if (-not (Get-LocalGroupMember Administrators | ? Name -like '*\\$ADMIN_USER')) {
  Add-LocalGroupMember Administrators '$ADMIN_USER'
}
EOF
fi

if [ -n "$ADO_ISO" ]; then
  echo "==> Uploading $ADO_ISO"
  upload "$ADO_ISO" C:/ado/azuredevops.iso
fi

echo "==> Installing Azure DevOps Server (about 6 minutes)"
winps <<EOF
\$ErrorActionPreference = 'Stop'
if (-not (Test-Path C:\\ado\\azuredevops.iso)) {
  curl.exe -fsSL -o C:\\ado\\azuredevops.iso "$ADO_ISO_URL"
  if (\$LASTEXITCODE -ne 0) { throw "downloading the ISO failed" }
}
\$vol = Mount-DiskImage C:\\ado\\azuredevops.iso -PassThru | Get-Volume
\$p = Start-Process -FilePath (\$vol.DriveLetter + ':\\AzureDevOps.exe') -ArgumentList '/Quiet','/NoRestart','/Log','C:\\ado\\setup.log' -Wait -PassThru
Dismount-DiskImage C:\\ado\\azuredevops.iso | Out-Null
if (\$p.ExitCode -ne 0 -and \$p.ExitCode -ne 3010) { throw "setup exited with \$(\$p.ExitCode); see C:\\ado\\setup.log" }
Remove-Item C:\\ado\\azuredevops.iso
"setup: exit \$(\$p.ExitCode)"
EOF

if [ -n "$SQLEXPRESS_EXE" ]; then
  echo "==> Uploading $SQLEXPRESS_EXE"
  winps <<'EOF'
New-Item -ItemType Directory -Force 'C:\Program Files\Azure DevOps Server\Tools\SqlExpress2025' | Out-Null
EOF
  upload "$SQLEXPRESS_EXE" "C:/Program Files/Azure DevOps Server/Tools/SqlExpress2025/SQLEXPR_x64_ENU.exe"
fi

echo "==> Configuring a basic server with SQL Server Express (10-20 minutes)"
winps <<EOF
\$ErrorActionPreference = 'Stop'
\$tc = 'C:\\Program Files\\Azure DevOps Server\\Tools\\TfsConfig.exe'
& \$tc unattend /create /type:NewServerBasic /unattendfile:C:\\ado\\basic.ini | Out-Null
\$host_ = ([uri]'$PUBLIC_URL').Host
(Get-Content C:\\ado\\basic.ini) \`
  -replace '^SendFeedback=.*', 'SendFeedback=False' \`
  -replace '^StartTrial=.*', 'StartTrial=True' \`
  -replace '^EnableSshService=.*', 'EnableSshService=False' \`
  -replace '^PublicUrl=.*', 'PublicUrl=$PUBLIC_URL' \`
  -replace '^UrlHostNameAlias=.*', "UrlHostNameAlias=\$host_" | Set-Content C:\\ado\\basic.ini
# Windows' own sshd already has port 22, so Azure DevOps' ssh service is off:
# git goes over HTTP.
Set-Content C:\\ado\\configure.cmd -Encoding ASCII -Value @(
  ('"' + \$tc + '" unattend /configure /unattendfile:C:\\ado\\basic.ini /continue > C:\\ado\\configure.out 2>&1'),
  'echo %ERRORLEVEL% > C:\\ado\\configure.rc')
Remove-Item C:\\ado\\configure.rc -ErrorAction SilentlyContinue
\$a = New-ScheduledTaskAction -Execute cmd.exe -Argument '/c C:\\ado\\configure.cmd'
Register-ScheduledTask -TaskName ado-configure -Action \$a -User SYSTEM -RunLevel Highest -Force | Out-Null
Start-ScheduledTask ado-configure
\$sw = [Diagnostics.Stopwatch]::StartNew()
while (-not (Test-Path C:\\ado\\configure.rc)) {
  if (\$sw.Elapsed.TotalMinutes -gt 45) { throw 'configuration is still running after 45 minutes; see C:\\ado\\configure.out' }
  Start-Sleep 15
}
Unregister-ScheduledTask -TaskName ado-configure -Confirm:\$false
\$rc = (Get-Content C:\\ado\\configure.rc).Trim()
if (\$rc -ne '0') { Get-Content C:\\ado\\configure.out -Tail 30; throw "tfsconfig exited with \$rc" }
"configured in {0:N0} minutes" -f \$sw.Elapsed.TotalMinutes
EOF

if [ -n "$ADMIN_PASSWORD" ]; then
  # Windows' Administrators reach Azure DevOps' admin groups only at the next
  # identity sync; until then the new user gets 401. Add it directly, as
  # SYSTEM (the account that configured the server).
  echo "==> Making $ADMIN_USER an Azure DevOps Server administrator"
  winps <<EOF
\$ErrorActionPreference = 'Stop'
\$ts = 'C:\\Program Files\\Azure DevOps Server\\Tools\\TFSSecurity.exe'
\$u = "n:\$env:COMPUTERNAME\\$ADMIN_USER"
Set-Content C:\\ado\\admin.cmd -Encoding ASCII -Value @(
  ('"' + \$ts + '" /g+ "Team Foundation Administrators" ' + \$u + ' /server:http://localhost/ > C:\\ado\\admin.out 2>&1'),
  ('"' + \$ts + '" /g+ "[DefaultCollection]\\Project Collection Administrators" ' + \$u + ' /collection:http://localhost/DefaultCollection >> C:\\ado\\admin.out 2>&1'),
  'echo %ERRORLEVEL% > C:\\ado\\admin.rc')
Remove-Item C:\\ado\\admin.rc -ErrorAction SilentlyContinue
\$a = New-ScheduledTaskAction -Execute cmd.exe -Argument '/c C:\\ado\\admin.cmd'
Register-ScheduledTask -TaskName ado-admin -Action \$a -User SYSTEM -RunLevel Highest -Force | Out-Null
Start-ScheduledTask ado-admin
\$sw = [Diagnostics.Stopwatch]::StartNew()
while (-not (Test-Path C:\\ado\\admin.rc)) {
  if (\$sw.Elapsed.TotalMinutes -gt 5) { throw 'TFSSecurity is still running; see C:\\ado\\admin.out' }
  Start-Sleep 3
}
Unregister-ScheduledTask -TaskName ado-admin -Confirm:\$false
# TF50235: already a member, as on a second run.
if (Select-String -Path C:\\ado\\admin.out -Pattern '^Error:' | ? Line -notmatch 'TF50235') {
  Get-Content C:\\ado\\admin.out; throw 'TFSSecurity failed'
}
EOF
fi

echo "==> Azure DevOps Server is at ${PUBLIC_URL}DefaultCollection"
echo "    Sign in as a Windows administrator (ADMIN_USER) to create a project and a personal access token."
