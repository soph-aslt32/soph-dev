# ウィザード（DevContainerSetup.ps1）の判断だけを行う関数の単体テスト。WSL の中では何も実行しない。Pester 3.4 で動かす。
#   Invoke-Pester -Script .\_dev-container-setup\tests\Wizard.Tests.ps1
# DevContainerSetup.ps1 は、. で読み込んだときは Invoke-Main を呼ばない（本番と同じく StrictMode を設定する）
. "$PSScriptRoot\..\DevContainerSetup.ps1"

Describe 'ConvertFrom-RunningEnvText' {
    It 'keeps valid names' { (ConvertFrom-RunningEnvText "foo`nBad Name`n`nbar-1`n") -join '|' | Should Be 'foo|bar-1' }
}
Describe 'Get-EnvMode' {
    It 'relay => LocalGit' { Get-EnvMode $true | Should Be 'LocalGit' }
    It 'else GitHub' { Get-EnvMode $false | Should Be 'GitHub' }
}
Describe 'Get-EnvLeftovers' {
    It 'none' { @(Get-EnvLeftovers 'foo' "bar`n" '' "dcs-bar-claude`n" "dcs-bar`n").Count | Should Be 0 }
    It 'exact match only' { (Get-EnvLeftovers 'foo' '' '' "dcs-foo-claude`ndcs-food-git`n" '') -join ' ' | Should Match 'dcs-foo-claude'; @(Get-EnvLeftovers 'foo' '' '' "dcs-food-git`n" '').Count | Should Be 0 }
    It 'all kinds' { @(Get-EnvLeftovers 'foo' "foo`n" "foo`n" "dcs-foo-git `n" "dcs-foo`n").Count | Should Be 4 }
    It 'VS Code state volume by label' {
        $v = "vscode-state-config-aaa /home/dcs/envs/foo/config/.devcontainer/devcontainer.json`nvscode-state-config-bbb /home/dcs/envs/food/config/.devcontainer/devcontainer.json`n"
        $r = @(Get-EnvLeftovers 'foo' '' '' $v '')
        $r.Count | Should Be 1
        ($r -join ' ') | Should Match 'vscode-state-config-aaa'
    }
}
Describe 'Get-EnvRunningHints' {
    It 'tells to close the window, and why an env not opened in VS Code can still be running' {
        $h = (Get-EnvRunningHints) -join "`n"
        $h | Should Match 'ウィンドウを閉じて'
        $h | Should Match 'ほかの開発環境を VS Code で開いている'
        $h | Should Match 'wsl --terminate dcs-base'
        $h | Should Match '何も変更していません'
    }
}
Describe 'Get-DeleteDoneText' {
    It 'mentions the Windows repository only for LocalGit' {
        Get-DeleteDoneText 'foo' $true | Should Match 'LocalGit のリポジトリは残っています'
        Get-DeleteDoneText 'foo' $true | Should Not Match 'dcs-sync'
        Get-DeleteDoneText 'foo' $false | Should Not Match 'LocalGit|dcs-sync'
        Get-DeleteDoneText 'foo' $false | Should Match '「foo」を削除しました'
    }
}
Describe 'Get-DeleteNameHelp' {
    It 'lists the envs and says a name with only leftovers can be entered' {
        $h = @(Get-DeleteNameHelp @('a', 'b'))
        $h[0] | Should Be '今ある開発環境: a、b'
        ($h -join "`n") | Should Match '残りがあると表示された名前'
    }
    It 'says none when there is no env' {
        @(Get-DeleteNameHelp @())[0] | Should Be '今ある開発環境: （なし）'
    }
}
Describe 'Get-UpdateEnvStepText' {
    It 'names the env and its place in the update, so each env has its own heading' {
        Get-UpdateEnvStepText 'e2e-lg' 2 2 | Should Be '開発環境（e2e-lg）のコンテナを作り直します（2/2）'
    }
}
Describe 'Get-GitHubSetupCommand' {
    It 'asks dcs-github for colors only when its output goes to the screen as it is (absolute paths. C1)' {
        (Get-GitHubSetupCommand $true) -join ' ' | Should Be '/usr/bin/env DCS_COLOR=1 /usr/local/bin/dcs-github'
        (Get-GitHubSetupCommand $false) -join ' ' | Should Be '/usr/local/bin/dcs-github'
    }
}
# コンテナの中のコマンドは、絶対パスで呼ぶ（C1。Claude が ~/.local/bin などに同じ名前のものを置いても使われない）
Describe 'commands in the container are called by absolute paths (C1)' {
    It 'dcs-verify' {
        Mock Invoke-InEnv { [pscustomobject]@{ Code = 0; Text = ''; Error = '' } }
        Mock Write-CheckLines {}
        Mock Write-Step {}
        $null = Test-EnvInside 'foo'
        Assert-MockCalled Invoke-InEnv -Scope It -Times 1 -Exactly -ParameterFilter { $Command[0] -eq '/usr/local/bin/dcs-verify' }
    }
    It 'dcs-settings' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 0; Text = ('{"outcome":"success","containerId":"' + ('a' * 64) + '"}'); Error = '' } }
        Mock Invoke-InEnv { [pscustomobject]@{ Code = 0; Text = ''; Error = '' } }
        Mock Write-Step {}
        Mock Write-Ok {}
        $null = Start-EnvContainer 'foo'
        Assert-MockCalled Invoke-InEnv -Scope It -Times 1 -Exactly -ParameterFilter { $Command[0] -eq '/usr/local/bin/dcs-settings' }
    }
}
# 「やり直す」の GitHub は、clone してあるリポジトリの origin と作者を、土台で work/.git/config を読んで取り出す（I1。
# コンテナを起動しない。ドライランや確認の前でも、何も変えない）
Describe 'Get-EnvRepoSettings' {
    $config = "[core]`n`tbare = false`n[remote `"origin`"]`n`turl = https://github.com/o/r.git`n[user]`n`tname = Dev`n`temail = dev@example.com`n"
    It 'reads the origin and the author from work/.git/config on the base, without starting the container (I1)' {
        Mock Invoke-InEnv { throw 'the container was started' }
        Mock Invoke-InBase { [pscustomobject]@{ Code = 0; Text = $config; Error = '' } }
        $s = Get-EnvRepoSettings 'foo'
        $s.Url | Should Be 'https://github.com/o/r.git'
        $s.UserName | Should Be 'Dev'
        $s.UserEmail | Should Be 'dev@example.com'
        Assert-MockCalled Invoke-InEnv -Scope It -Times 0 -Exactly
        Assert-MockCalled Invoke-InBase -Scope It -Times 1 -Exactly -ParameterFilter { $User -eq 'dcs' -and $ArgList[-1] -eq '/home/dcs/envs/foo/work' }
    }
    It 'is nothing before the clone' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 3; Text = ''; Error = '' } }
        Get-EnvRepoSettings 'foo' | Should BeNullOrEmpty
    }
    It 'stops when .git is not what the clone made (a symlink and so on)' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 4; Text = ''; Error = '' } }
        { Get-EnvRepoSettings 'foo' } | Should Throw '.git'
    }
    It 'stops when it cannot read the file' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 1; Text = ''; Error = 'x' } }
        { Get-EnvRepoSettings 'foo' } | Should Throw '読めませんでした'
    }
    It 'removes control characters from the values' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 0; Text = "[user]`n`tname = a$([char]27)[31mb`n"; Error = '' } }
        (Get-EnvRepoSettings 'foo').UserName | Should Be 'a?[31mb'
    }
}
# 土台の検証（Invoke-Preface）: 「更新」のときは、B2（wsl.conf）の NG で止めずに進む（更新で wsl.conf を置き直すため）
Describe 'Invoke-Preface' {
    BeforeEach {
        Mock Get-WslExe { 'wsl.exe' }
        Mock Get-BaseState { 'Ready' }
        Mock Write-CheckLines {}
        Mock Write-Note {}
        Mock Write-Ok {}
        Mock Write-Step {}
    }
    It 'goes on to the update when only B2 is NG (the wsl.conf of the tool was changed)' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 1; Text = "[OK] B1 a`n[NG] B2 b: c`n"; Error = '' } }
        { Invoke-Preface $false $true } | Should Not Throw
        { Invoke-Preface $false $false } | Should Throw '土台の検証に通りませんでした'
    }
    It 'checks the base also in a dry run, because it only reads (M1)' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 0; Text = "[OK] B1 a`n"; Error = '' } }
        $script:DryRun = $true
        try { $null = Invoke-Preface $false $false } finally { $script:DryRun = $false }
        Assert-MockCalled Invoke-InBase -Scope It -Times 1 -Exactly -ParameterFilter { ($ArgList -join ' ') -match 'verify-base\.sh' }
    }
}
Describe 'Invoke-VerifyOnly (dry run)' {
    It 'does not say that the env passed, because nothing was checked (M1)' {
        Mock Get-EnvNames { @('foo') }
        Mock Read-EnvName { 'foo' }
        Mock Test-EnvHasRelay { $false }
        Mock Get-RunningEnvNames { @() }
        Mock Start-EnvContainer { '' }
        Mock Test-Env { $true }
        Mock Write-Ok {}
        Mock Write-Step {}
        $script:DryRun = $true
        try { Invoke-VerifyOnly } finally { $script:DryRun = $false }
        Assert-MockCalled Write-Ok -Scope It -Times 0 -Exactly -ParameterFilter { $Text -like '*検証に通りました*' }
        Assert-MockCalled Write-Ok -Scope It -Times 1 -Exactly -ParameterFilter { $Text -like '*ドライランが終わりました*' }
    }
}
Describe 'Invoke-BaseChange' {
    It 'says what failed, not that it could not read (M2)' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 1; Text = ''; Error = 'boom' } }
        { Invoke-BaseChange @('docker', 'rm', '-f', 'x') 'コンテナの削除' } | Should Throw 'コンテナの削除に失敗しました（終了コード 1）。'
    }
    It 'returns quietly when it works' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 0; Text = 'x'; Error = '' } }
        { Invoke-BaseChange @('true') 'x' } | Should Not Throw
    }
}
Describe 'Get-EnvVerifyFailedHints' {
    It 'tells to choose the update when the image is older than the tool (M5)' {
        $h = (Get-EnvVerifyFailedHints '') -join "`n"
        $h | Should Match '「開発環境の設定をやり直す」'
        $h | Should Match '「更新」'
        $h | Should Match 'README の 7\.1'   # ツールの版を変えたときは、完全削除して入れ直す（D53。m3）
    }
}
Describe 'Add-SetupHint' {
    It 'adds lines to the hint of a Stop-Setup error' {
        $e = $null
        try { Stop-Setup 'm' @('a') } catch { $e = $_.Exception }
        Add-SetupHint $e @('b')
        @($e.Data['Hint']) -join '|' | Should Be 'a|b'
    }
    It 'leaves an unexpected error as it is' {
        $e = New-Object System.Exception 'x'
        Add-SetupHint $e @('b')
        $e.Data.Contains('Hint') | Should Be $false
    }
}
# 「作る」「やり直す」: 注文書のひな形の誤りは、値を聞く前に見つける（M4）
Describe 'checking the template first (M4)' {
    It 'Invoke-Create' {
        Mock Read-Extensions { @() }
        Mock Assert-DevcontainerTemplate { Stop-Setup 'the template is broken' }
        Mock Read-WizardValue { throw 'asked' }
        Mock Write-Step {}
        { Invoke-Create 'Ready' } | Should Throw 'the template is broken'
        Assert-MockCalled Read-WizardValue -Scope It -Times 0 -Exactly
    }
    It 'Invoke-Redo' {
        Mock Read-Extensions { @() }
        Mock Assert-DevcontainerTemplate { Stop-Setup 'the template is broken' }
        Mock Get-EnvNames { @('foo') }
        Mock Read-EnvName { throw 'asked' }
        Mock Write-Step {}
        { Invoke-Redo } | Should Throw 'the template is broken'
        Assert-MockCalled Read-EnvName -Scope It -Times 0 -Exactly
    }
}
# 「作る」が、開発環境のものを作り始めたあとで止まったときは、作りかけが残っていることと、続け方を伝える（M4。
# もう一度「作る」を選ぶと、残りがあって止まる）
Describe 'Invoke-Create (stops after the env was started)' {
    It 'tells how to go on or delete the env' {
        Mock Read-Extensions { @() }
        Mock Assert-DevcontainerTemplate {}
        Mock Read-WizardValue { 'foo' }
        Mock Get-EnvLeftoversNow { @() }
        Mock Read-DefaultDomains { @() }
        Mock Read-WizardChoice { 2 }
        Mock Read-WizardLocalGit { [pscustomobject]@{ RepoPath = 'C:\r.git'; RepoName = 'r' } }
        Mock Read-WizardDomains { @() }
        Mock Show-Summary {}
        Mock Read-WizardConfirm { 'y' }
        Mock Copy-ToBase {}
        Mock Build-DcsImage {}
        Mock New-EnvFiles {}
        Mock Start-EnvContainer { Stop-Setup 'up failed' @('first hint') }
        Mock Write-Step {}
        $err = $null
        try { Invoke-Create 'Ready' } catch { $err = $_.Exception }
        $err.Message | Should Be 'up failed'
        $h = @($err.Data['Hint']) -join "`n"
        $h | Should Match 'first hint'
        $h | Should Match '「開発環境の設定をやり直す」'
        $h | Should Match '「開発環境を削除する」'
    }
}
Describe 'Get-EnvVolumeNames' {
    It 'picks the volumes of the env, by name or by the VS Code label' {
        $v = "dcs-foo-claude `ndcs-foo-git `ndcs-food-claude `nvscode-state-config-aaa /home/dcs/envs/foo/config/.devcontainer/devcontainer.json`nvscode-state-config-bbb /home/dcs/envs/food/config/.devcontainer/devcontainer.json`nother `n"
        (Get-EnvVolumeNames 'foo' $v) -join '|' | Should Be 'dcs-foo-claude|dcs-foo-git|vscode-state-config-aaa'
    }
}
# 土台の env.json（D56）を読む・書く
Describe 'Get-EnvRepoPath' {
    It 'reads repo_path from env.json on the base' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 0; Text = "{`"repo_path`": `"C:\\r.git`"}"; Error = '' } }
        Get-EnvRepoPath 'foo' | Should Be 'C:\r.git'
    }
    It 'returns empty when env.json is not there (an env made before env.json)' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 3; Text = ''; Error = '' } }
        Get-EnvRepoPath 'foo' | Should Be ''
    }
    It 'returns empty when env.json has no repo_path (GitHub)' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 0; Text = '{}'; Error = '' } }
        Get-EnvRepoPath 'foo' | Should Be ''
    }
    It 'stops when it cannot read env.json' {
        Mock Invoke-InBase { [pscustomobject]@{ Code = 1; Text = ''; Error = 'denied' } }
        { Get-EnvRepoPath 'foo' } | Should Throw 'env.json'
    }
}
Describe 'New-EnvFiles (env.json)' {
    It 'writes env.json with repo_path for LocalGit' {
        $script:DryRun = $false
        Mock Invoke-InBase { [pscustomobject]@{ Code = 0; Text = ''; Error = '' } }
        Mock Write-BaseFile {}
        Mock New-DevcontainerJson { '{}' }
        Mock Write-Step {}
        Mock Write-Ok {}
        New-EnvFiles 'foo' 'LocalGit' 'r' -RepoPath 'C:\r.git'
        Assert-MockCalled Write-BaseFile -Scope It -Times 1 -Exactly -ParameterFilter {
            $Path -eq '/home/dcs/envs/foo/env.json' -and (ConvertFrom-EnvInfoText $Text).repo_path -eq 'C:\r.git' }
    }
    It 'stops before it changes anything when LocalGit has no repo_path' {
        $script:DryRun = $false
        Mock Invoke-InBase { [pscustomobject]@{ Code = 0; Text = ''; Error = '' } }
        Mock Write-Step {}
        { New-EnvFiles 'foo' 'LocalGit' 'r' } | Should Throw 'repo_path'
        Assert-MockCalled Invoke-InBase -Scope It -Times 0 -Exactly
    }
}
# 「やり直す」の LocalGit は repo_path を聞かず、土台の env.json から読む（D56。リポジトリを変えるときは、削除して作り直す）
Describe 'Invoke-Redo (LocalGit)' {
    Mock Read-Extensions { @() }
    Mock Assert-DevcontainerTemplate {}
    Mock Get-EnvNames { @('foo') }
    Mock Read-EnvName { 'foo' }
    Mock Assert-EnvNotRunning {}
    Mock Test-EnvHasRelay { $true }
    Mock Get-CurrentDomains { @() }
    Mock Read-WizardLocalGit { throw 'asked' }
    Mock Read-WizardDomains { @() }
    Mock Show-Summary {}
    Mock Read-WizardConfirm { 'y' }
    Mock Copy-ToBase {}
    Mock Build-DcsImage {}
    Mock New-EnvFiles {}
    Mock Remove-EnvContainer {}
    Mock Start-EnvContainer { '' }
    Mock Write-EnvScripts {}
    Mock Invoke-SyncScript {}
    Mock Test-Env { $true }
    Mock Show-NextSteps {}
    Mock Write-Step {}
    Mock Write-Info {}
    It 'uses repo_path from env.json, and does not ask it' {
        $script:DryRun = $false
        Mock Get-EnvRepoPath { 'C:\r.git' }
        Mock ConvertFrom-LocalGitRepoPath { [pscustomobject]@{ RepoPath = 'C:\r.git'; RepoName = 'r'; Error = $null } }
        Invoke-Redo
        Assert-MockCalled Read-WizardLocalGit -Scope It -Times 0 -Exactly
        Assert-MockCalled New-EnvFiles -Scope It -Times 1 -Exactly -ParameterFilter { $RepoPath -eq 'C:\r.git' -and $RepoName -eq 'r' }
        Assert-MockCalled Write-EnvScripts -Scope It -Times 1 -Exactly -ParameterFilter { $RepoPath -eq 'C:\r.git' }
    }
    It 'stops before it asks or changes anything when env.json has no repo_path (an env the tool does not support)' {
        $script:DryRun = $false
        Mock Get-EnvRepoPath { '' }
        { Invoke-Redo } | Should Throw 'サポート外'
        Assert-MockCalled Read-WizardDomains -Scope It -Times 0 -Exactly
        Assert-MockCalled Copy-ToBase -Scope It -Times 0 -Exactly
    }
    It 'stops before it asks or changes anything when the repository cannot be used, and tells to delete and create again' {
        $script:DryRun = $false
        Mock Get-EnvRepoPath { 'C:\gone.git' }
        Mock ConvertFrom-LocalGitRepoPath { [pscustomobject]@{ RepoPath = 'C:\gone.git'; RepoName = 'gone'; Error = (New-InputError 'repo_path のフォルダが見つかりません: C:\gone.git') } }
        $err = $null
        try { Invoke-Redo } catch { $err = $_.Exception }
        $err.Message | Should Match 'C:\\gone\.git'
        (@($err.Data['Hint']) -join "`n") | Should Match '「開発環境を削除する」'
        Assert-MockCalled Read-WizardDomains -Scope It -Times 0 -Exactly
        Assert-MockCalled Copy-ToBase -Scope It -Times 0 -Exactly
    }
}
# 削除で、Windows 側の同期の記録（dcs-sync\<名前>.txt）も消す（D56。記録が見つからないときは、何も言わない）
Describe 'Remove-EnvSyncRecord' {
    Mock Write-Note {}
    Mock Write-Ok {}
    # TestDrive に、bare リポジトリのフォルダの代わりのフォルダを作り、dcs-sync\foo.txt を置く
    function New-RecordRepo([string]$Folder) {
        $repo = Join-Path $TestDrive $Folder
        $null = New-Item -ItemType Directory -Path (Join-Path $repo 'dcs-sync') -Force
        [IO.File]::WriteAllText((Join-Path $repo 'dcs-sync\foo.txt'), 'x')
        return $repo
    }
    It 'removes the record' {
        $repo = New-RecordRepo 'r.git'
        Remove-EnvSyncRecord 'foo' $repo
        Test-Path (Join-Path $repo 'dcs-sync\foo.txt') | Should Be $false
        Assert-MockCalled Write-Ok -Scope It -Times 1 -Exactly -ParameterFilter { $Text -match 'dcs-sync\\foo\.txt' }
    }
    # Pester 3.4 では、It の中のモックが Describe の終わりまで残るので、Remove-SyncRecord を置き換えるものは Context に分ける
    Context 'when the record is not found' {
        It 'does nothing and says nothing when there is no repo_path (GitHub, or an env the tool does not support)' {
            { Remove-EnvSyncRecord 'foo' '' } | Should Not Throw
            Assert-MockCalled Write-Ok -Scope It -Times 0 -Exactly
            Assert-MockCalled Write-Note -Scope It -Times 0 -Exactly
        }
        It 'does nothing and says nothing when the repository folder is not found (Review Focus 4)' {
            { Remove-EnvSyncRecord 'foo' (Join-Path $TestDrive 'gone.git') } | Should Not Throw
            Assert-MockCalled Write-Ok -Scope It -Times 0 -Exactly
            Assert-MockCalled Write-Note -Scope It -Times 0 -Exactly
        }
    }
    Context 'when the record cannot be removed' {
        Mock Remove-SyncRecord { throw 'locked' }
        It 'stops with the paths to remove by hand, only the ones that are left (Review Focus 5)' {
            $repo = New-RecordRepo 'locked.git'
            $err = $null
            try { Remove-EnvSyncRecord 'foo' $repo } catch { $err = $_.Exception }
            $err.Message | Should Match '同期の記録を消せませんでした'
            $hint = @($err.Data['Hint']) -join "`n"
            $hint | Should Match 'dcs-sync\\foo\.txt'
            $hint | Should Not Match 'foo\.txt\.tmp|foo\.bundle\.tmp'
        }
        It 'shows the dcs-sync folder when no record file is left (the folder could not be removed)' {
            $repo = Join-Path $TestDrive 'emptied.git'
            $null = New-Item -ItemType Directory -Path (Join-Path $repo 'dcs-sync') -Force
            $err = $null
            try { Remove-EnvSyncRecord 'foo' $repo } catch { $err = $_.Exception }
            $hint = @($err.Data['Hint']) -join "`n"
            $hint | Should Match ([regex]::Escape((Join-Path $repo 'dcs-sync')))
            $hint | Should Not Match 'foo\.txt'
        }
    }
}
Describe 'Invoke-Delete (the sync record)' {
    Mock Read-WizardValue { 'foo' }
    Mock Get-EnvNames { @() }
    Mock Assert-EnvNotRunning {}
    Mock Get-EnvLeftoversNow { @() }
    Mock Get-EnvScriptDir { Join-Path $TestDrive 'none' }
    Mock Write-Step {}
    Mock Write-Info {}
    Mock Write-Note {}
    Mock Write-Ok {}
    Mock Write-DryRun {}
    Mock Write-WizardQuestion {}
    Mock Read-WizardLine { 'foo' }
    Mock Test-EnvHasRelay { $true }
    Mock Get-BaseText { '' }
    Mock Get-VolumeText { '' }
    It 'reads repo_path before it removes the env, and removes the record last' {
        $script:DryRun = $false
        $script:events = @()
        Mock Get-EnvRepoPath { $script:events += 'read'; 'C:\r.git' }
        Mock Invoke-BaseChange { $script:events += 'base' }
        Mock Remove-EnvSyncRecord { $script:events += 'record' }
        Invoke-Delete
        $script:events -join ',' | Should Be 'read,base,record'
        Assert-MockCalled Remove-EnvSyncRecord -Scope It -Times 1 -Exactly -ParameterFilter { $Name -eq 'foo' -and $RepoPath -eq 'C:\r.git' }
    }
    # 削除は、壊れた開発環境を片付ける出口なので、env.json を読めなくても止めない（記録の場所が分からないだけ）
    It 'removes the env even when env.json cannot be read, and leaves the record' {
        $script:DryRun = $false
        Mock Get-EnvRepoPath { Stop-Setup 'env.json is broken' }
        Mock Invoke-BaseChange {}
        Mock Remove-EnvSyncRecord {}
        { Invoke-Delete } | Should Not Throw
        Assert-MockCalled Invoke-BaseChange -Scope It -Times 1 -Exactly
        Assert-MockCalled Remove-EnvSyncRecord -Scope It -Times 1 -Exactly -ParameterFilter { $RepoPath -eq '' }
    }
    It 'does not remove the record in a dry run' {
        Mock Get-EnvRepoPath { 'C:\r.git' }
        Mock Remove-EnvSyncRecord {}
        try {
            $script:DryRun = $true
            Invoke-Delete
        } finally {
            $script:DryRun = $false
        }
        Assert-MockCalled Remove-EnvSyncRecord -Scope It -Times 0 -Exactly
    }
    # ドライランの表示は、実際に消すもの（今ある記録のファイル）と同じにする
    It 'does not mention the sync record in a dry run when the repository folder is not found' {
        Mock Get-EnvRepoPath { Join-Path $TestDrive 'gone.git' }
        try {
            $script:DryRun = $true
            Invoke-Delete
        } finally {
            $script:DryRun = $false
        }
        Assert-MockCalled Write-DryRun -Scope It -Times 1 -Exactly
        Assert-MockCalled Write-DryRun -Scope It -Times 0 -Exactly -ParameterFilter { $Text -match '同期の記録' }
    }
    It 'shows the record files that exist in a dry run' {
        $script:dryRepo = Join-Path $TestDrive 'dry.git'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:dryRepo 'dcs-sync') -Force
        [IO.File]::WriteAllText((Join-Path $script:dryRepo 'dcs-sync\foo.txt'), 'x')
        Mock Get-EnvRepoPath { $script:dryRepo }
        try {
            $script:DryRun = $true
            Invoke-Delete
        } finally {
            $script:DryRun = $false
        }
        Assert-MockCalled Write-DryRun -Scope It -Times 1 -Exactly -ParameterFilter {
            $Text -match [regex]::Escape((Join-Path $script:dryRepo 'dcs-sync\foo.txt')) -and $Text -notmatch 'など' }
    }
}
# リポジトリのドライブが無い（外付けのドライブを外した、ドライブ文字が変わった）ときも、削除は最後まで進む（Review Focus 4）。
# 上の Describe は Remove-EnvSyncRecord をモックにしているので、本物を使うために分ける
Describe 'Invoke-Delete (the drive of the repository is gone)' {
    Mock Read-WizardValue { 'foo' }
    Mock Get-EnvNames { @() }
    Mock Assert-EnvNotRunning {}
    Mock Get-EnvLeftoversNow { @() }
    Mock Get-EnvScriptDir { Join-Path $TestDrive 'none' }
    Mock Write-Step {}
    Mock Write-Info {}
    Mock Write-Note {}
    Mock Write-Ok {}
    Mock Write-DryRun {}
    Mock Write-WizardQuestion {}
    Mock Read-WizardLine { 'foo' }
    Mock Test-EnvHasRelay { $true }
    Mock Get-BaseText { '' }
    Mock Get-VolumeText { '' }
    Mock Invoke-BaseChange {}
    It 'removes the env when repo_path is on a drive that does not exist' {
        $script:DryRun = $false
        $letter = @([char[]](90..68) | Where-Object { -not (Test-Path -LiteralPath "$($_):\") }) | Select-Object -First 1
        $script:goneRepo = "$($letter):\r.git"
        Mock Get-EnvRepoPath { $script:goneRepo }
        { Invoke-Delete } | Should Not Throw
        Assert-MockCalled Invoke-BaseChange -Scope It -Times 1 -Exactly
    }
}
# 作る・やり直すのあとの「次の作業」（設計の 3。1 行は半角 80 文字分まで。パスの行は切らない）
Describe 'Show-NextSteps' {
    function Get-DisplayWidth([string]$Text) { $w = 0; foreach ($c in $Text.ToCharArray()) { if ([int]$c -ge 0x1100) { $w += 2 } else { $w += 1 } }; return $w }
    Mock Write-Host { if ($NoNewline) { $script:cur += [string]$Object } else { $script:lines += ($script:cur + [string]$Object); $script:cur = '' } }
    $localGit = @(
        '',
        '==> 開発環境の準備ができました。次の作業をしてください（README の 6 章）',
        '  [作業1] Windows の VS Code のユーザーの設定に、次の 5 つがあるか確かめる',
        '          "dev.containers.mountWaylandSocket": false,',
        '          "dev.containers.forwardWSLServices": false,',
        '          "dev.containers.executeInWSL": true,',
        '          "dev.containers.executeInWSLDistro": "dcs-base",',
        '          "dev.containers.cacheVolume": false',
        '  [作業2] %USERPROFILE%\.wslconfig の [wsl2] を確かめる',
        '          guiApplications=false があること',
        '          hostFileSystemAccess=false の行が無いこと',
        '          （直したら、PowerShell で wsl --shutdown を実行する）',
        '  [作業3] 次のファイルをダブルクリックし、右下の「Reopen in Container」を押す',
        '          C:\t\envs\foo\Code-foo.cmd',
        '          作業フォルダは /workspaces/bar です。',
        '          開発環境ごとの拡張機能は、拡張機能のビューの「Install」で入れる',
        '          （コンテナを作り直すと消える。README の 6.2）',
        '  [作業4] コンテナのターミナルで claude を起動し、ログインする',
        '          コンテナを止めるときは、VS Code のウィンドウを閉じる',
        '          （docker start で直接起動しない。ファイアウォールが入らないため）',
        '  [作業5] Windows 側と同期するときは、次のファイルをダブルクリックする',
        '          C:\t\envs\foo\Sync-foo.cmd',
        '          コミットの前に、作業フォルダで user.name・user.email を設定する',
        '          （git config で設定する。--global は使わない）')
    Context 'a short folder' {
        Mock Get-EnvScriptDir { 'C:\t\envs\foo' }
        It 'shows the next steps of LocalGit mode, with [作業5]' {
            $script:lines = @(); $script:cur = ''
            Show-NextSteps 'foo' 'LocalGit' 'bar'
            $script:lines -join "`n" | Should Be ($localGit -join "`n")
        }
        It 'shows the next steps of GitHub mode, without [作業5]' {
            $script:lines = @(); $script:cur = ''
            Show-NextSteps 'foo' 'GitHub' 'bar'
            $script:lines -join "`n" | Should Be ($localGit[0..19] -join "`n")
        }
        It 'keeps every line within 80 columns' {
            $script:lines = @(); $script:cur = ''
            Show-NextSteps 'foo' 'LocalGit' 'bar'
            @($script:lines | Where-Object { (Get-DisplayWidth $_) -gt 80 }).Count | Should Be 0
        }
        It 'colors the labels Cyan, and shows no note' {
            Show-NextSteps 'foo' 'LocalGit' 'bar'
            Assert-MockCalled Write-Host -Scope It -Times 5 -Exactly -ParameterFilter { $Object -match '^  \[作業[1-5]\] $' -and $ForegroundColor -eq 'Cyan' }
            Assert-MockCalled Write-Host -Scope It -Times 0 -Exactly -ParameterFilter { $ForegroundColor -eq 'Yellow' }
        }
    }
    Context 'a deep folder and a 32-character name' {
        # モックの中からも見えるよう、$script: に置く（Wizard.Tests.ps1 の $script:events と同じ）
        $script:deep = 'C:\Users\someone\Documents\a-very-long-folder-name-for-the-tools\_dev-container-setup\envs\abcdefghijklmnopqrstuvwxyz012345'
        Mock Get-EnvScriptDir { $script:deep }
        It 'prints the script path whole on one line, even when it is longer than 80 columns' {
            $script:lines = @(); $script:cur = ''
            Show-NextSteps 'abcdefghijklmnopqrstuvwxyz012345' 'GitHub' 'bar'
            @($script:lines) -contains "          $($script:deep)\Code-abcdefghijklmnopqrstuvwxyz012345.cmd" | Should Be $true
        }
    }
}
# 基本の拡張機能の一覧は、ツールのフォルダの image\extensions.txt（D59）
Describe 'Read-Extensions' {
    It 'reads image\extensions.txt of the tool folder' {
        $saved = $script:ToolRoot
        try {
            $script:ToolRoot = $TestDrive
            $null = New-Item -ItemType Directory -Force (Join-Path $TestDrive 'image')
            [IO.File]::WriteAllText((Join-Path $TestDrive 'image\extensions.txt'), "# c`nx.y`n", (New-Object Text.UTF8Encoding($false)))
            (Read-Extensions) -join '|' | Should Be 'x.y'
        } finally { $script:ToolRoot = $saved }
    }
    # 土台に置くとき（Copy-ToBase）と同じ決まりで、値を聞く前に止める（M4。メモ帳などで保存し直したとき）
    It 'stops on a CRLF image\extensions.txt, as Copy-ToBase would' {
        $saved = $script:ToolRoot
        try {
            $script:ToolRoot = $TestDrive
            $null = New-Item -ItemType Directory -Force (Join-Path $TestDrive 'image')
            [IO.File]::WriteAllText((Join-Path $TestDrive 'image\extensions.txt'), "x.y`r`n", (New-Object Text.UTF8Encoding($false)))
            { Read-Extensions } | Should Throw 'CRLF'
        } finally { $script:ToolRoot = $saved }
    }
    It 'stops on an image\extensions.txt with a BOM, as Copy-ToBase would' {
        $saved = $script:ToolRoot
        try {
            $script:ToolRoot = $TestDrive
            $null = New-Item -ItemType Directory -Force (Join-Path $TestDrive 'image')
            [IO.File]::WriteAllText((Join-Path $TestDrive 'image\extensions.txt'), "x.y`n", (New-Object Text.UTF8Encoding($true)))
            { Read-Extensions } | Should Throw 'BOM'
        } finally { $script:ToolRoot = $saved }
    }
}
# 作るときはイメージを作り得るので、image\extensions.txt の誤りは、値を聞く前に見つける（M4）
Describe 'Invoke-Create (checks image\extensions.txt first)' {
    Mock Write-Step {}
    Mock Read-Extensions { Stop-Setup 'bad extensions' }
    Mock Assert-DevcontainerTemplate {}
    Mock Read-WizardValue { throw 'asked' }
    It 'stops before it asks anything' {
        { Invoke-Create 'Ready' } | Should Throw 'bad extensions'
        Assert-MockCalled Read-WizardValue -Scope It -Times 0 -Exactly
    }
}
# やり直すも、イメージが無ければ作るので、image\extensions.txt の誤りは、値を聞く前に見つける（M4）
Describe 'Invoke-Redo (checks image\extensions.txt first)' {
    Mock Write-Step {}
    Mock Read-Extensions { Stop-Setup 'bad extensions' }
    Mock Assert-DevcontainerTemplate {}
    Mock Get-EnvNames { @('foo') }
    Mock Read-EnvName { throw 'asked' }
    It 'stops before it asks anything' {
        { Invoke-Redo } | Should Throw 'bad extensions'
        Assert-MockCalled Read-EnvName -Scope It -Times 0 -Exactly
    }
}
# 更新は必ずイメージを作るので、image\extensions.txt の誤りは、聞く前・何かを変える前に見つける（M4）
Describe 'Invoke-Update (checks image\extensions.txt first)' {
    Mock Write-Step {}
    Mock Write-Info {}
    Mock Assert-EnvNotRunning {}
    Mock Get-EnvNames { @() }
    Mock Read-Extensions { Stop-Setup 'bad extensions' }
    Mock Read-WizardYesNo { throw 'asked' }
    Mock Copy-ToBase {}
    It 'stops before it asks or changes anything' {
        { Invoke-Update } | Should Throw 'bad extensions'
        Assert-MockCalled Read-WizardYesNo -Scope It -Times 0 -Exactly
        Assert-MockCalled Copy-ToBase -Scope It -Times 0 -Exactly
    }
}
# 更新の画面の表示: 作り直す開発環境の一覧を出す。拡張機能が入り終わるまで待つ案内は出さない（D59 でやめた）
Describe 'Invoke-Update (messages)' {
    Mock Read-Extensions { @() }
    Mock Write-Step {}
    Mock Write-Info {}
    Mock Write-Ok {}
    Mock Write-DryRun {}
    Mock Write-Host {}
    Mock Assert-EnvNotRunning {}
    Mock Read-WizardYesNo { $true }
    Mock Copy-ToBase {}
    Mock Invoke-BaseSetup {}
    Mock Stop-Base {}
    Mock Test-Base { $true }
    Mock Build-DcsImage {}
    Mock Test-EnvHasRelay { $false }
    Mock Remove-EnvContainer {}
    Mock Start-EnvContainer { '' }
    Mock Test-Env { $true }
    Mock Invoke-BaseChange {}
    Mock Get-EnvNames { @('foo', 'bar') }
    It 'lists the envs it rebuilds, and does not tell to wait for the extensions (D59)' {
        $script:DryRun = $false
        Invoke-Update
        Assert-MockCalled Write-Info -Scope It -Times 1 -Exactly -ParameterFilter { $Text -eq '作り直す開発環境: foo、bar（work/ とボリュームはそのまま）' }
        Assert-MockCalled Write-Host -Scope It -Times 0 -Exactly -ParameterFilter { $ForegroundColor -eq 'Yellow' }
    }
}
