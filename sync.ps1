# Windows PowerShell 5.1 or PowerShell 7. Only sync the active world.
param([Parameter(Mandatory)][ValidateSet('upload','download')][string]$Action)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$world = '612-26.4.1-compact'
$repo = $PSScriptRoot
$play = Join-Path (Split-Path -Parent $repo) $world
$tracked = Join-Path $repo $world

function Invoke-SaveGit {
    $result = & git -C $repo @args
    if ($LASTEXITCODE -ne 0) { throw "Git failed ($LASTEXITCODE): $($args[0])" }
    $result
}

function Assert-WorldFolder([string]$Folder) {
    if (!(Test-Path -LiteralPath "$Folder\level.dat" -PathType Leaf) -or
        !(Test-Path -LiteralPath "$Folder\dimensions\minecraft\overworld\region" -PathType Container) -or
        !(Test-Path -LiteralPath "$Folder\players\data" -PathType Container)) {
        throw "Missing or incomplete world: $Folder"
    }
    if (((Get-Item -LiteralPath $Folder -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ChildItem -LiteralPath $Folder -Recurse -Force -Attributes ReparsePoint)) {
        throw "World contains a link. Check the folder manually: $Folder"
    }
    if (!(Get-ChildItem -LiteralPath "$Folder\dimensions\minecraft\overworld\region" -Filter '*.mca' -File)) {
        throw 'No terrain files found.'
    }
}

function Get-SessionGuard {
    $file = Join-Path $play 'session.lock'
    if (Test-Path -LiteralPath $file) {
        try { return [IO.File]::Open($file, 'Open', 'Read', 'None') }
        catch { throw 'Save and quit this world in Minecraft first, then try again.' }
    }
}

function Copy-WorldSnapshot([string]$From, [string]$To) {
    Assert-WorldFolder $From
    New-Item -ItemType Directory -Path $To | Out-Null
    foreach ($item in (Get-ChildItem -LiteralPath $From -Force)) {
        if ($item.Name -in @('session.lock','gc-logs','realms-upload.log')) { continue }
        Copy-Item -LiteralPath $item.FullName -Destination $To -Force -Recurse
    }
    Assert-WorldFolder $To
}

function Install-WorldSnapshot([string]$Stage, [string]$Target, [string]$Backup) {
    $exists = Test-Path -LiteralPath $Target
    if ($exists) {
        Assert-WorldFolder $Target
        [IO.Directory]::Move($Target, $Backup)
        Write-Host "Previous copy: $Backup"
    }
    try { [IO.Directory]::Move($Stage, $Target) }
    catch {
        if ($exists -and !(Test-Path -LiteralPath $Target)) { [IO.Directory]::Move($Backup, $Target) }
        throw
    }
}

try {
    if (!(Get-Command git.exe -ErrorAction SilentlyContinue)) {
        # If Git for Windows is not on PATH, try an installed Codex runtime.
        if (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue) {
            $packages = Get-AppxPackage -Name 'OpenAI.CodexPrimaryRuntime*' | Sort-Object Version -Descending
            foreach ($package in $packages) {
                $bin = Join-Path $package.InstallLocation 'dependencies\native\git\cmd'
                if (Test-Path -LiteralPath "$bin\git.exe" -PathType Leaf) {
                    $env:Path = "$bin;$env:Path"
                    break
                }
            }
        }
        if (!(Get-Command git.exe -ErrorAction SilentlyContinue)) { throw 'Install Git for Windows, then try again.' }
    }
    if (!(Test-Path -LiteralPath "$repo\.git" -PathType Container)) { throw 'Use a normal Git clone under .minecraft\saves.' }
    if ((Invoke-SaveGit branch --show-current) -ne 'main') { throw 'Switch to the main branch first.' }
    if (Invoke-SaveGit status --porcelain) { throw 'Repository has local changes. Save or resolve them first.' }
    $id = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,6)
    $store = Join-Path $repo '.git\world-backups'
    [IO.Directory]::CreateDirectory($store) | Out-Null
    $stage = Join-Path $store "$id-stage"
    $guard = Get-SessionGuard
    if ($guard) { $guard.Dispose() }
    Invoke-SaveGit fetch origin main
    $remote = Invoke-SaveGit rev-parse FETCH_HEAD
    $head = Invoke-SaveGit rev-parse HEAD
    if ($Action -eq 'download') {
        if ($remote -ne $head) {
            $base = Invoke-SaveGit merge-base HEAD $remote
            if ($base -ne $head) { throw 'Unpushed or divergent local commits. Resolve them first.' }
            Invoke-SaveGit merge --ff-only $remote
        }
        Copy-WorldSnapshot $tracked $stage
        $guard = Get-SessionGuard
        if ($guard) { $guard.Dispose() }
        Install-WorldSnapshot $stage $play (Join-Path $store "$id-play")
        Write-Host "Downloaded $world to $play"
    } else {
        if ($remote -ne $head) {
            if ((Invoke-SaveGit merge-base HEAD $remote) -ne $remote) {
                throw 'Remote changed. Back up your play folder and reconcile before uploading.'
            }
            if (Invoke-SaveGit diff --name-only $remote HEAD -- . ":(exclude)$world/**") {
                throw 'Unpushed changes outside the active world. Review them first.'
            }
        }
        # Check commit identity before changing the tracked folder.
        Invoke-SaveGit var GIT_AUTHOR_IDENT | Out-Null
        Invoke-SaveGit var GIT_COMMITTER_IDENT | Out-Null
        $guard = Get-SessionGuard
        try { Copy-WorldSnapshot $play $stage }
        finally { if ($guard) { $guard.Dispose() } }
        Install-WorldSnapshot $stage $tracked (Join-Path $store "$id-repo")
        Invoke-SaveGit add -A -- $world
        if (Invoke-SaveGit diff --cached --name-only -- $world) {
            Invoke-SaveGit commit -m "Sync $world" -- $world
        }
        if ((Invoke-SaveGit rev-parse HEAD) -ne $remote) {
            Invoke-SaveGit push origin HEAD:refs/heads/main
            Write-Host "Uploaded $world"
        } else { Write-Host "Already up to date: $world" }
    }
} catch {
    [Console]::Error.WriteLine("Sync stopped: $($_.Exception.Message)")
    exit 1
}
exit 0
