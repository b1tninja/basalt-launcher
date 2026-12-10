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
    'Get-CtxOverride', 'Get-OverriddenConfig', 'Get-EffectiveConfig', 'Get-RowContext', 'Compare-Version', 'Get-BenchSummary',
    'Get-ReleaseEngine', 'Get-MainEngine', 'Get-Engine', 'Find-BasaltHome', 'Get-KvKiB', 'Get-BenchKv',
    'Offer-ContinuousCliUpdate', 'Show-YesNoCancel',
    'ConvertTo-LooseKey', 'ConvertTo-LooseRegex', 'Get-ModelShape', 'Test-VectorEntry', 'Read-VectorManifest',
    'Find-VectorMeasurement', 'Get-VectorRefusal', 'Get-VectorOffers', 'New-UncensorVariant')) -join "`n")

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

    Write-Host '--- which Basalt a model starts with'
    function New-Release([string]$Root, [string]$Version) {
        $d = Join-Path $Root "basalt-v$Version-windows-x64"
        New-Item -ItemType Directory -Force -Path (Join-Path $d 'bin') | Out-Null
        Set-Content -LiteralPath (Join-Path $d 'bin\basalt.exe') -Value 'x'
    }
    $r1 = Join-Path $TempDir 'a'; $r2 = Join-Path $TempDir 'b'; $empty = Join-Path $TempDir 'c'
    New-Release $r1 '0.6.2'; New-Release $r1 '0.6.10'
    New-Item -ItemType Directory -Force -Path $r2, $empty | Out-Null
    Assert-Is (Get-Engine $r1).Version '0.6.10' 'the newest release wins (0.6.10 is newer than 0.6.2)'
    Assert-Is ($null -eq (Get-Engine $empty)) $true 'a folder without a release has no engine'
    Assert-Is (Find-BasaltHome @($empty, $r2, $r1)) $r1 'an existing install is found among the candidate folders'
    Assert-Is ($null -eq (Find-BasaltHome @($empty, $r2))) $true 'no install anywhere: nothing found, so the caller suggests a drive'
    Assert-Is (Get-Engine $r1 'D:\m\Qwen3.8-27B-QUASAR-NVFP4.basalt').Version '0.6.10' 'a model that releases run keeps the release'
    $q4 = Get-Engine $r1 'D:\m\Qwen4-35B-A3B-NVFP4.basalt'
    Assert-Is $q4.Version '0.6.10' 'a Qwen4 model without a basalt-main-* build falls back to the release'
    $r3 = Join-Path $TempDir 'd'
    New-Release $r3 '0.7.2'
    New-Item -ItemType Directory -Force -Path (Join-Path $r3 'basalt-main-test\bin') | Out-Null
    Set-Content -LiteralPath (Join-Path $r3 'basalt-main-test\bin\basalt.exe') -Value 'x'
    Assert-Is (Get-Engine $r3 'D:\m\Qwen4-35B-A3B-NVFP4.basalt').Version '0.7.2' 'a release from 0.7.0 on runs Qwen4: it wins over a leftover basalt-main-* build'
    $toolkit = @(Get-ChildItem 'C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA' -Directory -Filter 'v13*' -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'bin\x64\cudart64_13.dll') }).Count -gt 0
    New-Item -ItemType Directory -Force -Path (Join-Path $r1 'basalt-main-test\bin') | Out-Null
    Set-Content -LiteralPath (Join-Path $r1 'basalt-main-test\bin\basalt.exe') -Value 'x'
    $q4 = Get-Engine $r1 'D:\m\Qwen4-35B-A3B-NVFP4.basalt'
    if ($toolkit) {
        Assert-Is "$($q4.Version) $($q4.Exe -like '*basalt-main-test*') $($q4.Cuda -like '*\bin\x64') $($q4.PathExtra -like '*basalt-v0.6.10*')" 'main True True True' 'a Qwen4 model starts with the main build, the toolkit runtime and the release''s .venv'
        Assert-Is (Get-Engine $r1 'D:\m\Qwen3.8-27B-QUASAR-NVFP4.basalt').Version '0.6.10' 'other models still use the release when a main build exists'
    } else { Write-Host '  skip the main build with a toolkit: no CUDA 13 toolkit on this PC' }

    Write-Host '--- KV per position'
    Assert-Is (Get-KvKiB 'Qwen3.8-27B-QUASAR-NVFP4.basalt' 'int8') '33' 'the 27B at int8'
    Assert-Is (Get-KvKiB 'Qwen4-35B-A3B-NVFP4.basalt' 'int8') '10.3' 'Qwen4 at int8'
    Assert-Is (Get-KvKiB 'Qwen4-35B-A3B-NVFP4.basalt' 'fp16') '20' 'Qwen4 at fp16'
    Assert-Is ($null -eq (Get-KvKiB 'Qwen4-35B-A3B-NVFP4.basalt' 'nvfp4')) $true 'Qwen4 has no nvfp4 KV figure'
    Assert-Is ($null -eq (Get-KvKiB 'Other.basalt' 'int8')) $true 'a model with no figure'
    $ui = [pscustomobject]@{ BenchKvBox = [pscustomobject]@{ SelectedItem = '(config)' } }
    Assert-Is (Get-BenchKv $row) 'int8' 'the benchmark takes the config''s kv when the box says (config)'
    $ui.BenchKvBox.SelectedItem = 'fp16'
    Assert-Is (Get-BenchKv $row) 'fp16' 'the benchmark''s own kv choice wins'

    Write-Host '--- the Continuous CLI update prompt'
    $script:installed = $null; $script:answer = 'Yes'
    function Get-ContinuousCli { 'continuous.cmd' }
    function Get-ContinuousCliVersion($c) { $script:have }
    function Get-ContinuousRelease { [pscustomobject]@{ Version = $script:newest } }
    function Show-YesNoCancel($t) { $script:asked = $t; $script:answer }
    function Install-ContinuousCli([switch]$Update) { $script:installed = [bool]$Update; $true }
    $script:have = '2.38.15'; $script:newest = '2.38.15'; $script:asked = $null
    Assert-Is "$(Offer-ContinuousCliUpdate) $($null -eq $script:asked)" 'False True' 'up to date: no question, the CLI opens'
    $script:have = ''; $script:newest = '2.38.15'
    Assert-Is "$(Offer-ContinuousCliUpdate) $($null -eq $script:asked)" 'False True' 'an unreadable version: no question, the CLI opens'
    $script:have = '2.4.4'; $script:newest = '2.38.15'
    $script:answer = 'Yes'
    Assert-Is "$(Offer-ContinuousCliUpdate) $script:installed $($script:asked -like '*2.4.4*2.38.15*')" 'True True True' 'Yes: the update starts, nothing opens, the question names both versions'
    $script:answer = 'No'; $script:installed = $null
    Assert-Is "$(Offer-ContinuousCliUpdate) $($null -eq $script:installed)" 'False True' 'No: the old CLI opens, nothing installs'
    $script:answer = 'Cancel'
    Assert-Is "$(Offer-ContinuousCliUpdate) $($null -eq $script:installed)" 'True True' 'Cancel: nothing opens, nothing installs'
    $script:have = '2.38.9'; $script:newest = '2.38.10'; $script:answer = 'No'
    Assert-Is "$(Offer-ContinuousCliUpdate)" 'False' '2.38.10 is newer than 2.38.9 (asked, and No opens it)'

    Write-Host '--- control vectors: the shared manifest, the guard and the variant config'
    $vdir = Join-Path $TempDir 'vectors'
    New-Item -ItemType Directory -Path $vdir | Out-Null
    $hex = 'a' * 64
    function New-Entry([string]$Id, [int]$Hidden, [int]$Layers, [string]$Quant = 'NVFP4', [string]$Engine = 'basalt', [string[]]$Never = @('NVIDIA NVFP4', 'FP4-Local')) {
        [pscustomobject]@{ id = $Id; file = "$Id.gguf"; sha256 = $hex; effect = 'refusal-removal'
            geometry = [pscustomobject]@{ hidden_size = $Hidden; layers_covered = @(1, 38); model_layers = $Layers }
            apply = [pscustomobject]@{ mode = 'project'; dir = 'per-layer'; scale = 1.0; layer_range = @(7, 27) }
            source = [pscustomobject]@{ licence = 'test' }
            measured_on = @([pscustomobject]@{ model = 'Qwen4-35B-A3B'; quant = "$Quant (checkpoint converted by Basalt)"; engine = $Engine; measured = 'a test' })
            never_use_with = $Never }
    }
    $q4 = New-Entry 'q4' 2048 40
    Assert-Is (Test-VectorEntry $q4) '' 'a complete entry is usable'
    $bad = New-Entry 'bad' 2048 40; $bad.sha256 = 'xyz'
    Assert-Is ((Test-VectorEntry $bad) -like '*SHA-256*') $true 'an entry with a bad sum is refused'
    $bad = New-Entry 'bad' 2048 40; $bad.apply.layer_range = @(0, 27)
    Assert-Is ((Test-VectorEntry $bad) -like '*outside geometry.layers_covered*') $true 'a layer range outside the covered layers is refused'
    $bad = New-Entry 'bad' 2048 40; $bad.apply.mode = 'subtract'
    Assert-Is ((Test-VectorEntry $bad) -like '*not project or add*') $true 'an unknown mode is refused'
    $bad = New-Entry 'bad' 2048 40; $bad.file = '..\x.gguf'
    Assert-Is ((Test-VectorEntry $bad) -like '*plain file name*') $true 'a file name with a path is refused'

    Assert-Is (Get-ModelShape 'A:\m\Qwen4-35B-A3B-RadixArk-NVFP4.basalt').Hidden 2048 'Qwen4-35B-A3B is 2048 wide'
    Assert-Is (Get-ModelShape 'A:\m\Qwen3.8-FN-NVFP4-DQ6_K.basalt').Layers 48 'Flash-Next has 48 layers'
    Assert-Is ($null -eq (Get-ModelShape 'A:\m\Qwen3.8-27B-QUASAR-NVFP4.basalt')) $true 'a model whose shape cannot be told has none (fail closed)'

    Assert-Is (Get-VectorRefusal 'A:\m\Qwen4-35B-A3B-RadixArk-NVFP4.basalt' $q4) '' 'Qwen4 NVFP4 on Basalt: offered'
    Assert-Is (Get-VectorRefusal 'A:\m\Qwen4-35B-A3B-NVFP4.basalt' $q4) '' 'the official Qwen4 NVFP4 pack matches the same measurement'
    Assert-Is ((Get-VectorRefusal 'A:\m\Qwen4-35B-A3B-unsloth-UD-Q4_K_XL.basalt' $q4) -like '*not measured*') $true 'other weights of the same model: not measured, refused'
    Assert-Is ((Get-VectorRefusal 'A:\m\NVIDIA-Qwen4-35B-A3B-NVFP4.basalt' $q4) -like '*NVIDIA''s NVFP4*') $true 'the licence guard refuses NVIDIA weights in code'
    $noguard = New-Entry 'noguard' 2048 40 'NVFP4' 'basalt' @()
    Assert-Is ((Get-VectorRefusal 'A:\m\NVIDIA-NVFP4-Qwen4-35B-A3B.basalt' $noguard) -like '*NVIDIA''s NVFP4*') $true 'an empty never_use_with cannot remove the code guard'
    $fp = New-Entry 'fp' 2048 40 'NVFP4' 'basalt' @('FP4-Local')
    Assert-Is ((Get-VectorRefusal 'A:\m\Qwen4-35B-A3B-FP4-Local-NVFP4.basalt' $fp) -ne '') $true 'FP4-Local is refused too'
    $strata = New-Entry 'strata' 2048 40 'NVFP4' 'strata'
    Assert-Is ((Get-VectorRefusal 'A:\m\Qwen4-35B-A3B-NVFP4.basalt' $strata) -like '*not measured*') $true 'a measurement on another engine does not count'
    $fn = New-Entry 'fn' 2560 48
    $fn.measured_on[0].model = 'Qwen3.8-FN'   # the pack's own name; a manifest that says Flash-Next does not match 'FN' (fail closed)
    Assert-Is ((Get-VectorRefusal 'A:\m\Qwen3.8-FN-NVFP4-DQ6_K.basalt' $fn) -eq '') $true 'Flash-Next with a basalt measurement for it is offered'
    Assert-Is ((Get-VectorRefusal 'A:\m\Qwen4-35B-A3B-NVFP4.basalt' $fn) -like '*is for a model 2560 wide*') $true 'a 2560-wide vector is not offered to a 2048-wide model'
    $deep = New-Entry 'deep' 2048 64
    Assert-Is ((Get-VectorRefusal 'A:\m\Qwen4-35B-A3B-NVFP4.basalt' $deep) -like '*with 64 layers*') $true 'the layer count has to match as well as the width'
    Assert-Is ((Get-VectorRefusal 'A:\m\Other-model-NVFP4.basalt' $q4) -like '*cannot be told*') $true 'an unknown model is refused'
    $offers = @(Get-VectorOffers 'A:\m\Qwen4-35B-A3B-NVFP4.basalt' @($q4, $fn))
    Assert-Is "$($offers.Count) $($offers[0].Refusal -eq '') $($offers[1].Refusal -ne '')" '2 True True' 'one row per entry, with its refusal'

    $man = Read-VectorManifest (Join-Path $TempDir 'nowhere')
    Assert-Is $man.Found $false 'no manifest folder: not found'
    '{"schema_version": 2, "vectors": []}' | Set-Content -LiteralPath (Join-Path $vdir 'manifest.json') -Encoding ascii
    Assert-Is ((Read-VectorManifest $vdir).Found) $false 'another schema version is not read'
    @{ schema_version = 1; vectors = @($q4, $q4, $bad) } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $vdir 'manifest.json') -Encoding ascii
    $man = Read-VectorManifest $vdir
    Assert-Is "$($man.Found) $($man.Vectors.Count) $($man.Notes.Count)" 'True 1 2' 'a repeated id and a bad entry are skipped, with a note each'

    $real = 'A:\control-vectors'
    if (Test-Path -LiteralPath (Join-Path $real 'manifest.json')) {
        $rm = Read-VectorManifest $real
        Assert-Is "$($rm.Found) $($rm.Notes.Count)" 'True 0' 'the shared manifest on this PC parses with no skipped entries'
        $names = @($rm.Vectors | ForEach-Object { $_.id }) -join ','
        Assert-Is ($names -like '*qwen4-refusal-mean-v1*') $true 'it lists the Qwen4 vector'
        $o = @(Get-VectorOffers 'A:\models\basalt\Qwen4-35B-A3B-RadixArk-NVFP4.basalt' $rm.Vectors | Where-Object { -not $_.Refusal })
        Assert-Is (($o | ForEach-Object { $_.Entry.id }) -join ',') 'qwen4-refusal-mean-v1' 'the RadixArk pack is offered the Qwen4 vector and nothing else'
        $o = @(Get-VectorOffers 'A:\models\basalt\Qwen3.8-FN-NVFP4-DQ6_K.basalt' $rm.Vectors | Where-Object { -not $_.Refusal })
        Assert-Is $o.Count 0 'the NVIDIA-derived Flash-Next NVFP4 pack is offered none (no basalt measurement matches it)'
        $o = @(Get-VectorOffers 'A:\models\basalt\Qwen3.8-FN-RedHat-NVFP4.basalt' $rm.Vectors | Where-Object { -not $_.Refusal })
        Assert-Is (($o | ForEach-Object { $_.Entry.id }) -join ',') 'flash-next-refusal-gptq-v1' 'the RedHat Flash-Next NVFP4 pack is offered Strata''s vector, measured on it'
    } else { Write-Host '  skip the shared manifest on this PC (not there)' }

    $cfg = '{"version":2,"models":[{"model":"A:/models/x-NVFP4.basalt","alias":"x","kv":"int8"}],"engine":{"vram-reserve-mib":700,"control-vector-scaled":"old.gguf:1.0","cvec-mode":"add"},"server":{"host":"127.0.0.1","port":8090}}' | ConvertFrom-Json
    $v = New-UncensorVariant $cfg 'basalt-x.json' $q4 'A:\control-vectors\q4.gguf' 8123
    Assert-Is $v.File 'basalt-x-uncensored.json' 'the variant''s file name'
    $txt = $v.Cfg | ConvertTo-Json -Depth 20
    $back = $txt | ConvertFrom-Json
    Assert-Is (@($back.models).Count) 1 'models stays a list'
    Assert-Is ($txt -match '"models":\s*\[') $true 'models is written as a JSON array'
    Assert-Is "$($back.models[0].alias) $($back.server.port) $($back.server.host) $($back.models[0].kv)" 'x-uncensored 8123 127.0.0.1 int8' 'its own alias and port; the other settings stay'
    Assert-Is "$($back.engine.'control-vector-scaled') $(@($back.engine.'control-vector-layer-range') -join ',') $($back.engine.'cvec-mode') $($back.engine.'cvec-dir') $($back.engine.'vram-reserve-mib')" 'A:/control-vectors/q4.gguf:1.0 7,27 project per-layer 700' 'the vector flags replace the old ones'
    Assert-Is ((@($back.engine.PSObject.Properties.Name) | Where-Object { $_ -eq 'cvec-mode' }).Count) 1 'no duplicate vector key'
    Assert-Is $cfg.server.port 8090 'the original config object is not changed'
    $again = New-UncensorVariant $back 'basalt-x-uncensored.json' $q4 'A:\control-vectors\q4.gguf' 8124
    Assert-Is "$($again.File) $($again.Cfg.models[0].alias)" 'basalt-x-uncensored.json x-uncensored' 'rebuilding a variant keeps one -uncensored'
} finally { Remove-Item -LiteralPath $TempDir -Recurse -Force -ErrorAction SilentlyContinue }

if ($script:failed) { Write-Host "$script:failed failed" -ForegroundColor Red; exit 1 }
Write-Host 'all good' -ForegroundColor Green
