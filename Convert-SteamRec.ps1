<#
.SYNOPSIS
    Steam Game Recording (DASH .m4s) を一括で MP4 に無劣化変換する。
    Losslessly batch-convert Steam Game Recording (DASH .m4s) folders to MP4.

.DESCRIPTION
    Steam のゲーム録画フォルダ内の bg_<appid>_<date>_<time> フォルダを列挙し、
    init-stream + chunk-stream を連結して ffmpeg で無劣化 mux する。
    録画日時・ゲーム名を MP4 メタデータとファイルタイムスタンプに反映する。
    元の m4s フォルダには一切書き込まない。

    -Source を省略した場合、Steam の設定 (localconfig.vdf の BackgroundRecordPath)
    から録画フォルダを自動検出する。

.PARAMETER Source
    録画フォルダ (bg_* フォルダが並んでいる video フォルダ)。省略時は自動検出。

.PARAMETER Dest
    出力先フォルダ。省略時は録画フォルダの隣の "converted"。無ければ作成する。

.PARAMETER FFmpeg
    ffmpeg 実行ファイルのパス。省略時は PATH から探す。

.PARAMETER Force
    変換済みの出力があっても作り直す。省略時はスキップ (再実行安全)。

.EXAMPLE
    .\Convert-SteamRec.ps1
    .\Convert-SteamRec.ps1 -Source "D:\SteamRec\video" -Dest "D:\exports" -Force
#>
[CmdletBinding()]
param(
    [string]$Source = "",
    [string]$Dest   = "",
    [string]$FFmpeg = "",
    [switch]$Force
)

$ErrorActionPreference = "Stop"

# --- ffmpeg の場所 ---
if (-not $FFmpeg) {
    $cmd = Get-Command ffmpeg -ErrorAction SilentlyContinue
    if (-not $cmd) {
        throw "ffmpeg が見つかりません。https://ffmpeg.org/ から入手して PATH に追加するか、-FFmpeg でパスを指定してください。"
    }
    $FFmpeg = $cmd.Source
} elseif (-not (Test-Path $FFmpeg)) {
    throw "指定された ffmpeg が存在しません: $FFmpeg"
}

# --- Steam インストール先 (レジストリから) ---
function Get-SteamPath {
    foreach ($key in "HKCU:\Software\Valve\Steam", "HKLM:\SOFTWARE\WOW6432Node\Valve\Steam", "HKLM:\SOFTWARE\Valve\Steam") {
        try {
            $p = (Get-ItemProperty $key -ErrorAction Stop)
            $v = if ($p.SteamPath) { $p.SteamPath } else { $p.InstallPath }
            if ($v -and (Test-Path $v)) { return ($v -replace '/', '\') }
        } catch {}
    }
    $fallback = "${env:ProgramFiles(x86)}\Steam"
    if (Test-Path $fallback) { return $fallback }
    return $null
}

# --- 録画フォルダの自動検出 ---
# Steam の設定 (userdata\<id>\config\localconfig.vdf の BackgroundRecordPath) を読む。
# 未設定の場合の既定は userdata\<id>\gamerecordings。
function Find-RecordingSources([string]$SteamPath) {
    $found = New-Object System.Collections.Generic.List[string]
    if (-not $SteamPath) { return $found }
    foreach ($userDir in Get-ChildItem (Join-Path $SteamPath "userdata") -Directory -ErrorAction SilentlyContinue) {
        $recRoot = $null
        $cfg = Join-Path $userDir.FullName "config\localconfig.vdf"
        if (Test-Path $cfg) {
            $m = Select-String -Path $cfg -Pattern '"BackgroundRecordPath"\s+"(.+)"' | Select-Object -First 1
            if ($m) { $recRoot = $m.Matches[0].Groups[1].Value -replace '\\\\', '\' }
        }
        if (-not $recRoot) { $recRoot = Join-Path $userDir.FullName "gamerecordings" }
        $video = Join-Path $recRoot "video"
        if ((Test-Path $video) -and ($found -notcontains $video)) { $found.Add($video) }
    }
    return $found
}

$steamPath = Get-SteamPath

if (-not $Source) {
    $candidates = @(Find-RecordingSources $steamPath)
    if ($candidates.Count -eq 0) {
        throw "録画フォルダを自動検出できませんでした。-Source で bg_* フォルダの親 (video フォルダ) を指定してください。"
    }
    if ($candidates.Count -gt 1) {
        Write-Host "複数の録画フォルダを検出しました。先頭を使用します:" -ForegroundColor Yellow
        $candidates | ForEach-Object { Write-Host "  $_" }
    }
    $Source = $candidates[0]
    Write-Host "録画フォルダ (自動検出): $Source" -ForegroundColor DarkGray
}
if (-not (Test-Path $Source)) { throw "Source が存在しません: $Source" }

if (-not $Dest) { $Dest = Join-Path (Split-Path $Source -Parent) "converted" }
if (-not (Test-Path $Dest)) { New-Item -ItemType Directory -Force -Path $Dest | Out-Null }

# --- ゲーム名解決: 全 Steam ライブラリの appmanifest_<appid>.acf から "name" を引く ---
$script:steamLibs = $null
function Get-SteamLibraries {
    if ($null -ne $script:steamLibs) { return $script:steamLibs }
    $libs = New-Object System.Collections.Generic.List[string]
    if ($steamPath) {
        $mainSteamapps = Join-Path $steamPath "steamapps"
        if (Test-Path $mainSteamapps) { $libs.Add($mainSteamapps) }
        $vdf = Join-Path $mainSteamapps "libraryfolders.vdf"
        if (Test-Path $vdf) {
            foreach ($line in Get-Content $vdf) {
                if ($line -match '"path"\s+"(.+)"') {
                    $p = Join-Path ($Matches[1] -replace '\\\\', '\') "steamapps"
                    if ((Test-Path $p) -and ($libs -notcontains $p)) { $libs.Add($p) }
                }
            }
        }
    }
    $script:steamLibs = $libs
    return $libs
}

$script:gameNameCache = @{}
function Get-GameName([string]$AppId) {
    if ($script:gameNameCache.ContainsKey($AppId)) { return $script:gameNameCache[$AppId] }
    $name = "App$AppId"
    foreach ($lib in Get-SteamLibraries) {
        $acf = Join-Path $lib "appmanifest_$AppId.acf"
        if (Test-Path $acf) {
            $m = Select-String -Path $acf -Pattern '"name"\s+"(.+)"' | Select-Object -First 1
            if ($m) { $name = $m.Matches[0].Groups[1].Value; break }
        }
    }
    $script:gameNameCache[$AppId] = $name
    return $name
}

function Get-SafeFileName([string]$Name) {
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $safe = $Name -replace "[$([regex]::Escape($invalid))]", ''
    return ($safe -replace '\s+', ' ').Trim()
}

# --- init + chunks をバイナリ連結（チャンク数が多くコマンドライン長制限に掛かるため .NET で結合）---
function Join-Stream([string]$Folder, [int]$StreamId, [string]$OutFile) {
    $init = Join-Path $Folder "init-stream$StreamId.m4s"
    $chunks = Get-ChildItem $Folder -Filter "chunk-stream$StreamId-*.m4s" -File |
        Sort-Object { [int]($_.Name -replace "chunk-stream$StreamId-(\d+)\.m4s", '$1') }
    if ($chunks.Count -eq 0) { throw "stream$StreamId のチャンクがありません" }

    $out = [System.IO.File]::Create($OutFile)
    try {
        foreach ($f in @($init) + ($chunks | ForEach-Object FullName)) {
            $in = [System.IO.File]::OpenRead($f)
            try { $in.CopyTo($out) } finally { $in.Dispose() }
        }
    } finally { $out.Dispose() }
    return $chunks.Count
}

# --- メイン ---
$results = @()
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "steamrec_convert"
New-Item -ItemType Directory -Force -Path $tempDir | Out-Null

$folders = Get-ChildItem $Source -Directory -Filter "bg_*" | Sort-Object Name
if ($folders.Count -eq 0) { Write-Warning "bg_* フォルダが見つかりません: $Source" }

foreach ($folder in $folders) {
    $name = $folder.Name

    # 完全性チェック: 録画中/破棄済みフォルダ（.tmp のみ等）はスキップ
    $hasInit = Test-Path (Join-Path $folder.FullName "init-stream0.m4s")
    $hasMpd  = Test-Path (Join-Path $folder.FullName "session.mpd")
    if (-not ($hasInit -and $hasMpd)) {
        Write-Host "[skip] $name : 不完全（init-stream0.m4s / session.mpd がない）" -ForegroundColor Yellow
        $results += [PSCustomObject]@{ Folder = $name; Status = "skip(不完全)"; Output = "" }
        continue
    }

    # フォルダ名から appid と録画日時をパース
    if ($name -notmatch '^bg_(\d+)_(\d{8})_(\d{6})$') {
        Write-Host "[skip] $name : フォルダ名の形式が想定外" -ForegroundColor Yellow
        $results += [PSCustomObject]@{ Folder = $name; Status = "skip(名前不正)"; Output = "" }
        continue
    }
    $appId = $Matches[1]
    $recTime = [datetime]::ParseExact($Matches[2] + $Matches[3], "yyyyMMddHHmmss", $null)
    $gameName = Get-SafeFileName (Get-GameName $appId)

    $outName = "{0} {1}.mp4" -f $gameName, $recTime.ToString("yyyy-MM-dd HH-mm-ss")
    $outPath = Join-Path $Dest $outName

    if ((Test-Path $outPath) -and -not $Force) {
        Write-Host "[skip] $name : 変換済み ($outName)" -ForegroundColor DarkGray
        $results += [PSCustomObject]@{ Folder = $name; Status = "skip(変換済み)"; Output = $outName }
        continue
    }

    Write-Host "[conv] $name -> $outName" -ForegroundColor Cyan
    $tmpV = Join-Path $tempDir "v.mp4"
    $tmpA = Join-Path $tempDir "a.mp4"
    try {
        $nV = Join-Stream $folder.FullName 0 $tmpV
        Write-Host "       映像: $nV チャンク連結"
        $hasAudio = Test-Path (Join-Path $folder.FullName "init-stream1.m4s")
        if ($hasAudio) {
            $nA = Join-Stream $folder.FullName 1 $tmpA
            Write-Host "       音声: $nA チャンク連結"
        }

        $creationUtc = $recTime.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        $title = "{0} {1}" -f $gameName, $recTime.ToString("yyyy-MM-dd HH:mm:ss")
        $ffArgs = @("-hide_banner", "-loglevel", "error", "-y", "-i", $tmpV)
        if ($hasAudio) { $ffArgs += @("-i", $tmpA) }
        $ffArgs += @(
            "-c", "copy", "-movflags", "+faststart",
            "-metadata", "creation_time=$creationUtc",
            "-metadata", "title=$title",
            "-metadata", "comment=Steam Game Recording: $name",
            $outPath
        )
        & $FFmpeg @ffArgs
        if ($LASTEXITCODE -ne 0) { throw "ffmpeg がエラー終了 (exit $LASTEXITCODE)" }

        # ファイルタイムスタンプも録画日時に合わせる
        $item = Get-Item $outPath
        $item.CreationTime = $recTime
        $item.LastWriteTime = $recTime

        $sizeMB = [math]::Round($item.Length / 1MB, 1)
        Write-Host "       完了: $outName (${sizeMB} MB)" -ForegroundColor Green
        $results += [PSCustomObject]@{ Folder = $name; Status = "OK"; Output = $outName }
    }
    catch {
        Write-Host "[fail] $name : $_" -ForegroundColor Red
        $results += [PSCustomObject]@{ Folder = $name; Status = "失敗: $_"; Output = "" }
        if (Test-Path $outPath) { Remove-Item $outPath -Force -ErrorAction SilentlyContinue }
    }
    finally {
        Remove-Item $tmpV, $tmpA -Force -ErrorAction SilentlyContinue
    }
}

Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ""
Write-Host "===== サマリ =====" -ForegroundColor White
$results | Format-Table Folder, Status, Output -AutoSize
$ok = @($results | Where-Object Status -eq "OK").Count
Write-Host ("変換 {0} 件 / スキップ {1} 件 / 失敗 {2} 件  → 出力先: {3}" -f `
    $ok,
    @($results | Where-Object { $_.Status -like "skip*" }).Count,
    @($results | Where-Object { $_.Status -like "失敗*" }).Count,
    $Dest)
