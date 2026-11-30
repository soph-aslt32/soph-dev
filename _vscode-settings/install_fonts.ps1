<#
  フォントのインストール（自分のユーザーのみ）
    - fonts フォルダ以下の *.zip に入っているフォント（.ttf / .otf / .ttc）をインストールする
    - インストールは Windows 標準の「右クリック → インストール」と同じ方法で行う
      （このスクリプトがレジストリやフォントフォルダを直接操作することはない）
    - インストール済みのフォント（同じファミリー名）はスキップする
    - 最後に VS Code の editor.fontFamily に書く例を表示する
  install.bat から実行される。単体で実行する場合:
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File install_fonts.ps1 [-DryRun]
      -DryRun : インストールだけを行わず、それ以外（展開・フォント名の読み取り・判定・表示）を行う

  ※ 同じフォルダの temp フォルダは、このスクリプトが作成・削除する作業用フォルダ。
     中に自分のファイルを置かないこと。
  ※ このファイルは「UTF-8 (BOM 付き)」で保存すること。
     BOM なしだと Windows PowerShell 5.1 が Shift-JIS として読み、日本語が化けて動かない。
#>
param([switch]$DryRun)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'                   # Expand-Archive の進捗表示を出さない
$fontsDir   = Join-Path $PSScriptRoot 'fonts'
$tempDir    = Join-Path $PSScriptRoot 'temp'
$fontExts   = '.ttf', '.otf', '.ttc'
$fonts      = New-Object System.Collections.Generic.List[object]   # 見つかったフォントファイルと処理状態
$errorCount = 0

# ----- ログ出力（install.ps1 と同じ見た目。例: 10:15:32 [INFO]  メッセージ）
function Write-Log {
    param([string]$Level, [string]$Message)
    $color = @{ INFO = 'Blue'; OK = 'Green'; WARN = 'Yellow'; ERROR = 'Red' }[$Level]
    Write-Host (Get-Date -Format 'HH:mm:ss ') -NoNewline -ForegroundColor DarkGray
    Write-Host ("[$Level]".PadRight(8)) -NoNewline -ForegroundColor $color
    if ($Level -in 'WARN', 'ERROR') { Write-Host $Message -ForegroundColor $color }
    else                            { Write-Host $Message }
}
function Write-Step {
    param([string]$Title)
    Write-Host "`n=== $Title ===" -ForegroundColor Cyan
}

# ----- フォントファイルに書かれているファミリー名（英語表記）を返す。.ttc は中の全フォント分
function Get-FontFamilyName {
    param([string]$Path)
    $en = [Globalization.CultureInfo]'en-US'
    $names = foreach ($typeface in [System.Windows.Media.Fonts]::GetTypefaces($Path)) {
        $glyph = $null
        if ($typeface.TryGetGlyphTypeface([ref]$glyph)) {
            $n = $glyph.Win32FamilyNames
            if ($n.ContainsKey($en)) { $n[$en] } else { @($n.Values)[0] }
        }
    }
    return @($names | Where-Object { $_ } | Select-Object -Unique)
}

# ----- Windows に「インストール済みフォントの一覧」を問い合わせ、ファミリー名（英語表記）を返す
#       -FreshProcess : バックグラウンドジョブ（別のプロセス）で取得する
#                       （同じプロセスだと古い一覧のままの可能性があるため）
$listFontsBlock = {
    Add-Type -AssemblyName System.Drawing
    (New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object { $_.GetName(1033) }
}
function Get-InstalledFontFamily {
    param([switch]$FreshProcess)
    if ($FreshProcess) {
        $job = Start-Job -ScriptBlock $listFontsBlock
        return @(Receive-Job -Job $job -Wait -AutoRemoveJob)    # 失敗時はエラーとして呼び出し元に伝わる
    }
    return @(& $listFontsBlock)
}

# ----- 右クリックメニューの項目名から「&」「(&I)」を除いた表示名を返す（例: '&Install' → 'Install'）
function Get-PlainVerbName {
    param([string]$Name)
    return ($Name -replace '\(&.\)', '' -replace '&', '').Trim()
}

# ----- フォントファイルの右クリックメニューから「インストール」（自分のユーザーのみ）の項目を探す
#       この項目は内部名（'install' など）では呼び出せないため、表示名で探す。
#       表示名は Windows の表示言語で変わるので、英語・日本語の両方に対応する。
#       「すべてのユーザーに対してインストール」は名前が一致しないため選ばれない。
$installVerbNames = 'Install', 'インストール'
function Get-FontInstallVerb {
    param([string]$Path)
    $shell = New-Object -ComObject Shell.Application
    $item  = $shell.Namespace((Split-Path -Parent $Path)).ParseName((Split-Path -Leaf $Path))
    if (-not $item) { throw "フォントファイルを開けません: $Path" }
    $verbs = @($item.Verbs())
    $verb  = $verbs | Where-Object { $installVerbNames -contains (Get-PlainVerbName $_.Name) } | Select-Object -First 1
    if (-not $verb) {
        $names = @($verbs | ForEach-Object { Get-PlainVerbName $_.Name } | Where-Object { $_ }) -join ' / '
        throw "右クリックメニューに「$($installVerbNames -join '」「')」が見つかりません（メニュー: $names）"
    }
    return $verb
}

# ----- 待機する。待機中も Windows のメッセージを処理し、裏で進むインストール処理を止めないようにする
function Wait-WithMessagePump {
    param([int]$Seconds)
    Add-Type -AssemblyName System.Windows.Forms
    $until = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $until) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 100
    }
}

function Format-FontLabel {
    param($Font)
    return "$($Font.Name) ($($Font.Families -join ', '))"
}

# ===== メイン処理 ==============================================================
function Invoke-FontSetup {
    # ---- 1. フォント zip の確認
    Write-Step '[1/4] フォント zip の確認'
    $zips = @()
    if (Test-Path -LiteralPath $fontsDir -PathType Container) {
        $zips = @(Get-ChildItem -LiteralPath $fontsDir -Filter '*.zip' -File -Recurse | Sort-Object FullName)
    }
    if ($zips.Count -eq 0) {
        Write-Log WARN "フォントの zip ファイルがないため、フォントのインストールを省略します: $fontsDir"
        return
    }
    foreach ($zip in $zips) { Write-Log OK $zip.FullName.Substring($fontsDir.Length + 1) }

    # ---- 2. 展開とフォント名の読み取り
    Write-Step '[2/4] 展開とフォント名の読み取り'
    if (Test-Path -LiteralPath $tempDir) {
        Write-Log INFO "前回の作業用フォルダが残っているため削除します: $tempDir"
        Remove-Item -LiteralPath $tempDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $tempDir | Out-Null
    Add-Type -AssemblyName PresentationCore

    $index = 0
    foreach ($zip in $zips) {
        $index++
        $zipLabel = $zip.FullName.Substring($fontsDir.Length + 1)
        $dest     = Join-Path $tempDir ('{0:D2}_{1}' -f $index, $zip.BaseName)   # 同名 zip が別フォルダにあっても衝突しない
        try {
            Expand-Archive -LiteralPath $zip.FullName -DestinationPath $dest
        }
        catch {
            Write-Log ERROR "展開に失敗しました: $zipLabel ($($_.Exception.Message))"
            $script:errorCount++
            continue
        }
        $files = @(Get-ChildItem -LiteralPath $dest -File -Recurse |
                   Where-Object { $fontExts -contains $_.Extension.ToLower() } | Sort-Object Name)
        if ($files.Count -eq 0) {
            Write-Log WARN "フォントファイル（$($fontExts -join ' / ')）が入っていません: $zipLabel"
            continue
        }
        Write-Log INFO "$zipLabel : $($files.Count) 件"
        foreach ($file in $files) {
            $families = Get-FontFamilyName $file.FullName
            if ($families.Count -eq 0) {
                Write-Log WARN "フォント名を読み取れないためスキップします: $($file.Name)"
                continue
            }
            $font = [pscustomobject]@{ Zip = $zipLabel; Name = $file.Name; File = $file.FullName; Families = $families; Status = 'Pending' }
            $fonts.Add($font)
            Write-Log OK (Format-FontLabel $font)
        }
    }

    # ---- 3. インストール
    Write-Step '[3/4] インストール'
    $installed = Get-InstalledFontFamily
    foreach ($font in $fonts) {
        $missing = @($font.Families | Where-Object { $installed -notcontains $_ })
        if ($missing.Count -eq 0) {
            $font.Status = 'Skipped'
            Write-Log OK "インストール済みのためスキップ : $(Format-FontLabel $font)"
        }
        elseif ($DryRun) {
            $font.Status = 'DryRun'
            try {
                $verb = Get-FontInstallVerb $font.File
                Write-Log INFO "未インストール（確認モードのためインストールしない）: $(Format-FontLabel $font) / 使用する項目「$(Get-PlainVerbName $verb.Name)」"
            }
            catch {
                $font.Status = 'Failed'
                Write-Log ERROR "$(Format-FontLabel $font) : $($_.Exception.Message)"
            }
        }
        else {
            try {
                $verb = Get-FontInstallVerb $font.File
                $verb.DoIt()                                  # 右クリック →「インストール」を押すのと同じ
                $font.Status = 'Requested'
                Write-Log INFO "インストールを実行 : $(Format-FontLabel $font) / 使用した項目「$(Get-PlainVerbName $verb.Name)」"
            }
            catch {
                $font.Status = 'Failed'
                Write-Log ERROR "インストールに失敗しました: $(Format-FontLabel $font) ($($_.Exception.Message))"
            }
        }
    }

    # ---- 4. インストール結果の確認（新しい PowerShell で一覧を取り直す。反映待ちのため最大 5 回）
    Write-Step '[4/4] インストール結果の確認'
    $requested = @($fonts | Where-Object { $_.Status -eq 'Requested' })
    if ($requested.Count -eq 0) {
        Write-Log INFO 'インストールを実行したフォントがないため、確認を省略します'
        return
    }
    for ($try = 1; $try -le 5; $try++) {
        $now = Get-InstalledFontFamily -FreshProcess
        foreach ($font in @($requested | Where-Object { $_.Status -eq 'Requested' })) {
            if (@($font.Families | Where-Object { $now -notcontains $_ }).Count -eq 0) {
                $font.Status = 'Installed'
                Write-Log OK "インストールを確認 : $(Format-FontLabel $font)"
            }
        }
        $waiting = @($requested | Where-Object { $_.Status -eq 'Requested' }).Count
        if ($waiting -eq 0) { break }
        if ($try -lt 5) {
            Write-Log INFO "まだ反映されていないフォントが $waiting 件あるため、2 秒待って再確認します（$try/5 回目）"
            Wait-WithMessagePump -Seconds 2
        }
    }
    foreach ($font in @($requested | Where-Object { $_.Status -eq 'Requested' })) {
        $font.Status = 'Failed'
        Write-Log ERROR "インストールを確認できませんでした: $(Format-FontLabel $font)"
    }
}

$success = $false
try {
    Write-Log INFO "フォントフォルダ : $fontsDir"
    if ($DryRun) { Write-Log WARN '確認モード（-DryRun）: フォントのインストールは行いません' }
    Invoke-FontSetup
    $success = $true
}
catch {
    Write-Log ERROR $_.Exception.Message
}
finally {
    # 作業用フォルダは必ず削除する（削除できなくても次回の実行時に削除される）
    if (Test-Path -LiteralPath $tempDir) {
        Write-Step '後片付け'
        Write-Log INFO "作業用フォルダを削除します: $tempDir"
        try {
            Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction Stop
            Write-Log OK '作業用フォルダを削除しました'
        }
        catch { Write-Log WARN "作業用フォルダを削除できませんでした（次回の実行時に削除します）: $tempDir" }
    }
}

# ===== 結果一覧 ================================================================
Write-Step '結果（フォント）'
$labels = @{ Installed = 'インストール'; Skipped = 'インストール済み'; DryRun = '未インストール（確認モード）'; Failed = '失敗'; Pending = '未処理'; Requested = '未確認' }
foreach ($font in $fonts) {
    $level = if ($font.Status -eq 'Failed') { 'ERROR' } elseif ($font.Status -in 'Installed', 'Skipped') { 'OK' } else { 'INFO' }
    Write-Log $level "$($labels[$font.Status]) : $(Format-FontLabel $font)"
}
$failed = @($fonts | Where-Object { $_.Status -eq 'Failed' }).Count
if ($failed -gt 0 -or $errorCount -gt 0) { $success = $false }

# ----- VS Code での指定方法（使える状態のフォントすべて。zip の順）
$usable = @($fonts | Where-Object { $_.Status -in 'Installed', 'Skipped', 'DryRun' } |
            ForEach-Object { $_.Families } | Select-Object -Unique)
if ($usable.Count -gt 0) {
    Write-Step 'VS Code でのフォント指定'
    if ($DryRun) { Write-Log WARN '確認モードのため、未インストールのフォントも含めて表示しています' }
    Write-Log INFO 'すべてのフォントを使う場合は、settings.json に次のように書きます'
    Write-Log INFO '（先頭のフォントが優先され、2 つ目以降は先頭のフォントに無い文字の表示に使われます）'
    Write-Host ('                 "editor.fontFamily": "{0}"' -f (($usable | ForEach-Object { "'$_'" }) -join ', ')) -ForegroundColor White
}

if ($success) {
    if ($DryRun) { Write-Host "`n確認モードで終了しました（フォントのインストールは行っていません）。" -ForegroundColor Green }
    else         { Write-Host "`nフォントのインストールが完了しました。" -ForegroundColor Green }
    exit 0
}
Write-Host "`nフォントのインストールに失敗したものがあります。上の [ERROR] の内容を確認してください。" -ForegroundColor Red
exit 1
