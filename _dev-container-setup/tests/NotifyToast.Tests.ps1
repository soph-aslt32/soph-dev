# notify-extension\toast.ps1（通知の拡張が起動して、トーストを出す・消すスクリプト）のテスト。
# 命令の確かめと、トーストの XML の組み立てだけを見る（WinRT は呼ばない。dot-source したときは本体が動かない）。
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\notify-extension\toast.ps1"
$uri = 'vscode://dcs-local.dcs-notify/open?tag=0123456789ab&windowId=2'
function ConvertTo-B64([string]$s) { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($s)) }
Describe 'ConvertFrom-ToastCommand' {
    It 'reads show, remove and removeGroup' {
        $c = ConvertFrom-ToastCommand "show dcs-ntest 0123456789ab approval 3 $uri $(ConvertTo-B64 '✳ 題')"
        "$($c.Op) $($c.Group) $($c.Tag) $($c.Kind) $($c.TerminalNo) $($c.Uri) $($c.Title)" | Should Be "show dcs-ntest 0123456789ab approval 3 $uri ✳ 題"
        (ConvertFrom-ToastCommand 'remove dcs-ntest 0123456789ab').Op | Should Be 'remove'
        (ConvertFrom-ToastCommand 'removeGroup dcs-ntest').Group | Should Be 'dcs-ntest'
    }
    It 'rejects anything outside the rules' {
        foreach ($l in @("show dcs-Bad 0123456789ab done 1 $uri", "show dcs-ntest 0123456789AB done 1 $uri", "show dcs-ntest 0123456789ab Done 1 $uri",
                         "show dcs-ntest 0123456789ab done 1 $uri;calc", 'show dcs-ntest 0123456789ab done 1 vscode://other.ext/open?tag=0123456789ab',
                         "show dcs-ntest 0123456789ab done 1 $uri !!!", "show dcs-ntest 0123456789ab done 1 $uri a b", 'Remove dcs-ntest 0123456789ab', 'removeGroup dcs-ntest x', '')) {
            ConvertFrom-ToastCommand $l | Should Be $null
        }
    }
}
Describe 'Format-ToastError' {
    It 'writes only the type and the HRESULT, in ASCII (the message is localized)' {
        $e = New-Object System.Runtime.InteropServices.COMException('要素が見つかりません。', -2147023728)
        Format-ToastError 'show' $e | Should Be 'error: show: COMException 0x80070490'
    }
}
Describe 'Get-CleanTitle' {
    It 'replaces control, bidi and invisible characters' { Get-CleanTitle ("a" + [char]0x1B + [char]0x202E + [char]0x200B + [char]0xFEFF + "b") | Should Be 'a????b' }
    It 'cuts a title at 40 code points without splitting a surrogate pair' {
        $t = Get-CleanTitle (('あ' * 39) + [char]::ConvertFromUtf32(0x1F600) + 'x')
        $t | Should Be (('あ' * 39) + [char]::ConvertFromUtf32(0x1F600))
    }
}
Describe 'New-ToastXml' {
    It 'builds a reminder with the two buttons and the link' {
        $x = New-ToastXml 'ntest' 'done' '3' $uri '✳ 題'
        $x.toast.scenario | Should Be 'reminder'; $x.toast.launch | Should Be $uri; $x.toast.activationType | Should Be 'protocol'
        @($x.SelectNodes('//text') | ForEach-Object { $_.InnerText }) -join '|' | Should Be 'ntest: 完了|✳ 題'
        @($x.SelectNodes('//action') | ForEach-Object { "$($_.content)/$($_.activationType)/$($_.arguments)" }) -join '|' | Should Be "開く/protocol/$uri|閉じる/system/dismiss"
    }
    It 'shows the terminal number when there is no title' { (New-ToastXml 'ntest' 'question' '2' $uri $null).SelectNodes('//text')[1].InnerText | Should Be 'ターミナル 2' }
    It 'shows ターミナル ? when the terminal is unknown' { (New-ToastXml 'ntest' 'error' '0' $uri $null).SelectNodes('//text')[1].InnerText | Should Be 'ターミナル ?' }
    It 'keeps markup in a title as text' {
        $x = New-ToastXml 'ntest' 'approval' '1' $uri '<b>&amp;'
        $x.SelectNodes('//text')[1].InnerText | Should Be '<b>&amp;'; $x.SelectNodes('//b').Count | Should Be 0
    }
}
