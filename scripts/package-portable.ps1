param(
    [string]$Binary = 'src-tauri/target/release/stone-bridge.exe',
    [string]$Output
)

$ErrorActionPreference = 'Stop'
$version = node -p "require('./package.json').version"
if (!$Output) { $Output = "artifacts/stone-bridge_${version}_x64-portable.zip" }
$outputPath = [IO.Path]::GetFullPath($Output)
$source = (Resolve-Path -LiteralPath $Binary).Path
$payload = (Resolve-Path -LiteralPath 'src-tauri/payload').Path
foreach ($file in @('ssh.exe', 'sshd.exe', 'ssh-keygen.exe', 'sftp-server.exe')) {
    if (!(Test-Path -LiteralPath (Join-Path $payload $file) -PathType Leaf)) { throw "Missing OpenSSH file: $file" }
}

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$work = Join-Path $temp ('stone-bridge-package-' + [guid]::NewGuid().ToString('N'))
$portable = Join-Path $work 'stone-bridge-Win64'
try {
    New-Item -ItemType Directory -Path $portable | Out-Null
    Copy-Item -LiteralPath $source -Destination (Join-Path $portable 'stone-bridge.exe')
    Copy-Item -LiteralPath $payload -Destination (Join-Path $portable 'payload') -Recurse
    [IO.File]::WriteAllText((Join-Path $portable 'portable.marker'), 'stone-bridge portable')
    [IO.Directory]::CreateDirectory((Split-Path -Parent $outputPath)) | Out-Null
    [IO.Compression.ZipFile]::CreateFromDirectory($portable, $outputPath, [IO.Compression.CompressionLevel]::Optimal, $true)
    Write-Output $outputPath
} finally {
    if (Test-Path -LiteralPath $work) {
        $absolute = (Resolve-Path -LiteralPath $work).Path
        if ($absolute -ne $work -or (Split-Path -Parent $absolute) -ne $temp) { throw 'Unexpected packaging work directory' }
        Remove-Item -LiteralPath $absolute -Recurse -Force
    }
}
