# Adapted from Safe Code HostBridgeBroker.ps1 (https://github.com/Muchuaner/safe-code, MIT, Copyright (c) 2026 Safe Code contributors).
# Runs as SYSTEM from a scheduled task, so sshd and every session it starts
# live in session 0 and never show a window on the user's desktop.
$ErrorActionPreference='Stop'
$root=[Environment]::GetFolderPath('CommonApplicationData')+'\StoneBridgeHostBridge'
$r=Get-Content -LiteralPath ($root+'\active.json') -Raw -Encoding UTF8 | ConvertFrom-Json
# A kernel job closes every sshd even if the broker itself is killed.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class StoneBridgeLeaseJob {
 [StructLayout(LayoutKind.Sequential)] struct Basic {public long ProcessTime,JobTime;public uint Flags;public UIntPtr Min,Max;public uint Processes;public UIntPtr Affinity;public uint Priority,Scheduling;}
 [StructLayout(LayoutKind.Sequential)] struct Counters {public ulong ReadOps,WriteOps,OtherOps,ReadBytes,WriteBytes,OtherBytes;}
 [StructLayout(LayoutKind.Sequential)] struct Limits {public Basic Basic;public Counters IO;public UIntPtr ProcessMemory,JobMemory,PeakProcessMemory,PeakJobMemory;}
 [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr CreateJobObject(IntPtr attributes,string name);
 [DllImport("kernel32.dll",SetLastError=true)] static extern bool SetInformationJobObject(IntPtr job,int info,IntPtr value,uint size);
 [DllImport("kernel32.dll",SetLastError=true)] static extern bool AssignProcessToJobObject(IntPtr job,IntPtr process);
 [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr handle);
 public static IntPtr Create() {
  IntPtr job=CreateJobObject(IntPtr.Zero,null);if(job==IntPtr.Zero)throw new InvalidOperationException("SSH job");
  var limits=new Limits();limits.Basic.Flags=0x2000;int size=Marshal.SizeOf(typeof(Limits));IntPtr memory=Marshal.AllocHGlobal(size);
  try {Marshal.StructureToPtr(limits,memory,false);if(!SetInformationJobObject(job,9,memory,(uint)size)){CloseHandle(job);throw new InvalidOperationException("SSH job limits");}return job;}
  finally {Marshal.FreeHGlobal(memory);}
 }
 public static void Assign(IntPtr job,IntPtr process) {if(!AssignProcessToJobObject(job,process))throw new InvalidOperationException("SSH job assign");}
}
'@
$servers=@{}
$restarts=@{}
$job=[IntPtr]::Zero
function Start-Site($site) {
 $dir=$root+'\sites\'+$site.Id
 $process=Start-Process -FilePath ($root+'\bin\sshd.exe') -ArgumentList @('-D','-e','-f',('"'+$dir+'\sshd_config"')) -WindowStyle Hidden -RedirectStandardError ($dir+'\sshd.log') -RedirectStandardOutput ($dir+'\sshd-out.log') -PassThru
 [StoneBridgeLeaseJob]::Assign($job,$process.Handle)
 $servers[$site.Id]=$process
}
try {
 $job=[StoneBridgeLeaseJob]::Create()
 foreach($site in $r.Sites){$restarts[$site.Id]=0;Start-Site $site}
 while($true) {
  if(-not(Test-Path -LiteralPath $r.Lease)){break}
  if ((Get-Content -LiteralPath $r.Lease -Raw -ErrorAction Stop).Trim() -cne $r.Nonce) { break }
  if(([DateTime]::UtcNow-(Get-Item -LiteralPath $r.Lease).LastWriteTimeUtc).TotalSeconds -gt 30){break}
  foreach($site in $r.Sites) {
   $process=$servers[$site.Id]
   $process.Refresh()
   if($process.HasExited -and $restarts[$site.Id] -lt 5){$restarts[$site.Id]++;Start-Site $site}
  }
  [IO.File]::WriteAllText($root+'\alive.txt',$r.Nonce,[Text.Encoding]::ASCII)
  Start-Sleep -Seconds 1
 }
} finally {
 if($job -ne [IntPtr]::Zero){[StoneBridgeLeaseJob]::CloseHandle($job) | Out-Null}
 foreach($process in $servers.Values){if(-not $process.HasExited){& "$env:SystemRoot\System32\taskkill.exe" /PID $process.Id /T /F | Out-Null}}
 foreach($site in $r.Sites){Remove-Item -LiteralPath ($root+'\sites\'+$site.Id+'\authorized_keys') -Force -ErrorAction SilentlyContinue}
 [IO.File]::WriteAllText($root+'\stopped.txt',$r.Nonce,[Text.Encoding]::ASCII)
}
