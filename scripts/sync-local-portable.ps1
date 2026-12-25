param(
    [string]$Binary,
    [switch]$Publish
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
Push-Location -LiteralPath $repo
try {
    $version = (Get-Content -Raw -LiteralPath 'package.json' | ConvertFrom-Json).version
    $config = Get-Content -Raw -LiteralPath 'src-tauri/tauri.conf.json' | ConvertFrom-Json
    $cargo = Get-Content -Raw -LiteralPath 'src-tauri/Cargo.toml'
    $manifestVersion = [regex]::Match($cargo, '(?m)^version\s*=\s*"([^"]+)"').Groups[1].Value
    if (!$version -or $version -ne $config.version -or $version -ne $manifestVersion) {
        throw 'package.json, Tauri and Cargo versions must match'
    }

    $folder = Join-Path $repo 'stone-bridge-Win64'
    $exe = Join-Path $folder 'stone-bridge.exe'
    $zip = Join-Path $repo 'stone-bridge-Win64.zip'
    function RunningPortable {
        Get-Process -Name stone-bridge -ErrorAction SilentlyContinue | Where-Object Path -eq $exe
    }

    if ($Publish) {
        if ($Binary) { throw 'A release must be built from the committed source' }
        if (RunningPortable) { throw 'Exit the local portable app before publishing a release' }
        $branch = git branch --show-current
        if ($LASTEXITCODE -ne 0 -or !$branch) { throw 'A checked-out branch is required for publishing' }
        $tag = "v$version"
        $head = git rev-parse HEAD
        if ($LASTEXITCODE -ne 0) { throw 'Could not identify the release commit' }
        $changes = git status --porcelain
        if ($LASTEXITCODE -ne 0 -or $changes) { throw 'Commit the release source before publishing' }
        $existingTag = git tag --list $tag
        if ($LASTEXITCODE -ne 0) { throw 'Could not check the release tag' }
        if ($existingTag -and (git rev-list -n 1 $tag) -ne $head) {
            throw "$tag already references a different commit"
        }
    }

    if (!$Binary) {
        $cargoRoot = if ($env:CARGO_HOME) { $env:CARGO_HOME } else { Join-Path $env:USERPROFILE '.cargo' }
        $rustupRoot = if ($env:RUSTUP_HOME) { $env:RUSTUP_HOME } else { Join-Path $env:USERPROFILE '.rustup' }
        $candidates = @(
            (Get-Command cargo.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source)
            (Join-Path $cargoRoot 'bin/cargo.exe')
            (Join-Path $rustupRoot 'toolchains/stable-x86_64-pc-windows-msvc/bin/cargo.exe')
        )
        $selectedCargo = $null
        foreach ($candidate in ($candidates | Select-Object -Unique)) {
            if (!$candidate -or !(Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
            try {
                & $candidate --version 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    $selectedCargo = $candidate
                    break
                }
            } catch { continue }
        }
        if (!$selectedCargo) { throw 'No working Cargo executable found. Check the Rust installation.' }
        Write-Output "Using Cargo: $selectedCargo"
        $env:Path = "$(Split-Path -Parent $selectedCargo);$env:Path"
        npm.cmd run package -- --no-bundle
        if ($LASTEXITCODE -ne 0) { throw 'Portable build failed' }
        $target = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { 'src-tauri/target' }
        $Binary = Join-Path $target 'release/stone-bridge.exe'
    }

    $work = Join-Path $repo ('stone-bridge-Win64-local-' + [guid]::NewGuid().ToString('N'))
    $stagedZip = Join-Path $work 'portable.zip'
    $extract = Join-Path $work 'extract'
    $previous = Join-Path $work 'previous'
    $keepBackup = $false
    try {
        & (Join-Path $PSScriptRoot 'package-portable.ps1') -Binary $Binary -Output $stagedZip
        if (RunningPortable) {
            if ($Publish) { throw 'The local portable app started during the build. Exit it before publishing.' }
            [IO.File]::Move($stagedZip, $zip, $true)
            Write-Output "Windows portable ZIP $version updated. The running executable will still use its current version."
            return
        }

        [IO.Directory]::CreateDirectory($folder) | Out-Null
        $actualFolder = Get-Item -LiteralPath $folder
        if ($actualFolder.FullName -ne $folder -or $actualFolder.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
            throw 'Unexpected portable destination'
        }
        [IO.Compression.ZipFile]::ExtractToDirectory($stagedZip, $extract)
        $staged = Join-Path $extract 'stone-bridge-Win64'
        [IO.Directory]::CreateDirectory($previous) | Out-Null
        $parts = @('stone-bridge.exe', 'payload', 'portable.marker')
        $replaced = @()
        try {
            foreach ($part in $parts) {
                $live = Join-Path $folder $part
                if (Test-Path -LiteralPath $live) { Move-Item -LiteralPath $live -Destination (Join-Path $previous $part) }
                $replaced += $part
                Move-Item -LiteralPath (Join-Path $staged $part) -Destination $live
            }
            if ((Get-Item -LiteralPath $exe).VersionInfo.ProductVersion -ne $version) {
                throw 'Updated portable executable has the wrong version'
            }
            [IO.File]::Move($stagedZip, $zip, $true)
        } catch {
            $originalError = $_
            $keepBackup = $true
            foreach ($part in $replaced) {
                $live = Join-Path $folder $part
                $backup = Join-Path $previous $part
                if (Test-Path -LiteralPath $live) { Move-Item -LiteralPath $live -Destination (Join-Path $staged $part) }
                if (Test-Path -LiteralPath $backup) { Move-Item -LiteralPath $backup -Destination $live }
            }
            $keepBackup = $false
            throw $originalError
        }
        Write-Output "Windows portable executable and ZIP updated to $version"
    } finally {
        if ($keepBackup) { Write-Warning "Previous portable files are in $previous" }
        elseif (Test-Path -LiteralPath $work) {
            $actualWork = Get-Item -LiteralPath $work
            if ($actualWork.FullName -ne $work -or (Split-Path -Parent $work) -ne $repo -or
                $actualWork.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected temporary directory' }
            Remove-Item -LiteralPath $work -Recurse -Force
        }
    }

    if ($Publish) {
        $changes = git status --porcelain
        if ($LASTEXITCODE -ne 0 -or $changes -or (git rev-parse HEAD) -ne $head) {
            throw 'The release commit or working tree changed during the build'
        }
        if (!$existingTag) {
            git tag -a $tag -m "stone-bridge $tag"
            if ($LASTEXITCODE -ne 0) { throw 'Could not create the release tag' }
        }
        git push --atomic origin "HEAD:refs/heads/$branch" "refs/tags/$tag"
        if ($LASTEXITCODE -ne 0) { throw 'Could not push the release' }
    }
} finally {
    Pop-Location
}
