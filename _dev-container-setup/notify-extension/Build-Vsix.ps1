param([switch]$Install)
# =============================================================================
# Build-Vsix.ps1 — 通知の VS Code 拡張（notify-extension）の VSIX を作る（D58）
#
# npm・vsce・通信を使わず、PowerShell だけで作る。項目名は / 区切り（Windows PowerShell 5.1 の Compress-Archive は
# \ になるおそれがあり、VS Code が読めないため、ZipArchive で直接作る）。名前・発行者・版などは package.json から読む。
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File Build-Vsix.ps1 [-Install]
# できた VSIX は out\<発行者>.<名前>-<版>.vsix。-Install を付けると、Windows の VS Code に入れる（code --install-extension）。
# ふだんは、ツールのフォルダの install-notify.cmd（setup-wizard.cmd と同じ場所）をダブルクリックする。
# =============================================================================
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# VSIX に入れるファイル（この順。ほかは入れない）
$script:VsixFiles = @('package.json', 'README.md', 'toast.ps1', 'src/core.js', 'src/toast-queue.js', 'src/powershell.js', 'src/extension.js')

function Get-PackageValue($Package, [string]$Name) {
    $p = $Package.PSObject.Properties[$Name]
    if ($null -eq $p -or $null -eq $p.Value -or "$($p.Value)" -eq '') { throw "package.json に $Name がありません。" }
    return $p.Value
}

function New-VsixManifestBytes($Package) {
    $ns = 'http://schemas.microsoft.com/developer/vsx-schema/2011'
    $x = New-Object System.Xml.XmlDocument
    [void]$x.AppendChild($x.CreateXmlDeclaration('1.0', 'utf-8', $null))
    $add = {
        param($parent, [string]$name, [hashtable]$attrs, $text)
        $e = $x.CreateElement($name, $ns)
        foreach ($k in @($attrs.Keys | Sort-Object)) { $e.SetAttribute($k, [string]$attrs[$k]) }
        if ($null -ne $text) { [void]$e.AppendChild($x.CreateTextNode([string]$text)) }
        [void]$parent.AppendChild($e)
        $e
    }
    $root = & $add $x 'PackageManifest' @{ Version = '2.0.0' } $null
    $meta = & $add $root 'Metadata' @{} $null
    [void](& $add $meta 'Identity' @{ Language = 'en-US'; Id = (Get-PackageValue $Package 'name'); Version = (Get-PackageValue $Package 'version'); Publisher = (Get-PackageValue $Package 'publisher') } $null)
    [void](& $add $meta 'DisplayName' @{} (Get-PackageValue $Package 'displayName'))
    $desc = & $add $meta 'Description' @{} (Get-PackageValue $Package 'description')
    [void]$desc.SetAttribute('space', 'http://www.w3.org/XML/1998/namespace', 'preserve')
    $props = & $add $meta 'Properties' @{} $null
    $engine = Get-PackageValue (Get-PackageValue $Package 'engines') 'vscode'
    $kinds = @(Get-PackageValue $Package 'extensionKind') -join ','
    [void](& $add $props 'Property' @{ Id = 'Microsoft.VisualStudio.Code.Engine'; Value = $engine } $null)
    [void](& $add $props 'Property' @{ Id = 'Microsoft.VisualStudio.Code.ExtensionKind'; Value = $kinds } $null)
    $inst = & $add $root 'Installation' @{} $null
    [void](& $add $inst 'InstallationTarget' @{ Id = 'Microsoft.VisualStudio.Code' } $null)
    [void](& $add $root 'Dependencies' @{} $null)
    $assets = & $add $root 'Assets' @{} $null
    [void](& $add $assets 'Asset' @{ Type = 'Microsoft.VisualStudio.Code.Manifest'; Path = 'extension/package.json'; Addressable = 'true' } $null)
    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Encoding = New-Object System.Text.UTF8Encoding($false)
    $settings.Indent = $true
    $ms = New-Object System.IO.MemoryStream
    $w = [System.Xml.XmlWriter]::Create($ms, $settings)
    try { $x.Save($w) } finally { $w.Dispose() }
    # , を付けて、バイト列を 1 つの配列のまま返す（付けないと、PowerShell が 1 バイトずつに分けて返す）
    return , $ms.ToArray()
}

# VSIX を作り、そのパスを返す
function New-NotifyVsix([string]$SourceDir, [string]$OutDir) {
    Add-Type -AssemblyName System.IO.Compression
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $package = [IO.File]::ReadAllText((Join-Path $SourceDir 'package.json'), $utf8) | ConvertFrom-Json
    $name = Get-PackageValue $package 'name'
    $publisher = Get-PackageValue $package 'publisher'
    $version = Get-PackageValue $package 'version'
    # すべてのファイルを先に読む（1 つでも無ければ、何も作らずに止める）
    $entries = New-Object System.Collections.Specialized.OrderedDictionary
    $contentTypes = '<?xml version="1.0" encoding="utf-8"?>' + "`n" +
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
        '<Default Extension=".json" ContentType="application/json"/><Default Extension=".js" ContentType="application/javascript"/>' +
        '<Default Extension=".ps1" ContentType="text/plain"/><Default Extension=".md" ContentType="text/markdown"/>' +
        '<Default Extension=".vsixmanifest" ContentType="text/xml"/></Types>' + "`n"
    $entries['[Content_Types].xml'] = $utf8.GetBytes($contentTypes)
    $entries['extension.vsixmanifest'] = New-VsixManifestBytes $package
    foreach ($rel in $script:VsixFiles) {
        $path = Join-Path $SourceDir ($rel -replace '/', '\')
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "VSIX に入れるファイルがありません: $path" }
        $entries["extension/$rel"] = [IO.File]::ReadAllBytes($path)
    }
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $out = Join-Path $OutDir "$publisher.$name-$version.vsix"
    if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force }
    $fs = [IO.File]::Open($out, [IO.FileMode]::CreateNew)
    try {
        $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($key in $entries.Keys) {
                $bytes = [byte[]]$entries[$key]
                $s = $zip.CreateEntry($key).Open()
                try { $s.Write($bytes, 0, $bytes.Length) } finally { $s.Dispose() }
            }
        } finally { $zip.Dispose() }
    } finally { $fs.Dispose() }
    return $out
}

# 画面の表示。色はウィザード（lib\Common.ps1）に合わせる: 手順の見出しは水色、完了は緑、失敗は赤、次にすることは黄色
function Write-BuildStep([int]$Number, [int]$Total, [string]$Text) { Write-Host ''; Write-Host "[$Number/$Total] $Text" -ForegroundColor Cyan }
function Write-BuildInfo([string]$Text) { Write-Host "  $Text" }
function Write-BuildOk([string]$Text) { Write-Host "  [完了] $Text" -ForegroundColor Green }
function Write-BuildError([string]$Text) { Write-Host "  [失敗] $Text" -ForegroundColor Red }

# VSIX を作り、-Install のときは Windows の VS Code に入れる。手順ごとに見出しを出し、終了コード（0 か 1）を返す。
# CodePath は code コマンドのパス（テスト用。省くと PATH から探す）
function Invoke-NotifyBuild([string]$SourceDir, [string]$OutDir, [switch]$Install, [string]$CodePath) {
    $total = if ($Install) { 3 } else { 1 }
    Write-BuildStep 1 $total 'VSIX（拡張のパッケージ）を作ります'
    Write-BuildInfo "拡張のフォルダ: $SourceDir"
    Write-BuildInfo ('まとめるファイル: ' + ($script:VsixFiles -join '・'))
    try {
        $vsix = New-NotifyVsix $SourceDir $OutDir
    } catch {
        Write-BuildError "VSIX を作れませんでした: $($_.Exception.Message)"
        return 1
    }
    Write-BuildOk "VSIX を作りました: $vsix"
    if (-not $Install) { return 0 }

    Write-BuildStep 2 $total 'VS Code の code コマンドを探します'
    if (-not $CodePath) {
        $code = Get-Command code -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $code) { $CodePath = $code.Source }
    }
    if (-not $CodePath) {
        Write-BuildError 'VS Code の code コマンドが見つかりません。VS Code を入れるときに「PATH への追加」を選んでください（README の 2 章）。'
        return 1
    }
    Write-BuildOk "見つかりました: $CodePath"

    Write-BuildStep 3 $total 'Windows の VS Code に入れます'
    Write-BuildInfo '実行: code --install-extension <VSIX> --force（同じ版が入っていても入れ直す）'
    # code の出力は字下げして表示する（戻り値に混ぜない）。エラーの出力は、そのまま画面に出る
    & $CodePath --install-extension $vsix --force | ForEach-Object { Write-BuildInfo "$_" }
    if ($LASTEXITCODE -ne 0) {
        Write-BuildError "VS Code に入れられませんでした（終了コード $LASTEXITCODE）。上に表示されたメッセージを確かめてください。"
        return 1
    }
    Write-BuildOk 'Windows の VS Code に入れました。'
    Write-Host ''
    Write-Host '次にすること: 開いている dcs の開発環境の窓で「Developer: Reload Window」を実行してください。' -ForegroundColor Yellow
    return 0
}

# 本体（dot-source したときは動かさない）
if ($MyInvocation.InvocationName -ne '.') {
    exit (Invoke-NotifyBuild $PSScriptRoot (Join-Path $PSScriptRoot 'out') -Install:$Install)
}
