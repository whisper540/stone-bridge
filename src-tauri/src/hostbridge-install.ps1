# Elevated part of the Windows host bridge, modelled on Safe Code
# HostBridgeInstall.ps1 (https://github.com/Muchuaner/safe-code, MIT).
# stone-bridge.exe validates the request before running this script.
$ErrorActionPreference='Stop'
$r=$env:SB_HOSTBRIDGE | ConvertFrom-Json
$broker=$env:SB_HOSTBRIDGE_BROKER
$root=[Environment]::GetFolderPath('CommonApplicationData')+'\StoneBridgeHostBridge'
$taskName='StoneBridge-HostBridge'
$admins=New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
$system=New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
$users=New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')

function PrivateFile($path) {
 $acl=New-Object Security.AccessControl.FileSecurity
 $acl.SetAccessRuleProtection($true,$false)
 $acl.SetOwner($admins)
 foreach($sid in @($system,$admins)){$acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','Allow')))}
 Set-Acl -LiteralPath $path -AclObject $acl
}
function WritePrivate($path,$text) {
 if(-not(Test-Path -LiteralPath $path)){[IO.File]::WriteAllText($path,'')}
 PrivateFile $path
 [IO.File]::WriteAllText($path,$text,[Text.Encoding]::ASCII)
}

# Stop a running bridge first; the new one replaces its server list.
$existing=Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if($existing -and $existing.State -eq 'Running') {
 Remove-Item -LiteralPath ($root+'\lease') -Force -ErrorAction SilentlyContinue
 for($i=0;$i -lt 20 -and (Get-ScheduledTask -TaskName $taskName).State -eq 'Running';$i++){Start-Sleep -Milliseconds 250}
 Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
}

if(Test-Path -LiteralPath $root) {
 $item=Get-Item -LiteralPath $root -Force
 if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Host bridge directory must not be a link.'}
 $owner=(Get-Acl -LiteralPath $root).GetOwner([Security.Principal.SecurityIdentifier])
 if(-not($owner.Equals($admins) -or $owner.Equals($system))){throw 'Host bridge directory has an unexpected owner.'}
} else {
 New-Item -ItemType Directory -Path $root | Out-Null
}
$acl=New-Object Security.AccessControl.DirectorySecurity
$acl.SetAccessRuleProtection($true,$false)
$acl.SetOwner($admins)
foreach($sid in @($admins,$system)){$acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow')))}
$acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($users,'ReadAndExecute','ContainerInherit,ObjectInherit','None','Allow')))
Set-Acl -LiteralPath $root -AclObject $acl

# Copy the bundled Win32-OpenSSH only after checking Microsoft's signature,
# because these binaries will run as SYSTEM. Files already copied unchanged
# into this admin-only folder were checked before and are kept.
$bin=$root+'\bin'
New-Item -ItemType Directory -Path $bin -Force | Out-Null
foreach($file in Get-ChildItem -LiteralPath $r.Payload -File) {
 $copied=$bin+'\'+$file.Name
 if((Test-Path -LiteralPath $copied) -and (Get-FileHash -LiteralPath $copied).Hash -eq (Get-FileHash -LiteralPath $file.FullName).Hash){continue}
 if($file.Extension -in '.exe','.dll') {
  $signature=Get-AuthenticodeSignature -LiteralPath $file.FullName
  if($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|,\s*)CN=Microsoft (Corporation|3rd Party Application Component)(,|$)'){throw ('OpenSSH signature check failed: '+$file.Name)}
  Copy-Item -LiteralPath $file.FullName -Destination $bin -Force
 } elseif($file.Name -eq 'moduli') {
  Copy-Item -LiteralPath $file.FullName -Destination $bin -Force
 }
}
foreach($name in @('sshd.exe','sshd-session.exe','sshd-auth.exe','sftp-server.exe')){if(-not(Test-Path -LiteralPath ($bin+'\'+$name))){throw ('Missing OpenSSH file: '+$name)}}

$sitesRoot=$root+'\sites'
New-Item -ItemType Directory -Path $sitesRoot -Force | Out-Null
$wanted=@($r.Sites | ForEach-Object { $_.Id })
foreach($old in Get-ChildItem -LiteralPath $sitesRoot -Directory){if($wanted -notcontains $old.Name){Remove-Item -LiteralPath $old.FullName -Recurse -Force}}
$p=$root.Replace('\','/')
$user=$r.Username.ToLowerInvariant()
foreach($site in $r.Sites) {
 $dir=$sitesRoot+'\'+$site.Id
 New-Item -ItemType Directory -Path $dir -Force | Out-Null
 foreach($name in @('sshd.log','sshd-out.log')){WritePrivate ($dir+'\'+$name) ''}
 WritePrivate ($dir+'\host') ($site.HostKey.Replace("`r",'').TrimEnd()+"`n")
 WritePrivate ($dir+'\authorized_keys') ($site.PublicKey+"`n")
 $d=$p+'/sites/'+$site.Id
 $config=@"
Port $($site.Port)
AddressFamily inet
ListenAddress 127.0.0.1
HostKey "$d/host"
PidFile "$d/sshd.pid"
AuthorizedKeysFile "$d/authorized_keys"
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
AllowUsers $user
DisableForwarding yes
PermitTunnel no
GatewayPorts no
PermitUserEnvironment no
StrictModes yes
LogLevel VERBOSE
Subsystem sftp "$p/bin/sftp-server.exe"
"@
 [IO.File]::WriteAllText($dir+'\sshd_config',$config,[Text.Encoding]::ASCII)
 # PowerShell 5.1 turns native stderr into an error under 'Stop'.
 $ErrorActionPreference='Continue'
 $check=& "$bin\sshd.exe" -t -f ($dir+'\sshd_config') 2>&1
 $ErrorActionPreference='Stop'
 if($LASTEXITCODE -ne 0){throw ('SSH configuration check failed: '+($check -join ' '))}
}

$lease=$root+'\lease'
[IO.File]::WriteAllText($lease,$r.Nonce,[Text.Encoding]::ASCII)
$leaseAcl=Get-Acl -LiteralPath $lease
$leaseAcl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule((New-Object Security.Principal.SecurityIdentifier($r.Sid)),'Modify','Allow')))
Set-Acl -LiteralPath $lease -AclObject $leaseAcl
$active=@{Sid=$r.Sid;Nonce=$r.Nonce;Lease=$lease;Sites=@($r.Sites | ForEach-Object { @{Id=$_.Id;Port=$_.Port} })}
[IO.File]::WriteAllText($root+'\active.json',($active | ConvertTo-Json -Depth 4),[Text.Encoding]::UTF8)
foreach($name in @('stopped.txt','alive.txt','result.json')){Remove-Item -LiteralPath ($root+'\'+$name) -Force -ErrorAction SilentlyContinue}

$encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($broker))
$action=New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument ('-NoProfile -NonInteractive -EncodedCommand '+$encoded)
$principal=New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $taskName
# No startup trigger and no firewall rule. The lease expires 30s after the app stops.
$ready=$false
for($i=0;$i -lt 30 -and -not $ready;$i++) {
 Start-Sleep -Milliseconds 500
 $ready=$true
 foreach($site in $r.Sites) {
  $listener=@(Get-NetTCPConnection -State Listen -LocalPort $site.Port -ErrorAction SilentlyContinue)
  if(@($listener | Where-Object LocalAddress -ne '127.0.0.1').Count -gt 0){throw 'SSH is not limited to the loopback address.'}
  if($listener.Count -eq 0){$ready=$false}
 }
}
if(-not $ready){throw 'SSH did not start. Check the logs under the host bridge sites directory.'}
[IO.File]::WriteAllText($root+'\result.json',(@{Nonce=$r.Nonce;Ready=$true} | ConvertTo-Json),[Text.Encoding]::ASCII)
