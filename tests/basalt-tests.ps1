# Tests for basalt-launcher.ps1 without starting its window: pull the real function bodies out of the file with the
# AST, then drive them with stubs.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\basalt-tests.ps1
$ErrorActionPreference = 'Stop'
$gui = Join-Path (Split-Path -Parent $PSScriptRoot) 'basalt-launcher.ps1'
$script:failed = 0

function Get-FunctionText([string]$Path, [string[]]$Names) {
    $t = $null; $e = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$t, [ref]$e)
    if ($e.Count) { throw "$Path does not parse: $($e[0].Message)" }
    foreach ($n in $Names) {
        $fd = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true)
        if (-not $fd) { throw "function $n not found in $Path" }
        $fd.Extent.Text
    }
}

function Assert-Is($Got, $Want, [string]$What) {
    if ("$Got" -ceq "$Want") { Write-Host "  ok   $What" }
    else { Write-Host "  FAIL $What`n       got:  $Got`n       want: $Want" -ForegroundColor Red; $script:failed++ }
}

Invoke-Expression ((Get-FunctionText $gui @('Clean-Path', 'Format-Tokens', 'Get-ConfigModel', 'Get-CfgValue', 'Resolve-ModelPath',
    'Get-CtxOverride', 'Get-OverriddenConfig', 'Get-EffectiveConfig', 'Get-RowContext', 'Compare-Version', 'Get-BenchSummary')) -join "`n")

$TempDir = Join-Path $env:TEMP ('basalt-launcher-tests-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path (Join-Path $TempDir 'home') | Out-Null
try {
    Write-Host '--- model paths and settings as Basalt reads them'
    $cfgPath = Join-Path $TempDir 'home\basalt-test.json'
    Assert-Is (Resolve-ModelPath $cfgPath 'models/x.basalt') (Join-Path $TempDir 'home\models\x.basalt') 'a relative model path is the config folder''s'
    Assert-Is (Resolve-ModelPath $cfgPath 'D:/m/x.basalt') 'D:\m\x.basalt' 'a full path stays (slashes made Windows ones)'
    $cfg = '{"version":2,"models":[{"model":"models/x.basalt","kv":"int8"}],"engine":{"max-context":65536,"vram-reserve-mib":900},"server":{"port":8090}}' | ConvertFrom-Json
    Assert-Is (Get-CfgValue $cfg 'kv') 'int8' 'a model entry key'
    Assert-Is (Get-CfgValue $cfg 'max-context') '65536' 'an engine key when the model entry has none'
    Assert-Is (Get-CfgValue $cfg 'spec') '' 'a key nobody sets'

    Write-Host '--- launch overrides'
    '{"version":2,"models":[{"model":"models/x.basalt","alias":"x","max-context":131072,"kv":"int8"}],"server":{"port":8090}}' |
        Set-Content -LiteralPath $cfgPath -Encoding ascii
    $row = [pscustomobject]@{ Path = $cfgPath; File = 'basalt-test.json'; Port = 8090; ModelFile = (Join-Path $TempDir 'home\models\x.basalt')
        Cfg = (Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json) }
    function New-Ui([string]$Ctx = '(config)', [string]$Vram = '', [string]$Spec = '(config)', [bool]$Fit = $false) {
        [pscustomobject]@{ CtxBox = [pscustomobject]@{ Text = $Ctx }; VramBox = [pscustomobject]@{ Text = $Vram }
            SpecBox = [pscustomobject]@{ SelectedItem = $Spec }; FitChk = [pscustomobject]@{ IsChecked = $Fit } }
    }
    $script:health = @{}
    $ui = New-Ui
    Assert-Is (Get-EffectiveConfig $row) $cfgPath 'no override: the config itself, no copy'
    Assert-Is (Get-RowContext $row) '131072' 'the config''s context'
    $ui = New-Ui '65536' '4096' '0 (off)' $true
    $out = Get-EffectiveConfig $row
    Assert-Is ($out -like "$TempDir*") $true 'an override writes a copy to the temp folder'
    $c = Get-Content -LiteralPath $out -Raw | ConvertFrom-Json
    $m = $c.models[0]
    Assert-Is "$($m.'max-context') $($m.spec) $($m.'fit-max-tokens') $($c.engine.'vram-reserve-mib')" '65536 0 True 4096' 'context, draft depth 0, fit and the VRAM reserve'
    Assert-Is $m.model $row.ModelFile 'the copy names the model by its full path (it lives elsewhere)'
    Assert-Is "$($m.kv) $($m.alias) $($c.server.port)" 'int8 x 8090' 'the rest of the config is kept'
    Assert-Is (Get-RowContext $row) '65536' 'the context override counts before the config'
    $script:health[8090] = [pscustomobject]@{ Context = 32768 }
    Assert-Is (Get-RowContext $row) '32768' 'a running server''s own context counts first'
    $ui = New-Ui '12k'
    $msg = try { [void](Get-EffectiveConfig $row); 'no error' } catch { $_.Exception.Message }
    Assert-Is ($msg -like 'Max context must be a number*') $true 'a context that is not a number says so'

    Write-Host '--- benchmark results'
    $j = '{"engine_version":"0.6.2","summary":[{"test":"pp16384","tok_s_mean":15655.3},{"test":"tg conv","tok_s_mean":236.7,"accept_pct_mean":41.2}]}' | ConvertFrom-Json
    Assert-Is (Get-BenchSummary $j 'tg conv').tok_s_mean '236.7' 'a test''s summary'
    Assert-Is (Get-BenchSummary $j 'tg prose') '' 'a test the run did not have'

    Write-Host '--- versions'
    Assert-Is (Compare-Version '0.6.2' '0.6.10') '-1' '0.6.10 is newer than 0.6.2'
    Assert-Is (Compare-Version '0.7' '0.6.9') '1' '0.7 is newer than 0.6.9'
} finally { Remove-Item -LiteralPath $TempDir -Recurse -Force -ErrorAction SilentlyContinue }

if ($script:failed) { Write-Host "$script:failed failed" -ForegroundColor Red; exit 1 }
Write-Host 'all good' -ForegroundColor Green
