# =============================================================================
# toast.ps1 — 通知の VS Code 拡張（dcs-local.dcs-notify）が起動して、Windows のトーストを出す・消す（D58）
#
# 拡張が、次の形で起動する（引数は固定。命令は標準入力に 1 行 1 件）。
#   powershell.exe -NoProfile -NonInteractive -NoLogo -ExecutionPolicy Bypass -File toast.ps1
# 命令（区切りは半角空白 1 つ。すべて許可リストの正規表現で確かめ、合わないものは断る）:
#   show <group> <tag> <kind> <terminalNo> <uri> [<titleBase64>]
#   remove <group> <tag>
#   removeGroup <group>
# 成功した命令ごとに、標準出力へ「ok <命令> <tag か group>」、断った・失敗した命令は、標準エラーへ 1 行を書く。
# 通知元の名前は「Windows PowerShell」（PowerShell の既定の AUMID）。レジストリには何も書かない。
# このファイルは UTF-8（BOM あり）。PowerShell 5.1 が日本語を読めるようにするため。
# =============================================================================
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:ToastAppId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
$script:ToastLabels = @{ approval = '承認待ち'; question = '回答待ち'; done = '完了'; error = 'エラーで停止' }

# コンテナから来るタイトル（ターミナルのタイトル）を整える: 制御文字・方向制御・見えない文字・タグ文字を ? に置き換え、
# コードポイントで数えて 40 までにする（サロゲートペアは 1 つと数え、割らない。対になっていないサロゲートは ?）
function Get-CleanTitle([string]$Text) {
    $sb = New-Object System.Text.StringBuilder
    $count = 0
    $i = 0
    while ($i -lt $Text.Length -and $count -lt 40) {
        $ch = $Text[$i]
        if ([char]::IsHighSurrogate($ch) -and $i + 1 -lt $Text.Length -and [char]::IsLowSurrogate($Text[$i + 1])) {
            $cp = [char]::ConvertToUtf32($ch, $Text[$i + 1])
            if ($cp -ge 0xE0000 -and $cp -le 0xE007F) { [void]$sb.Append('?') } else { [void]$sb.Append($Text.Substring($i, 2)) }
            $i += 2
        } else {
            $c = [int]$ch
            $bad = ($c -le 0x1F) -or ($c -ge 0x7F -and $c -le 0x9F) -or ($c -ge 0x200B -and $c -le 0x200F) -or
                   ($c -ge 0x2028 -and $c -le 0x202E) -or ($c -ge 0x2060 -and $c -le 0x2069) -or ($c -eq 0xFEFF) -or
                   [char]::IsSurrogate($ch)
            if ($bad) { [void]$sb.Append('?') } else { [void]$sb.Append($ch) }
            $i += 1
        }
        $count += 1
    }
    return $sb.ToString()
}

# 1 行の命令を読む。規則に合わなければ $null
function ConvertFrom-ToastCommand([string]$Line) {
    $p = $Line.Split(' ')
    $group = '\Adcs-[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?\z'
    $tag = '\A[0-9a-f]{12}\z'
    if ($p[0] -ceq 'show' -and ($p.Count -eq 6 -or $p.Count -eq 7) -and $p[1] -cmatch $group -and $p[2] -cmatch $tag -and
        $p[3] -cmatch '\A(approval|question|done|error)\z' -and $p[4] -cmatch '\A[0-9]{1,2}\z' -and
        $p[5] -cmatch '\Avscode(-insiders)?://dcs-local\.dcs-notify/open\?tag=[0-9a-f]{12}(&windowId=[0-9]{1,6})?\z') {
        $title = $null
        if ($p.Count -eq 7) {
            if ($p[6] -cnotmatch '\A[A-Za-z0-9+/]{1,400}={0,2}\z') { return $null }
            try { $title = Get-CleanTitle ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($p[6]))) } catch { return $null }
        }
        return [pscustomobject]@{ Op = 'show'; Group = $p[1]; Tag = $p[2]; Kind = $p[3]; TerminalNo = $p[4]; Uri = $p[5]; Title = $title }
    }
    if ($p[0] -ceq 'remove' -and $p.Count -eq 3 -and $p[1] -cmatch $group -and $p[2] -cmatch $tag) {
        return [pscustomobject]@{ Op = 'remove'; Group = $p[1]; Tag = $p[2]; Kind = $null; TerminalNo = $null; Uri = $null; Title = $null }
    }
    if ($p[0] -ceq 'removeGroup' -and $p.Count -eq 2 -and $p[1] -cmatch $group) {
        return [pscustomobject]@{ Op = 'removeGroup'; Group = $p[1]; Tag = $null; Kind = $null; TerminalNo = $null; Uri = $null; Title = $null }
    }
    return $null
}

# トーストの XML を組む（文字列をつながず、要素・属性・テキストのノードで組む）。
# 画面に残る reminder で、「開く」（押したら開くリンク）と「閉じる」のボタンを付ける
function New-ToastXml([string]$EnvName, [string]$Kind, [string]$TerminalNo, [string]$Uri, [string]$Title) {
    $x = New-Object System.Xml.XmlDocument
    $toast = $x.CreateElement('toast')
    $toast.SetAttribute('launch', $Uri)
    $toast.SetAttribute('activationType', 'protocol')
    $toast.SetAttribute('scenario', 'reminder')
    [void]$x.AppendChild($toast)
    $visual = $x.CreateElement('visual')
    [void]$toast.AppendChild($visual)
    $binding = $x.CreateElement('binding')
    $binding.SetAttribute('template', 'ToastGeneric')
    [void]$visual.AppendChild($binding)
    if ($Title) { $second = $Title } elseif ($TerminalNo -eq '0') { $second = 'ターミナル ?' } else { $second = "ターミナル $TerminalNo" }
    foreach ($line in @("${EnvName}: $($script:ToastLabels[$Kind])", $second)) {
        $text = $x.CreateElement('text')
        [void]$text.AppendChild($x.CreateTextNode($line))
        [void]$binding.AppendChild($text)
    }
    $actions = $x.CreateElement('actions')
    [void]$toast.AppendChild($actions)
    foreach ($a in @(@('開く', 'protocol', $Uri), @('閉じる', 'system', 'dismiss'))) {
        $action = $x.CreateElement('action')
        $action.SetAttribute('content', $a[0])
        $action.SetAttribute('activationType', $a[1])
        $action.SetAttribute('arguments', $a[2])
        [void]$actions.AppendChild($action)
    }
    return $x
}

# 失敗の 1 行。例外の文（Windows の言語で変わる）は書かず、型と HRESULT だけを英数字で書く（拡張が文字コードで迷わないように）
function Format-ToastError([string]$Op, $Exception) {
    return ('error: {0}: {1} 0x{2:X8}' -f $Op, $Exception.GetType().Name, $Exception.HResult)
}

# 本体: 命令を 1 行ずつ読んで、トーストを出す・消す（dot-source したときは動かさない）
function Invoke-ToastMain {
    [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
    [void][Windows.UI.Notifications.ToastNotification, Windows.UI.Notifications, ContentType = WindowsRuntime]
    [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
    while ($null -ne ($line = [Console]::In.ReadLine())) {
        $c = ConvertFrom-ToastCommand $line
        if ($null -eq $c) { [Console]::Error.WriteLine("rejected: $($line.Split(' ')[0])"); continue }
        try {
            if ($c.Op -ceq 'show') {
                $w = [Windows.Data.Xml.Dom.XmlDocument]::new()
                $w.LoadXml((New-ToastXml $c.Group.Substring(4) $c.Kind $c.TerminalNo $c.Uri $c.Title).OuterXml)
                $n = [Windows.UI.Notifications.ToastNotification]::new($w)
                $n.Tag = $c.Tag
                $n.Group = $c.Group
                $n.ExpirationTime = [DateTimeOffset]::Now.AddHours(12)
                $n.ExpiresOnReboot = $true
                $n.NotificationMirroring = [Windows.UI.Notifications.NotificationMirroring]::Disabled
                [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($script:ToastAppId).Show($n)
                [Console]::Out.WriteLine("ok show $($c.Tag)")
            } elseif ($c.Op -ceq 'remove') {
                [Windows.UI.Notifications.ToastNotificationManager]::History.Remove($c.Tag, $c.Group, $script:ToastAppId)
                [Console]::Out.WriteLine("ok remove $($c.Tag)")
            } else {
                [Windows.UI.Notifications.ToastNotificationManager]::History.RemoveGroup($c.Group, $script:ToastAppId)
                [Console]::Out.WriteLine("ok removeGroup $($c.Group)")
            }
        } catch {
            [Console]::Error.WriteLine((Format-ToastError $c.Op $_.Exception))
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') { Invoke-ToastMain }
