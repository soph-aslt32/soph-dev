# notify-extension\Build-Vsix.ps1（通知の拡張の VSIX を作る）のテスト。TestDrive に小さな拡張のフォルダを作って確かめる。
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\notify-extension\Build-Vsix.ps1"
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

# VSIX に入れる 7 つのファイルを持つ、小さな拡張のフォルダを作る
function New-FakeExtension([string]$Dir) {
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    New-Item -ItemType Directory -Force -Path (Join-Path $Dir 'src') | Out-Null
    $pkg = '{"name":"dcs-notify","publisher":"dcs-local","version":"1.2.3","displayName":"表示名","description":"説明","engines":{"vscode":"^1.150.0"},"extensionKind":["ui"],"main":"./src/extension.js"}'
    [IO.File]::WriteAllText((Join-Path $Dir 'package.json'), $pkg, $utf8)
    foreach ($f in 'README.md', 'src\core.js', 'src\toast-queue.js', 'src\powershell.js', 'src\extension.js') { [IO.File]::WriteAllText((Join-Path $Dir $f), 'x', $utf8) }
    [IO.File]::WriteAllText((Join-Path $Dir 'toast.ps1'), '# t', (New-Object System.Text.UTF8Encoding($true)))
}
# VSIX の項目を読む（名前 -> バイト列。名前は入っている順）
function Read-Vsix([string]$Path) {
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $out = [ordered]@{}
        foreach ($e in $zip.Entries) {
            $s = $e.Open(); $m = New-Object System.IO.MemoryStream
            try { $s.CopyTo($m) } finally { $s.Dispose() }
            $out[$e.FullName] = $m.ToArray()
        }
        return $out
    } finally { $zip.Dispose() }
}

Describe 'New-NotifyVsix' {
    New-FakeExtension "$TestDrive\ext"
    $vsix = New-NotifyVsix "$TestDrive\ext" "$TestDrive\out"
    $entries = Read-Vsix $vsix
    It 'names the file <publisher>.<name>-<version>.vsix' {
        $vsix | Should Be (Join-Path "$TestDrive\out" 'dcs-local.dcs-notify-1.2.3.vsix')
    }
    It 'puts exactly the listed files, with / as the separator' {
        @($entries.Keys) -join '|' | Should Be ('[Content_Types].xml|extension.vsixmanifest|extension/package.json|extension/README.md|extension/toast.ps1|' +
            'extension/src/core.js|extension/src/toast-queue.js|extension/src/powershell.js|extension/src/extension.js')
        @($entries.Keys | Where-Object { $_.Contains('\') }).Count | Should Be 0
    }
    It 'takes the identity from package.json' {
        [xml]$m = (New-Object System.Text.UTF8Encoding($false)).GetString($entries['extension.vsixmanifest'])
        $id = $m.PackageManifest.Metadata.Identity
        "$($id.Id) $($id.Publisher) $($id.Version)" | Should Be 'dcs-notify dcs-local 1.2.3'
        $m.PackageManifest.Metadata.DisplayName | Should Be '表示名'
        $props = @{}; foreach ($p in $m.PackageManifest.Metadata.Properties.Property) { $props[$p.Id] = $p.Value }
        $props['Microsoft.VisualStudio.Code.Engine'] | Should Be '^1.150.0'
        $props['Microsoft.VisualStudio.Code.ExtensionKind'] | Should Be 'ui'
        $m.PackageManifest.Assets.Asset.Path | Should Be 'extension/package.json'
    }
    It 'keeps the BOM of toast.ps1' {
        $b = $entries['extension/toast.ps1']
        "$($b[0]) $($b[1]) $($b[2])" | Should Be '239 187 191'
    }
    It 'stops when a listed file is missing' {
        New-FakeExtension "$TestDrive\broken"
        Remove-Item -LiteralPath "$TestDrive\broken\src\core.js"
        { New-NotifyVsix "$TestDrive\broken" "$TestDrive\out2" } | Should Throw
    }
    It 'builds the real notify-extension folder' {
        $real = New-NotifyVsix "$PSScriptRoot\..\notify-extension" "$TestDrive\real"
        [xml]$m = (New-Object System.Text.UTF8Encoding($false)).GetString((Read-Vsix $real)['extension.vsixmanifest'])
        $id = $m.PackageManifest.Metadata.Identity
        "$($id.Id) $($id.Publisher) $($id.Version)" | Should Be 'dcs-notify dcs-local 1.0.1'
    }
}

# code コマンドの代わり（受け取った引数を表示し、決めた終了コードで終わる）
function New-FakeCode([string]$Dir, [int]$ExitCode) {
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    $path = Join-Path $Dir 'code.cmd'
    [IO.File]::WriteAllText($path, "@echo off`r`necho fake %*`r`nexit /b $ExitCode`r`n", [Text.Encoding]::ASCII)
    return $path
}
# Invoke-NotifyBuild を動かし、画面に出した行（Write-Host）と戻り値を分けて返す
function Invoke-BuildCapture([hashtable]$Params) {
    $all = @(Invoke-NotifyBuild @Params 6>&1)
    $records = @($all | Where-Object { $_ -is [System.Management.Automation.InformationRecord] })
    return @{
        Records = $records
        Text    = (@($records | ForEach-Object { "$($_.MessageData)" }) -join "`n")
        Result  = @($all | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] })
    }
}
# 手順の見出し（[n/m] で始まる行）
function Get-StepHeading($Capture) {
    return @($Capture.Records | Where-Object { "$($_.MessageData)" -match '^\[\d/\d\] ' })
}

Describe 'Invoke-NotifyBuild' {
    New-FakeExtension "$TestDrive\ext"
    It 'shows one numbered step when it only builds' {
        $r = Invoke-BuildCapture @{ SourceDir = "$TestDrive\ext"; OutDir = "$TestDrive\o1" }
        "$($r.Result)" | Should Be '0'
        @(Get-StepHeading $r | ForEach-Object { "$($_.MessageData)" }) -join '|' | Should Be '[1/1] VSIX（拡張のパッケージ）を作ります'
        $r.Text | Should Match '\[完了\] VSIX を作りました: .*dcs-local\.dcs-notify-1\.2\.3\.vsix'
    }
    It 'shows three numbered steps in cyan when it installs' {
        $code = New-FakeCode "$TestDrive\c0" 0
        $r = Invoke-BuildCapture @{ SourceDir = "$TestDrive\ext"; OutDir = "$TestDrive\o2"; Install = $true; CodePath = $code }
        "$($r.Result)" | Should Be '0'
        $heads = Get-StepHeading $r
        @($heads | ForEach-Object { "$($_.MessageData)" }) -join '|' |
            Should Be '[1/3] VSIX（拡張のパッケージ）を作ります|[2/3] VS Code の code コマンドを探します|[3/3] Windows の VS Code に入れます'
        @($heads | Where-Object { $_.MessageData.ForegroundColor -ne [ConsoleColor]::Cyan }).Count | Should Be 0
        $r.Text | Should Match 'fake --install-extension .*dcs-local\.dcs-notify-1\.2\.3\.vsix --force'
        $r.Text | Should Match '\[完了\] Windows の VS Code に入れました'
    }
    It 'reports a failed install with its exit code' {
        $code = New-FakeCode "$TestDrive\c3" 3
        $r = Invoke-BuildCapture @{ SourceDir = "$TestDrive\ext"; OutDir = "$TestDrive\o3"; Install = $true; CodePath = $code }
        "$($r.Result)" | Should Be '1'
        $r.Text | Should Match '\[失敗\] .*終了コード 3'
        $r.Text | Should Not Match '\[完了\] Windows'
    }
    It 'reports a missing file instead of stopping with an error' {
        New-FakeExtension "$TestDrive\broken2"
        Remove-Item -LiteralPath "$TestDrive\broken2\src\core.js"
        $code = New-FakeCode "$TestDrive\c9" 0
        $r = Invoke-BuildCapture @{ SourceDir = "$TestDrive\broken2"; OutDir = "$TestDrive\o4"; Install = $true; CodePath = $code }
        "$($r.Result)" | Should Be '1'
        $r.Text | Should Match '\[失敗\] VSIX を作れませんでした'
        @(Get-StepHeading $r).Count | Should Be 1
    }
}
