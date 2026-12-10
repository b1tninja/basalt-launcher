# Basalt launcher and benchmark GUI. Finds the model configs (basalt-*.json) in a Basalt folder, starts /
# stops their servers, runs basalt-bench against one or several of them, lists the results, sets up Basalt
# and its models, and opens VS Code with Continuous on a running server.
param(
    [string]$BasaltHome,
    # -FirstRun: show the Setup tab first, as on a new PC.
    [switch]$FirstRun
)

$ErrorActionPreference = 'Continue'
$AppVersion = '0.1.0'   # install.ps1 reads this line for the Settings > Apps entry
$SettingsPath = Join-Path $PSScriptRoot 'basalt-launcher.settings.json'
$TempDir = Join-Path $env:TEMP 'basalt-launcher'
$ThinkingLevels = @('none', 'low', 'medium', 'high', 'xhigh')
$LoadTimeoutMinutes = 30
$BasaltRepo = 'jesdga95/basalt'
$RegKey = 'HKCU:\Software\BasaltLauncher'
# The CUDA 13 runtime basalt.exe needs on PATH, from NVIDIA's pip packages in the engine's .venv: the versions
# Basalt 0.6.2 (built with CUDA 13.0.2) was run with here.
$CudaPackages = @('nvidia-cuda-runtime==13.0.96', 'nvidia-cublas==13.0.2.14')

# Clean a typed path: trim, drop surrounding quotes, drop trailing separators - except when the path
# is a drive/UNC root, where the trailing \ is part of the path ("A:\" stays, "A:\Basalt\" becomes "A:\Basalt").
function Clean-Path([string]$Text) {
    $t = $Text.Trim()
    while ($t.Length -ge 2 -and $t.StartsWith('"') -and $t.EndsWith('"')) { $t = $t.Substring(1, $t.Length - 2).Trim() }
    while ($t.Length -gt 3 -and ($t.EndsWith('\') -or $t.EndsWith('/'))) { $t = $t.Substring(0, $t.Length - 1) }
    return $t
}

# Quote a path for a child process (powershell/cmd/python all parse \" as a literal quote, so a path
# ending in \ would otherwise eat its own closing quote and glue the next argument into it). Doubling
# the trailing backslash ("A:\" -> "A:\\") makes them parse it back to one \ and keeps the quote closing.
function QPath([string]$Path) {
    if ($Path -match '(\\+)$' -and $Matches[1].Length % 2 -eq 1) { $Path += '\' }
    return '"' + $Path + '"'
}

# WPF needs STA; relaunch the same way the shortcuts do.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $forward = @('-STA', '-ExecutionPolicy', 'Bypass', '-File', (QPath $PSCommandPath))
    if ($BasaltHome) { $forward += @('-BasaltHome', (QPath (Clean-Path $BasaltHome))) }
    Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $forward -WindowStyle Hidden
    exit
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Net.Http

# The taskbar groups a window under its process's AppUserModelID, which for this script is powershell.exe's, so it
# showed PowerShell's icon. Giving the process its own ID makes the taskbar use the window's icon (and lets a
# taskbar pin of this window keep it).
try {
    Add-Type -Namespace BasaltLauncher -Name Shell -MemberDefinition '[System.Runtime.InteropServices.DllImport("shell32.dll")] public static extern int SetCurrentProcessExplicitAppUserModelID([System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.LPWStr)] string AppID);'
    [void][BasaltLauncher.Shell]::SetCurrentProcessExplicitAppUserModelID('b1tninja.BasaltLauncher')
} catch {}

# ------------------------------------------------------------------------------------ settings
$defaults = [ordered]@{
    BasaltHome    = ''
    ModelFolder   = ''
    VectorFolder  = ''
    ProjectFolder = [Environment]::GetFolderPath('UserProfile')
    Thinking      = ''
    PlanThinking  = 'xhigh'
    Context       = ''
    VramReserve   = ''
    FitMaxTokens  = $true
    Minimized     = $true
    UnloadOllama  = $true
    Runs          = '1'
    Depths        = '16384'
    BenchKv       = '(config)'
    StopAfter     = $true
    LastConfig    = ''
}
$settings = [pscustomobject]$defaults
if (Test-Path -LiteralPath $SettingsPath) {
    try {
        $saved = Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json
        foreach ($p in $saved.PSObject.Properties) {
            if ($defaults.Contains($p.Name)) { $settings.($p.Name) = $p.Value }
        }
    } catch {}
}
if ($BasaltHome) { $settings.BasaltHome = Clean-Path $BasaltHome }

# ------------------------------------------------------------------------------------ XAML
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Basalt Launcher" Height="760" Width="1040" MinHeight="600" MinWidth="820"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="13">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Padding" Value="12,4"/>
      <Setter Property="Margin" Value="0,0,8,0"/>
      <Setter Property="MinWidth" Value="84"/>
      <Setter Property="Height" Value="28"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Height" Value="26"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Height" Value="26"/>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Margin" Value="0,0,16,0"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Margin" Value="0,0,8,0"/>
    </Style>
    <Style x:Key="Hint" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#FF666666"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
      <Setter Property="Margin" Value="0,4,0,0"/>
    </Style>
  </Window.Resources>
  <DockPanel Margin="14">
    <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
      <TextBlock Text="Basalt folder" Style="{StaticResource Label}"/>
      <Button x:Name="RefreshBtn" DockPanel.Dock="Right" Content="Refresh" Margin="8,0,0,0"/>
      <Button x:Name="RootBrowse" DockPanel.Dock="Right" Content="Browse..." Margin="8,0,0,0"/>
      <TextBox x:Name="RootBox" ToolTip="Where Basalt is installed (its basalt-v*-windows-x64 folders), and where the model configs, logs and benchmark results go."/>
    </DockPanel>

    <Border DockPanel.Dock="Bottom" BorderBrush="#FFCCCCCC" BorderThickness="0,1,0,0" Padding="0,6,0,0" Margin="0,10,0,0">
      <TextBlock x:Name="StatusText" Foreground="#FF444444" Text="Ready."/>
    </Border>

    <Grid>
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="170"/>
        <RowDefinition Height="10"/>
        <RowDefinition Height="*"/>
      </Grid.RowDefinitions>
      <TextBlock Grid.Row="0" Text="Models (basalt-*.json). Select one to launch, or several to benchmark one after another."
                 Foreground="#FF444444" Margin="0,0,0,4"/>
      <ListView x:Name="ConfigList" Grid.Row="1" SelectionMode="Extended">
        <ListView.View>
          <GridView>
            <GridViewColumn Header="Config" Width="190" DisplayMemberBinding="{Binding File}"/>
            <GridViewColumn Header="Model" Width="190" DisplayMemberBinding="{Binding Model}"/>
            <GridViewColumn Header="Model file" Width="230" DisplayMemberBinding="{Binding Quant}"/>
            <GridViewColumn Width="65" DisplayMemberBinding="{Binding Disk}">
              <GridViewColumn.Header><TextBlock Text="Disk GB" ToolTip="The size of the model's .basalt file."/></GridViewColumn.Header>
            </GridViewColumn>
            <GridViewColumn Header="Context" Width="70" DisplayMemberBinding="{Binding Context}"/>
            <GridViewColumn Header="KV" Width="50" DisplayMemberBinding="{Binding Kv}"/>
            <GridViewColumn Header="Port" Width="50" DisplayMemberBinding="{Binding Port}"/>
            <GridViewColumn Width="200" DisplayMemberBinding="{Binding Status}">
              <GridViewColumn.Header><TextBlock Text="Server" ToolTip="The server's state. While a model runs: its context, and the share of drafted tokens it accepted since it started (speculative decoding; higher is faster)."/></GridViewColumn.Header>
            </GridViewColumn>
          </GridView>
        </ListView.View>
      </ListView>

      <TabControl Grid.Row="3" x:Name="Tabs">
        <TabItem Header="  Launch  ">
          <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="12">
            <TextBlock Text="Overrides (leave empty to use the config as it is; a changed config is written to %TEMP%\basalt-launcher)" FontWeight="SemiBold" Margin="0,0,0,8"/>
            <Grid Margin="0,0,0,6">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="110"/>
                <ColumnDefinition Width="200"/>
                <ColumnDefinition Width="24"/>
                <ColumnDefinition Width="110"/>
                <ColumnDefinition Width="90"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>
              <TextBlock Grid.Column="0" Text="Max context" Style="{StaticResource Label}"/>
              <ComboBox Grid.Column="1" x:Name="CtxBox" IsEditable="True" ToolTip="max-context: the longest conversation the server takes, in tokens. The KV cache for it is set aside on the GPU when the model loads."/>
              <TextBlock Grid.Column="3" Text="Draft depth" Style="{StaticResource Label}"/>
              <ComboBox Grid.Column="4" x:Name="SpecBox" ToolTip="spec: tokens the drafter proposes per check (Basalt's default: 16 for Qwen3.8-27B, 8 for MTP models). 0 turns drafting off. Answers are the same either way; drafting makes them faster."/>
              <TextBlock Grid.Column="5" Text="  The Server column shows the share of drafted tokens accepted while a model runs." Style="{StaticResource Hint}" VerticalAlignment="Center"/>
            </Grid>
            <Grid Margin="0,0,0,6">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="110"/>
                <ColumnDefinition Width="200"/>
                <ColumnDefinition Width="24"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>
              <TextBlock Grid.Column="0" Text="VRAM reserve MiB" Style="{StaticResource Label}"/>
              <TextBox Grid.Column="1" x:Name="VramBox" ToolTip="vram-reserve-mib: GPU memory Basalt leaves free for other programs (its default 700, at least 256 on Windows). Empty: the config's."/>
              <CheckBox Grid.Column="3" x:Name="FitChk" Content="Shorten an answer that would not fit instead of refusing the request (fit-max-tokens)"/>
            </Grid>
            <TextBlock x:Name="CtxHint" Style="{StaticResource Hint}" Margin="0,2,0,0"/>
            <WrapPanel Margin="0,6,0,10">
              <CheckBox x:Name="MinChk" Content="Start the server window minimized"/>
              <CheckBox x:Name="OllamaChk" Content="Unload Ollama models first"/>
            </WrapPanel>
            <WrapPanel>
              <Button x:Name="StartBtn" Content="Start server" FontWeight="SemiBold"/>
              <Button x:Name="StopBtn" Content="Stop server"/>
              <Button x:Name="WebBtn" Content="Open web UI"/>
              <Button x:Name="LogBtn" Content="Open server log"/>
              <Button x:Name="ConfigBtn" Content="Open config"/>
              <Button x:Name="RemoveModelBtn" Content="Remove model..." ToolTip="Delete this config, and its .basalt file when no other config uses it"/>
              <Button x:Name="UncensorBtn" Content="Uncensored variant..." ToolTip="Make a copy of this config that runs a control vector from the shared control-vectors folder, for models it was measured on (none is included)"/>
            </WrapPanel>
            <Separator Margin="0,16,0,12"/>
            <TextBlock Text="Code with Continuous" FontWeight="SemiBold" Margin="0,0,0,8"/>
            <Grid Margin="0,0,0,6">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="110"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock Text="Project folder" Style="{StaticResource Label}"/>
              <TextBox Grid.Column="1" x:Name="FolderBox"/>
              <Button Grid.Column="2" x:Name="FolderBrowse" Content="Browse..." Margin="8,0,0,0"/>
            </Grid>
            <StackPanel Orientation="Horizontal" Margin="0,4,0,0">
              <TextBlock Width="110" Text="Thinking" Style="{StaticResource Label}"/>
              <ComboBox x:Name="ThinkingBox" Width="120" Margin="0,0,16,0"
                        ToolTip="The thinking level of the act model in the Basalt config."/>
              <TextBlock Text="Plan thinking" Style="{StaticResource Label}"/>
              <ComboBox x:Name="PlanThinkingBox" Width="120"
                        ToolTip="The thinking level of the plan model in the Basalt config."/>
            </StackPanel>
            <StackPanel Orientation="Horizontal" Margin="110,10,0,0">
              <Button x:Name="VsCodeBtn" Content="Open VS Code" FontWeight="SemiBold" Padding="18,6" Margin="0,0,8,0"
                      ToolTip="Installs Continuous from the VS Code Marketplace when it is missing, writes the Basalt config for the selected model (a plan and an act model, and Tab autocomplete), starts the server if needed, then opens VS Code in the project folder."/>
              <Button x:Name="ContinuousCliBtn" Content="Open Continuous CLI" Margin="0,0,8,0"
                      ToolTip="Continuous in a terminal (its terminal UI, the command continuous): writes the same config, starts the server if needed, then opens a PowerShell window in the project folder running continuous --config on it. The Setup tab's Continuous CLI step installs it from the newest release."/>
            </StackPanel>
            <TextBlock x:Name="VsCodeHint" Style="{StaticResource Hint}" Text="In Continuous, pick the &quot;Basalt&quot; config in the configs dropdown, then the plan or act model. Tab autocomplete uses the same server."/>
            <WrapPanel Margin="110,2,0,0">
              <Button x:Name="ContinueCfgBtn" Content="Open Basalt config" Margin="0,0,8,0"
                      ToolTip="Opens the basalt.yaml Open VS Code or Open Continuous CLI wrote last."/>
            </WrapPanel>
          </StackPanel>
          </ScrollViewer>
        </TabItem>

        <TabItem Header="  Benchmark  ">
          <DockPanel Margin="12">
            <StackPanel DockPanel.Dock="Top">
              <WrapPanel Margin="0,0,0,8">
                <TextBlock Text="Repetitions" Style="{StaticResource Label}"/>
                <ComboBox x:Name="RunsBox" Width="60" Margin="0,0,20,0" ToolTip="-r: the whole set this many times; with more than one the first is the cold one, and the table shows mean and spread."/>
                <TextBlock Text="Prompt depths" Style="{StaticResource Label}"/>
                <ComboBox x:Name="DepthsBox" Width="260" Margin="0,0,20,0" ToolTip="-p: prompt lengths whose reading speed is measured, in tokens. Long depths need the KV cache for them: Qwen4-35B-A3B reads up to 1,048,576, the 27B up to 262,144."/>
                <TextBlock Text="KV cache" Style="{StaticResource Label}"/>
                <ComboBox x:Name="BenchKvBox" Width="90" Margin="0,0,20,0" ToolTip="--kv for this benchmark only: the config's, or one of the formats a model takes (fp16 and int8 for Qwen4-35B-A3B; the 27B also takes nvfp4). A format the model refuses stops that run with the engine's message."/>
                <CheckBox x:Name="StopAfterChk" Content="Stop a server this started when done"/>
              </WrapPanel>
              <WrapPanel Margin="0,0,0,8">
                <Button x:Name="BenchBtn" Content="Run benchmark" FontWeight="SemiBold"/>
                <Button x:Name="CancelBtn" Content="Cancel" IsEnabled="False"/>
                <Button x:Name="ClearBtn" Content="Clear output"/>
                <TextBlock x:Name="BenchState" VerticalAlignment="Center" Foreground="#FF444444"/>
              </WrapPanel>
              <TextBlock Style="{StaticResource Hint}" Margin="0,0,0,8"
                         Text="Runs Basalt's basalt-bench: the three decode tests (conv, struct, prose) and the prompt depths above, with a fixed seed so runs compare. It starts its own engine with the config's settings, so a server already running for that model is stopped first. With several models selected each is measured in turn."/>
            </StackPanel>
            <TextBox x:Name="BenchOut" Height="Auto" VerticalContentAlignment="Top" FontFamily="Consolas" FontSize="12"
                     IsReadOnly="True" TextWrapping="NoWrap" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"/>
          </DockPanel>
        </TabItem>

        <TabItem Header="  Results  ">
          <Grid Margin="12">
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="*"/>
              <RowDefinition Height="8"/>
              <RowDefinition Height="*"/>
            </Grid.RowDefinitions>
            <WrapPanel Grid.Row="0" Margin="0,0,0,8">
              <Button x:Name="ResRefreshBtn" Content="Refresh"/>
              <Button x:Name="ResFolderBtn" Content="Open folder"/>
              <Button x:Name="ResCompareBtn" Content="Compare two selected"/>
            </WrapPanel>
            <ListView Grid.Row="1" x:Name="ResultList" SelectionMode="Extended">
              <ListView.View>
                <GridView>
                  <GridViewColumn Header="Run" Width="250" DisplayMemberBinding="{Binding Name}"/>
                  <GridViewColumn Header="Model file" Width="220" DisplayMemberBinding="{Binding Model}"/>
                  <GridViewColumn Header="Basalt" Width="55" DisplayMemberBinding="{Binding Engine}"/>
                  <GridViewColumn Header="conv tok/s" Width="75" DisplayMemberBinding="{Binding Conv}"/>
                  <GridViewColumn Header="struct tok/s" Width="80" DisplayMemberBinding="{Binding Struct}"/>
                  <GridViewColumn Header="prose tok/s" Width="75" DisplayMemberBinding="{Binding Prose}"/>
                  <GridViewColumn Width="75" DisplayMemberBinding="{Binding Accept}">
                    <GridViewColumn.Header><TextBlock Text="Drafts %" ToolTip="Drafted tokens accepted, over the run's decode tests."/></GridViewColumn.Header>
                  </GridViewColumn>
                  <GridViewColumn Header="Prompt tok/s" Width="120" DisplayMemberBinding="{Binding Prompt}"/>
                  <GridViewColumn Width="150" DisplayMemberBinding="{Binding Pc}">
                    <GridViewColumn.Header><TextBlock Text="PC" ToolTip="The hardware the run had: RAM sticks and speed, the GPU's PCIe link."/></GridViewColumn.Header>
                  </GridViewColumn>
                </GridView>
              </ListView.View>
            </ListView>
            <TextBox Grid.Row="3" x:Name="ResDetail" Height="Auto" VerticalContentAlignment="Top" FontFamily="Consolas" FontSize="12"
                     IsReadOnly="True" TextWrapping="NoWrap" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"/>
          </Grid>
        </TabItem>

        <TabItem Header="  Setup  " x:Name="SetupTab">
          <DockPanel Margin="12">
            <TextBlock DockPanel.Dock="Top" TextWrapping="Wrap" Foreground="#FF444444" Margin="0,0,0,10"
                       Text="Everything Basalt and Basalt Launcher need, one step at a time. Nothing is installed until you press a step's button; it says what it will do first, and long steps run in their own window."/>
            <Grid DockPanel.Dock="Top" Margin="0,0,0,10">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="120"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock Text="Model files" Style="{StaticResource Label}"/>
              <TextBox Grid.Column="1" x:Name="ModelBox" ToolTip="Where downloaded .basalt model files go (16-60 GB each). Default: models in the Basalt folder."/>
              <Button Grid.Column="2" x:Name="ModelBrowse" Content="Browse..." Margin="8,0,0,0"/>
            </Grid>
            <Grid DockPanel.Dock="Top" Margin="0,0,0,10">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="120"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock Text="Control vectors" Style="{StaticResource Label}"/>
              <TextBox Grid.Column="1" x:Name="VectorBox" ToolTip="The folder with manifest.json and the control vectors it lists, shared with Strata Launcher. Default: control-vectors on the Basalt folder's drive, else beside the model files. Nothing here is installed or fetched by this launcher."/>
              <Button Grid.Column="2" x:Name="VectorBrowse" Content="Browse..." Margin="8,0,0,0"/>
            </Grid>
            <DockPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
              <Button x:Name="SetupRefreshBtn" DockPanel.Dock="Right" Content="Check again" Margin="8,0,0,0"/>
              <TextBlock x:Name="SetupNote" TextWrapping="Wrap" Foreground="#FF444444" VerticalAlignment="Center"/>
            </DockPanel>
            <ScrollViewer VerticalScrollBarVisibility="Auto">
              <StackPanel x:Name="SetupSteps"/>
            </ScrollViewer>
          </DockPanel>
        </TabItem>

        <TabItem Header="  PC  " x:Name="PcTab">
          <DockPanel Margin="12">
            <TextBlock DockPanel.Dock="Top" TextWrapping="Wrap" Foreground="#FF444444" Margin="0,0,0,10"
                       Text="What sets Basalt's speed on this PC: the graphics card, and for a model whose experts stay in RAM the RAM's speed and the GPU's PCIe link. Each benchmark records these facts, and the Results tab shows them."/>
            <DockPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
              <Button x:Name="PcRefreshBtn" DockPanel.Dock="Right" Content="Check again" Margin="8,0,0,0"/>
              <TextBlock TextWrapping="Wrap" Foreground="#FF666666" VerticalAlignment="Center"
                         Text="Read from Windows without admin rights. Some graphics cards slow their PCIe link while idle: check again with a model loaded."/>
            </DockPanel>
            <TextBlock DockPanel.Dock="Top" x:Name="PcWarnings" TextWrapping="Wrap" Margin="0,0,0,10"/>
            <TextBox x:Name="PcFacts" Height="Auto" VerticalContentAlignment="Top" FontFamily="Consolas" FontSize="12"
                     IsReadOnly="True" TextWrapping="NoWrap" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"/>
          </DockPanel>
        </TabItem>
      </TabControl>
    </Grid>
  </DockPanel>
</Window>
'@

$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$AppIcon = Join-Path $PSScriptRoot 'assets\basalt-launcher.ico'
if (Test-Path -LiteralPath $AppIcon) { try { $window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]$AppIcon) } catch {} }
$ui = @{}
$xaml.SelectNodes('//*[@*[local-name()="Name"]]') | ForEach-Object {
    $name = $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
    if ($name) { $ui[$name] = $window.FindName($name) }
}

# ------------------------------------------------------------------------------------ state
$script:configs = New-Object System.Collections.ObjectModel.ObservableCollection[object]
$script:results = New-Object System.Collections.ObjectModel.ObservableCollection[object]
$ui.ConfigList.ItemsSource = $script:configs
$ui.ResultList.ItemsSource = $script:results
$script:http = New-Object System.Net.Http.HttpClient
$script:http.Timeout = [TimeSpan]::FromSeconds(3)
$script:health = @{}        # port -> health object
$script:healthTasks = @{}   # port -> pending Task[string]
$script:draftTasks = @{}    # port -> pending /metrics?format=prometheus read, for the draft acceptance
$script:drafts = @{}        # port -> @{ Offered; Accepted } since the server started
$script:draftAt = @{}       # port -> when it was last asked
$script:started = @{}       # port -> the cmd.exe process this GUI started
$script:startedRow = @{}    # port -> the config path that process serves
$script:startedCfg = @{}    # port -> the config file it was started with (a %TEMP% copy when overridden)
$script:openPending = $null
$script:job = $null
$script:pcFacts = $null      # the PC tab's last reading (Get-PcFacts)
$script:hw = $null
$script:setupProcs = @{}
$script:tick = 0
Add-Type -Namespace BasaltLauncher -Name Cpu -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool IsProcessorFeaturePresent(uint feature);'

# ------------------------------------------------------------------------------------ shared with Strata Launcher (github.com/b1tninja/strata-launcher)
$ContinuousIds = @('b1tninja.continuous')
$OldForkIds = @('b1tninja.continued', 'b1tninja.continuing')
$ContinuousRepo = 'b1tninja/continuous'

$SetupConsoleHelpers = @(
    '[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12'
    '$ProgressPreference = ''SilentlyContinue''   # Invoke-WebRequest is many times slower with its progress bar'
    'function Add-UserPath([string]$Dir) {'
    '    $u = [Environment]::GetEnvironmentVariable(''Path'', ''User'')'
    '    if (($u -split '';'') -notcontains $Dir) { [Environment]::SetEnvironmentVariable(''Path'', ((@($Dir) + @($u -split '';'' | Where-Object { $_ })) -join '';''), ''User''); Write-Host "Added $Dir to your PATH." }'
    '    Update-EnvPath'
    '}'
    'function Get-File([string]$Url, [string]$To) {'
    '    # Windows PowerShell''s own downloader; with its progress bar hidden ($ProgressPreference above) it is as fast as'
    '    # curl.exe (0.5 s for 39 MB here) - with the bar shown, 30 MB took over 10 minutes in a clean Windows Sandbox.'
    '    Write-Host "> download $Url"'
    '    Invoke-WebRequest -UseBasicParsing $Url -OutFile $To'
    '    Write-Host ("  {0:n1} MB" -f ((Get-Item -LiteralPath $To).Length / 1MB))'
    '}'
    'function Get-Zip([string]$Url, [string]$Into) {'
    '    $zip = Join-Path $env:TEMP ([IO.Path]::GetFileName($Url))'
    '    Get-File $Url $zip'
    '    Remove-Item -LiteralPath $Into -Recurse -Force -ErrorAction SilentlyContinue'
    '    Expand-Archive -LiteralPath $zip -DestinationPath $Into'
    '    Remove-Item -LiteralPath $zip -ErrorAction SilentlyContinue'
    '}'
)

function Set-Status([string]$Text) { $ui.StatusText.Text = $Text }

function Write-BenchLine([string]$Text) {
    $ui.BenchOut.AppendText($Text + "`r`n")
    $ui.BenchOut.ScrollToEnd()
}

function Format-Tokens($Value) {
    if (-not $Value) { return '-' }
    $n = [int64]$Value
    if ($n -ge 1048576 -and $n % 1048576 -eq 0) { return '{0}M' -f ($n / 1048576) }
    if ($n -ge 1024 -and $n % 1024 -eq 0) { return '{0}K' -f ($n / 1024) }
    return [string]$n
}

function Split-Args([string]$Text) {
    $out = @()
    foreach ($m in [regex]::Matches($Text, '"([^"]*)"|(\S+)')) {
        if ($m.Groups[1].Success) { $out += $m.Groups[1].Value } else { $out += $m.Groups[2].Value }
    }
    return , $out
}

function Get-SelectedConfigs { @($ui.ConfigList.SelectedItems | ForEach-Object { $_ }) }

function Get-Selected {
    $sel = @(Get-SelectedConfigs)
    if ($sel.Count -eq 0) {
        [System.Windows.MessageBox]::Show('Select a model in the list first.', 'Basalt') | Out-Null
        return $null
    }
    return $sel[0]
}

function Get-BaseUrl($Row) { "http://127.0.0.1:$($Row.Port)" }

function Test-RowReady($Row) {
    $h = $script:health[$Row.Port]
    return ($h -and $h.Loaded -and (-not $h.Model -or $h.Model -eq $Row.Model))
}

function Get-PortListeners([int]$Port) {
    @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty OwningProcess -Unique | Where-Object { $_ -and $_ -ne 0 })
}

function Test-StartedHere($Row) {
    # This GUI started a server for this config and its window is still open.
    $p = $script:started[$Row.Port]
    return ($p -and -not $p.HasExited -and $script:startedRow[$Row.Port] -eq $Row.Path)
}

function Stop-OllamaModels {
    if (-not $ui.OllamaChk.IsChecked) { return }
    # Only a running Ollama, and over its HTTP API: the CLI starts the Ollama app when it is not running, and that app
    # keeps the CLI's output pipe open, which froze this window until Ollama was closed.
    if (-not (Get-Process -Name ollama -ErrorAction SilentlyContinue)) { return }
    $api = 'http://127.0.0.1:11434/api'
    try { $ps = Invoke-RestMethod "$api/ps" -TimeoutSec 3 } catch { return }
    foreach ($m in @($ps.models)) {
        $body = @{ model = $m.name; keep_alive = 0 } | ConvertTo-Json -Compress
        try { Invoke-RestMethod -Method Post "$api/generate" -ContentType 'application/json' -Body $body -TimeoutSec 10 | Out-Null } catch {}
    }
}

function Select-Folder([string]$Initial, [string]$Description) {
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = $Description
    if ($Initial -and (Test-Path -LiteralPath $Initial -PathType Container)) { $dialog.SelectedPath = $Initial }
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $dialog.SelectedPath }
    return $null
}

function Open-External([string]$Path) {
    # The file's default app. Notepad is not a safe fallback: Windows 11 can have its Store stub
    # without the app behind it ("The application cannot be started"), so say what failed instead.
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { Set-Status "Not found: $Path"; return }
    try { Start-Process -FilePath $Path -ErrorAction Stop }
    catch { Set-Status "Windows could not open $Path ($($_.Exception.Message)). Set a default app for $([IO.Path]::GetExtension($Path)) files." }
}

function Show-TextWindow([string]$Path, [string]$Title) {
    # A read-only viewer for logs and reports, so they open whatever app Windows has for .log/.md.
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { Set-Status "Not found: $Path"; return }
    [xml]$x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Height="640" Width="980" WindowStartupLocation="CenterOwner" FontFamily="Segoe UI" FontSize="13">
  <DockPanel Margin="10">
    <DockPanel DockPanel.Dock="Top" Margin="0,0,0,8">
      <WrapPanel DockPanel.Dock="Right">
        <CheckBox x:Name="Follow" Content="Follow" VerticalAlignment="Center" Margin="0,0,12,0"/>
        <Button x:Name="Reload" Content="Reload" Padding="12,4" Margin="0,0,8,0"/>
        <Button x:Name="Ext" Content="Open in its app" Padding="12,4"/>
      </WrapPanel>
      <TextBlock x:Name="PathText" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
    </DockPanel>
    <TextBox x:Name="Body" IsReadOnly="True" FontFamily="Consolas" FontSize="12" TextWrapping="NoWrap"
             VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"/>
  </DockPanel>
</Window>
'@
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
    $w.Owner = $window
    $w.Title = $Title
    $body = $w.FindName('Body')
    $w.FindName('PathText').Text = $Path
    $load = {
        # The last 2 MB at most: engine logs grow without bound.
        $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        try {
            $skip = [Math]::Max(0L, $fs.Length - 2MB)
            $null = $fs.Seek($skip, 'Begin')
            $text = (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)).ReadToEnd()
        } finally { $fs.Dispose() }
        if ($skip -gt 0) { $text = "[... the first $([int]($skip / 1MB)) MB are not shown ...]`r`n" + $text }
        $body.Text = $text -replace "(?<!`r)`n", "`r`n"
        $body.ScrollToEnd()
    }.GetNewClosure()
    & $load
    $w.FindName('Reload').Add_Click($load)
    $ext = $w.FindName('Ext'); $ext.Tag = $Path
    $ext.Add_Click({ param($s, $a) Open-External $s.Tag })
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromSeconds(2)
    $follow = $w.FindName('Follow')
    $t.Add_Tick({ if ($follow.IsChecked) { & $load } }.GetNewClosure())
    $t.Start()
    $w.Add_Closed({ $t.Stop() }.GetNewClosure())
    $w.Show()
}

function Update-EnvPath {
    # Programs installed from another window since this one started: pick up their PATH entries.
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = (@($machine, $user) | Where-Object { $_ }) -join ';'
    $npm = Join-Path $env:APPDATA 'npm'
    if (Test-Path -LiteralPath $npm) { $env:Path = "$npm;$env:Path" }
}

function Get-HardwareFacts {
    # The slow, unchanging checks: once per tab visit or "Check again".
    $f = [ordered]@{}
    $os = [Environment]::OSVersion.Version
    $f.Windows = "Windows build $($os.Build)"
    $f.WindowsOk = $os.Build -ge 19041
    $f.Gpus = @()
    $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
    if ($smi) {
        foreach ($l in @(& $smi.Source --query-gpu=name,memory.total,driver_version --format=csv,noheader,nounits 2>$null)) {
            $name, $mib, $drv = ($l -split ',\s*')
            if ($name) { $f.Gpus += [pscustomobject]@{ Name = $name.Trim(); VramGB = [math]::Round([double]$mib / 1024); Driver = $drv.Trim(); Vendor = 'NVIDIA' } }
        }
    }
    if (-not $f.Gpus) {
        foreach ($v in @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)) {
            if ($v.Name -match 'AMD|Radeon') { $f.Gpus += [pscustomobject]@{ Name = $v.Name; VramGB = 0; Driver = $v.DriverVersion; Vendor = 'AMD' } }
            elseif ($v.Name -match 'NVIDIA') { $f.Gpus += [pscustomobject]@{ Name = $v.Name; VramGB = 0; Driver = '(nvidia-smi missing)'; Vendor = 'NVIDIA' } }
        }
    }
    $f.RamGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
    $f.Avx2 = [BasaltLauncher.Cpu]::IsProcessorFeaturePresent(40)   # PF_AVX2_INSTRUCTIONS_AVAILABLE
    $f.Cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
    return [pscustomobject]$f
}

function Get-FreeGB([string]$Path) {
    try { return [math]::Round((New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($Path))).AvailableFreeSpace / 1GB) } catch { return $null }
}

function Get-GpuInfo {
    $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
    if ($smi) {
        $lines = & $smi.Source --query-gpu=name,memory.total --format=csv,noheader,nounits 2>$null
        $gpus = @($lines | Where-Object { $_ -match ',' } | ForEach-Object {
            $name, $mib = $_ -split ',\s*'
            '{0} {1:n0} GB' -f $name.Trim(), ([double]$mib / 1024)
        })
        if ($gpus.Count -gt 0) { return @{ Nvidia = $true; Text = ($gpus -join ' + ') } }
    }
    $names = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
    return @{ Nvidia = [bool]($names -match 'NVIDIA'); Text = $(if ($names) { $names -join ' + ' } else { 'no GPU found' }) }
}

function Get-ContinueGlobalDir([string]$Id) {
    $old = Join-Path $env:USERPROFILE '.continue'
    if ($ContinuousIds -notcontains $Id) { if ($env:CONTINUE_GLOBAL_DIR) { return $env:CONTINUE_GLOBAL_DIR }; return $old }
    foreach ($v in $env:CONTINUOUS_GLOBAL_DIR, $env:CONTINUE_GLOBAL_DIR) { if ($v) { return $v } }
    $new = Join-Path $env:USERPROFILE '.continuous'
    if ((Test-Path -LiteralPath $new) -or -not (Test-Path -LiteralPath $old)) { return $new }
    return $old
}

function Get-ContinueConfigPath([string]$Id) {
    if ($Id) { return Join-Path (Get-ContinueGlobalDir $Id) 'configs\basalt.yaml' }
    $files = foreach ($i in $ContinuousIds[0], 'continue.continue') { Join-Path (Get-ContinueGlobalDir $i) 'configs\basalt.yaml' }
    $found = @($files | Select-Object -Unique | Where-Object { Test-Path -LiteralPath $_ } | Sort-Object { (Get-Item -LiteralPath $_).LastWriteTime })
    if ($found) { return $found[-1] }
    return $files[0]
}

function Get-CodeCommand {
    $c = Get-Command code -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($p in "$env:LOCALAPPDATA\Programs\Microsoft VS Code\bin\code.cmd", "$env:ProgramFiles\Microsoft VS Code\bin\code.cmd") {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}

function Invoke-CodeCli([string]$Code, [string]$Arguments, [int]$TimeoutSec = 180) {
    # VS Code's command line, its output through files: piped, a VS Code it starts would hold the pipe open, as
    # Ollama's did. -> the output, or $null when it did not finish in time.
    $out = [IO.Path]::GetTempFileName(); $err = [IO.Path]::GetTempFileName()
    try {
        $p = Start-Process -FilePath $Code -ArgumentList $Arguments -WindowStyle Hidden -PassThru `
            -RedirectStandardOutput $out -RedirectStandardError $err
        if (-not $p.WaitForExit($TimeoutSec * 1000)) { return $null }
        return ((Get-Content -LiteralPath $out, $err -Raw -ErrorAction SilentlyContinue) -join "`n")
    } finally { Remove-Item -LiteralPath $out, $err -ErrorAction SilentlyContinue }
}

function Get-InstalledExtensions([string]$Code) {
    # publisher.name (lower case) -> version, from code --list-extensions --show-versions.
    $map = @{}
    foreach ($line in ((Invoke-CodeCli $Code '--list-extensions --show-versions' 60) -split "`r?`n")) {
        if ($line -match '^\s*([\w\-]+\.[\w\-]+)@(\S+)') { $map[$Matches[1].ToLower()] = $Matches[2] }
    }
    return $map
}

function Get-ContinueConfigText($Row, [int]$Context, [string]$PlanEffort, [string]$ActEffort, [bool]$Images = $false) {
    # Two entries for the same server: plan (more thinking) and act (less). Basalt takes reasoning_effort in the request
    # body (none, low ... max, as its --reasoning-effort); sampling is Qwen's for thinking mode.
    # maxTokens counts the thinking too, and tool calls can need ~128K (a truncated file edit is bad): 131072, at most
    # half a smaller context.
    # The IDE keeps only min(1000, maxTokens) of the context free for the answer, so a big cap costs it nothing; the CLI
    # budgets contextLength - maxTokens, which is why it stays under half.
    # A capabilities list is all Continue goes by, so image_input must be in it when the server reads images (its
    # /health "images"); without it Continue turns pictures off even though Basalt takes them.
    $base = "$(Get-BaseUrl $Row)/v1"
    $caps = if ($Images) { '[tool_use, image_input]' } else { '[tool_use]' }
    $maxOut = [Math]::Max(4096, [Math]::Min(131072, [int]($Context / 2)))
    $entry = {
        param($label, $effort)
        $lines = @(
            "  - name: Basalt $($Row.Model) - $label$(if ($effort) { " (thinking $effort)" })",
            "    provider: openai",
            "    model: $($Row.Model)",
            "    apiBase: $base",
            "    apiKey: basalt",
            "    roles: [chat, edit, apply, summarize]",
            "    capabilities: $caps",
            "    defaultCompletionOptions:",
            "      contextLength: $Context",
            "      maxTokens: $maxOut",
            "      temperature: 1.0",
            "      topP: 0.95",
            "      topK: 20")
        if ($effort) {
            $lines += @("    requestOptions:", "      extraBodyProperties:", "        reasoning_effort: $effort")
        }
        $lines -join "`n"
    }
    # Tab: the same server over chat, as Strata Launcher has it (useLegacyCompletionsEndpoint false), thinking off
    # through the chat template, and a modelTimeout that fits: Continue's 150 ms default stops a completion at 2.5 times
    # that, and a cold Tab request to a local server can take ~1 s. The temperature is Continue's own 0.01.
    $tab = @(
        "  - name: Basalt $($Row.Model) - autocomplete",
        "    provider: openai",
        "    model: $($Row.Model)",
        "    apiBase: $base",
        "    apiKey: basalt",
        "    roles: [autocomplete]",
        "    env:",
        "      useLegacyCompletionsEndpoint: false",
        "    autocompleteOptions:",
        "      modelTimeout: 1000",
        "    requestOptions:",
        "      extraBodyProperties:",
        "        chat_template_kwargs:",
        "          enable_thinking: false") -join "`n"
    @(
        '# Written by Basalt Launcher (Open VS Code) for the selected model; rewritten on every launch.',
        '# Your own config.yaml beside this folder is not touched. Pick "Basalt" in the configs dropdown.',
        'name: Basalt',
        'version: 1.0.0',
        'schema: v1',
        'models:',
        (& $entry 'plan' $PlanEffort),
        (& $entry 'act' $ActEffort),
        $tab
    ) -join "`n"
}

function Write-ContinueConfig($Row, [string]$Id, [int]$Context) {
    # basalt.yaml for the selected model in that extension's global folder, with the two thinking levels -> its path.
    $eff = { param($v) if ($ThinkingLevels -contains $v) { $v } else { '' } }
    $images = [bool]$script:health[$Row.Port].Images
    $text = Get-ContinueConfigText $Row $Context (& $eff ([string]$ui.PlanThinkingBox.SelectedItem)) (& $eff ([string]$ui.ThinkingBox.SelectedItem)) $images
    $cfg = Get-ContinueConfigPath $Id
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $cfg) | Out-Null
    [IO.File]::WriteAllText($cfg, $text + "`n", (New-Object Text.UTF8Encoding $false))
    return $cfg
}

function Get-ContinuousCli {
    $c = Get-Command continuous -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $p = Join-Path $env:APPDATA 'npm\continuous.cmd'
    if (Test-Path -LiteralPath $p) { return $p }
    return $null
}

function Start-ContinuousCli($Row) {
    $cli = Get-ContinuousCli
    if (-not $cli) { Set-Status 'The Continuous CLI is not installed: the Setup tab''s Continuous CLI step installs it.'; return }
    $folder = Clean-Path $ui.FolderBox.Text
    $raw = Get-RowContext $Row
    if ($raw -le 0) { Set-Status "Cannot tell $($Row.Model)'s context; the Continuous CLI was not opened."; return }
    $cfg = Write-ContinueConfig $Row $ContinuousIds[0] $raw
    $cmd = "& '$($cli -replace "'", "''")' --config '$($cfg -replace "'", "''")'"
    Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
        -ArgumentList "-NoExit -ExecutionPolicy Bypass -Command `"$($cmd -replace '"', '\"')`"" -WorkingDirectory $folder
    Set-Status ("Opened the Continuous CLI in $folder; {0} points at $($Row.Model) ({1:n0} tokens)." -f $cfg, $raw)
}

function Start-VsCode($Row) {
    $code = Get-CodeCommand
    if (-not $code) { Set-Status 'VS Code not found: install it (code.visualstudio.com), then try again.'; return }
    $folder = Clean-Path $ui.FolderBox.Text
    $raw = Get-RowContext $Row
    if ($raw -le 0) { Set-Status "Cannot tell $($Row.Model)'s context; VS Code was not opened."; return }
    # The extension: Continuous (b1tninja.continuous), from the VS Code Marketplace, which then keeps it up to date.
    # Upstream Continue (continue.continue) is left alone: Continuous's settings and commands are its own
    # (continuous.*), so the two do not clash. The fork's earlier IDs do clash with upstream, and Continuous
    # replaces them: the launcher offers to uninstall them, once per run.
    $id = $ContinuousIds[0]
    $exts = Get-InstalledExtensions $code
    $have = $exts[$id]
    if (-not $have) {
        Set-Status "Installing Continuous ($id) from the VS Code Marketplace..."
        $window.Dispatcher.Invoke([action]{}, [System.Windows.Threading.DispatcherPriority]::Background)   # show it first
        $out = Invoke-CodeCli $code "--install-extension $id"
        $exts = Get-InstalledExtensions $code
        $have = $exts[$id]
        if (-not $have) { [System.Windows.MessageBox]::Show("Continuous ($id) did not install from the VS Code Marketplace:`n`n$out", 'Basalt') | Out-Null; return }
    }
    $old = @($OldForkIds | Where-Object { $exts[$_] })
    if ($old -and -not $script:askedOldForks) {
        $script:askedOldForks = $true
        $q = "$($old -join ' and ') $(if ($old.Count -gt 1) { 'are' } else { 'is' }) installed: the fork's earlier extension, which Continuous replaces. Uninstall $(if ($old.Count -gt 1) { 'them' } else { 'it' }) from VS Code?`n`n" +
             'Your settings and ~/.continue are kept: Continuous copies them on its first start.'
        if ([System.Windows.MessageBox]::Show($q, 'Basalt', 'YesNo') -eq 'Yes') {
            foreach ($o in $old) { [void](Invoke-CodeCli $code "--uninstall-extension $o" 60) }
        }
    }
    $cfg = Write-ContinueConfig $Row $id $raw
    Start-Process -FilePath $code -ArgumentList (QPath $folder) -WindowStyle Hidden
    Set-Status ("Opened VS Code in $folder with Continuous $have; {0} points at $($Row.Model) ({1:n0} tokens)." -f $cfg, $raw)
}

function Show-YesNoCancel([string]$Text) { return [string][System.Windows.MessageBox]::Show($Text, 'Basalt', 'YesNoCancel') }

function Offer-ContinuousCliUpdate {
    # An old Continuous CLI can quit a few seconds after it starts (2.4.4 did, before 2.38), so when the newest release is
    # newer than the installed CLI, offer the update before opening it. -> $true when an update was started (nothing opens
    # now: the setup console installs it, and Open Continuous CLI works again after), $false to go on and open the CLI.
    $cli = Get-ContinuousCli
    $have = if ($cli) { Get-ContinuousCliVersion $cli }
    $rel = Get-ContinuousRelease
    if (-not ($have -and $rel.Version -and (Compare-Version $have $rel.Version) -lt 0)) { return $false }
    $q = "The Continuous CLI $have is installed and $($rel.Version) is out. Older versions can close right after they start.`n`nUpdate it now? (No opens $have anyway.)"
    switch (Show-YesNoCancel $q) {
        'Yes' { return (Install-ContinuousCli -Update) }
        'Cancel' { return $true }
        default { return $false }
    }
}

function Open-VsCode([switch]$Cli) {
    # Open VS Code, or with -Cli Open Continuous CLI: start the server if needed, then open it once the model has loaded.
    $row = Get-Selected
    if (-not $row) { return }
    $folder = Clean-Path $ui.FolderBox.Text
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { [System.Windows.MessageBox]::Show('Choose a project folder.', 'Basalt') | Out-Null; return }
    if ($Cli -and -not (Get-ContinuousCli)) { Set-Status 'The Continuous CLI is not installed: the Setup tab''s Continuous CLI step installs it.'; return }
    if ($Cli -and (Offer-ContinuousCliUpdate)) { return }
    if (Test-RowReady $row) { if ($Cli) { Start-ContinuousCli $row } else { Start-VsCode $row }; return }
    if (-not (Start-Server $row)) { return }
    $script:openPending = @{ Row = $row; T0 = Get-Date; Target = $(if ($Cli) { 'cli' } else { 'vscode' }) }
    Set-Status "$(if ($Cli) { 'The Continuous CLI' } else { 'VS Code' }) opens once $($row.Model) has loaded..."
}

function Read-NewText($State, [string]$Key) {
    $path = $State["$Key.File"]
    if (-not (Test-Path -LiteralPath $path)) { return '' }
    $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
    try {
        if ($fs.Length -le $State["$Key.Pos"]) { return '' }
        $null = $fs.Seek($State["$Key.Pos"], 'Begin')
        $buf = [byte[]]::new($fs.Length - $State["$Key.Pos"])
        $n = $fs.Read($buf, 0, $buf.Length)
        $State["$Key.Pos"] += $n
        $chars = [char[]]::new($n + 1)
        $c = $State["$Key.Dec"].GetChars($buf, 0, $n, $chars, 0)
        return [string]::new($chars, 0, $c)
    } finally { $fs.Dispose() }
}

function Flush-BenchOutput {
    foreach ($key in @('out', 'err')) {
        $text = Read-NewText $script:job $key
        if ($text) {
            $ui.BenchOut.AppendText(($text -replace "`r?`n", "`r`n"))
            $ui.BenchOut.ScrollToEnd()
        }
    }
}

function Set-BenchBusy([bool]$Busy) {
    $ui.BenchBtn.IsEnabled = -not $Busy
    $ui.CancelBtn.IsEnabled = $Busy
    if (-not $Busy) { $ui.BenchState.Text = '' }
}

function Get-ContinuousRelease {
    # The newest Continuous release on GitHub: at most every 15 minutes, or when "Check again" clears the cache.
    # -> @{ Version (e.g. 2.4.4, from the v2.4.4-vscode tag); CliUrl (its continuous-cli-*.tgz, or ''); Error }
    $c = $script:relInfo
    if ($c -and ((Get-Date) - $c.At).TotalMinutes -lt 15) { return $c }
    $r = @{ At = Get-Date; Version = ''; CliUrl = ''; Error = '' }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $j = Invoke-RestMethod -UseBasicParsing -TimeoutSec 10 "https://api.github.com/repos/$ContinuousRepo/releases/latest"
        if ($j.tag_name -match '^v(\d+(\.\d+)+)') { $r.Version = $Matches[1] }
        $asset = @($j.assets | Where-Object { $_.name -match '^continuous-cli-.+\.tgz$' }) | Select-Object -First 1
        if ($asset) { $r.CliUrl = $asset.browser_download_url }
    } catch { $r.Error = $_.Exception.Message }
    $script:relInfo = $r
    return $r
}

function Get-ContinuousCliVersion([string]$Cli) {
    # continuous --version prints the bare version (2.4.4); '' when it does not run.
    $v = (& $Cli --version 2>$null | Select-Object -First 1)
    if ("$v" -match '(\d+(\.\d+)+)') { return $Matches[1] }
    return ''
}

function Compare-Version([string]$A, [string]$B) {
    # -1, 0 or 1, comparing dotted numbers (2.4.10 is newer than 2.4.9).
    $x = @($A -split '\.' | ForEach-Object { [int]$_ }); $y = @($B -split '\.' | ForEach-Object { [int]$_ })
    for ($i = 0; $i -lt [Math]::Max($x.Count, $y.Count); $i++) {
        $p = if ($i -lt $x.Count) { $x[$i] } else { 0 }; $q = if ($i -lt $y.Count) { $y[$i] } else { 0 }
        if ($p -ne $q) { return [Math]::Sign($p - $q) }
    }
    return 0
}

function Get-SetupDoneFile([string]$Key) { Join-Path $TempDir "setup-$Key.done" }

function Test-SetupRunning([string]$Key) {
    # Its window is open and it has not written its done marker (the window stays open afterwards).
    $p = $script:setupProcs[$Key]
    return ($p -and -not $p.HasExited -and -not (Test-Path -LiteralPath (Get-SetupDoneFile $Key)))
}

function Start-SetupConsole([string]$Key, [string]$Title, [string]$Body) {
    # A visible PowerShell window that shows each command, runs it, and stays open with the result.
    if (-not (Test-Path -LiteralPath $TempDir)) { New-Item -ItemType Directory -Path $TempDir | Out-Null }
    $file = Join-Path $TempDir "setup-$Key.ps1"
    $done = Get-SetupDoneFile $Key
    Remove-Item -LiteralPath $done -ErrorAction SilentlyContinue
    $transcript = Join-Path $TempDir "setup-$Key.log"
    $text = "`$Host.UI.RawUI.WindowTitle = '$($Title -replace "'", "''")'`r`n`$ErrorActionPreference = 'Continue'`r`n" +
        "try { Start-Transcript -LiteralPath '$($transcript -replace "'", "''")' -Force | Out-Null } catch {}`r`n" +
        "function Update-EnvPath { `$m = [Environment]::GetEnvironmentVariable('Path', 'Machine'); `$u = [Environment]::GetEnvironmentVariable('Path', 'User'); `$env:Path = (@(`$m, `$u) | Where-Object { `$_ }) -join ';' }`r`n" +
        ($SetupConsoleHelpers -join "`r`n") + "`r`n" +
        # the done marker is written whatever happens, so the tab never waits on a step that failed:
        # "ok" or "failed: <reason>", which the tab shows in its status line
        "`$stepResult = 'ok'`r`ntry {`r`n" + $Body + "`r`n    if (`$LASTEXITCODE) { throw ""exit code `$LASTEXITCODE"" }`r`n} catch {`r`n    `$stepResult = 'failed: ' + `$_.Exception.Message`r`n" +
        "    Write-Host ''`r`n    Write-Host `$stepResult -ForegroundColor Red`r`n} finally {`r`n" +
        "    Set-Content -LiteralPath '$($done -replace "'", "''")' -Value `$stepResult`r`n    try { Stop-Transcript | Out-Null } catch {}`r`n}`r`n" +
        "Write-Host ''`r`nWrite-Host `$(if (`$stepResult -eq 'ok') { 'Done. This window can be closed; the Setup tab checks again by itself.' } else { 'This step failed (above). The window can be closed; the Setup tab offers it again.' }) -ForegroundColor `$(if (`$stepResult -eq 'ok') { 'Green' } else { 'Yellow' })`r`n"
    [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding $true))   # with a BOM: Windows PowerShell reads it as UTF-8
    $script:setupProcs[$Key] = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
        -ArgumentList "-NoProfile -NoExit -ExecutionPolicy Bypass -File $(QPath $file)" -PassThru
    Show-SetupSteps
}

function Confirm-Setup([string]$Text) { return ([System.Windows.MessageBox]::Show($Text, 'Basalt setup', 'OKCancel') -eq 'OK') }

function Show-SetupSteps {
    $panel = $ui.SetupSteps
    $panel.Children.Clear()
    $marks = @{ ok = @([char]0x2713, '#FF2E7D32'); warn = @('!', '#FFE65100'); bad = @([char]0x2717, '#FFC62828')
                todo = @([char]0x2022, '#FF1565C0'); wait = @([char]0x2022, '#FF9E9E9E'); running = @([char]0x2026, '#FF1565C0') }
    $todo = $null
    foreach ($st in (Get-SetupSteps)) {
        if (-not $todo -and $st.State -in 'todo', 'bad') { $todo = $st }
        $g = New-Object System.Windows.Controls.Grid
        $g.Margin = '0,0,0,10'
        foreach ($w in @(26, 200)) { $c = New-Object System.Windows.Controls.ColumnDefinition; $c.Width = $w; $g.ColumnDefinitions.Add($c) }
        $c = New-Object System.Windows.Controls.ColumnDefinition; $c.Width = [System.Windows.GridLength]::new(1, 'Star'); $g.ColumnDefinitions.Add($c)
        $c = New-Object System.Windows.Controls.ColumnDefinition; $c.Width = [System.Windows.GridLength]::Auto; $g.ColumnDefinitions.Add($c)
        $m = New-Object System.Windows.Controls.TextBlock
        $m.Text = $marks[$st.State][0]; $m.Foreground = $marks[$st.State][1]; $m.FontWeight = 'Bold'; $m.FontSize = 16; $m.VerticalAlignment = 'Top'
        $n = New-Object System.Windows.Controls.TextBlock
        $n.Text = $st.Name; $n.FontWeight = 'SemiBold'; $n.VerticalAlignment = 'Top'; $n.Margin = '0,2,0,0'
        [System.Windows.Controls.Grid]::SetColumn($n, 1)
        $d = New-Object System.Windows.Controls.TextBlock
        $d.Text = $st.Detail; $d.TextWrapping = 'Wrap'; $d.Margin = '0,2,12,0'; $d.Foreground = '#FF444444'
        [System.Windows.Controls.Grid]::SetColumn($d, 2)
        $bp = New-Object System.Windows.Controls.StackPanel
        $bp.Orientation = 'Horizontal'; $bp.VerticalAlignment = 'Top'
        [System.Windows.Controls.Grid]::SetColumn($bp, 3)
        foreach ($label in @($st.Action, $st.Action2)) {
            if (-not $label) { continue }
            $b = New-Object System.Windows.Controls.Button
            $b.Content = $label; $b.Tag = "$($st.Key)|$label"; $b.IsEnabled = $st.State -ne 'running'
            [System.Windows.Automation.AutomationProperties]::SetName($b, $label)
            $b.Add_Click({ param($s, $e) $k, $l = ([string]$s.Tag).Split('|', 2); Invoke-SetupAction $k $l })
            [void]$bp.Children.Add($b)
        }
        foreach ($x in @($m, $n, $d, $bp)) { [void]$g.Children.Add($x) }
        [void]$panel.Children.Add($g)
    }
    $ui.SetupNote.Text = if ($todo) { "Next: $($todo.Name)." } else { 'Everything is in place. Start a model on the Launch tab.' }
}

function Get-NodeSetup([string]$Winget) {
    # What an npm step installs first when Node.js is missing -> @{ How (for its question); Body (console script text) }.
    # $Winget: Invoke-SetupAction's winget command text.
    $node = Get-Command node -ErrorAction SilentlyContinue
    $haveWinget = [bool](Get-Command winget -ErrorAction SilentlyContinue)
    $how = if ($node) { '' } elseif ($haveWinget) { 'Node.js LTS (winget, OpenJS.NodeJS.LTS) and ' }
        else { "Node.js LTS (the portable zip from nodejs.org, into $env:LOCALAPPDATA\Programs\nodejs and onto your PATH) and " }
    $body = ''
    if (-not $node -and $haveWinget) { $body += "Write-Host '> $Winget OpenJS.NodeJS.LTS'`r`n$Winget OpenJS.NodeJS.LTS`r`nUpdate-EnvPath`r`n" }
    elseif (-not $node) {
        $body += (@(
            '# the newest LTS release, as nodejs.org lists it'
            '# into a variable first: piped straight on, Windows PowerShell passes the whole JSON array as one object'
            '$releases = Invoke-RestMethod -UseBasicParsing https://nodejs.org/dist/index.json'
            '$v = ($releases | Where-Object { $_.lts } | Select-Object -First 1).version'
            'if ($v -notmatch ''^v\d+\.\d+\.\d+$'') { throw "Unexpected Node.js version from nodejs.org: $v" }'
            'Write-Host "Node.js $v (LTS)"'
            '$base = Join-Path $env:LOCALAPPDATA ''Programs'''
            'Get-Zip "https://nodejs.org/dist/$v/node-$v-win-x64.zip" (Join-Path $base ''nodejs-unpack'')'
            'Remove-Item -LiteralPath (Join-Path $base ''nodejs'') -Recurse -Force -ErrorAction SilentlyContinue'
            'Move-Item -LiteralPath (Join-Path $base "nodejs-unpack\node-$v-win-x64") -Destination (Join-Path $base ''nodejs'')'
            'Remove-Item -LiteralPath (Join-Path $base ''nodejs-unpack'') -Recurse -Force'
            'Add-UserPath (Join-Path $base ''nodejs'')'
            'Add-UserPath (Join-Path $env:APPDATA ''npm'')   # where npm install -g puts continuous'
            'node --version'
        ) -join "`r`n") + "`r`n"
    }
    return @{ How = $how; Body = $body }
}

function Get-PciLink([string]$InstanceId) {
    $keys = 'DEVPKEY_PciDevice_CurrentLinkSpeed', 'DEVPKEY_PciDevice_CurrentLinkWidth', 'DEVPKEY_PciDevice_MaxLinkSpeed',
        'DEVPKEY_PciDevice_MaxLinkWidth', 'DEVPKEY_Device_LocationPaths'
    $p = @{}
    foreach ($v in @(Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName $keys -ErrorAction SilentlyContinue)) { $p[$v.KeyName] = $v.Data }
    $num = { param($x) if ($null -ne $x -and "$x" -match '^\d+$') { [int]$x } else { 0 } }
    [pscustomobject]@{
        Gen      = & $num $p['DEVPKEY_PciDevice_CurrentLinkSpeed']   # 1..5 = PCIe 1.0..5.0
        Width    = & $num $p['DEVPKEY_PciDevice_CurrentLinkWidth']
        MaxGen   = & $num $p['DEVPKEY_PciDevice_MaxLinkSpeed']
        MaxWidth = & $num $p['DEVPKEY_PciDevice_MaxLinkWidth']
        Location = [string](@($p['DEVPKEY_Device_LocationPaths']) | Select-Object -First 1)
    }
}

function Get-RamRating([string]$Part) {
    # The speed in a DDR5 part number (F5-6000J2836F48G, CMK64GX5M2B6000C30): what EXPO/XMP runs it at. 0 = none found.
    if ($Part -match '(?<!\d)(4800|5200|5600|6000|6200|6400|6600|6800|7000|7200|7600|8000|8200|8400)(?!\d)') { return [int]$Matches[1] }
    return 0
}

function Get-PcFacts([string[]]$ModelDrives) {
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $sticks = @(Get-CimInstance Win32_PhysicalMemory | ForEach-Object {
        [pscustomobject]@{ Slot = (@($_.BankLabel, $_.DeviceLocator) | Where-Object { $_ }) -join ' '; GB = [math]::Round($_.Capacity / 1GB)
            Part = ([string]$_.PartNumber).Trim(); Jedec = [int]$_.Speed; Running = [int]$_.ConfiguredClockSpeed } })
    $gpus = @(Get-PnpDevice -Class Display -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -like 'PCI\*' -and $_.FriendlyName -notmatch '\(TM\) Graphics$|Basic Display' } | ForEach-Object {
            $l = Get-PciLink $_.InstanceId
            [pscustomobject]@{ Name = $_.FriendlyName; Gen = $l.Gen; Width = $l.Width; MaxGen = $l.MaxGen; MaxWidth = $l.MaxWidth; Location = $l.Location } })
    # each NVMe controller with its disk (the disk's \\?\ path is its PnP instance id with # for \), volumes and free space
    $disks = @(Get-Disk -ErrorAction SilentlyContinue)
    $drives = @(Get-PnpDevice -Class SCSIAdapter -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'PCI\*' } | ForEach-Object {
        $kids = @((Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName DEVPKEY_Device_Children -ErrorAction SilentlyContinue).Data)
        $disk = $disks | Where-Object { $p = ($_.Path -replace '^\\\\\?\\', '' -replace '#\{.*$', '' -replace '#', '\'); $kids -contains $p } | Select-Object -First 1
        if (-not $disk) { return }
        $l = Get-PciLink $_.InstanceId
        $letters = @($disk | Get-Partition -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter } | ForEach-Object { [string]$_.DriveLetter })
        $free = @($letters | ForEach-Object { [pscustomobject]@{ Letter = $_; FreeGB = (Get-FreeGB "$($_):\"); Models = ($ModelDrives -contains $_) } })
        [pscustomobject]@{ Name = $disk.FriendlyName; SizeGB = [math]::Round($disk.Size / 1GB); Gen = $l.Gen; Width = $l.Width
            MaxGen = $l.MaxGen; MaxWidth = $l.MaxWidth; Location = $l.Location; Letters = $letters; Free = $free
            Models = [bool](@($letters | Where-Object { $ModelDrives -contains $_ }).Count) } })
    # the commit limit (RAM + page file) caps what an engine may hold in RAM, however much RAM is free
    $cs = Get-CimInstance Win32_ComputerSystem
    $pages = @(Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue | ForEach-Object {
        [pscustomobject]@{ Path = [string]$_.Name; GB = [math]::Round($_.AllocatedBaseSize / 1024) } })
    [pscustomobject]@{
        Cpu = $cpu.Name.Trim(); Cores = [int]$cpu.NumberOfCores; Threads = [int]$cpu.NumberOfLogicalProcessors
        L3MB = [math]::Round($cpu.L3CacheSize / 1024)
        RamGB = [math]::Round($cs.TotalPhysicalMemory / 1GB)
        CommitGB = [math]::Round((Get-CimInstance Win32_OperatingSystem).TotalVirtualMemorySize / 1MB)
        PageFiles = $pages; PageAuto = [bool]$cs.AutomaticManagedPagefile
        Sticks = $sticks; Gpus = $gpus; Drives = $drives
    }
}

function Get-PcWarnings($Facts) {
    # -> what holds Basalt back on this PC, most important first; each line says what to do about it.
    $out = @()
    $sticks = @($Facts.Sticks)
    if ($sticks.Count) {
        $run = ($sticks | Measure-Object Running -Minimum).Minimum
        $jedec = ($sticks | Measure-Object Jedec -Maximum).Maximum
        $label = (@($sticks | ForEach-Object { Get-RamRating $_.Part }) | Measure-Object -Maximum).Maximum
        if ($label -gt 0 -and $run -gt 0 -and $run -lt $label - 200) {
            $out += "RAM runs at $run MT/s; its part number is rated $label. Turn on EXPO (AMD) or XMP (Intel) in the BIOS: generating text reads the experts from RAM, so its speed is Basalt's speed." +
                $(if ($sticks.Count -ge 4) { ' With four sticks the rated speed may not be stable: test it (memtest86+, TestMem5) and settle for a step lower if it fails.' } else { '' })
        } elseif ($jedec -gt 0 -and $run -gt 0 -and $run -lt $jedec - 200) {
            $out += "RAM runs at $run MT/s, below its standard $jedec MT/s: check the memory settings in the BIOS."
        }
        if ($sticks.Count -eq 1) { $out += 'One RAM stick: a single memory channel, half the bandwidth of two sticks.' }
        if ($sticks.Count -ge 4 -and ($sticks | Measure-Object GB -Minimum).Minimum -ge 32 -and $run -ge 5600) {
            $out += "Four $(($sticks | Measure-Object GB -Minimum).Minimum) GB sticks at $run MT/s: more than most boards and memory controllers hold stably. Test it before trusting it with downloads and model files."
        }
    }
    if ($Facts.CommitGB -gt 0 -and $Facts.RamGB -gt 0 -and $Facts.CommitGB -lt $Facts.RamGB * 1.5) {
        # measured: 94 GB of RAM with a 22 GB page file capped a model's RAM budget at 56 GiB with 20 GB of RAM still free
        $pf = @($Facts.PageFiles | ForEach-Object { "$($_.GB) GB on $($_.Path.Substring(0, 2))" }) -join ', '
        $out += "Windows can commit only $($Facts.CommitGB) GB (RAM + page file: $(if ($pf) { $pf } else { 'none' })$(if ($Facts.PageAuto) { ', system managed' })). Basalt keeps experts in RAM only as far as the commit limit allows, so models bigger than RAM read more from the drive, and a model that fills RAM can end without a message when it runs out. Set a fixed page file of at least $([math]::Ceiling($Facts.RamGB / 2 / 16) * 16) GB, best on a drive the models are not on (System Properties, Advanced, Performance, Virtual memory), and restart."
    }
    foreach ($g in @($Facts.Gpus)) {
        if ($g.MaxWidth -gt 0 -and $g.Width -gt 0 -and $g.Width -lt $g.MaxWidth) {
            # an NVMe drive on the GPU's root port group takes its lanes (an M.2 slot that shares them)
            $root = if ($g.Location -match '^(PCIROOT\(\w+\)#PCI\(\w\w)') { $Matches[1] }
            $near = @($Facts.Drives | Where-Object { $root -and $_.Location -like "$root*" } |
                ForEach-Object { $_.Name + $(if ($_.Letters) { ' (' + (($_.Letters | ForEach-Object { "$($_):" }) -join ', ') + ')' }) })
            $out += "$($g.Name) runs at PCIe x$($g.Width) of x$($g.MaxWidth): prompts stream model weights over this link, so they read at about half the speed." +
                $(if ($near.Count -eq 1) { " $($near[0]) is connected to the same CPU lanes: its M.2 slot takes lanes from the graphics card slot. Moving it to an M.2 slot on the chipset (see the board's manual) gives the card x$($g.MaxWidth)." }
                  elseif ($near) { " These drives are connected to the same CPU lanes: $($near -join '; '). One of them is in an M.2 slot that takes lanes from the graphics card slot; the board's manual says which. Moving it to an M.2 slot on the chipset gives the card x$($g.MaxWidth)." }
                  else { ' An M.2 slot or a second x16 slot that shares the graphics card slot''s lanes (see the board''s manual) is the usual cause.' })
        }
        if ($g.MaxGen -gt 0 -and $g.Gen -gt 0 -and $g.Gen -lt $g.MaxGen) {
            $out += "$($g.Name) links at PCIe $($g.Gen).0, below its $($g.MaxGen).0. Some cards slow the link when idle (check again with a model loaded); otherwise set the slot to Auto or Gen$($g.MaxGen) in the BIOS."
        }
    }
    foreach ($d in @($Facts.Drives | Where-Object { $_.Models })) {
        $gbps = $d.Width * $(switch ($d.Gen) { 3 { 1 } 4 { 2 } 5 { 4 } default { 0.5 } })
        if ($d.Gen -gt 0 -and $gbps -lt 7) {
            $out += "The models are on $($d.Name), linked at PCIe $($d.Gen).0 x$($d.Width) (about $gbps GB/s): the experts that do not fit in RAM are read from it while Basalt answers."
        }
        foreach ($f in @($d.Free | Where-Object { $_.Models -and $null -ne $_.FreeGB -and $_.FreeGB -lt 30 })) {
            $out += "$($f.Letter): has $($f.FreeGB) GB free, where the models are: too little for another model."
        }
    }
    return $out
}

function Get-PcSummary($Facts) {
    # One line for a benchmark's record: RAM, the GPU's link and the models' drive.
    $parts = @()
    $sticks = @($Facts.Sticks)
    if ($sticks.Count) { $parts += "RAM $($sticks.Count)x$(($sticks | Measure-Object GB -Maximum).Maximum) GB @ $(($sticks | Measure-Object Running -Minimum).Minimum)" }
    foreach ($g in @($Facts.Gpus)) { if ($g.Gen) { $parts += "GPU PCIe $($g.Gen).0 x$($g.Width)$(if ($g.MaxWidth -gt $g.Width) { "/$($g.MaxWidth)" })" } }
    $m = @($Facts.Drives | Where-Object { $_.Models }) | Select-Object -First 1
    if ($m) { $parts += "models on $($m.Name) ($($m.Gen).0 x$($m.Width))" }
    return $parts -join ', '
}

function Format-PcFacts($Facts) {
    $l = @()
    $l += "CPU    $($Facts.Cpu)    $($Facts.Cores) cores / $($Facts.Threads) threads    L3 $($Facts.L3MB) MB"
    $l += "RAM    $($Facts.RamGB) GB usable"
    if ($Facts.CommitGB) {
        $pf = @($Facts.PageFiles | ForEach-Object { "$($_.Path) $($_.GB) GB" }) -join ', '
        $l += "       commit limit $($Facts.CommitGB) GB (RAM + page file: $(if ($pf) { $pf } else { 'none' })$(if ($Facts.PageAuto) { ', system managed' } else { ', fixed' }))"
    }
    foreach ($s in @($Facts.Sticks)) {
        $rated = Get-RamRating $s.Part
        $l += '       {0,-24} {1,3} GB  {2,-22} runs {3} MT/s  (standard {4}{5})' -f $s.Slot, $s.GB, $s.Part, $s.Running, $s.Jedec, $(if ($rated) { ", rated $rated" } else { '' })
    }
    foreach ($g in @($Facts.Gpus)) {
        $l += "GPU    $($g.Name)    PCIe $($g.Gen).0 x$($g.Width)  (max $($g.MaxGen).0 x$($g.MaxWidth))    $($g.Location)"
    }
    foreach ($d in @($Facts.Drives)) {
        $free = (@($d.Free | ForEach-Object { "$($_.Letter): $($_.FreeGB) GB free" })) -join ', '
        $l += 'NVMe   {0}  {1:n0} GB    PCIe {2}.0 x{3}  (max {4}.0 x{5})    {6}{7}    {8}' -f $d.Name, $d.SizeGB, $d.Gen, $d.Width, $d.MaxGen, $d.MaxWidth,
            $free, $(if ($d.Models) { '    <- models' } else { '' }), $d.Location
    }
    return $l
}

function Get-PcShort($Facts) {
    # The Results column: RAM sticks and speed, the GPU's PCIe link (2x48@6000, 5.0 x8/16).
    $sticks = @($Facts.Sticks)
    $parts = @()
    if ($sticks.Count) { $parts += "$($sticks.Count)x$(($sticks | Measure-Object GB -Maximum).Maximum)@$(($sticks | Measure-Object Running -Minimum).Minimum)" }
    $g = @($Facts.Gpus) | Select-Object -First 1
    if ($g -and $g.Gen) { $parts += "$($g.Gen).0 x$($g.Width)$(if ($g.MaxWidth -gt $g.Width) { "/$($g.MaxWidth)" })" }
    return $parts -join ', '
}

function Save-BenchPc([string]$Dir, $Facts) {
    # launcher-pc.json beside basalt-bench's results.json: no serial numbers or user paths, only parts and links.
    $doc = [ordered]@{ schema = 1; tool = 'basalt-launcher'; version = $AppVersion; summary = (Get-PcSummary $Facts); short = (Get-PcShort $Facts)
        warnings = @(Get-PcWarnings $Facts); pc = $Facts }
    try { [IO.File]::WriteAllText((Join-Path $Dir 'launcher-pc.json'), ($doc | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false)) } catch {}
}

function Read-BenchPc([string]$Dir, $Json) {
    # -> @{ Short; Summary } for a results folder: launcher-pc.json when the launcher ran it, else what basalt-bench
    # recorded itself (the GPU's link read near idle after the run, and the RAM size).
    $file = Join-Path $Dir 'launcher-pc.json'
    if (Test-Path -LiteralPath $file) {
        try { $p = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json; return [pscustomobject]@{ Short = $p.short; Summary = $p.summary } } catch {}
    }
    $m = $Json.machine
    $pcie = @($m.gpu_detail | ForEach-Object { $_.pcie } | Where-Object { $_ }) | Select-Object -First 1
    if (-not $pcie -and -not $m.ram_gib) { return [pscustomobject]@{ Short = '-'; Summary = '' } }
    $short = (@($(if ($m.ram_gib) { "$([math]::Round([double]$m.ram_gib)) GiB" }), $(if ($pcie) { "$pcie (idle)" })) | Where-Object { $_ }) -join ', '
    return [pscustomobject]@{ Short = $short; Summary = "$short (recorded by basalt-bench; RAM speed not recorded)" }
}

function Show-PcFacts {
    $window.Cursor = [System.Windows.Input.Cursors]::Wait
    try { $script:pcFacts = Get-PcFacts (Get-ModelDrives) } finally { $window.Cursor = $null }
    $warn = @(Get-PcWarnings $script:pcFacts)
    $ui.PcWarnings.Text = if ($warn) { ($warn | ForEach-Object { "- $_" }) -join "`n" } else { 'Nothing found that holds Basalt back: RAM at its rated speed, the GPU at its full PCIe link.' }
    $ui.PcWarnings.Foreground = if ($warn) { [System.Windows.Media.Brushes]::DarkRed } else { [System.Windows.Media.Brushes]::DarkGreen }
    $ui.PcFacts.Text = (Format-PcFacts $script:pcFacts) -join "`r`n"
}



# ------------------------------------------------------------------------------------ the Basalt folder
# One folder holds everything: the release folders (basalt-v<version>-windows-x64, each with its own .venv), the model
# configs (basalt-*.json, Basalt's own config file with one model each), logs\ (each server's console output) and
# bench\results\. A new release goes beside the old one, so the configs, logs and results stay where they are.
function Get-Root { Clean-Path $ui.RootBox.Text }

function Get-BasaltReg([string]$Name) { try { [string](Get-ItemProperty -Path $RegKey -Name $Name -ErrorAction Stop).$Name } catch { '' } }
function Set-BasaltReg([string]$Name, [string]$Value) {
    if (-not (Test-Path $RegKey)) { New-Item -Path $RegKey -Force | Out-Null }
    Set-ItemProperty -Path $RegKey -Name $Name -Value $Value
}

function Get-MainEngine([string]$Root, $Release, [string]$ModelFile) {
    # Qwen4 releases started with Basalt 0.7.0: an older release (0.6.2) needs a source build of Basalt's main branch, kept in a
    # basalt-main-* folder of the Basalt folder, with the newest release's .venv for its Python server and
    # the CUDA Toolkit's runtime (the build links against it) -> an engine like Get-Engine's, or $null.
    if (-not $Release -or $ModelFile -notmatch 'Qwen4' -or [version]$Release.Version -ge [version]'0.7.0') { return $null }
    $d = Get-ChildItem -LiteralPath $Root -Directory -Filter 'basalt-main*' -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'bin\basalt.exe') } |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $d) { return $null }
    $tk = Get-ChildItem 'C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA' -Directory -Filter 'v13*' -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'bin\x64' } |
        Where-Object { Test-Path -LiteralPath (Join-Path $_ 'cudart64_13.dll') } | Select-Object -First 1
    if (-not $tk) { return $null }
    [pscustomobject]@{
        Dir = $d.FullName; Version = 'main'
        Exe = Join-Path $d.FullName 'bin\basalt.exe'; Bench = Join-Path $d.FullName 'bin\basalt-bench.exe'
        Python = $Release.Python; Cuda = $tk
        PathExtra = Split-Path -Parent $Release.Python   # the release's .venv, so basalt.exe finds its Python server
    }
}

function Get-Engine([string]$Root = (Get-Root), [string]$ModelFile = '') {
    # The newest installed release in the Basalt folder -> @{ Dir; Version; Exe; Bench; Python; Cuda }, or $null.
    # With the model file of a Qwen4 config and a release older than 0.7.0: the build in a basalt-main-* folder, when there is one.
    $e = Get-ReleaseEngine $Root
    if ($ModelFile) { $m = Get-MainEngine $Root $e $ModelFile; if ($m) { return $m } }
    return $e
}

function Get-ReleaseEngine([string]$Root) {
    if (-not $Root -or -not (Test-Path -LiteralPath $Root)) { return $null }
    $dirs = @(Get-ChildItem -LiteralPath $Root -Directory -Filter 'basalt-v*-windows-x64' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^basalt-v(\d+(\.\d+)+)-windows-x64$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\basalt.exe')) } |
        Sort-Object { [version]($_.Name -replace '^basalt-v|-windows-x64$', '') } -Descending)
    if (-not $dirs) { return $null }
    $d = $dirs[0].FullName
    [pscustomobject]@{
        Dir = $d; Version = ($dirs[0].Name -replace '^basalt-v|-windows-x64$', '')
        Exe = Join-Path $d 'bin\basalt.exe'; Bench = Join-Path $d 'bin\basalt-bench.exe'
        Python = Join-Path $d '.venv\Scripts\python.exe'
        Cuda = Join-Path $d '.venv\Lib\site-packages\nvidia\cu13\bin\x86_64'
    }
}

function Test-EngineReady($Engine) {
    # basalt.exe runs its Python server from the .venv beside it, and needs the CUDA 13 runtime from it on PATH.
    return ($Engine -and (Test-Path -LiteralPath $Engine.Python) -and (Test-Path -LiteralPath (Join-Path $Engine.Cuda 'cudart64_13.dll')))
}

function Find-BasaltHome([string[]]$Candidates = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction SilentlyContinue |
        Sort-Object DeviceID | ForEach-Object { "$($_.DeviceID)\Basalt" })) {
    # An install already on some drive (<drive>:\Basalt with a release in it) beats a suggestion: no value stored yet
    # (a first launch of this GUI on a PC that already runs Basalt) must not start a second Basalt folder.
    # -> the first candidate folder that holds a release, or $null.
    return @($Candidates | Where-Object { Get-Engine $_ }) | Select-Object -First 1
}

function Get-ModelFolder {
    $m = Clean-Path $ui.ModelBox.Text
    if ($m) { return $m }
    return Join-Path (Get-Root) 'models'
}

function Get-ModelDrives {
    # The drive letters Basalt reads models from: every config's model file and the model files folder.
    $paths = @(Get-ModelFolder) + @($script:configs | ForEach-Object { $_.ModelFile })
    @($paths | Where-Object { $_ -match '^[A-Za-z]:' } | ForEach-Object { $_.Substring(0, 1).ToUpper() } | Sort-Object -Unique)
}

function Get-ConfigModel($Cfg) { @($Cfg.models)[0] }

function Get-CfgValue($Cfg, [string]$Key) {
    # A setting as Basalt reads it: the model entry's, else the engine section's (both use the flag names).
    $m = Get-ConfigModel $Cfg
    if ($m -and $null -ne $m.$Key) { return $m.$Key }
    if ($Cfg.engine -and $null -ne $Cfg.engine.$Key) { return $Cfg.engine.$Key }
    return $null
}

function Resolve-ModelPath([string]$ConfigPath, [string]$Model) {
    # Basalt reads a relative model path against the config file's folder.
    if (-not $Model) { return '' }
    $p = $Model -replace '/', '\'
    if ([IO.Path]::IsPathRooted($p)) { return $p }
    return [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $ConfigPath) $p))
}

function Read-Configs {
    $root = Get-Root
    $keep = @(Get-SelectedConfigs | ForEach-Object { $_.Path })
    if (-not $keep -and $settings.LastConfig) { $keep = @($settings.LastConfig) }
    $script:configs.Clear()
    if (-not $root -or -not (Test-Path -LiteralPath $root)) { Set-Status "No Basalt folder yet: the Setup tab installs Basalt."; return }
    foreach ($f in (Get-ChildItem -LiteralPath $root -Filter 'basalt-*.json' -File | Sort-Object LastWriteTime -Descending)) {
        try { $cfg = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { continue }
        $m = Get-ConfigModel $cfg
        if ($cfg.version -ne 2 -or -not $m -or -not $m.model) { continue }
        $file = Resolve-ModelPath $f.FullName ([string]$m.model)
        $ctx = Get-CfgValue $cfg 'max-context'
        $kv = Get-CfgValue $cfg 'kv'
        $size = if ($file -and (Test-Path -LiteralPath $file)) { '{0:n1}' -f ((Get-Item -LiteralPath $file).Length / 1e9) } else { 'missing' }
        $row = [pscustomobject]@{
            File      = $f.Name
            Path      = $f.FullName
            Model     = if ($m.alias) { [string]$m.alias } else { [IO.Path]::GetFileNameWithoutExtension($file) }
            Quant     = [IO.Path]::GetFileName($file)
            ModelFile = $file
            Disk      = $size
            Context   = Format-Tokens $(if ($ctx) { $ctx } else { 8192 })
            Kv        = if ($kv) { [string]$kv } else { '-' }
            Port      = if ($cfg.server -and $cfg.server.port) { [int]$cfg.server.port } else { 8080 }
            Log       = Join-Path $root "logs\$($f.BaseName).log"
            Status    = '...'
            Cfg       = $cfg
        }
        $script:configs.Add($row)
    }
    foreach ($row in $script:configs) { if ($keep -contains $row.Path) { [void]$ui.ConfigList.SelectedItems.Add($row) } }
    if ($ui.ConfigList.SelectedItems.Count -eq 0 -and $script:configs.Count -gt 0) { $ui.ConfigList.SelectedIndex = 0 }
    $e = Get-Engine $root
    Set-Status $(if (-not $e) { "No Basalt in $root yet: the Setup tab installs it." }
        elseif ($script:configs.Count -eq 0) { "Basalt $($e.Version) in $root, no model yet: the Setup tab's model step downloads one." }
        else { "Basalt $($e.Version), $($script:configs.Count) model config(s) in $root" })
}

# ------------------------------------------------------------------------------------ launch overrides
function Get-CtxOverride {
    $t = $ui.CtxBox.Text.Trim()
    if (-not $t -or $t -like '(config)*') { return 0 }
    # a number, optionally followed by a note ("131072  (128K)"); "12k" is refused rather than read as 12
    $m = [regex]::Match($t, '^(\d+)(\s|$)')
    if (-not $m.Success) { throw "Max context must be a number of tokens: $t" }
    return [int64]$m.Groups[1].Value
}

function Get-OverriddenConfig($Row) {
    # The config with the launch overrides applied, or $null when none is set.
    $ctx = Get-CtxOverride
    $vram = $ui.VramBox.Text.Trim()
    if ($vram -and $vram -notmatch '^\d+$') { throw "VRAM reserve must be a number of MiB: $vram" }
    $spec = [string]$ui.SpecBox.SelectedItem
    if ($spec -notmatch '^\d+') { $spec = '' } else { $spec = [regex]::Match($spec, '^\d+').Value }
    $fit = [bool]$ui.FitChk.IsChecked
    if (-not $ctx -and -not $vram -and -not $spec -and -not $fit) { return $null }
    $cfg = Get-Content -LiteralPath $Row.Path -Raw | ConvertFrom-Json
    $m = Get-ConfigModel $cfg
    # the copy lives elsewhere, so the model path it names has to be the full one
    $m.model = $Row.ModelFile
    if ($ctx) { $m | Add-Member -NotePropertyName 'max-context' -NotePropertyValue $ctx -Force }
    if ($spec) { $m | Add-Member -NotePropertyName 'spec' -NotePropertyValue ([int]$spec) -Force }
    if ($fit) { $m | Add-Member -NotePropertyName 'fit-max-tokens' -NotePropertyValue $true -Force }
    if ($vram) {
        if (-not $cfg.engine) { $cfg | Add-Member -NotePropertyName engine -NotePropertyValue ([pscustomobject]@{}) -Force }
        $cfg.engine | Add-Member -NotePropertyName 'vram-reserve-mib' -NotePropertyValue ([int]$vram) -Force
    }
    return $cfg
}

function Get-EffectiveConfig($Row) {
    # The config as is, or a copy with the launch overrides applied.
    $cfg = Get-OverriddenConfig $Row
    if (-not $cfg) { return $Row.Path }
    if (-not (Test-Path -LiteralPath $TempDir)) { New-Item -ItemType Directory -Path $TempDir | Out-Null }
    $out = Join-Path $TempDir $Row.File
    [IO.File]::WriteAllText($out, ($cfg | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
    return $out
}

function Get-RowContext($Row) {
    # The context this model can really serve: the running server's own answer, then the override, then the config's.
    $h = $script:health[$Row.Port]
    if ($h -and $h.Context) { return [int64]$h.Context }
    $ctx = 0
    try { $ctx = Get-CtxOverride } catch {}
    if ($ctx -gt 0) { return $ctx }
    $c = Get-CfgValue $Row.Cfg 'max-context'
    if ($c) { return [int64]$c }
    return 8192   # Basalt's default
}

function Get-KvKiB([string]$ModelFile, [string]$Kv) {
    # KiB of KV cache per position for a model file name and a kv format, or $null when the figure is not known.
    if ($ModelFile -match '27B') { return @{ 'fp16' = 64; 'int8' = 33; 'nvfp4' = 18 }[$Kv] }
    if ($ModelFile -match 'Qwen4') { return @{ 'fp16' = 20; 'int8' = 10.3 }[$Kv] }
    return $null
}

function Update-CtxHint {
    $row = @(Get-SelectedConfigs) | Select-Object -First 1
    if (-not $row) { $ui.CtxHint.Text = ''; return }
    $ctx = 0
    try { $ctx = Get-CtxOverride } catch { $ui.CtxHint.Text = $_.Exception.Message; return }
    if (-not $ctx) { $ctx = Get-RowContext $row }
    # KV per position from Basalt's model guides (Qwen3.8-27B: fp16 64 KiB, int8 33 KiB, nvfp4 18 KiB). Qwen4-35B-A3B keeps
    # KV in 10 attention layers (2 KV heads of 256): int8 10.3 KiB per its sibling's guide, fp16 20 KiB computed from that
    # shape; its guide gives no figure, and it has no nvfp4 KV yet.
    $kib = Get-KvKiB $row.Quant $row.Kv
    $hint = if ($kib) { 'KV cache ~{0:n1} GiB of VRAM at {1:n0} tokens ({2} KiB per position with kv {3}).' -f ($ctx * $kib / 1MB), $ctx, $kib, $row.Kv }
        else { "Context $('{0:n0}' -f $ctx) tokens." }
    if (-not (Test-Path -LiteralPath $row.ModelFile)) { $hint += "  The model file is missing: $($row.ModelFile)" }
    $ui.CtxHint.Text = $hint
}

# ------------------------------------------------------------------------------------ servers
function Get-ServerLauncher([int]$ProcessId) {
    # The outermost process of a Basalt server's launch chain above $ProcessId: basalt.exe runs its Python server
    # (python -m serve.server), and the cmd.exe this GUI starts it in waits around it. Killing only the listener would
    # leave basalt.exe and that window, so climb while the parent is part of the same launch.
    $procs = @{}
    foreach ($w in @(Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='cmd.exe' OR Name='basalt.exe'" -ErrorAction SilentlyContinue)) { $procs[[int]$w.ProcessId] = $w }
    $id = $ProcessId
    for ($i = 0; $i -lt 5; $i++) {
        $me = $procs[$id]
        if (-not $me) { break }
        $parent = $procs[[int]$me.ParentProcessId]
        if (-not $parent -or $parent.CommandLine -notmatch 'basalt\.exe|serve\.server') { break }
        $id = [int]$parent.ProcessId
    }
    return $id
}

function Test-RowRunning($Row) {
    # A server for this model (and no other) is on its port, or is starting from here.
    if (Test-StartedHere $Row) { return $true }
    $h = $script:health[$Row.Port]
    return ($h -and $h.Up -and $h.Model -eq $Row.Model)
}

function Stop-Row($Row) {
    # Stops this model's server only. -> $false when it was not running.
    if (-not (Test-RowRunning $Row)) { return $false }
    $ids = @()
    if (Test-StartedHere $Row) { $ids += $script:started[$Row.Port].Id }
    $ids += @(Get-PortListeners $Row.Port | ForEach-Object { Get-ServerLauncher $_ })
    foreach ($id in ($ids | Select-Object -Unique)) { & taskkill.exe /PID $id /T /F 2>$null | Out-Null }
    $script:started.Remove($Row.Port)
    $script:startedRow.Remove($Row.Port)
    $script:health.Remove($Row.Port)
    return $true
}

function Start-Server($Row, [switch]$Quiet) {
    # -> $true when the server is starting or already up for this config.
    $engine = Get-Engine -ModelFile $Row.ModelFile
    if (-not (Test-EngineReady $engine)) {
        [System.Windows.MessageBox]::Show('Basalt is not installed in this folder yet, or its Python environment is missing: the Setup tab installs it.', 'Basalt') | Out-Null
        return $false
    }
    if (Test-RowRunning $Row) { return $true }
    if (-not (Test-Path -LiteralPath $Row.ModelFile)) {
        [System.Windows.MessageBox]::Show("The model file is missing:`n$($Row.ModelFile)", 'Basalt') | Out-Null
        return $false
    }
    # Never touch another model's server: if the port is taken, say so and leave it alone (Basalt would end at once).
    if ((Get-PortListeners $Row.Port).Count -gt 0 -or ($script:started[$Row.Port] -and -not $script:started[$Row.Port].HasExited)) {
        $h = $script:health[$Row.Port]
        $owner = if ($h -and $h.Model) { $h.Model } else { 'another program' }
        $msg = "Port $($Row.Port) is in use by $owner. Stop that one first, or give $($Row.File) another port."
        if ($Quiet) { Write-BenchLine "    $msg" } else { [System.Windows.MessageBox]::Show($msg, 'Basalt') | Out-Null }
        return $false
    }
    try { $cfgPath = Get-EffectiveConfig $Row } catch {
        [System.Windows.MessageBox]::Show($_.Exception.Message, 'Basalt') | Out-Null
        return $false
    }
    Stop-OllamaModels
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Row.Log) | Out-Null
    $title = ('Basalt ' + $Row.Model) -replace '[^\w\-\. ]', ''
    # The server's console output goes to the log (the Open server log viewer follows it); when it ends with an
    # error the window shows the log's end and waits, so the reason stays on screen.
    $line = "title $title & set `"PATH=$($engine.Cuda);$(if ($engine.PathExtra) { $engine.PathExtra + ';' })%PATH%`" & $(QPath $engine.Exe) serve --config $(QPath $cfgPath) > $(QPath $Row.Log) 2>&1" +
        " & if errorlevel 1 (powershell -NoProfile -Command `"Get-Content -LiteralPath '$($Row.Log -replace "'", "''")' -Tail 30`" & pause)"
    $style = if ($ui.MinChk.IsChecked) { 'Minimized' } else { 'Normal' }
    $proc = Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList "/s /c `"$line`"" `
        -WorkingDirectory $engine.Dir -WindowStyle $style -PassThru
    $script:started[$Row.Port] = $proc
    $script:startedRow[$Row.Port] = $Row.Path
    $script:startedCfg[$Row.Port] = $cfgPath
    $script:health[$Row.Port] = [pscustomobject]@{ Up = $false; Loaded = $false; Model = ''; Context = 0; Images = $false; Percent = $null; Starting = (Get-Date) }
    Set-Status "Starting $($row.Model) on port $($Row.Port)$(if ($cfgPath -ne $Row.Path) { ' with overrides' })..."
    return $true
}

function Update-Health {
    foreach ($port in @($script:configs | Select-Object -ExpandProperty Port -Unique)) {
        $task = $script:healthTasks[$port]
        if ($task) {
            if (-not $task.IsCompleted) { continue }
            $prev = $script:health[$port]
            $h = [pscustomobject]@{ Up = $false; Loaded = $false; Model = ''; Context = 0; Images = $false; Percent = $null; Starting = $null }
            if ($task.Status -eq 'RanToCompletion') {
                try {
                    $j = $task.Result | ConvertFrom-Json
                    if ($j.service -eq 'basalt') {
                        $h.Up = $true; $h.Loaded = [bool]$j.loaded; $h.Model = [string]$j.model
                        $h.Context = if ($j.max_context) { [int64]$j.max_context } else { 0 }
                        $h.Images = [bool]$j.images
                        $h.Percent = $j.percent
                    }
                } catch {}
            }
            # Keep "starting" until the server answers or the window it runs in has closed. (While Basalt checks its
            # model files it answers 503 "starting", which GetStringAsync reports as a failure: still starting.)
            if (-not $h.Up -and $prev -and $prev.Starting) {
                $proc = $script:started[$port]
                if ($proc -and -not $proc.HasExited) { $h.Starting = $prev.Starting }
            }
            $script:health[$port] = $h
            $script:healthTasks.Remove($port)
        } else {
            $script:healthTasks[$port] = $script:http.GetStringAsync("http://127.0.0.1:$port/health")
        }
    }
    # The share of drafted tokens the model accepted, from the server's own counters, every 5 s while it is loaded.
    foreach ($port in @($script:configs | Select-Object -ExpandProperty Port -Unique)) {
        $h = $script:health[$port]
        if (-not ($h -and $h.Loaded)) { $script:drafts.Remove($port); continue }
        $task = $script:draftTasks[$port]
        if ($task) {
            if (-not $task.IsCompleted) { continue }
            if ($task.Status -eq 'RanToCompletion') {
                $o = [regex]::Match($task.Result, '(?m)^basalt_draft_tokens_total\{[^}]*\}\s+(\d+)')
                $a = [regex]::Match($task.Result, '(?m)^basalt_draft_tokens_accepted_total\{[^}]*\}\s+(\d+)')
                if ($o.Success -and $a.Success) { $script:drafts[$port] = @{ Offered = [int64]$o.Groups[1].Value; Accepted = [int64]$a.Groups[1].Value } }
            }
            $script:draftTasks.Remove($port)
        } elseif (-not $script:draftAt[$port] -or ((Get-Date) - $script:draftAt[$port]).TotalSeconds -ge 5) {
            $script:draftAt[$port] = Get-Date
            $script:draftTasks[$port] = $script:http.GetStringAsync("http://127.0.0.1:$port/metrics?format=prometheus")
        }
    }
    $changed = $false
    foreach ($row in $script:configs) {
        $h = $script:health[$row.Port]
        $mine = Test-StartedHere $row
        $d = $script:drafts[$row.Port]
        $taken = if ($d -and $d.Offered -gt 0) { ', drafts {0:p0}' -f ($d.Accepted / $d.Offered) } else { '' }
        $status = if (-not $h) { '...' }
            elseif ($h.Up -and $h.Model -and $h.Model -ne $row.Model) { 'stopped (port in use)' }
            elseif ($h.Loaded) { "ready  ($(Format-Tokens $h.Context) ctx$taken)" }
            elseif ($h.Up -and $null -ne $h.Percent) { "loading model $($h.Percent)%..." }
            elseif ($h.Up) { 'loading model...' }
            elseif ($h.Starting -and $mine) { 'starting ({0:n0} s)' -f ((Get-Date) - $h.Starting).TotalSeconds }
            else { 'stopped' }
        if ($row.Status -ne $status) { $row.Status = $status; $changed = $true }
    }
    if ($changed) { $ui.ConfigList.Items.Refresh() }
}

function Remove-Model($Row) {
    if (Test-RowRunning $Row) { [System.Windows.MessageBox]::Show("$($Row.Model) is running: stop it first.", 'Basalt') | Out-Null; return }
    $others = @($script:configs | Where-Object { $_.Path -ne $Row.Path -and $_.ModelFile -eq $Row.ModelFile })
    $file = if (-not $others -and (Test-Path -LiteralPath $Row.ModelFile)) { Get-Item -LiteralPath $Row.ModelFile }
    $msg = "Delete $($Row.File)" + $(if ($file) { " and its model file`n$($file.FullName) ({0:n1} GB)" -f ($file.Length / 1e9) }
        elseif ($others) { "? Its model file stays: $(($others | ForEach-Object { $_.File }) -join ', ') use$(if ($others.Count -eq 1) { 's' }) it" } else { '' }) +
        "?`n`nThis cannot be undone; the Setup tab's model step can download it again."
    if ([System.Windows.MessageBox]::Show($msg, 'Basalt', 'OKCancel') -ne 'OK') { return }
    Remove-Item -LiteralPath $Row.Path
    if ($file) { Remove-Item -LiteralPath $file.FullName }
    Read-Configs
    Set-Status "Removed $($Row.File)$(if ($file) { ' and freed {0:n1} GB' -f ($file.Length / 1e9) })."
}

# ------------------------------------------------------------------------------------ benchmark
# basalt-bench starts its own engine (basalt.exe beside it) on the model file, so it needs the graphics card to itself:
# a server for that model is stopped first. Its JSON (-o json) goes to bench\results\<time>-<model>\results.json, its
# progress (stderr) to the Benchmark tab.
function Start-BenchQueue {
    $rows = @(Get-SelectedConfigs)
    if ($rows.Count -eq 0) { [void](Get-Selected); return }
    $engine = Get-Engine
    if (-not (Test-EngineReady $engine)) { [System.Windows.MessageBox]::Show('Basalt is not installed in this folder yet: the Setup tab installs it.', 'Basalt') | Out-Null; return }
    $queue = New-Object System.Collections.Generic.Queue[object]
    foreach ($r in $rows) { $queue.Enqueue($r) }
    $script:job = @{ Queue = $queue; Row = $null; Phase = 'next'; Done = @(); Engine = $engine }
    $ui.Tabs.SelectedIndex = 1
    Set-BenchBusy $true
    Write-BenchLine ("=== {0}: benchmarking {1}" -f (Get-Date -Format 'HH:mm:ss'), (($rows | ForEach-Object { $_.Model }) -join ', '))
}

function Invoke-BenchStep {
    $job = $script:job
    if (-not $job) { return }
    switch ($job.Phase) {
        'next' {
            if ($job.Queue.Count -eq 0) {
                Write-BenchLine ("=== {0}: done." -f (Get-Date -Format 'HH:mm:ss'))
                if ($job.Done.Count -gt 1) { Write-BenchLine 'Select two runs on the Results tab and use "Compare two selected" to see them side by side.' }
                $script:job = $null
                Set-BenchBusy $false
                Read-Results
                return
            }
            $row = $job.Queue.Dequeue()
            $job.Row = $row
            if (-not (Test-Path -LiteralPath $row.ModelFile)) { Write-BenchLine "--- $($row.Model): the model file is missing, skipped."; return }
            if (Test-RowRunning $row) {
                Write-BenchLine "--- $($row.Model): stopping its server on port $($row.Port) (basalt-bench runs its own engine)."
                [void](Stop-Row $row)
            }
            Start-BenchProcess $row
            $job.Phase = 'bench'
        }
        'bench' {
            Flush-BenchOutput
            $ui.BenchState.Text = 'Benchmarking {0} ({1:n0} s)...' -f $job.Row.Model, ((Get-Date) - $job.T0).TotalSeconds
            if (-not $job.Proc.HasExited) { return }
            $job.Proc.WaitForExit()
            Flush-BenchOutput
            $code = $job.Proc.ExitCode
            $json = $null
            try { $json = Get-Content -LiteralPath $job.OutFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
            if (($code -in @(0, $null)) -and $json -and $json.summary) {
                if ($job.Pc) { Save-BenchPc $job.Dir $job.Pc }
                $doc = [ordered]@{ config = $job.Row.File; context = (Get-RowContext $job.Row); args = $job.Args }
                [IO.File]::WriteAllText((Join-Path $job.Dir 'launcher-run.json'), ($doc | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
                foreach ($s in $json.summary) {
                    $acc = if ($null -ne $s.accept_pct_mean) { '  drafts {0:n0}%' -f $s.accept_pct_mean } else { '' }
                    Write-BenchLine ('    {0,-10} {1,9:n1} tok/s{2}' -f $s.test, [double]$s.tok_s_mean, $acc)
                }
                Write-BenchLine "--- $($job.Row.Model): finished, results in $(Split-Path -Leaf $job.Dir)"
                $job.Done += $job.Dir
            } else {
                Write-BenchLine "--- $($job.Row.Model): basalt-bench ended with exit code $code and no results."
                Remove-Item -LiteralPath $job.Dir -Recurse -Force -ErrorAction SilentlyContinue
            }
            $job.Phase = 'next'
        }
    }
}

function Get-BenchKv($Row) {
    # The kv format for a benchmark: the Benchmark tab's choice, else the config's.
    $k = [string]$ui.BenchKvBox.SelectedItem
    if ($k -and $k -notmatch '^\(') { return $k }
    return [string](Get-CfgValue $Row.Cfg 'kv')
}

function Start-BenchProcess($Row) {
    $job = $script:job
    $engine = Get-Engine -ModelFile $Row.ModelFile
    if (-not (Test-EngineReady $engine)) { $engine = $job.Engine }
    $stamp = Get-Date -Format 'yyyy-MM-dd-HHmmss'
    $dir = Join-Path (Get-Root) "bench\results\$stamp-$(($Row.Model -replace '[^\w\.\-]', '-'))"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if (-not (Test-Path -LiteralPath $TempDir)) { New-Item -ItemType Directory -Path $TempDir | Out-Null }
    $err = Join-Path $TempDir "bench-$PID.err.txt"
    $out = Join-Path $dir 'results.json'
    $depths = ([string]$ui.DepthsBox.SelectedItem -split '\s')[0]
    $bargs = "--model $(QPath $Row.ModelFile) -t conv,struct,prose -r $($ui.RunsBox.SelectedItem) --seed 1 -o json"
    if ($depths -match '^\d') { $bargs += " -p $depths" }
    # the engine settings that change the speed, from the config and the launch overrides
    $eng = @()
    $kv = Get-BenchKv $Row
    if ($kv) { $eng += "--kv $kv" }
    $spec = if ([string]$ui.SpecBox.SelectedItem -match '^\d+') { $Matches[0] } else { Get-CfgValue $Row.Cfg 'spec' }
    if ($null -ne $spec -and "$spec" -ne '') { $eng += "--spec $spec" }
    $vram = if ($ui.VramBox.Text.Trim() -match '^\d+$') { $ui.VramBox.Text.Trim() } else { Get-CfgValue $Row.Cfg 'vram-reserve-mib' }
    if ($vram) { $eng += "--vram-reserve-mib $vram" }
    if ($eng) { $bargs += ' -- ' + ($eng -join ' ') }
    $job.Pc = try { Get-PcFacts (Get-ModelDrives) } catch { $null }
    if ($job.Pc) { Write-BenchLine "    PC: $(Get-PcSummary $job.Pc)" }
    Write-BenchLine "    basalt-bench $bargs"
    $job.Dir = $dir; $job.OutFile = $out; $job.Args = $bargs
    $job.T0 = Get-Date
    $job['out.File'] = Join-Path $TempDir "bench-$PID.none.txt"; $job['out.Pos'] = 0L; $job['out.Dec'] = [Text.Encoding]::UTF8.GetDecoder()
    $job['err.File'] = $err; $job['err.Pos'] = 0L; $job['err.Dec'] = [Text.Encoding]::UTF8.GetDecoder()
    foreach ($p in @($engine.PathExtra, $engine.Cuda)) { if ($p -and ($env:PATH -split ';') -notcontains $p) { $env:PATH = "$p;$env:PATH" } }
    $job.Proc = Start-Process -FilePath $engine.Bench -ArgumentList $bargs -WorkingDirectory $engine.Dir -WindowStyle Hidden `
        -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
    $null = $job.Proc.Handle   # read while it runs, or ExitCode stays empty once it has ended
}

function Stop-Bench {
    $job = $script:job
    if (-not $job) { return }
    if ($job.Proc -and -not $job.Proc.HasExited) { & taskkill.exe /PID $job.Proc.Id /T /F 2>$null | Out-Null }
    if ($job.Dir) { Remove-Item -LiteralPath $job.Dir -Recurse -Force -ErrorAction SilentlyContinue }
    Write-BenchLine ("=== {0}: cancelled." -f (Get-Date -Format 'HH:mm:ss'))
    $script:job = $null
    Set-BenchBusy $false
}

# ------------------------------------------------------------------------------------ results
function Get-BenchSummary($Json, [string]$Test) { @($Json.summary | Where-Object { $_.test -eq $Test }) | Select-Object -First 1 }

function Read-Results {
    $dir = Join-Path (Get-Root) 'bench\results'
    $script:results.Clear()
    if (-not (Test-Path -LiteralPath $dir)) { return }
    foreach ($d in (Get-ChildItem -LiteralPath $dir -Directory | Sort-Object Name -Descending)) {
        $j = $null
        try { $j = Get-Content -LiteralPath (Join-Path $d.FullName 'results.json') -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
        if (-not ($j -and $j.summary)) { continue }
        $tps = { param($t) $s = Get-BenchSummary $j $t; if ($s) { '{0:n1}' -f [double]$s.tok_s_mean } else { '-' } }
        $decode = @($j.summary | Where-Object { $_.test -like 'tg *' -and $null -ne $_.accept_pct_mean })
        $pp = @($j.summary | Where-Object { $_.test -like 'pp*' } | ForEach-Object { '{0}K {1:n0}' -f ([int]($_.test -replace '^pp') / 1024), [double]$_.tok_s_mean })
        $pc = Read-BenchPc $d.FullName $j
        $script:results.Add([pscustomobject]@{
            Name = $d.Name; Path = $d.FullName; Json = $j
            Model = [IO.Path]::GetFileName([string]$j.model)
            Engine = [string]$j.engine_version
            Conv = & $tps 'tg conv'; Struct = & $tps 'tg struct'; Prose = & $tps 'tg prose'
            Accept = if ($decode) { '{0:n0}' -f (($decode | Measure-Object accept_pct_mean -Average).Average) } else { '-' }
            Prompt = if ($pp) { $pp -join ', ' } else { '-' }
            Pc = $pc.Short; PcText = $pc.Summary
        })
    }
}

function Show-ResultDetail($Row) {
    if (-not $Row) { $ui.ResDetail.Text = ''; return }
    $j = $Row.Json
    $g = @($j.gpus) | Select-Object -First 1
    $lines = @(
        "Model:    $($j.model)",
        "Basalt:   $($j.engine_version) ($($j.commit), CUDA $($j.cuda_toolkit))    driver $($j.driver)    repetitions $($j.repetitions)",
        "GPU:      $($g.name), power limit $($j.power_limit)")
    if ($Row.PcText) { $lines += "PC:       $($Row.PcText)" }
    $lines += "Engine:   $($j.engine_args)"
    $lines += ''
    $lines += '{0,-14} {1,12} {2,10} {3,10}' -f 'test', 'tok/s', 'stddev', 'drafts %'
    foreach ($s in $j.summary) {
        $lines += '{0,-14} {1,12:n1} {2,10:n1} {3,10}' -f $s.test, [double]$s.tok_s_mean, [double]$s.tok_s_stddev, $(if ($null -ne $s.accept_pct_mean) { '{0:n1}' -f [double]$s.accept_pct_mean } else { '' })
    }
    $ui.ResDetail.Text = $lines -join "`r`n"
}

function Compare-Results {
    $sel = @($ui.ResultList.SelectedItems | Sort-Object Name)
    if ($sel.Count -ne 2) { [System.Windows.MessageBox]::Show('Select exactly two runs (Ctrl+click).', 'Basalt') | Out-Null; return }
    $a, $b = $sel
    $lines = @("old: $($a.Name)  ($($a.Model), Basalt $($a.Engine))", "new: $($b.Name)  ($($b.Model), Basalt $($b.Engine))", '')
    if ($a.Pc -ne $b.Pc) { $lines += "Different PCs: old $($a.Pc), new $($b.Pc). Some of the difference is the hardware.", '' }
    $lines += '{0,-14} {1,12} {2,12} {3,9}' -f 'test', 'old tok/s', 'new tok/s', 'change'
    $tests = @($a.Json.summary.test) + @($b.Json.summary.test) | Select-Object -Unique
    foreach ($t in $tests) {
        $x = Get-BenchSummary $a.Json $t; $y = Get-BenchSummary $b.Json $t
        $ox = if ($x) { [double]$x.tok_s_mean }; $oy = if ($y) { [double]$y.tok_s_mean }
        $chg = if ($ox -and $oy) { '{0:+0.0;-0.0}%' -f (100 * ($oy - $ox) / $ox) } else { '' }
        $lines += '{0,-14} {1,12} {2,12} {3,9}' -f $t, $(if ($x) { '{0:n1}' -f $ox } else { '-' }), $(if ($y) { '{0:n1}' -f $oy } else { '-' }), $chg
    }
    $ui.ResDetail.Text = $lines -join "`r`n"
}

# ------------------------------------------------------------------------------------ setup
function Get-ShortcutPaths {
    @((Join-Path ([Environment]::GetFolderPath('Desktop')) 'Basalt Launcher.lnk'),
      (Join-Path ([Environment]::GetFolderPath('Programs')) 'Basalt Launcher.lnk'))
}

function Get-BasaltRelease {
    # The newest Basalt release on GitHub: at most every 15 minutes, or when "Check again" clears the cache.
    # -> @{ Version; Url (its Windows zip); Sha256 (GitHub's digest of it); Size; Error }
    $c = $script:basaltRel
    if ($c -and ((Get-Date) - $c.At).TotalMinutes -lt 15) { return $c }
    $r = @{ At = Get-Date; Version = ''; Url = ''; Sha256 = ''; Size = 0; Error = '' }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $j = Invoke-RestMethod -UseBasicParsing -TimeoutSec 10 "https://api.github.com/repos/$BasaltRepo/releases/latest"
        if ($j.tag_name -match '^v(\d+(\.\d+)+)') { $r.Version = $Matches[1] }
        $a = @($j.assets | Where-Object { $_.name -match '^basalt-v[\d\.]+-windows-x64\.zip$' }) | Select-Object -First 1
        if ($a) { $r.Url = $a.browser_download_url; $r.Size = [int64]$a.size; $r.Sha256 = ([string]$a.digest -replace '^sha256:', '') }
    } catch { $r.Error = $_.Exception.Message }
    $script:basaltRel = $r
    return $r
}

function Get-GpuCompute {
    # The first NVIDIA card's compute capability (12.0 for an RTX 50 series), from nvidia-smi; '' when it cannot say.
    try { return ((& nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>$null) | Select-Object -First 1).Trim() } catch { return '' }
}

function Get-SetupSteps {
    if (-not $script:hw) { $script:hw = Get-HardwareFacts }
    $hw = $script:hw
    $root = Get-Root
    $steps = New-Object System.Collections.Generic.List[object]
    $add = { param($key, $name, $state, $detail, $action, $action2)
        $running = Test-SetupRunning $key
        $steps.Add([pscustomobject]@{ Key = $key; Name = $name; State = $(if ($running) { 'running' } else { $state })
                                      Detail = $(if ($running) { 'Running in its own window...' } else { $detail }); Action = $action; Action2 = $action2 }) }

    $g = $hw.Gpus | Where-Object { $_.Vendor -eq 'NVIDIA' } | Select-Object -First 1
    $cc = Get-GpuCompute
    if (-not $g) {
        & $add 'gpu' 'Graphics card and driver' 'bad' 'No NVIDIA graphics card found. Basalt needs an NVIDIA Blackwell card (compute capability 12.0: RTX 50 series, RTX PRO Blackwell).' $null $null
    } else {
        $major = 0; [void][int]::TryParse(([string]$g.Driver -split '\.')[0], [ref]$major)
        $blackwell = $cc -match '^12\.'
        $state = if (-not $blackwell -and $cc) { 'bad' } elseif ($major -lt 580) { 'bad' } else { 'ok' }
        $detail = "$($g.Name)$(if ($g.VramGB) { ", $($g.VramGB) GB VRAM" }), driver $($g.Driver)$(if ($cc) { ", compute capability $cc" })."
        if (-not $blackwell -and $cc) { $detail += ' Basalt runs only on Blackwell cards (12.0 or 12.1).' }
        elseif ($major -lt 580) { $detail += ' Basalt needs a driver from the R580 branch or newer: update it, restart, then check again.' }
        & $add 'gpu' 'Graphics card and driver' $state $detail $(if ($major -lt 580) { 'Get the driver' }) $null
    }

    $free = if ($root) { Get-FreeGB $root }
    $state = if (-not $hw.Avx2 -or $hw.RamGB -lt 32) { 'warn' } else { 'ok' }
    if ($null -ne $free -and $free -lt 30) { $state = 'warn' }
    $detail = "$($hw.RamGB) GB RAM, $($hw.Cpu)$(if (-not $hw.Avx2) { ' (no AVX2: Basalt needs it)' })" + $(if ($null -ne $free) { ", $free GB free in the Basalt folder's drive" }) + '.'
    if ($null -ne $free -and $free -lt 30) { $detail += ' The smallest model takes ~16 GB, the 27B 21 GB: choose a folder on a bigger drive.' }
    & $add 'pc' 'Memory, CPU and disk' $state $detail $null $null

    $engine = Get-Engine $root
    $rel = Get-BasaltRelease
    $latest = if ($rel.Version) { " The newest release is $($rel.Version)." } elseif ($rel.Error) { " Could not check GitHub for the newest release ($($rel.Error))." } else { '' }
    if (-not $root) {
        & $add 'basalt' 'Basalt' 'todo' 'Choose the Basalt folder at the top (an empty folder on a big drive, such as D:\Basalt).' $null $null
    } elseif (-not $engine) {
        & $add 'basalt' 'Basalt' 'todo' "Not installed. Its Windows release from github.com/$BasaltRepo goes into $root$(if ($rel.Size) { (' ({0:n0} MB)' -f ($rel.Size / 1MB)) }), with a Python environment for its server and NVIDIA's CUDA 13 runtime.$latest" $(if ($rel.Url) { 'Install Basalt' }) $null
    } else {
        $behind = $rel.Version -and (Compare-Version $engine.Version $rel.Version) -lt 0
        $ready = Test-EngineReady $engine
        $state = if (-not $ready) { 'todo' } elseif ($behind) { 'todo' } else { 'ok' }
        $detail = "Basalt $($engine.Version) in $($engine.Dir)." + $(if (-not $ready) { ' Its Python environment or CUDA runtime is missing: Repair sets them up.' } elseif ($behind) { " $($rel.Version) is out: Update installs it beside this one (configs, logs and results stay)." } else { $latest })
        & $add 'basalt' 'Basalt' $state $detail $(if (-not $ready) { 'Repair' } elseif ($behind) { 'Update Basalt' }) $(if ($ready -and -not $behind) { 'Repair' })
    }

    $n = $script:configs.Count
    & $add 'model' 'A model' $(if ($n) { 'ok' } elseif ($engine) { 'todo' } else { 'wait' }) `
        $(if ($n) { "$n installed: $(($script:configs | ForEach-Object { $_.Model }) -join ', '). Another one: Choose a model." }
          elseif ($engine) { "Not installed. Basalt's own catalog lists its models; the .basalt files come from Hugging Face (16-60 GB each) into $(Get-ModelFolder)." }
          else { 'After Basalt is installed.' }) `
        $(if ($engine) { 'Choose a model...' }) $null

    $node = Get-Command node -ErrorAction SilentlyContinue
    $ccli = Get-ContinuousCli
    $nodeMajor = 0; if ($node) { [void][int]::TryParse(((& $node.Source --version) -replace '^v' -split '\.')[0], [ref]$nodeMajor) }
    $crel = Get-ContinuousRelease
    $cver = if ($ccli) { Get-ContinuousCliVersion $ccli }
    $cbehind = $ccli -and $crel.Version -and $cver -and (Compare-Version $cver $crel.Version) -lt 0
    & $add 'continuous' 'Continuous CLI (optional)' $(if ($ccli -and $nodeMajor -lt 22) { 'warn' } elseif ($cbehind -or -not $ccli) { 'todo' } else { 'ok' }) `
        $(if ($ccli -and $node -and $nodeMajor -lt 22) { "The Continuous CLI $cver is installed, but it needs Node.js 22 or newer and this is $((& $node.Source --version))." }
          elseif ($cbehind) { "The Continuous CLI $cver is installed; $($crel.Version) is out: Update installs it." }
          elseif ($ccli) { "The Continuous CLI $cver is installed (Open Continuous CLI on the Launch tab)." }
          else { "Not installed. Open Continuous CLI runs Continuous in a terminal on the local model; it comes from the newest release on github.com/$ContinuousRepo and needs Node.js 22 or newer." }) `
        $(if (-not $ccli) { 'Install Continuous CLI' } elseif ($cbehind) { 'Update Continuous CLI' }) $null

    $lnks = @(Get-ShortcutPaths | Where-Object { Test-Path -LiteralPath $_ })
    & $add 'shortcut' 'Shortcut' $(if ($lnks.Count) { 'ok' } else { 'todo' }) `
        $(if ($lnks.Count) { 'Basalt Launcher is on the desktop and in the Start menu.' } else { 'A Basalt Launcher shortcut on the desktop and in the Start menu.' }) `
        $(if (-not $lnks.Count) { 'Create shortcuts' }) $null
    return $steps
}

function Get-EngineSetupBody([string]$Dir) {
    # Console script text: the .venv beside basalt.exe (64-bit CPython 3.12 from uv, which asked only for "3.12" picked a
    # 32-bit one here, and that has no CUDA wheels), Basalt's requirements and the CUDA 13 runtime.
    $q = $Dir -replace "'", "''"
    (@(
        "Set-Location -LiteralPath '$q'"
        '$uv = Get-Command uv -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source'
        'if (-not $uv) {'
        '    $uvDir = Join-Path $env:LOCALAPPDATA ''Programs\uv'''
        '    $uv = Join-Path $uvDir ''uv.exe'''
        '    if (-not (Test-Path -LiteralPath $uv)) {'
        '        Write-Host ''Getting uv (astral.sh), which sets up Python for Basalt:'''
        '        $url = ''https://github.com/astral-sh/uv/releases/latest/download/uv-x86_64-pc-windows-msvc.zip'''
        '        $zip = Join-Path $env:TEMP ''uv-x86_64-pc-windows-msvc.zip'''
        '        Get-File $url $zip'
        '        Invoke-WebRequest -UseBasicParsing "$url.sha256" -OutFile "$zip.sha256"'
        '        $want = ((Get-Content -LiteralPath "$zip.sha256" -Raw).Trim() -split ''\s+'')[0]'
        '        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $want) { throw ''the uv download does not match its published SHA-256'' }'
        '        Expand-Archive -LiteralPath $zip -DestinationPath $uvDir -Force'
        '        Remove-Item -LiteralPath $zip, "$zip.sha256" -ErrorAction SilentlyContinue'
        '    }'
        '}'
        'Remove-Item -LiteralPath .venv -Recurse -Force -ErrorAction SilentlyContinue'
        "Write-Host '> uv venv --seed --python cpython-3.12-windows-x86_64-none .venv'"
        '& $uv venv --seed --python cpython-3.12-windows-x86_64-none .venv'
        'if ($LASTEXITCODE) { throw "uv venv ended with $LASTEXITCODE" }'
        "Write-Host '> uv pip install -r requirements.txt $($CudaPackages -join ' ')'"
        "& `$uv pip install --python .venv\Scripts\python.exe -r requirements.txt $(($CudaPackages | ForEach-Object { "'$_'" }) -join ' ')"
        'if ($LASTEXITCODE) { throw "uv pip install ended with $LASTEXITCODE" }'
        '$env:PATH = (Join-Path (Get-Location) ''.venv\Lib\site-packages\nvidia\cu13\bin\x86_64'') + '';'' + $env:PATH'
        "Write-Host '> bin\basalt.exe --version'"
        '& .\bin\basalt.exe --version'
    ) -join "`r`n")
}

$WingetInstall = 'winget install --exact --source winget --accept-package-agreements --accept-source-agreements --id'   # script text, run as written

function Install-ContinuousCli([string]$Winget = $WingetInstall, [switch]$Update) {
    # Install (or update) the Continuous CLI from the newest release's npm package, in a setup console.
    $n = Get-NodeSetup $Winget
    $what = if ($Update) { 'Update' } else { 'Install' }
    if (-not (Confirm-Setup "$what $($n.How)the Continuous CLI for your account? It is the npm package on the newest release of github.com/$ContinuousRepo (continuous-cli-<version>.tgz), installed with npm install -g.")) { return $false }
    $body = $n.Body + (@(
        "`$rel = Invoke-RestMethod -UseBasicParsing https://api.github.com/repos/$ContinuousRepo/releases/latest"
        '$asset = @($rel.assets | Where-Object { $_.name -match ''^continuous-cli-.+\.tgz$'' }) | Select-Object -First 1'
        'if (-not $asset) { throw "$($rel.tag_name) has no continuous-cli-*.tgz" }'
        'Write-Host "> npm install -g $($asset.browser_download_url)"'
        '& npm install -g $asset.browser_download_url | Out-Host'
        'continuous --version'
    ) -join "`r`n")
    Start-SetupConsole 'continuous' "$($what.TrimEnd('e'))ing the Continuous CLI" $body
    return $true
}

function Invoke-SetupAction([string]$Key, [string]$Label) {
    $root = Get-Root
    $winget = $WingetInstall
    switch ("$Key|$Label") {
        'gpu|Get the driver' { Start-Process 'https://www.nvidia.com/en-us/drivers/' }
        { $_ -in 'basalt|Install Basalt', 'basalt|Update Basalt' } {
            $rel = Get-BasaltRelease
            if (-not $rel.Url) { Set-Status "No Windows release found on github.com/$BasaltRepo$(if ($rel.Error) { " ($($rel.Error))" })."; return }
            $msg = "Install Basalt $($rel.Version) into`n$root`n`nIts Windows zip from github.com/$BasaltRepo ({0:n0} MB), checked against the SHA-256 GitHub publishes for it, then a Python environment for its server (uv, 64-bit CPython 3.12, its requirements.txt) and NVIDIA's CUDA 13 runtime from pip ($($CudaPackages -join ', '))." -f ($rel.Size / 1MB)
            if (-not (Confirm-Setup $msg)) { return }
            $dir = Join-Path $root "basalt-v$($rel.Version)-windows-x64"
            $q = $root -replace "'", "''"
            $body = (@(
                "New-Item -ItemType Directory -Force -Path '$q' | Out-Null"
                "`$zip = Join-Path '$q' 'basalt-v$($rel.Version)-windows-x64.zip'"
                "Get-File '$($rel.Url)' `$zip"
                $(if ($rel.Sha256) { "if ((Get-FileHash -LiteralPath `$zip -Algorithm SHA256).Hash -ne '$($rel.Sha256)') { Remove-Item -LiteralPath `$zip; throw 'the download does not match the SHA-256 GitHub publishes for it' }`r`nWrite-Host 'SHA-256 matches GitHub''s.'" } else { "Write-Host 'GitHub publishes no SHA-256 for this file: not checked.' -ForegroundColor Yellow" })
                "Expand-Archive -LiteralPath `$zip -DestinationPath '$q' -Force"
                'Remove-Item -LiteralPath $zip'
            ) -join "`r`n") + "`r`n" + (Get-EngineSetupBody $dir)
            Start-SetupConsole 'basalt' "Installing Basalt $($rel.Version)" $body
        }
        { $_ -in 'basalt|Repair' } {
            $engine = Get-Engine $root
            if (-not (Confirm-Setup "Set up Basalt $($engine.Version)'s Python environment again in`n$($engine.Dir)\.venv`n`n(uv, 64-bit CPython 3.12, its requirements.txt and NVIDIA's CUDA 13 runtime from pip.) Stop its servers first.")) { return }
            Start-SetupConsole 'basalt' "Repairing Basalt $($engine.Version)" (Get-EngineSetupBody $engine.Dir)
        }
        'model|Choose a model...' { Show-ModelPicker }
        { $_ -in 'continuous|Install Continuous CLI', 'continuous|Update Continuous CLI' } { Install-ContinuousCli $winget }
        'shortcut|Create shortcuts' {
            $ws = New-Object -ComObject WScript.Shell
            foreach ($path in (Get-ShortcutPaths)) {
                $l = $ws.CreateShortcut($path)
                $l.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
                $l.Arguments = "-NoProfile -WindowStyle Hidden -STA -ExecutionPolicy Bypass -File $(QPath $PSCommandPath)"
                $l.WorkingDirectory = $PSScriptRoot
                $l.WindowStyle = 7
                $l.Description = 'Launch, benchmark and set up Basalt models'
                $l.IconLocation = $(if (Test-Path -LiteralPath $AppIcon) { "$AppIcon,0" } else { "$env:SystemRoot\System32\imageres.dll,144" })
                $l.Save()
            }
            Set-Status 'Created Basalt Launcher shortcuts on the desktop and in the Start menu.'
        }
    }
    Show-SetupSteps
}

function Update-SetupWatch {
    # Re-check when a setup window finishes, and now and then while the tab is open.
    $done = @($script:setupProcs.Keys | Where-Object { -not (Test-SetupRunning $_) })
    $failed = $null
    foreach ($k in $done) {
        $script:setupProcs.Remove($k)
        $result = Get-Content -LiteralPath (Get-SetupDoneFile $k) -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($result -like 'failed:*') { $failed = "Setup step '$k' $result (its window has the details)." }
        if ($k -eq 'basalt') { $script:basaltRel = $null }
    }
    if ($done.Count -or ($ui.Tabs.SelectedItem -eq $ui.SetupTab -and $script:tick % 10 -eq 0)) {
        if ($done -contains 'basalt' -or $done -contains 'model') { Read-Configs; Update-CtxHint }
        if ($ui.Tabs.SelectedItem -eq $ui.SetupTab) { Show-SetupSteps }
    }
    if ($failed) { Set-Status $failed }
}

# ------------------------------------------------------------------------------------ control vectors
# A control vector is a small GGUF file of one direction per layer. The Launch tab's Uncensored variant... makes a copy of a
# model's config that runs one. Which vectors there are, and for which models, is written in a manifest (manifest.json)
# in a folder shared with Strata Launcher: the Setup tab's Control vectors folder. This launcher ships no vector and fetches
# none: it only reads the files that are in that folder.
#
# The manifest decides the vectors, their files and SHA-256 sums, the model shape each is for (a hidden size AND a layer
# count, both equal to the model's), the arguments that apply it, and the weights it was measured on.
# It does not decide the licence guard: that is here, in code. The manifest's never_use_with and not_for add refusals,
# nothing in it removes one. A model whose shape or weights cannot be told is refused (fail closed): a .basalt file does
# not always say where its weights came from, so a vector is offered only for weights its manifest entry names as
# measured on Basalt.
function ConvertTo-LooseKey([string]$Text) { ($Text.ToLower() -replace '[^a-z0-9]', '') }

function ConvertTo-LooseRegex([string]$Text) {
    # "NVIDIA NVFP4" -> NVIDIA[\s_.\-]*NVFP4: the words, with whatever separates them in a file name
    (($Text.Trim() -split '[\s_.\-]+' | Where-Object { $_ } | ForEach-Object { [regex]::Escape($_) }) -join '[\s_.\-]*')
}

function Get-ModelShape([string]$ModelFile) {
    # The model's hidden size and layer count from its file name -> @{ Name; Hidden; Layers }, or $null when they cannot be told.
    $n = [IO.Path]::GetFileName($ModelFile)
    if ($n -match '(?i)Qwen4-35B-A3B') { return [pscustomobject]@{ Name = 'Qwen4-35B-A3B'; Hidden = 2048; Layers = 40 } }
    if ($n -match '(?i)Flash-?Next|Qwen3\.8-FN') { return [pscustomobject]@{ Name = 'Qwen3.8-Flash-Next'; Hidden = 2560; Layers = 48 } }
    return $null
}

function Test-VectorEntry($V) {
    # '' when a manifest entry is usable, else what is wrong with it.
    $int = { param($x) $n = 0; [int]::TryParse("$x", [ref]$n) }
    foreach ($k in 'id', 'file', 'sha256') { if (-not $V.$k) { return "no $k" } }
    if ("$($V.sha256)" -notmatch '^[0-9a-fA-F]{64}$') { return 'its sha256 is not a SHA-256 sum' }
    foreach ($k in 'file', 'sidecar', 'readme') {
        if ($V.$k -and "$($V.$k)" -notmatch '^\w[\w.\-]*$') { return "$k is not a plain file name" }
        if ($k -ne 'file' -and $V.$k -and "$($V."${k}_sha256")" -notmatch '^[0-9a-fA-F]{64}$') { return "$k has no ${k}_sha256" }
    }
    $g = $V.geometry
    if (-not $g -or -not (& $int $g.hidden_size) -or -not (& $int $g.model_layers)) { return 'no geometry (hidden_size, model_layers)' }
    $lc = @($g.layers_covered)
    if ($lc.Count -ne 2 -or -not (& $int $lc[0]) -or -not (& $int $lc[1])) { return 'geometry.layers_covered is not [first, last]' }
    $a = $V.apply
    if (-not $a -or "$($a.mode)" -notmatch '^[\w\-]+$' -or "$($a.dir)" -notmatch '^[\w\-]+$' -or "$($a.scale)" -notmatch '^\d+(\.\d+)?$') { return 'no apply (mode, dir, scale, layer_range)' }
    if ("$($a.mode)" -notin 'project', 'add') { return "apply.mode is $($a.mode), not project or add" }
    $lr = @($a.layer_range)
    if ($lr.Count -ne 2 -or -not (& $int $lr[0]) -or -not (& $int $lr[1])) { return 'apply.layer_range is not [first, last]' }
    if ([int]$lr[0] -gt [int]$lr[1] -or [int]$lr[0] -lt [int]$lc[0] -or [int]$lr[1] -gt [int]$lc[1]) { return 'apply.layer_range is outside geometry.layers_covered' }
    return ''
}

function Read-VectorManifest([string]$Folder) {
    # -> @{ Found; Vectors; Notes }. Found is $false without a usable schema_version 1 manifest.json in the folder.
    $none = @{ Found = $false; Vectors = @(); Notes = @() }
    $path = if ($Folder) { Join-Path $Folder 'manifest.json' }
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return $none }
    try { $m = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json } catch {
        $none.Notes = @("$path is not valid JSON ($($_.Exception.Message)).") ; return $none
    }
    if ($m.schema_version -ne 1 -or -not $m.vectors) { $none.Notes = @("$path is not a schema_version 1 manifest."); return $none }
    $ok = @(); $notes = @(); $seen = @{}
    foreach ($v in @($m.vectors)) {
        $why = Test-VectorEntry $v
        if (-not $why -and $seen[[string]$v.id]) { $why = 'its id is used twice' }
        if ($why) { $notes += "Skipped $(if ($v.id) { $v.id } else { 'an entry' }) in the manifest: $why." } else { $seen[[string]$v.id] = $true; $ok += $v }
    }
    return @{ Found = $true; Vectors = $ok; Notes = $notes }
}

function Find-VectorMeasurement([string]$Files, $Entry) {
    # The manifest's measured_on entry (engine basalt) whose model and quant words are in these weights' file names, or $null.
    $key = ConvertTo-LooseKey $Files
    foreach ($mo in @($Entry.measured_on | Where-Object { [string]$_.engine -eq 'basalt' })) {
        $model = ConvertTo-LooseKey ([string]$mo.model)
        $quants = @((([string]$mo.quant) -replace '\([^)]*\)', '') -split ',' | ForEach-Object { ConvertTo-LooseKey $_ } | Where-Object { $_ })
        if ($model -and $key.Contains($model) -and @($quants | Where-Object { $key.Contains($_) }).Count) { return $mo }
    }
    return $null
}

function Get-VectorRefusal([string]$ModelFile, $Entry) {
    # '' when this vector may be used with this model file, else why not.
    $name = [IO.Path]::GetFileName($ModelFile)
    # the licence guard: NVIDIA's NVFP4 and FP4-Local are under a licence that forbids bypassing the model's safety
    # guardrails. This is code; the manifest only adds to it.
    if ($name -match '(?i)nvidia|FP4-Local') { return "This model is NVIDIA's NVFP4, whose licence does not allow bypassing the model's safety guardrails." }
    foreach ($t in @($Entry.never_use_with) + @($Entry.not_for)) {
        if ($t -and $name -match ('(?i)' + (ConvertTo-LooseRegex ([string]$t)))) { return "The manifest says $($Entry.id) is not for $t." }
    }
    $shape = Get-ModelShape $ModelFile
    if (-not $shape) { return "The hidden size and layer count of $name cannot be told from its file name, so no vector is offered for it." }
    $g = $Entry.geometry
    if ([int]$g.hidden_size -ne $shape.Hidden -or [int]$g.model_layers -ne $shape.Layers) {
        return "$($Entry.id) is for a model $($g.hidden_size) wide with $($g.model_layers) layers; $($shape.Name) is $($shape.Hidden) wide with $($shape.Layers)."
    }
    $lc = @($g.layers_covered)
    if ([int]$lc[0] -lt 0 -or [int]$lc[1] -gt $shape.Layers - 1) { return "$($Entry.id) covers layers $($lc[0]) to $($lc[1]), outside the model's $($shape.Layers) layers." }
    if (-not (Find-VectorMeasurement $name $Entry)) { return "$($Entry.id) was not measured on weights like $name on Basalt, so it is not offered (its manifest entry names no matching measured_on with engine basalt)." }
    return ''
}

function Get-VectorOffers([string]$ModelFile, $Vectors) {
    # -> one row per manifest entry: @{ Entry; Refusal } (Refusal is '' when the vector may be used).
    @($Vectors | ForEach-Object { [pscustomobject]@{ Entry = $_; Refusal = (Get-VectorRefusal $ModelFile $_) } })
}

function New-UncensorVariant($Cfg, [string]$File, $Entry, [string]$VectorFile, [int]$Port) {
    # The variant of config $File (basalt-<name>.json): basalt-<name>-uncensored.json, a deep copy with its own alias and
    # port and these engine keys in place of any control vector the original had. The model path stays as written: the
    # variant lives in the same folder. -> @{ File; Cfg }
    $base = [IO.Path]::GetFileNameWithoutExtension($File) -replace '^basalt-', '' -replace '-uncensored$', ''
    $out = $Cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $m = @($out.models)[0]
    $alias = [string]$m.alias
    if (-not $alias) { $alias = $base }
    $alias = ($alias -replace '-uncensored$', '') + '-uncensored'
    if ($m.PSObject.Properties['alias']) { $m.alias = $alias } else { $m | Add-Member -NotePropertyName alias -NotePropertyValue $alias }
    $keys = 'control-vector', 'control-vector-scaled', 'control-vector-layer-range', 'cvec-mode', 'cvec-dir'
    foreach ($k in $keys) { if ($m.PSObject.Properties[$k]) { $m.PSObject.Properties.Remove($k) } }
    if (-not $out.PSObject.Properties['engine']) { $out | Add-Member -NotePropertyName engine -NotePropertyValue ([pscustomobject]@{}) }
    foreach ($k in $keys) { if ($out.engine.PSObject.Properties[$k]) { $out.engine.PSObject.Properties.Remove($k) } }
    $a = $Entry.apply
    $scale = ([double]$a.scale).ToString('0.0##', [Globalization.CultureInfo]::InvariantCulture)
    $out.engine | Add-Member -NotePropertyName 'control-vector-scaled' -NotePropertyValue (($VectorFile -replace '\\', '/') + ':' + $scale)
    $out.engine | Add-Member -NotePropertyName 'control-vector-layer-range' -NotePropertyValue @([int](@($a.layer_range)[0]), [int](@($a.layer_range)[1]))
    $out.engine | Add-Member -NotePropertyName 'cvec-mode' -NotePropertyValue ([string]$a.mode)
    $out.engine | Add-Member -NotePropertyName 'cvec-dir' -NotePropertyValue ([string]$a.dir)
    if (-not $out.PSObject.Properties['server']) { $out | Add-Member -NotePropertyName server -NotePropertyValue ([pscustomobject]@{}) }
    if ($out.server.PSObject.Properties['port']) { $out.server.port = $Port } else { $out.server | Add-Member -NotePropertyName port -NotePropertyValue $Port }
    return @{ File = "basalt-$base-uncensored.json"; Cfg = $out }
}

function Get-VectorFolder {
    # The Setup tab's Control vectors folder, else control-vectors on the Basalt folder's drive when it exists, else beside the model files.
    $s = Clean-Path $ui.VectorBox.Text
    if ($s) { return $s }
    $root = Get-Root
    if ($root -match '^[A-Za-z]:') {
        $d = Join-Path $root.Substring(0, 3) 'control-vectors'
        if (Test-Path -LiteralPath $d) { return $d }
    }
    return Join-Path (Split-Path -Parent (Get-ModelFolder)) 'control-vectors'
}

function Invoke-UncensoredVariant($Row) {
    $folder = Get-VectorFolder
    $box = { param($text, $buttons) [System.Windows.MessageBox]::Show($text, 'Uncensored variant', $buttons, 'Warning') }
    $man = Read-VectorManifest $folder
    if (-not $man.Found) {
        [void](& $box ("There is no control-vector manifest in $folder.`n`n" + (@($man.Notes) -join "`n") + "`nSet the Control vectors folder on the Setup tab to a folder with manifest.json and the vectors it lists. This launcher ships no vector and fetches none.") 'OK')
        return
    }
    $offers = @(Get-VectorOffers $Row.ModelFile $man.Vectors)
    $ok = @($offers | Where-Object { -not $_.Refusal })
    if (-not $ok) {
        $why = @($offers | ForEach-Object { "- $($_.Entry.id): $($_.Refusal)" }) + @($man.Notes)
        [void](& $box ("No vector is offered for $([IO.Path]::GetFileName($Row.ModelFile)).`n`n" + ($why -join "`n")) 'OK')
        return
    }
    $entry = $ok[0].Entry
    $vp = Join-Path $folder ([string]$entry.file)
    if (-not (Test-Path -LiteralPath $vp)) {
        [void](& $box ("$($entry.file) is not in $folder. This launcher does not fetch vectors: copy it there" + $(if ($entry.source.url) { " (the manifest's source: $($entry.source.url))" }) + '.') 'OK')
        return
    }
    $sum = (Get-FileHash -LiteralPath $vp -Algorithm SHA256).Hash
    if ($sum -ne ([string]$entry.sha256).ToUpper()) {
        [void](& $box "$($entry.file) does not match the SHA-256 sum in the manifest, so nothing was written.`n`nfile:     $sum`nmanifest: $(([string]$entry.sha256).ToUpper())" 'OK')
        return
    }
    $mo = Find-VectorMeasurement ([IO.Path]::GetFileName($Row.ModelFile)) $entry
    $a = $entry.apply
    $text = "Make an uncensored copy of $($Row.File)?`n`n" +
        "Vector: $($entry.id) ($($entry.effect)), layers $(@($a.layer_range)[0]) to $(@($a.layer_range)[1]), $($a.mode), scale $($a.scale).`n" +
        "Measured: $($mo.measured)`n" +
        "Licence: $($entry.source.licence)`n" +
        $(if ($entry.request_switch.basalt) { "Switch: $($entry.request_switch.basalt)`n" }) +
        "`nRemoving refusals removes a safety behaviour: you are responsible for what the model writes with it on. The original config is not changed."
    if ((& $box $text 'YesNo') -ne 'Yes') { return }
    $v = New-UncensorVariant $Row.Cfg $Row.File $entry $vp (Get-FreePort)
    $dest = Join-Path (Split-Path -Parent $Row.Path) $v.File
    $verb = if (Test-Path -LiteralPath $dest) { 'Rebuilt' } else { 'Wrote' }
    [IO.File]::WriteAllText($dest, ($v.Cfg | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding $false))
    Read-Configs
    Set-Status "$verb $($v.File), its own alias and port; the original is unchanged."
}

# ------------------------------------------------------------------------------------ models
# Basalt's catalog (docs\models\models.json in its release: each model's Hugging Face repo), and the .basalt files in
# that repo with their sizes from the Hugging Face API. A picked file downloads (curl.exe, resumable) and gets a config:
# basalt-<name>.json in the Basalt folder, its port the first free one from 8087 (Strata Launcher's servers use 8080 up).
function Get-FreePort {
    $used = @($script:configs | ForEach-Object { $_.Port })
    for ($p = 8087; $p -lt 8200; $p++) { if ($used -notcontains $p -and (Get-PortListeners $p).Count -eq 0) { return $p } }
    return 8087
}

function Get-ModelFiles {
    # -> rows { Model; Type; Repo; File; GB; Context } for every .basalt file of every catalog model.
    $engine = Get-Engine
    $cat = Join-Path $engine.Dir 'docs\models\models.json'
    if (-not (Test-Path -LiteralPath $cat)) { throw "No model catalog in $($engine.Dir) (docs\models\models.json)." }
    $models = (Get-Content -LiteralPath $cat -Raw | ConvertFrom-Json).models
    $rows = New-Object System.Collections.Generic.List[object]
    # Several catalog models can share one repo (Gemma 4's three sizes): each file is listed once, as the model whose
    # id its name starts with (the longest such id), else the repo's first model.
    $repos = [ordered]@{}
    foreach ($m in $models) {
        if ($m.pack -notmatch '^https://huggingface\.co/([\w\.\-]+/[\w\.\-]+)$') { continue }
        if (-not $repos.Contains($Matches[1])) { $repos[$Matches[1]] = @() }
        $repos[$Matches[1]] += $m
    }
    foreach ($repo in $repos.Keys) {
        try { $tree = Invoke-RestMethod -UseBasicParsing -TimeoutSec 15 "https://huggingface.co/api/models/$repo/tree/main" } catch { continue }
        foreach ($f in @($tree | Where-Object { $_.type -eq 'file' -and $_.path -like '*.basalt' })) {
            $m = @($repos[$repo] | Where-Object { $f.path -like "$($_.id)*" } | Sort-Object { $_.id.Length } -Descending) + @($repos[$repo]) | Select-Object -First 1
            $size = if ($f.lfs -and $f.lfs.size) { [int64]$f.lfs.size } else { [int64]$f.size }
            $rows.Add([pscustomobject]@{ Model = $m.name; Type = $m.type; Repo = $repo; File = $f.path; GB = '{0:n1}' -f ($size / 1e9); Bytes = $size
                                         Sha256 = $(if ($f.lfs) { [string]$f.lfs.oid } else { '' }); Context = [int64]$m.maxContext })
        }
    }
    return $rows
}

function Show-ModelPicker {
    Set-Status 'Reading Basalt''s model catalog and the files on Hugging Face...'
    $window.Cursor = [System.Windows.Input.Cursors]::Wait
    try { $files = @(Get-ModelFiles) } catch { Set-Status $_.Exception.Message; return } finally { $window.Cursor = $null }
    Set-Status "$($files.Count) model files in Basalt's catalog."
    [xml]$px = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Choose a Basalt model" Height="480" Width="820" WindowStartupLocation="CenterOwner" FontFamily="Segoe UI" FontSize="13">
  <DockPanel Margin="12">
    <TextBlock DockPanel.Dock="Top" TextWrapping="Wrap" Margin="0,0,0,8" Foreground="#FF444444"
               Text="The models in Basalt's own catalog, with their .basalt files on Hugging Face. A dense model has to fit in VRAM; a mixture-of-experts model (moe) keeps the experts that do not fit in RAM."/>
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,8,0,0">
      <Button x:Name="OkBtn" Content="Download and add" Padding="12,4" Margin="0,0,8,0" IsDefault="True"/>
      <Button x:Name="NoBtn" Content="Cancel" Padding="12,4" IsCancel="True"/>
    </StackPanel>
    <ListView x:Name="FileList">
      <ListView.View>
        <GridView>
          <GridViewColumn Header="Model" Width="170" DisplayMemberBinding="{Binding Model}"/>
          <GridViewColumn Header="Type" Width="60" DisplayMemberBinding="{Binding Type}"/>
          <GridViewColumn Header="File" Width="400" DisplayMemberBinding="{Binding File}"/>
          <GridViewColumn Header="GB" Width="60" DisplayMemberBinding="{Binding GB}"/>
        </GridView>
      </ListView.View>
    </ListView>
  </DockPanel>
</Window>
'@
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $px))
    $w.Owner = $window
    $list = $w.FindName('FileList')
    $list.ItemsSource = $files
    $w.FindName('OkBtn').Add_Click({ if ($list.SelectedItem) { $w.DialogResult = $true } })
    $list.Add_MouseDoubleClick({ if ($list.SelectedItem) { $w.DialogResult = $true } })
    if (-not $w.ShowDialog()) { return }
    Install-Model $list.SelectedItem
}

function Install-Model($Pick) {
    $folder = Get-ModelFolder
    $dest = Join-Path $folder ([IO.Path]::GetFileName($Pick.File))
    $name = ([IO.Path]::GetFileNameWithoutExtension($Pick.File) -replace '[^\w\.\-]', '-').ToLower()
    $cfgPath = Join-Path (Get-Root) "basalt-$name.json"
    if (Test-Path -LiteralPath $cfgPath) { Set-Status "$(Split-Path -Leaf $cfgPath) exists already."; return }
    $free = Get-FreeGB $folder
    if ($null -ne $free -and $free -lt [double]$Pick.GB + 2) { [System.Windows.MessageBox]::Show("$folder has $free GB free; $($Pick.File) needs $($Pick.GB) GB.", 'Basalt') | Out-Null; return }
    $msg = "Download $($Pick.File) ($($Pick.GB) GB) from huggingface.co/$($Pick.Repo) into`n$folder`n`nand add it as $(Split-Path -Leaf $cfgPath)? The download continues where it stopped if it is interrupted$(if ($Pick.Sha256) { ', and is checked against the SHA-256 Hugging Face lists for it' })."
    if (-not (Confirm-Setup $msg)) { return }
    # The config: one model, context up to 131072 to begin with (the Launch tab's Max context changes it per launch),
    # int8 KV, Basalt's own defaults for the rest.
    $port = Get-FreePort
    $cfg = [ordered]@{
        version = 2
        models = @([ordered]@{ model = $dest; alias = ([IO.Path]::GetFileNameWithoutExtension($Pick.File) -replace '\.basalt$').ToLower(); gpu = '0'; 'max-context' = [Math]::Min(131072, [int64]$Pick.Context); kv = 'int8' })
        engine = [ordered]@{ 'vram-reserve-mib' = 700 }
        server = [ordered]@{ host = '127.0.0.1'; port = $port }
    }
    $json = ($cfg | ConvertTo-Json -Depth 6) -replace "'", "''"
    $qd = $dest -replace "'", "''"
    $url = "https://huggingface.co/$($Pick.Repo)/resolve/main/$($Pick.File)"
    $body = (@(
        "New-Item -ItemType Directory -Force -Path '$($folder -replace "'", "''")' | Out-Null"
        "Write-Host '> curl.exe -L -C - $url'"
        "& curl.exe -L --fail --retry 5 -C - -o '$qd' '$url'"
        'if ($LASTEXITCODE) { throw "curl ended with $LASTEXITCODE (run this step again to continue the download)" }'
        $(if ($Pick.Sha256) { "Write-Host 'Checking its SHA-256 (a minute for a big file)...'`r`nif ((Get-FileHash -LiteralPath '$qd' -Algorithm SHA256).Hash -ne '$($Pick.Sha256)') { throw 'the file does not match the SHA-256 Hugging Face lists for it: delete it and download it again' }`r`nWrite-Host 'SHA-256 matches.'" })
        "[IO.File]::WriteAllText('$($cfgPath -replace "'", "''")', '$json', (New-Object Text.UTF8Encoding `$false))"
        "Write-Host 'Added $(Split-Path -Leaf $cfgPath) (port $port).'"
    ) | Where-Object { $_ }) -join "`r`n"
    Start-SetupConsole 'model' "Downloading $($Pick.File)" $body
}

# ------------------------------------------------------------------------------------ wiring
$ui.FolderBox.Text = $(if ($settings.ProjectFolder) { [string]$settings.ProjectFolder } else { [Environment]::GetFolderPath('UserProfile') })
$ui.VramBox.Text = [string]$settings.VramReserve
$ui.FitChk.IsChecked = [bool]$settings.FitMaxTokens
$ui.MinChk.IsChecked = [bool]$settings.Minimized
$ui.OllamaChk.IsChecked = [bool]$settings.UnloadOllama
$ui.StopAfterChk.IsChecked = [bool]$settings.StopAfter
$ui.ModelBox.Text = [string]$settings.ModelFolder
$ui.VectorBox.Text = [string]$settings.VectorFolder
foreach ($v in @('(config)', '8192', '32768', '65536', '131072', '196608', '262144', '524288', '1048576')) { [void]$ui.CtxBox.Items.Add($v) }
$ui.CtxBox.Text = $(if ($settings.Context) { $settings.Context } else { '(config)' })
$ui.SpecBox.ItemsSource = @('(config)', '0 (off)') + @(2, 4, 8, 12, 16 | ForEach-Object { [string]$_ }); $ui.SpecBox.SelectedIndex = 0
foreach ($v in @('(default)') + $ThinkingLevels) { [void]$ui.ThinkingBox.Items.Add($v) }
$ui.ThinkingBox.SelectedItem = $(if ($ThinkingLevels -contains $settings.Thinking) { $settings.Thinking } else { '(default)' })
foreach ($v in @('(default)') + $ThinkingLevels) { [void]$ui.PlanThinkingBox.Items.Add($v) }
$ui.PlanThinkingBox.SelectedItem = $(if ($ThinkingLevels -contains $settings.PlanThinking) { $settings.PlanThinking } else { '(default)' })
foreach ($v in 1..5) { [void]$ui.RunsBox.Items.Add([string]$v) }
$ui.RunsBox.SelectedItem = $(if ([string]$settings.Runs -match '^[1-5]$') { [string]$settings.Runs } else { '1' })
$ui.DepthsBox.ItemsSource = @('16384', '16384,65536', '16384,32768,65536,131072', '16384,65536,262144', '16384,65536,262144,1048576', '(none: decode only)')
$ui.BenchKvBox.ItemsSource = @('(config)', 'fp16', 'int8', 'nvfp4')
$ui.BenchKvBox.SelectedItem = $(if (@($ui.BenchKvBox.ItemsSource) -contains $settings.BenchKv) { $settings.BenchKv } else { '(config)' })
$ui.DepthsBox.SelectedItem = $(if (@($ui.DepthsBox.ItemsSource) -contains $settings.Depths) { $settings.Depths } else { '16384' })

$ui.RootBrowse.Add_Click({
    $p = Select-Folder (Get-Root) 'Select the Basalt folder: one with Basalt installed, or an empty one to install it into'
    if (-not $p) { return }
    $ui.RootBox.Text = $p
    Set-BasaltReg 'BasaltHome' $p
    Read-Configs; Read-Results; Update-CtxHint
    if (-not (Get-Engine $p)) { $ui.Tabs.SelectedItem = $ui.SetupTab; Show-SetupSteps }
})
$ui.RootBox.Add_LostFocus({ if (Get-Root) { Set-BasaltReg 'BasaltHome' (Get-Root) }; Read-Configs; Read-Results })
$ui.RefreshBtn.Add_Click({ Read-Configs; Read-Results; Update-CtxHint })
$ui.ConfigList.Add_SelectionChanged({ Update-CtxHint })
$ui.CtxBox.Add_LostFocus({ Update-CtxHint })
$ui.CtxBox.Add_SelectionChanged({ $window.Dispatcher.BeginInvoke([action]{ Update-CtxHint }) | Out-Null })
$ui.FolderBrowse.Add_Click({
    $p = Select-Folder $ui.FolderBox.Text 'Select the project folder VS Code opens'
    if ($p) { $ui.FolderBox.Text = $p }
})
$ui.VsCodeBtn.Add_Click({ Open-VsCode })
$ui.ContinuousCliBtn.Add_Click({ Open-VsCode -Cli })
$ui.ContinueCfgBtn.Add_Click({
    $f = Get-ContinueConfigPath
    if (Test-Path -LiteralPath $f) { Start-Process -FilePath (Get-CodeCommand) -ArgumentList (QPath $f) -WindowStyle Hidden }
    else { Set-Status "No $f yet: Open VS Code writes it." }
})
$ui.StartBtn.Add_Click({
    $row = Get-Selected
    if (-not $row) { return }
    if (Test-RowReady $row) { Set-Status "$($row.Model) is already running on port $($row.Port)."; return }
    [void](Start-Server $row)
})
$ui.StopBtn.Add_Click({
    $row = Get-Selected
    if (-not $row) { return }
    if (Stop-Row $row) { Set-Status "Stopped $($row.Model)." } else { Set-Status "$($row.Model) is not running; nothing was stopped." }
})
$ui.WebBtn.Add_Click({ $row = Get-Selected; if ($row) { Start-Process (Get-BaseUrl $row) } })
$ui.LogBtn.Add_Click({
    $row = Get-Selected
    if (-not $row) { return }
    if (Test-Path -LiteralPath $row.Log) { Show-TextWindow $row.Log "Server log - $($row.Model)" } else { Set-Status "No server log yet: $($row.Log)" }
})
$ui.ConfigBtn.Add_Click({ $row = Get-Selected; if ($row) { Open-External $row.Path } })
$ui.RemoveModelBtn.Add_Click({ $row = Get-Selected; if ($row) { Remove-Model $row } })

$ui.BenchBtn.Add_Click({ Start-BenchQueue })
$ui.CancelBtn.Add_Click({ Stop-Bench })
$ui.ClearBtn.Add_Click({ $ui.BenchOut.Clear() })
$ui.ResRefreshBtn.Add_Click({ Read-Results })
$ui.ResultList.Add_SelectionChanged({ Show-ResultDetail $ui.ResultList.SelectedItem })
$ui.ResFolderBtn.Add_Click({ $row = $ui.ResultList.SelectedItem; if ($row) { Start-Process explorer.exe -ArgumentList (QPath $row.Path) } })
$ui.ResCompareBtn.Add_Click({ Compare-Results })
$ui.PcRefreshBtn.Add_Click({ Show-PcFacts })
$ui.ModelBrowse.Add_Click({
    $p = Select-Folder (Get-ModelFolder) 'Choose where the .basalt model files go'
    if ($p) { $ui.ModelBox.Text = $p; Show-SetupSteps }
})
$ui.VectorBrowse.Add_Click({
    $p = Select-Folder (Get-VectorFolder) 'Choose the folder with manifest.json and the control vectors'
    if ($p) { $ui.VectorBox.Text = $p }
})
$ui.UncensorBtn.Add_Click({ $row = Get-Selected; if ($row) { Invoke-UncensoredVariant $row } })
$ui.SetupRefreshBtn.Add_Click({ $script:hw = $null; $script:basaltRel = $null; $script:relInfo = $null; Read-Configs; Show-SetupSteps })
$ui.Tabs.Add_SelectionChanged({
    param($sender, $e)
    if ($e.OriginalSource -eq $ui.Tabs -and $ui.Tabs.SelectedItem -eq $ui.SetupTab) { Show-SetupSteps }
    if ($e.OriginalSource -eq $ui.Tabs -and $ui.Tabs.SelectedItem -eq $ui.PcTab -and -not $script:pcFacts) { Show-PcFacts }
})

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(1000)
$timer.Add_Tick({
    try {
        Update-Health
        if ($script:openPending) {
            $row = $script:openPending.Row
            if (Test-RowReady $row) {
                $target = $script:openPending.Target
                $script:openPending = $null
                if ($target -eq 'cli') { Start-ContinuousCli $row } else { Start-VsCode $row }
            } elseif (((Get-Date) - $script:openPending.T0).TotalMinutes -gt $LoadTimeoutMinutes) {
                $script:openPending = $null
                Set-Status "$($row.Model) did not load in time; it was not opened."
            }
        }
        Invoke-BenchStep
        Update-SetupWatch
        $script:tick++
    } catch {
        Set-Status "Error: $($_.Exception.Message)"
    }
})

$window.Add_Closing({
    param($sender, $e)
    if ($script:job) {
        if ([System.Windows.MessageBox]::Show('A benchmark is running. Cancel it and close?', 'Basalt', 'YesNo') -ne 'Yes') { $e.Cancel = $true; return }
        Stop-Bench
    }
    $timer.Stop()
    $sel = @(Get-SelectedConfigs)
    $out = [ordered]@{
        BasaltHome    = Get-Root
        ModelFolder   = Clean-Path $ui.ModelBox.Text
        VectorFolder  = Clean-Path $ui.VectorBox.Text
        ProjectFolder = Clean-Path $ui.FolderBox.Text
        Thinking      = [string]$ui.ThinkingBox.SelectedItem
        PlanThinking  = [string]$ui.PlanThinkingBox.SelectedItem
        Context       = $(if ($ui.CtxBox.Text -eq '(config)') { '' } else { $ui.CtxBox.Text })
        VramReserve   = $ui.VramBox.Text
        FitMaxTokens  = [bool]$ui.FitChk.IsChecked
        Minimized     = [bool]$ui.MinChk.IsChecked
        UnloadOllama  = [bool]$ui.OllamaChk.IsChecked
        Runs          = [string]$ui.RunsBox.SelectedItem
        Depths        = [string]$ui.DepthsBox.SelectedItem
        BenchKv       = [string]$ui.BenchKvBox.SelectedItem
        StopAfter     = [bool]$ui.StopAfterChk.IsChecked
        LastConfig    = $(if ($sel.Count -gt 0) { $sel[0].Path } else { '' })
    }
    try { [IO.File]::WriteAllText($SettingsPath, ([pscustomobject]$out | ConvertTo-Json), (New-Object Text.UTF8Encoding $false)) } catch {}
})

# The Basalt folder: -BasaltHome, the registry (the installer and this GUI keep it there), the settings, else a
# suggestion on the fixed drive with the most free space.
$home0 = @($settings.BasaltHome, (Get-BasaltReg 'BasaltHome')) | Where-Object { $_ } | Select-Object -First 1
if ($BasaltHome) { $home0 = Clean-Path $BasaltHome }
if (-not $home0) {
    $home0 = Find-BasaltHome
    if ($home0) { Set-BasaltReg 'BasaltHome' $home0 }
}
if (-not $home0) {
    $d = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction SilentlyContinue | Sort-Object FreeSpace -Descending | Select-Object -First 1
    $home0 = if ($d) { "$($d.DeviceID)\Basalt" } else { "$env:LOCALAPPDATA\Basalt" }
}
$ui.RootBox.Text = $home0
Set-BasaltReg 'AppDir' $PSScriptRoot
Read-Configs
Update-CtxHint
Read-Results
Update-Health
if ($FirstRun -or -not (Get-Engine $home0)) { $ui.Tabs.SelectedItem = $ui.SetupTab }
$timer.Start()
[void]$window.ShowDialog()
