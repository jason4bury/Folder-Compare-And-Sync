<#
.SYNOPSIS
    Folder Compare and Sync - Compare two folders and copy across what is missing or newer.

.DESCRIPTION
    PowerShell/WPF tool for comparing two folders and copying across what is missing or newer.

    Looks through two folders (and the folders inside them), for example a music folder and its copy
    on a NAS, and sorts every file into Only on the left, Only on the right, Newer on the left, Newer
    on the right, Different and Same. Ticked files can be copied either way (dates kept, never left
    half-copied) or moved to the Recycle Bin, and Sync both ways copies everything missing or older
    on either side without deleting anything. Folder pairs can be saved.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Folder Compare and Sync v<version>\" release folders, their zips and
                                        "Folder Compare and Sync.lnk", made by Build.cmd (no exe)
    Settings, saved pairs and log: %APPDATA%\Folder Compare and Sync

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Folder Compare and Sync v<version>".
$script:AppName     = 'Folder Compare and Sync'
$script:AppVersion  = '1.02'
$script:Description = 'PowerShell/WPF tool for comparing two folders and copying across what is missing or newer'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Folder-Compare-And-Sync'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Folder-Compare-And-Sync'   # taskbar ID; the shortcut made by New-FolderCompareAndSyncShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Folder Compare and Sync v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`""))
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Never inside Source\ (keeps personal data out of git) or a
       release folder (each version has its own, so data kept there would be left behind by the next
       version). FCS_DATA_DIR overrides it (for tests). #>
    if ($env:FCS_DATA_DIR) { return $env:FCS_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.IO.Compression, System.IO.Compression.FileSystem

# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look     = 'System'   # Light, Dark or System (the same as Windows)
        Left     = ''         # the last folders compared
        Right    = ''
        Skip     = ''         # names to leave out, separated by semicolons
        Tolerant = 'True'     # times within 2 seconds count as the same
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { if ($s.Contains($p.Name)) { $s[$p.Name] = [string]$p.Value } }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    try { ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows), used from the next start.
#  The colour is fixed: it's chosen when the app is built, not in Settings.
#  The light and dark shades are worked out from it. (FCS_PREVIEW_ACCENT is only for making colour previews.)
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }   # no Windows look setting to read: use the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:AccentColour = '#3A6EA5'   # Steel, picked by Jason 2026-12-15
if ($env:FCS_PREVIEW_ACCENT -match '^#[0-9A-Fa-f]{6}$') { $script:AccentColour = $env:FCS_PREVIEW_ACCENT }
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.55); Select = (Get-Mix $script:AccentColour '#121418' 0.45); Hover = (Get-Mix $script:AccentColour '#121418' 0.22); Band = (Get-Mix $script:AccentColour '#121418' 0.16) }
} else {
    @{ Accent = $script:AccentColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.16); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.07); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.12) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#121418'; Card = '#1A1D23'; Line = '#2C313A'; ScrollThumb = '#2C313A'; Ink = '#E6E9EF'; Soft = '#9AA2B1'; AccentInk = '#FFFFFF'
       Field = '#101216'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#F07178'; Gold = '#F2B33D' }
} else {
    @{ Page = '#F4F5F8'; Card = '#FFFFFF'; Line = '#D9DCE4'; ScrollThumb = '#858B97'; Ink = '#1B1F27'; Soft = '#5A6170'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E'; Gold = '#B7791F' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('FcsDwm' -as [type])) { Add-Type -Namespace '' -Name 'FcsDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][FcsDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Folder-Compare-And-Sync.ico'

# The little x inside a type-in box empties it (any TextBox using the ClearBox style).
[Windows.EventManager]::RegisterClassHandler([Windows.Controls.TextBox], [Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($s, $e)
        if ($e.OriginalSource -is [Windows.Controls.Button] -and $e.OriginalSource.Name -eq 'ClearX') { $s.Clear(); [void]$s.Focus(); $e.Handled = $true }
    })

# Shared styles: rounded buttons (normal and accent), slim scroll bars, text boxes (ClearBox has
# its own clear button), tick boxes, round choice buttons, drop-down lists, list rows, menus and the calendar.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="8,5"/><Setter Property="Margin" Value="0,0,4,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,4,0,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="360" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="B" Background="Transparent" Padding="12,7" CornerRadius="4"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Head" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Margin" Value="0,10,0,4"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <!-- The date calendar, in the app's own look (Windows' one stays light in the dark look) -->
    <Style x:Key="CalNav" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Padding="8,5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalDay" TargetType="CalendarDayButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarDayButton">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="4" Margin="1" MinWidth="32" MinHeight="30">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/><Setter TargetName="T" Property="Opacity" Value="0.55"/></Trigger>
          <Trigger Property="IsToday" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Accent}"/><Setter TargetName="T" Property="Foreground" Value="{AccentInk}"/><Setter TargetName="T" Property="Opacity" Value="1"/></Trigger>
          <Trigger Property="IsBlackedOut" Value="True"><Setter TargetName="T" Property="Opacity" Value="0.3"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalMonth" TargetType="CalendarButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarButton">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Margin="2" MinWidth="54" MinHeight="44">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="HasSelectedDays" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalItem" TargetType="CalendarItem">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarItem">
        <ControlTemplate.Resources>
          <DataTemplate x:Key="{x:Static CalendarItem.DayTitleTemplateResourceKey}">
            <TextBlock Text="{Binding}" Foreground="{Soft}" FontSize="12" HorizontalAlignment="Center" Margin="0,4,0,4"/>
          </DataTemplate>
        </ControlTemplate.Resources>
        <Grid x:Name="PART_Root">
          <StackPanel>
            <DockPanel Margin="0,0,0,4">
              <Button x:Name="PART_PreviousButton" DockPanel.Dock="Left" Style="{StaticResource CalNav}" Content="&#xE76B;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_NextButton" DockPanel.Dock="Right" Style="{StaticResource CalNav}" Content="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_HeaderButton" Style="{StaticResource CalNav}" FontWeight="SemiBold"/>
            </DockPanel>
            <Grid>
            <Grid x:Name="PART_MonthView" Visibility="Visible">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            <Grid x:Name="PART_YearView" Visibility="Hidden">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            </Grid>
          </StackPanel>
          <Rectangle x:Name="PART_DisabledVisual" Visibility="Collapsed"/>
        </Grid>
        <ControlTemplate.Triggers>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Year">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Decade">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Calendar">
      <Setter Property="CalendarItemStyle" Value="{StaticResource CalItem}"/>
      <Setter Property="CalendarDayButtonStyle" Value="{StaticResource CalDay}"/>
      <Setter Property="CalendarButtonStyle" Value="{StaticResource CalMonth}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Calendar">
        <StackPanel x:Name="PART_Root" Margin="4"><CalendarItem x:Name="PART_CalendarItem" Style="{TemplateBinding CalendarItemStyle}"/></StackPanel>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ClearBox" TargetType="TextBox" BasedOn="{StaticResource {x:Type TextBox}}">
      <Setter Property="Height" Value="32"/><Setter Property="Padding" Value="8,0,30,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <Grid>
            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
            <Button x:Name="ClearX" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Top"
                    Margin="0,4,4,0" Width="22" Height="22" Padding="0" Cursor="Hand" ToolTip="Clear" Focusable="False">
              <Button.Template><ControlTemplate TargetType="Button">
                <Border x:Name="C" Background="Transparent" CornerRadius="4"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
                <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="C" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers>
              </ControlTemplate></Button.Template>
            </Button>
          </Grid>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="Text" Value=""><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsReadOnly" Value="True"><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Accent}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style x:Key="MiniList" TargetType="ListBox">
      <Setter Property="BorderThickness" Value="1"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="Background" Value="{Field}"/><Setter Property="Padding" Value="3"/>
      <Setter Property="ScrollViewer.HorizontalScrollBarVisibility" Value="Disabled"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBox">
        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
          <ScrollViewer Focusable="False" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
        </Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="500" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="440">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Folder-Compare-And-Sync.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Settings, saved pairs and log: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX


if ($env:FCS_AUTO_ANSWER) {
    # Tests only: every question is answered with its first button, without showing it.
    function Show-AppMessage {
        param([Parameter(Mandatory)][string]$Text, [string]$Title, [string]$YesText = 'OK', [string]$NoText, [Windows.Window]$Owner)
        Write-AppLog "Test answer '$YesText' to: $($Text -replace "`r?`n", ' ')"
        return $true
    }
}

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Folder Compare and Sync looks through two folders, for example your music folder and its copy on the NAS, and shows what's different: files only on one side, files that are newer on one side, and files that look the same. Then it copies across what you tick.
## Comparing
Choose the folder on the left and the folder on the right (Browse, or type or paste a path, including network paths like \\NAS\Music), then press Compare. Folders inside them are looked through too. It can take a while for a big folder on a network drive; the bar at the bottom shows how it's going and Cancel stops it.
## When files count as the same
- Files count as the same when they have the same name, size and date.
- Times within 2 seconds count as the same, because some drives (memory cards, many NAS boxes) only keep times to 2 seconds; untick this if you want exact times.
- Tick Also compare what's inside files to read every same-size file on both sides and compare the contents too; it's slow, but it catches files that changed without their date changing.
## Skip these
Skip these leaves out files and folders whose names match, separated by semicolons. * stands for any letters, so *.tmp skips every .tmp file. Thumbs.db, desktop.ini, .DS_Store and Windows' own Recycle Bin and System Volume Information folders are skipped already.

=== Results and copying
## The results
The buttons above the list show each kind of difference with how many files and how big they are. Click one to see those files:
- Only on the left, Only on the right: the file isn't on the other side at all.
- Newer on the left, Newer on the right: both sides have it, and this side's copy was changed later.
- Different: both sides have it with the same date but a different size (or different contents).
- Same: nothing to do.
Click a column heading to sort by it. Right-click a file to open its folder on either side.
## Copying and tidying
Every file in the list has a tick box; the files you see start ticked, and Tick all and Tick none at the bottom change the whole list you're looking at. Then:
- Copy to the right copies ticked files from the left to the right (a newer copy replaces the older one). Copy to the left does the opposite.
- Recycle on the left or Recycle on the right moves ticked files on that side to the Recycle Bin. Network drives have no Recycle Bin, so there the app tells you first that they'll be deleted for good.
- Sync both ways (at the top) copies everything that's missing or older on either side to the other side in one go, and never deletes anything.
## Safe copying
The app always says how many files and how much space before it starts, and checks there's room. Files are copied with their dates kept, and a file is only put in place once it has copied completely, so a cancelled or failed copy never leaves half a file behind.

=== More
## Saved pairs
- Save pair keeps the two folders and the skip list under a name, so you can pick them again next time from Saved pairs.
- Remove takes the chosen pair off the list (no files are touched).
## Look
Light, Dark or the same as Windows, at the bottom right. The new look is used the next time the app starts.
## Where your settings are kept
On this PC in %APPDATA%\Folder Compare and Sync: settings.json (the look and the last folders), pairs.json (saved pairs) and a log of what was copied and recycled. About shows the full path. Nothing is sent anywhere.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region ROWS
# ---------------------------------------------------------------------------
#  One row of the results. A real .NET class (not a PowerShell object) so the
#  list can show tens of thousands of rows quickly and the tick boxes update.
# ---------------------------------------------------------------------------
if (-not ('FolderSync.Row' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
namespace FolderSync {
public class Row : INotifyPropertyChanged {
    public event PropertyChangedEventHandler PropertyChanged;
    void Changed(string n) { var h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }
    bool tick;
    public bool Tick { get { return tick; } set { if (tick != value) { tick = value; Changed("Tick"); } } }
    public string Path { get; set; }
    public string State { get; set; }   // OnlyLeft, OnlyRight, NewerLeft, NewerRight, Different, Same
    public long LeftSize { get; set; }
    public long RightSize { get; set; }
    public DateTime LeftTime { get; set; }
    public DateTime RightTime { get; set; }
    public bool HasLeft { get; set; }
    public bool HasRight { get; set; }
    string leftText, rightText;
    public string LeftText { get { return leftText; } set { leftText = value; Changed("LeftText"); } }
    public string RightText { get { return rightText; } set { rightText = value; Changed("RightText"); } }
    public long BiggerSize { get { return Math.Max(LeftSize, RightSize); } }
    public DateTime NewerTime { get { return LeftTime > RightTime ? LeftTime : RightTime; } }
    public void Refresh() { Changed("State"); Changed("BiggerSize"); }
}
}
'@
}
#endregion ROWS

#region WORK
# ---------------------------------------------------------------------------
#  Background work (looking through folders, copying, recycling) runs in a
#  second PowerShell so the window keeps working. It reports through $script:Sync.
# ---------------------------------------------------------------------------
$script:Sync = [hashtable]::Synchronized(@{ Busy = $false })
$script:AlwaysSkip = @('Thumbs.db', 'desktop.ini', '.DS_Store', '$RECYCLE.BIN', 'System Volume Information', '@eaDir', '#recycle')

$script:ScanWork = {
    param($Sync, [string]$Left, [string]$Right, [string[]]$Skip, [bool]$Tolerant, [bool]$Contents)
    $ErrorActionPreference = 'Stop'
    $patterns = @($Skip | Where-Object { $_ } | ForEach-Object { New-Object Management.Automation.WildcardPattern ($_, 'IgnoreCase') })
    function Test-Skip([string]$Name) { foreach ($p in $patterns) { if ($p.IsMatch($Name)) { return $true } } return $false }
    function Get-Tree([string]$Root, [string]$Side) {
        $files = New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::OrdinalIgnoreCase)
        $root = $Root.TrimEnd('\') + '\'
        $stack = New-Object Collections.Generic.Stack[string]
        $stack.Push($Root)
        while ($stack.Count) {
            if ($Sync.Cancel) { return $null }
            $dir = $stack.Pop()
            try {
                foreach ($d in (New-Object IO.DirectoryInfo $dir).EnumerateDirectories()) {
                    if (Test-Skip $d.Name) { continue }
                    if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }   # links and junctions: not followed, so nothing is counted twice
                    $stack.Push($d.FullName)
                }
                foreach ($f in (New-Object IO.DirectoryInfo $dir).EnumerateFiles()) {
                    if (Test-Skip $f.Name) { continue }
                    $files[$f.FullName.Substring($root.Length)] = @($f.Length, $f.LastWriteTimeUtc)
                    $Sync.Found++
                }
            } catch { $Sync.Problems.Add("$($Side): $dir - $($_.Exception.Message)") }
            $Sync.Text = "Looking through the $($Side.ToLower()) folder: $($Sync.Found) files so far..."
        }
        return $files
    }
    function Get-Hash([string]$Path) {
        $s = [IO.File]::OpenRead($Path)
        try { $md5 = [Security.Cryptography.MD5]::Create(); return [BitConverter]::ToString($md5.ComputeHash($s)) } finally { $s.Dispose() }
    }
    try {
        $l = Get-Tree $Left 'Left'; if ($null -eq $l) { $Sync.Cancelled = $true; return }
        $r = Get-Tree $Right 'Right'; if ($null -eq $r) { $Sync.Cancelled = $true; return }
        $Sync.Text = 'Comparing...'
        $rows = New-Object Collections.Generic.List[FolderSync.Row]
        $limit = if ($Tolerant) { 2.0 } else { 0.0 }
        $all = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($k in $l.Keys) { [void]$all.Add($k) }
        foreach ($k in $r.Keys) { [void]$all.Add($k) }
        $n = 0; $toHash = @(foreach ($k in $all) { if ($l.ContainsKey($k) -and $r.ContainsKey($k) -and $l[$k][0] -eq $r[$k][0]) { $k } }).Count
        $hashed = 0
        foreach ($k in $all) {
            if ($Sync.Cancel) { $Sync.Cancelled = $true; return }
            $row = New-Object FolderSync.Row
            $row.Path = $k
            if ($l.ContainsKey($k)) { $row.HasLeft = $true; $row.LeftSize = $l[$k][0]; $row.LeftTime = $l[$k][1] }
            if ($r.ContainsKey($k)) { $row.HasRight = $true; $row.RightSize = $r[$k][0]; $row.RightTime = $r[$k][1] }
            if (-not $row.HasRight) { $row.State = 'OnlyLeft' }
            elseif (-not $row.HasLeft) { $row.State = 'OnlyRight' }
            else {
                $gap = ($row.LeftTime - $row.RightTime).TotalSeconds
                if ([Math]::Abs($gap) -le $limit) {
                    if ($row.LeftSize -ne $row.RightSize) { $row.State = 'Different' }
                    elseif ($Contents) {
                        $hashed++; $Sync.Text = "Comparing what's inside files: $hashed of $toHash..."
                        try { $row.State = if ((Get-Hash (Join-Path $Left $k)) -eq (Get-Hash (Join-Path $Right $k))) { 'Same' } else { 'Different' } }
                        catch { $row.State = 'Different'; $Sync.Problems.Add("Couldn't read $k - $($_.Exception.Message)") }
                    } else { $row.State = 'Same' }
                } elseif ($gap -gt 0) { $row.State = 'NewerLeft' } else { $row.State = 'NewerRight' }
                if ($Contents -and $row.State -ne 'Same' -and $row.State -ne 'Different' -and $row.LeftSize -eq $row.RightSize) {
                    $hashed++; $Sync.Text = "Comparing what's inside files: $hashed of $toHash..."
                    try { if ((Get-Hash (Join-Path $Left $k)) -eq (Get-Hash (Join-Path $Right $k))) { $row.State = 'Same' } } catch { Write-Verbose 'unreadable' }
                }
            }
            $rows.Add($row); $n++
        }
        $Sync.Rows = $rows
    } catch { $Sync.Error = $_.Exception.Message }
}

$script:CopyWork = {
    param($Sync, [object[]]$Jobs)
    # Each job: @{ Row; From; To; Kind = 'Copy' or 'Recycle'; Side }
    $ErrorActionPreference = 'Stop'
    Add-Type -AssemblyName Microsoft.VisualBasic
    $buffer = New-Object byte[] (4MB)
    $Sync.DoneFiles = 0; $Sync.DoneBytes = [long]0
    foreach ($j in $Jobs) {
        if ($Sync.Cancel) { $Sync.Cancelled = $true; break }
        try {
            if ($j.Kind -eq 'Recycle') {
                $Sync.Text = "Recycling $($j.Row.Path)"
                if ($env:FCS_TEST_RECYCLE_DIR) { Move-Item -LiteralPath $j.From -Destination (Join-Path $env:FCS_TEST_RECYCLE_DIR ([guid]::NewGuid().ToString('N') + [IO.Path]::GetExtension($j.From))) }   # tests: a made-up "Recycle Bin"
                else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($j.From, 'OnlyErrorDialogs', 'SendToRecycleBin') }
                $Sync.Done.Add($j)
            } else {
                $Sync.Text = "Copying $($j.Row.Path)"
                $dir = Split-Path -Parent $j.To
                if (-not (Test-Path -LiteralPath $dir)) { [void][IO.Directory]::CreateDirectory($dir) }
                $tmp = $j.To + '.fcs-part'
                $in = [IO.File]::OpenRead($j.From)
                try {
                    $out = [IO.File]::Create($tmp)
                    try {
                        while (($n = $in.Read($buffer, 0, $buffer.Length)) -gt 0) {
                            if ($Sync.Cancel) { break }
                            $out.Write($buffer, 0, $n); $Sync.DoneBytes += $n
                        }
                    } finally { $out.Dispose() }
                } finally { $in.Dispose() }
                if ($Sync.Cancel) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue; $Sync.Cancelled = $true; break }
                $time = [IO.File]::GetLastWriteTimeUtc($j.From)
                [IO.File]::SetLastWriteTimeUtc($tmp, $time)
                if ([IO.File]::Exists($j.To)) {
                    $attr = [IO.File]::GetAttributes($j.To)
                    if ($attr -band [IO.FileAttributes]::ReadOnly) { [IO.File]::SetAttributes($j.To, $attr -band -bnot [IO.FileAttributes]::ReadOnly) }
                    [IO.File]::Delete($j.To)
                }
                [IO.File]::Move($tmp, $j.To)
                $j.Time = $time
                $Sync.Done.Add($j)
            }
            $Sync.DoneFiles++
        } catch {
            $Sync.Problems.Add("$($j.Row.Path): $($_.Exception.Message)")
            if ($tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }
        $tmp = $null
    }
}

function Start-Work([scriptblock]$Work, [object[]]$Arguments, [scriptblock]$Finished) {
    <# Runs Work in a second PowerShell; Finished runs on the window when it ends. #>
    $s = $script:Sync
    $s.Busy = $true; $s.Cancel = $false; $s.Cancelled = $false; $s.Error = $null; $s.Text = 'Starting...'; $s.Found = 0
    $s.Problems = [Collections.ArrayList]::Synchronized((New-Object Collections.ArrayList))
    $s.Done = [Collections.ArrayList]::Synchronized((New-Object Collections.ArrayList))
    $s.Rows = $null; $s.DoneFiles = 0; $s.DoneBytes = [long]0
    $rs = [runspacefactory]::CreateRunspace(); $rs.ApartmentState = 'STA'; $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript($Work)
    [void]$ps.AddArgument($s)
    foreach ($a in $Arguments) { [void]$ps.AddArgument($a) }
    $script:Job = @{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); Finished = $Finished; Started = Get-Date }
    Set-Busy $true
    $script:WorkTimer.Start()
}

function Watch-Work {
    $j = $script:Job; if (-not $j) { $script:WorkTimer.Stop(); return }
    $s = $script:Sync; $ui = $script:UI
    $ui.TxtWork.Text = [string]$s.Text
    if ($script:CopyTotal -gt 0 -and $s.DoneBytes -ge 0) {
        $ui.Bar.IsIndeterminate = $false
        $ui.Bar.Value = [Math]::Min(100, 100.0 * $s.DoneBytes / [Math]::Max(1, $script:CopyTotal))
        $ui.TxtWorkCount.Text = "$($s.DoneFiles) of $($script:CopyCount) files  ·  $(Format-Size $s.DoneBytes) of $(Format-Size $script:CopyTotal)"
    } else { $ui.Bar.IsIndeterminate = $true; $ui.TxtWorkCount.Text = '' }
    if (-not $j.Handle.IsCompleted) { return }
    $script:WorkTimer.Stop()
    try { [void]$j.PS.EndInvoke($j.Handle) } catch { $s.Error = $_.Exception.Message }
    if ($j.PS.Streams.Error.Count -and -not $s.Error) { $s.Error = [string]$j.PS.Streams.Error[0] }
    $j.PS.Dispose(); $j.RS.Dispose()
    $script:Job = $null
    $s.Busy = $false
    Set-Busy $false
    Invoke-Safely { & $j.Finished }
}

function Set-Busy([bool]$On) {
    $ui = $script:UI
    $ui.WorkBar.Visibility = if ($On) { 'Visible' } else { 'Collapsed' }
    foreach ($n in 'BtnCompare', 'BtnSync', 'BtnToRight', 'BtnToLeft', 'BtnRecycleLeft', 'BtnRecycleRight', 'BtnLeft', 'BtnRight', 'BtnSwap', 'CmbPairs', 'BtnSavePair', 'BtnRemovePair', 'TxtLeft', 'TxtRight', 'TxtSkip', 'ChkTolerant', 'ChkContents') {
        $ui[$n].IsEnabled = -not $On
    }
    if (-not $On) { Update-ActionButtons }
}
#endregion WORK

#region COMPARE
# ---------------------------------------------------------------------------
#  Comparing, the filter buttons and the list
# ---------------------------------------------------------------------------
$script:Rows = New-Object Collections.Generic.List[FolderSync.Row]
$script:ViewRows = New-Object Collections.Generic.List[FolderSync.Row]
$script:View = 'OnlyLeft'
$script:UK = [Globalization.CultureInfo]::GetCultureInfo('en-GB')
$script:StateNames = [ordered]@{
    OnlyLeft = 'Only on the left'; OnlyRight = 'Only on the right'; NewerLeft = 'Newer on the left'; NewerRight = 'Newer on the right'
    Different = 'Different'; Same = 'Same'
}

function Format-Size([double]$Bytes) {
    if ($Bytes -ge 1TB) { return '{0:0.0} TB' -f ($Bytes / 1TB) }
    if ($Bytes -ge 1GB) { return '{0:0.0} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:0.0} MB' -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return '{0:0} KB' -f ($Bytes / 1KB) }
    return "$([long]$Bytes) bytes"
}

function Format-Side([bool]$Has, [long]$Size, [datetime]$Time) {
    if (-not $Has) { return '-' }
    return "$(Format-Size $Size)  ·  $($Time.ToLocalTime().ToString('d MMM yyyy HH:mm', $script:UK))"
}

function Get-FolderProblem([string]$Path, [string]$Side) {
    if (-not $Path.Trim()) { return "Choose the folder on the $Side first." }
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return "The $Side folder can't be found: $Path" }
    return $null
}

function Get-SkipList { return @($script:AlwaysSkip) + @(($script:UI.TxtSkip.Text -split ';') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }

function Test-Overlap([string]$A, [string]$B) {
    $a1 = [IO.Path]::GetFullPath($A).TrimEnd('\') + '\'; $b1 = [IO.Path]::GetFullPath($B).TrimEnd('\') + '\'
    return $a1.StartsWith($b1, [StringComparison]::OrdinalIgnoreCase) -or $b1.StartsWith($a1, [StringComparison]::OrdinalIgnoreCase)
}

function Start-Compare {
    $ui = $script:UI
    $left = $ui.TxtLeft.Text.Trim().Trim('"'); $right = $ui.TxtRight.Text.Trim().Trim('"')
    foreach ($p in @((Get-FolderProblem $left 'left'), (Get-FolderProblem $right 'right'))) { if ($p) { [void](Show-AppMessage $p); return } }
    if (Test-Overlap $left $right) { [void](Show-AppMessage 'The two folders are the same folder, or one is inside the other. Choose two separate folders.'); return }
    $script:Settings.Left = $left; $script:Settings.Right = $right; $script:Settings.Skip = $ui.TxtSkip.Text
    $script:Settings.Tolerant = [string][bool]$ui.ChkTolerant.IsChecked; Save-AppSetting
    $script:Compared = @{ Left = $left; Right = $right }
    $script:CopyTotal = 0
    $script:Rows = New-Object Collections.Generic.List[FolderSync.Row]
    $ui.RowList.ItemsSource = $null
    Write-AppLog "Compare: $left  <->  $right"
    Start-Work $script:ScanWork @($left, $right, [string[]](Get-SkipList), [bool]$ui.ChkTolerant.IsChecked, [bool]$ui.ChkContents.IsChecked) {
        $s = $script:Sync
        if ($s.Error) { [void](Show-AppMessage "Couldn't compare the folders:`n`n$($s.Error)"); return }
        if ($s.Cancelled) { Set-Status 'Comparing was cancelled.' 'Soft'; Show-Summary; return }
        $script:Rows = $s.Rows
        foreach ($r in $script:Rows) { Set-RowText $r; $r.Tick = ($r.State -ne 'Same') }
        Show-Summary
        $first = @($script:StateNames.Keys | Where-Object { $_ -ne 'Same' -and @($script:Rows | Where-Object State -EQ $_).Count }) | Select-Object -First 1
        Set-View $(if ($first) { $first } else { 'Same' })
        Show-Problems 'Some folders or files couldn''t be read'
        Write-AppLog "Compared $($script:Rows.Count) files"
    }
}

function Set-RowText([FolderSync.Row]$Row) {
    $Row.LeftText = Format-Side $Row.HasLeft $Row.LeftSize $Row.LeftTime
    $Row.RightText = Format-Side $Row.HasRight $Row.RightSize $Row.RightTime
}

function Get-Count([string]$State) {
    $n = 0; [double]$size = 0
    foreach ($r in $script:Rows) { if ($r.State -eq $State) { $n++; $size += $r.BiggerSize } }
    return @{ Count = $n; Size = $size }
}

function Show-Summary {
    $ui = $script:UI
    $different = 0
    foreach ($k in $script:StateNames.Keys) {
        $c = Get-Count $k
        if ($k -ne 'Same') { $different += $c.Count }
        $b = $ui["F$k"]
        $b.Content = "$($script:StateNames[$k])  $($c.Count)$(if ($c.Count) { "  ·  $(Format-Size $c.Size)" })"
        $b.Opacity = if ($c.Count) { 1 } else { 0.6 }
    }
    $ui.TxtSummary.Text = if (-not $script:Rows.Count) { 'Choose two folders and press Compare' }
        elseif ($different) { "$different file$(if ($different -ne 1) { 's' }) differ between the two folders" }
        else { 'The two folders match' }
    $ui.TxtSub.Text = if ($script:Compared) { "$($script:Compared.Left)   and   $($script:Compared.Right)  ·  $($script:Rows.Count) files" } else { 'Pick the two folders, then Compare.' }
    $ui.BtnSync.IsEnabled = [bool](@($script:Rows | Where-Object { $_.State -ne 'Same' -and $_.State -ne 'Different' }).Count)
}

function Set-View([string]$State) {
    $ui = $script:UI
    $script:View = $State
    foreach ($k in $script:StateNames.Keys) { $ui["F$k"].IsChecked = ($k -eq $State) }
    $list = New-Object Collections.Generic.List[FolderSync.Row]
    foreach ($r in $script:Rows) { if ($r.State -eq $State) { $list.Add($r) } }
    $script:ViewRows = $list
    $ui.RowList.ItemsSource = $list
    Set-Sort $script:SortBy $false
    $ui.TxtEmpty.Visibility = if ($list.Count) { 'Collapsed' } else { 'Visible' }
    $ui.TxtEmpty.Text = if (-not $script:Rows.Count) { 'Nothing compared yet.' } else { "No files are $($script:StateNames[$State].ToLower())." }
    Update-ActionButtons
}

$script:SortBy = 'Path'; $script:SortDown = $false
function Set-Sort([string]$By, [bool]$Toggle = $true) {
    if ($Toggle) { if ($script:SortBy -eq $By) { $script:SortDown = -not $script:SortDown } else { $script:SortBy = $By; $script:SortDown = $false } }
    $view = [Windows.Data.CollectionViewSource]::GetDefaultView($script:UI.RowList.ItemsSource)
    if (-not $view) { return }
    $view.SortDescriptions.Clear()
    $prop = switch ($script:SortBy) { 'Size' { 'BiggerSize' } 'Date' { 'NewerTime' } default { 'Path' } }
    $view.SortDescriptions.Add((New-Object ComponentModel.SortDescription $prop, $(if ($script:SortDown) { 'Descending' } else { 'Ascending' })))
    foreach ($h in 'HPath', 'HSize', 'HDate') { $script:UI[$h].Opacity = 0.75 }
    $script:UI["H$($script:SortBy)"].Opacity = 1
}

function Get-Ticked { return @($script:ViewRows | Where-Object { $_.Tick }) }

function Update-ActionButtons {
    $ui = $script:UI
    if ($script:Sync.Busy) { return }
    $t = Get-Ticked
    [double]$size = 0; foreach ($r in $t) { $size += $r.BiggerSize }
    $ui.TxtTicked.Text = if ($t.Count) { "$($t.Count) ticked  ·  $(Format-Size $size)" } else { 'Nothing ticked' }
    $ui.BtnToRight.IsEnabled = [bool](@($t | Where-Object HasLeft).Count)
    $ui.BtnToLeft.IsEnabled = [bool](@($t | Where-Object HasRight).Count)
    $ui.BtnRecycleLeft.IsEnabled = [bool](@($t | Where-Object HasLeft).Count)
    $ui.BtnRecycleRight.IsEnabled = [bool](@($t | Where-Object HasRight).Count)
    $ui.BtnTickAll.IsEnabled = [bool]$script:ViewRows.Count; $ui.BtnTickNone.IsEnabled = [bool]$script:ViewRows.Count
}

function Show-Problems([string]$Heading) {
    $p = @($script:Sync.Problems)
    if (-not $p.Count) { return }
    foreach ($x in $p) { Write-AppLog "Problem: $x" }
    $shown = ($p | Select-Object -First 12) -join "`n"
    $more = if ($p.Count -gt 12) { "`n... and $($p.Count - 12) more (all are in the log)." } else { '' }
    [void](Show-AppMessage "${Heading}:`n`n$shown$more")
}
#endregion COMPARE

#region ACTIONS
# ---------------------------------------------------------------------------
#  Copying and recycling
# ---------------------------------------------------------------------------
function Test-NetworkPath([string]$Path) {
    if ($Path.StartsWith('\\')) { return $true }
    try { return ((New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($Path))).DriveType -eq 'Network') } catch { return $false }   # not a path Windows can name a drive for: treated as local
}

function Get-FreeSpace([string]$Path) {
    <# Free space where Path is, or -1 if Windows can't say (some network shares). #>
    try {
        if (-not ('FolderSync.Disk' -as [type])) {
            Add-Type -Namespace FolderSync -Name Disk -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool GetDiskFreeSpaceEx(string d, out ulong free, out ulong total, out ulong totalFree);'
        }
        $free = [uint64]0; $t1 = [uint64]0; $t2 = [uint64]0
        if ([FolderSync.Disk]::GetDiskFreeSpaceEx($Path.TrimEnd('\') + '\', [ref]$free, [ref]$t1, [ref]$t2)) { return [double]$free }
    } catch { Write-Verbose 'no free space' }
    return -1
}

function Start-Copy([object[]]$Rows, [string]$Direction, [string]$Why) {
    <# Direction: Right (left to right), Left, or Both (each missing/older file to the other side). #>
    $c = $script:Compared
    $jobs = New-Object Collections.Generic.List[object]
    [double]$toRight = 0; [double]$toLeft = 0
    foreach ($r in $Rows) {
        $dir = $Direction
        if ($Direction -eq 'Both') { $dir = if ($r.State -eq 'OnlyLeft' -or $r.State -eq 'NewerLeft') { 'Right' } elseif ($r.State -eq 'OnlyRight' -or $r.State -eq 'NewerRight') { 'Left' } else { '' } }
        if ($dir -eq 'Right' -and $r.HasLeft) { $jobs.Add(@{ Row = $r; From = (Join-Path $c.Left $r.Path); To = (Join-Path $c.Right $r.Path); Kind = 'Copy'; Side = 'Right'; Size = $r.LeftSize }); $toRight += $r.LeftSize }
        elseif ($dir -eq 'Left' -and $r.HasRight) { $jobs.Add(@{ Row = $r; From = (Join-Path $c.Right $r.Path); To = (Join-Path $c.Left $r.Path); Kind = 'Copy'; Side = 'Left'; Size = $r.RightSize }); $toLeft += $r.RightSize }
    }
    if (-not $jobs.Count) { return }
    $replace = @($jobs | Where-Object { ($_.Side -eq 'Right' -and $_.Row.HasRight) -or ($_.Side -eq 'Left' -and $_.Row.HasLeft) }).Count
    # Room enough? (the space a replaced file frees is not counted, to be safe)
    foreach ($side in @(@{ N = 'right'; P = $c.Right; Need = $toRight }, @{ N = 'left'; P = $c.Left; Need = $toLeft })) {
        if ($side.Need -le 0) { continue }
        $free = Get-FreeSpace $side.P
        if ($free -ge 0 -and $free -lt $side.Need) { [void](Show-AppMessage "There isn't room on the $($side.N): it needs $(Format-Size $side.Need) and has $(Format-Size $free) free."); return }
    }
    $what = @()
    if ($toRight -gt 0 -or @($jobs | Where-Object Side -EQ 'Right').Count) { $what += "$(@($jobs | Where-Object Side -EQ 'Right').Count) files ($(Format-Size $toRight)) to the right:  $($c.Right)" }
    if ($toLeft -gt 0 -or @($jobs | Where-Object Side -EQ 'Left').Count) { $what += "$(@($jobs | Where-Object Side -EQ 'Left').Count) files ($(Format-Size $toLeft)) to the left:  $($c.Left)" }
    $msg = "$Why`n`nCopy $($what -join "`nand ")?"
    if ($replace) { $msg += "`n`n$replace of them replace an older copy on the other side." }
    if (-not (Show-AppMessage $msg -YesText 'Copy' -NoText 'Cancel')) { return }
    $script:CopyTotal = [long]($toRight + $toLeft); $script:CopyCount = $jobs.Count
    Write-AppLog "Copying $($jobs.Count) files ($(Format-Size $script:CopyTotal)) between $($c.Left) and $($c.Right)"
    Start-Work $script:CopyWork @(, $jobs.ToArray()) {
        $s = $script:Sync
        foreach ($j in @($s.Done)) {
            $r = $j.Row
            if ($j.Side -eq 'Right') { $r.HasRight = $true; $r.RightSize = $r.LeftSize; $r.RightTime = $j.Time; $r.LeftTime = $j.Time }
            else { $r.HasLeft = $true; $r.LeftSize = $r.RightSize; $r.LeftTime = $j.Time; $r.RightTime = $j.Time }
            $r.State = 'Same'; $r.Tick = $false; Set-RowText $r; $r.Refresh()
            Write-AppLog "Copied to the $($j.Side.ToLower()): $($r.Path)"
        }
        $done = @($s.Done).Count
        $script:CopyTotal = 0
        Show-Summary; Set-View $script:View
        $note = if ($s.Cancelled) { ' Stopped part way (the file being copied was left out, not half-copied).' } else { '' }
        Set-Status "Copied $done file$(if ($done -ne 1) { 's' }).$note" $(if ($s.Problems.Count) { 'Warn' } else { 'Good' })
        Show-Problems "Some files couldn't be copied"
    }
}

function Start-Recycle([string]$Side) {
    $c = $script:Compared
    $rows = @(Get-Ticked | Where-Object { if ($Side -eq 'Left') { $_.HasLeft } else { $_.HasRight } })
    if (-not $rows.Count) { return }
    $root = if ($Side -eq 'Left') { $c.Left } else { $c.Right }
    [double]$size = 0; foreach ($r in $rows) { $size += $(if ($Side -eq 'Left') { $r.LeftSize } else { $r.RightSize }) }
    $both = @($rows | Where-Object { $_.HasLeft -and $_.HasRight }).Count
    $msg = "Move $($rows.Count) file$(if ($rows.Count -ne 1) { 's' }) ($(Format-Size $size)) on the $($Side.ToLower()) to the Recycle Bin?`n`n$root"
    if ($both) { $msg += "`n`n$both of them also have a copy on the other side." }
    if (Test-NetworkPath $root) { $msg += "`n`nThis is a network folder, which has no Recycle Bin: the files will be DELETED FOR GOOD." }
    $yes = if (Test-NetworkPath $root) { 'Delete for good' } else { 'Recycle' }
    if (-not (Show-AppMessage $msg -YesText $yes -NoText 'Cancel')) { return }
    $jobs = foreach ($r in $rows) { @{ Row = $r; From = (Join-Path $root $r.Path); Kind = 'Recycle'; Side = $Side } }
    $script:CopyTotal = 0
    Start-Work $script:CopyWork @(, @($jobs)) {
        $s = $script:Sync
        foreach ($j in @($s.Done)) {
            $r = $j.Row
            if ($j.Side -eq 'Left') { $r.HasLeft = $false; $r.LeftSize = 0 } else { $r.HasRight = $false; $r.RightSize = 0 }
            Write-AppLog "Recycled on the $($j.Side.ToLower()): $($r.Path)"
            if (-not $r.HasLeft -and -not $r.HasRight) { [void]$script:Rows.Remove($r); continue }
            $r.State = if ($r.HasLeft) { 'OnlyLeft' } else { 'OnlyRight' }
            $r.Tick = $false; Set-RowText $r; $r.Refresh()
        }
        $done = @($s.Done).Count
        Show-Summary; Set-View $script:View
        Set-Status "Moved $done file$(if ($done -ne 1) { 's' }) to the Recycle Bin." $(if ($s.Problems.Count) { 'Warn' } else { 'Good' })
        Show-Problems "Some files couldn't be recycled"
    }
}
#endregion ACTIONS

#region PAIRS
# ---------------------------------------------------------------------------
#  Saved pairs of folders (pairs.json)
# ---------------------------------------------------------------------------
$script:PairsPath = Join-Path $script:DataDir 'pairs.json'
function Get-Pair {
    if (-not (Test-Path -LiteralPath $script:PairsPath)) { return @() }
    try { return @(Get-Content -LiteralPath $script:PairsPath -Raw -Encoding UTF8 | ConvertFrom-Json | Where-Object { $_.Name }) }
    catch { Write-AppLog "pairs.json couldn't be read: $($_.Exception.Message)"; return @() }
}
function Save-Pair([object[]]$Pairs) { ConvertTo-Json -InputObject @($Pairs) -Depth 3 | Set-Content -LiteralPath $script:PairsPath -Encoding UTF8 }

function Update-PairList([string]$Select) {
    $ui = $script:UI
    $script:Loading = $true
    $ui.CmbPairs.Items.Clear()
    foreach ($p in Get-Pair) { $i = New-Object Windows.Controls.ComboBoxItem; $i.Content = $p.Name; $i.Tag = $p; [void]$ui.CmbPairs.Items.Add($i); if ($p.Name -eq $Select) { $ui.CmbPairs.SelectedItem = $i } }
    $ui.BtnRemovePair.IsEnabled = $null -ne $ui.CmbPairs.SelectedItem
    $script:Loading = $false
}

function Invoke-SavePair {
    $ui = $script:UI
    if (-not $ui.TxtLeft.Text.Trim() -or -not $ui.TxtRight.Text.Trim()) { [void](Show-AppMessage 'Choose both folders first.'); return }
    $suggest = if ($ui.CmbPairs.SelectedItem) { $ui.CmbPairs.SelectedItem.Content } else { "$(Split-Path -Leaf $ui.TxtLeft.Text.Trim().TrimEnd('\')) and $(Split-Path -Leaf $ui.TxtRight.Text.Trim().TrimEnd('\'))" }
    $name = Read-AppText 'Save these two folders as' $suggest
    if (-not $name) { return }
    $pairs = @(Get-Pair | Where-Object { $_.Name -ne $name }) + @([pscustomobject]@{ Name = $name; Left = $ui.TxtLeft.Text.Trim(); Right = $ui.TxtRight.Text.Trim(); Skip = $ui.TxtSkip.Text })
    Save-Pair ($pairs | Sort-Object Name)
    Update-PairList $name
    Set-Status "Saved as $name."
}

function Invoke-RemovePair {
    $ui = $script:UI
    if (-not $ui.CmbPairs.SelectedItem) { return }
    $name = [string]$ui.CmbPairs.SelectedItem.Content
    if (-not (Show-AppMessage "Take $name off the saved pairs? No files are touched." -YesText 'Remove' -NoText 'Cancel')) { return }
    Save-Pair @(Get-Pair | Where-Object { $_.Name -ne $name })
    Update-PairList ''
    Set-Status "Removed $name." 'Soft'
}

function Read-AppText([string]$Prompt, [string]$Default) {
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="460" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="AskText" TextWrapping="Wrap"/>
    <TextBox x:Name="AskBox" Style="{StaticResource ClearBox}" Margin="0,10,0,0" MaxLength="80"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
      <Button x:Name="AskOk" Content="Save" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="AskCancel" Content="Cancel" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
    $w = New-XamlWindow $x $script:Window
    $w.Title = $script:AppName
    $w.FindName('AskText').Text = $Prompt
    $box = $w.FindName('AskBox'); $box.Text = $Default; $box.SelectAll()
    $script:AskAnswer = $null
    $w.FindName('AskOk').Add_Click({ $win = [Windows.Window]::GetWindow($this); $script:AskAnswer = $win.FindName('AskBox').Text.Trim(); $win.Close() })
    $w.Add_ContentRendered({ [void]$this.FindName('AskBox').Focus() })
    [void]$w.ShowDialog()
    return $script:AskAnswer
}
#endregion PAIRS

#region WINDOW
# ---------------------------------------------------------------------------
#  The main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1400" Height="880" MinWidth="1060" MinHeight="620" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
    <Style x:Key="Filter" TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,0,8,8"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <Border x:Name="B" Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="16" Padding="14,6"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsChecked" Value="True"><Setter TargetName="B" Property="Background" Value="{Accent}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ColHead" TargetType="Button">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="FontSize" Value="13"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" Padding="4,4" CornerRadius="4"><ContentPresenter HorizontalAlignment="Left"/></Border>
        <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="6"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Background" Value="{Line}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Grid x:Name="TemplateRoot">
          <Border x:Name="PART_Track" Background="{TemplateBinding Background}" CornerRadius="3"/>
          <Border x:Name="PART_Indicator" Background="{TemplateBinding Foreground}" CornerRadius="3" HorizontalAlignment="Left"/>
          <Border x:Name="Indeterminate" Background="{TemplateBinding Foreground}" CornerRadius="3" Width="120" HorizontalAlignment="Left" Visibility="Collapsed">
            <Border.RenderTransform><TranslateTransform x:Name="Slide" X="0"/></Border.RenderTransform>
          </Border>
        </Grid>
        <ControlTemplate.Triggers>
          <Trigger Property="IsIndeterminate" Value="True">
            <Setter TargetName="PART_Indicator" Property="Visibility" Value="Collapsed"/>
            <Setter TargetName="Indeterminate" Property="Visibility" Value="Visible"/>
            <Trigger.EnterActions><BeginStoryboard x:Name="Run"><Storyboard RepeatBehavior="Forever">
              <DoubleAnimation Storyboard.TargetName="Slide" Storyboard.TargetProperty="X" From="-120" To="900" Duration="0:0:1.6"/>
            </Storyboard></BeginStoryboard></Trigger.EnterActions>
            <Trigger.ExitActions><StopStoryboard BeginStoryboardName="Run"/></Trigger.ExitActions>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
  </Window.Resources>
  <DockPanel Background="{Page}">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="22,14">
      <StackPanel>
        <DockPanel>
          <Image x:Name="Logo" Width="44" Height="44" Margin="0,0,14,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <Button x:Name="BtnHelp" Content="Help" MinWidth="70"/>
            <Button x:Name="BtnAbout" Content="About" MinWidth="70" Margin="0"/>
          </StackPanel>
          <StackPanel VerticalAlignment="Center">
            <TextBlock x:Name="TxtSummary" FontSize="19" FontWeight="SemiBold" TextWrapping="Wrap"/>
            <TextBlock x:Name="TxtSub" Foreground="{Soft}" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </DockPanel>
        <Grid Margin="0,14,0,0">
          <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <DockPanel>
            <TextBlock DockPanel.Dock="Top" Text="Left folder" Foreground="{Soft}" Margin="0,0,0,4"/>
            <Button x:Name="BtnLeft" DockPanel.Dock="Right" Content="Browse..." Margin="8,0,0,0"/>
            <TextBox x:Name="TxtLeft" Style="{StaticResource ClearBox}"/>
          </DockPanel>
          <Button x:Name="BtnSwap" Grid.Column="1" Style="{StaticResource Icon}" Content="&#xE8AB;" ToolTip="Swap left and right" VerticalAlignment="Bottom" Margin="12,0,12,0" Height="32"/>
          <DockPanel Grid.Column="2">
            <TextBlock DockPanel.Dock="Top" Text="Right folder" Foreground="{Soft}" Margin="0,0,0,4"/>
            <Button x:Name="BtnRight" DockPanel.Dock="Right" Content="Browse..." Margin="8,0,0,0"/>
            <TextBox x:Name="TxtRight" Style="{StaticResource ClearBox}"/>
          </DockPanel>
          <StackPanel Grid.Column="3" Orientation="Horizontal" VerticalAlignment="Bottom" Margin="16,0,0,0">
            <Button x:Name="BtnCompare" Content="Compare" Style="{StaticResource Accent}" MinWidth="110" Height="32"/>
            <Button x:Name="BtnSync" Content="Sync both ways" MinWidth="130" Height="32" Margin="0" IsEnabled="False"
                    ToolTip="Copies everything missing or older on either side to the other side. Never deletes anything."/>
          </StackPanel>
        </Grid>
        <WrapPanel Margin="0,10,0,0">
          <TextBlock Text="Saved pairs" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,4,8,0"/>
          <ComboBox x:Name="CmbPairs" Width="240"/>
          <Button x:Name="BtnSavePair" Content="Save pair..." Style="{StaticResource Small}" Margin="8,4,0,0"/>
          <Button x:Name="BtnRemovePair" Content="Remove" Style="{StaticResource Small}" Margin="6,4,24,0" IsEnabled="False"/>
          <CheckBox x:Name="ChkTolerant" Content="Times within 2 seconds count as the same" IsChecked="True" Margin="0,8,20,0"/>
          <CheckBox x:Name="ChkContents" Content="Also compare what's inside files (slow)" Margin="0,8,20,0"/>
          <StackPanel Orientation="Horizontal">
            <TextBlock Text="Skip these" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,4,8,0"/>
            <TextBox x:Name="TxtSkip" Style="{StaticResource ClearBox}" Width="220" Margin="0,4,0,0" ToolTip="Names to leave out, separated by semicolons, for example  *.tmp; Backup"/>
          </StackPanel>
        </WrapPanel>
      </StackPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="22,10">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <TextBlock Text="Look" VerticalAlignment="Center" Foreground="{Soft}" Margin="0,0,8,0"/>
          <ComboBox x:Name="CmbLook" Width="190">
            <ComboBoxItem Content="Light"/>
            <ComboBoxItem Content="Dark"/>
            <ComboBoxItem Content="The same as Windows"/>
          </ComboBox>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Border x:Name="WorkBar" DockPanel.Dock="Bottom" Background="{Band}" Padding="22,10" Visibility="Collapsed">
      <DockPanel>
        <Button x:Name="BtnCancel" DockPanel.Dock="Right" Content="Cancel" Margin="16,0,0,0"/>
        <StackPanel>
          <DockPanel>
            <TextBlock x:Name="TxtWorkCount" DockPanel.Dock="Right" Foreground="{Soft}" Margin="12,0,0,0"/>
            <TextBlock x:Name="TxtWork" TextTrimming="CharacterEllipsis"/>
          </DockPanel>
          <ProgressBar x:Name="Bar" Margin="0,8,0,0" Maximum="100" IsIndeterminate="True"/>
        </StackPanel>
      </DockPanel>
    </Border>
    <DockPanel Margin="22,14,22,12">
      <WrapPanel DockPanel.Dock="Top">
        <RadioButton x:Name="FOnlyLeft" Style="{StaticResource Filter}" GroupName="F" Tag="OnlyLeft"/>
        <RadioButton x:Name="FOnlyRight" Style="{StaticResource Filter}" GroupName="F" Tag="OnlyRight"/>
        <RadioButton x:Name="FNewerLeft" Style="{StaticResource Filter}" GroupName="F" Tag="NewerLeft"/>
        <RadioButton x:Name="FNewerRight" Style="{StaticResource Filter}" GroupName="F" Tag="NewerRight"/>
        <RadioButton x:Name="FDifferent" Style="{StaticResource Filter}" GroupName="F" Tag="Different"/>
        <RadioButton x:Name="FSame" Style="{StaticResource Filter}" GroupName="F" Tag="Same"/>
      </WrapPanel>
      <Border DockPanel.Dock="Bottom" Style="{StaticResource Card}" Padding="12,10" Margin="0,10,0,0">
        <DockPanel>
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
            <Button x:Name="BtnToLeft" Content="&#x2190;  Copy to the left" IsEnabled="False"/>
            <Button x:Name="BtnToRight" Content="Copy to the right  &#x2192;" Style="{StaticResource Accent}" IsEnabled="False"/>
            <Button x:Name="BtnRecycleLeft" Content="Recycle on the left" IsEnabled="False" Margin="16,0,8,0"/>
            <Button x:Name="BtnRecycleRight" Content="Recycle on the right" IsEnabled="False" Margin="0"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
            <Button x:Name="BtnTickAll" Content="Tick all" Style="{StaticResource Small}"/>
            <Button x:Name="BtnTickNone" Content="Tick none" Style="{StaticResource Small}"/>
            <TextBlock x:Name="TxtTicked" Foreground="{Soft}" VerticalAlignment="Center" Margin="10,0,0,0"/>
          </StackPanel>
        </DockPanel>
      </Border>
      <Border Style="{StaticResource Card}" Padding="6,6,6,6">
        <DockPanel>
          <Grid DockPanel.Dock="Top" Margin="10,2,22,4">
            <Grid.ColumnDefinitions><ColumnDefinition Width="34"/><ColumnDefinition Width="*"/><ColumnDefinition Width="260"/><ColumnDefinition Width="260"/></Grid.ColumnDefinitions>
            <Button x:Name="HPath" Grid.Column="1" Style="{StaticResource ColHead}" Content="File"/>
            <StackPanel Grid.Column="2" Orientation="Horizontal">
              <TextBlock Text="Left:" Foreground="{Soft}" FontWeight="SemiBold" FontSize="13" VerticalAlignment="Center" Margin="4,0,2,0"/>
              <Button x:Name="HSize" Style="{StaticResource ColHead}" Content="size"/>
              <Button x:Name="HDate" Style="{StaticResource ColHead}" Content="date"/>
            </StackPanel>
            <TextBlock Grid.Column="3" Text="Right" Foreground="{Soft}" FontWeight="SemiBold" FontSize="13" VerticalAlignment="Center" Margin="4,0,0,0"/>
          </Grid>
          <Grid>
            <TextBlock x:Name="TxtEmpty" Foreground="{Soft}" HorizontalAlignment="Center" VerticalAlignment="Center" Text="Nothing compared yet."/>
            <ListBox x:Name="RowList" Background="Transparent" BorderThickness="0" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                     VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.VirtualizationMode="Recycling" SelectionMode="Extended">
              <ListBox.ItemTemplate>
                <DataTemplate>
                  <Grid>
                    <Grid.ColumnDefinitions><ColumnDefinition Width="34"/><ColumnDefinition Width="*"/><ColumnDefinition Width="260"/><ColumnDefinition Width="260"/></Grid.ColumnDefinitions>
                    <CheckBox IsChecked="{Binding Tick, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" Margin="0" VerticalAlignment="Center"/>
                    <TextBlock Grid.Column="1" Text="{Binding Path}" TextTrimming="CharacterEllipsis" VerticalAlignment="Center" ToolTip="{Binding Path}"/>
                    <TextBlock Grid.Column="2" Text="{Binding LeftText}" Foreground="{Soft}" FontSize="13" VerticalAlignment="Center" Margin="8,0,0,0"/>
                    <TextBlock Grid.Column="3" Text="{Binding RightText}" Foreground="{Soft}" FontSize="13" VerticalAlignment="Center" Margin="8,0,0,0"/>
                  </Grid>
                </DataTemplate>
              </ListBox.ItemTemplate>
            </ListBox>
          </Grid>
        </DockPanel>
      </Border>
    </DockPanel>
  </DockPanel>
</Window>
'@

function Set-Status([string]$Text, [string]$Tone = 'Good') {
    $script:UI.TxtStatus.Text = $Text
    $script:UI.TxtStatus.Foreground = Get-Brush $Tone
    $script:StatusTimer.Stop()
    if ($Text -and $Tone -ne 'Bad') { $script:StatusTimer.Start() }
}

function Select-Folder([string]$Side) {
    $box = $script:UI["Txt$Side"]
    $d = New-Object HomeTools.FolderDialog
    $d.Description = "Choose the $($Side.ToLower()) folder"
    if ($box.Text.Trim()) { $d.SelectedPath = $box.Text.Trim() }
    if ($d.ShowDialog($script:Window) -eq 'OK') { $box.Text = $d.SelectedPath }
    $d.Dispose()
}

function Open-RowFolder([string]$Side) {
    $r = $script:UI.RowList.SelectedItem
    if (-not $r -or -not $script:Compared) { return }
    $root = if ($Side -eq 'Left') { $script:Compared.Left } else { $script:Compared.Right }
    $full = Join-Path $root $r.Path
    if (Test-Path -LiteralPath $full) { Start-Process explorer.exe "/select,`"$full`"" }
    else {
        $dir = Split-Path -Parent $full
        while ($dir -and -not (Test-Path -LiteralPath $dir)) { $dir = Split-Path -Parent $dir }
        if ($dir) { Start-Process explorer.exe "`"$dir`"" }
    }
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch { Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"; [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)") }
}
#endregion WINDOW

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $window.Icon = Get-AssetImage 'Folder-Compare-And-Sync.ico'
    Set-TitleBar $window
    $ui = @{}
    foreach ($n in 'Logo', 'BtnHelp', 'BtnAbout', 'TxtSummary', 'TxtSub', 'TxtLeft', 'TxtRight', 'BtnLeft', 'BtnRight', 'BtnSwap', 'BtnCompare', 'BtnSync',
        'CmbPairs', 'BtnSavePair', 'BtnRemovePair', 'ChkTolerant', 'ChkContents', 'TxtSkip', 'CmbLook', 'TxtStatus', 'WorkBar', 'BtnCancel', 'TxtWork', 'TxtWorkCount', 'Bar',
        'FOnlyLeft', 'FOnlyRight', 'FNewerLeft', 'FNewerRight', 'FDifferent', 'FSame', 'BtnToLeft', 'BtnToRight', 'BtnRecycleLeft', 'BtnRecycleRight',
        'BtnTickAll', 'BtnTickNone', 'TxtTicked', 'HPath', 'HSize', 'HDate', 'TxtEmpty', 'RowList') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $script:StatusTimer = New-Object Windows.Threading.DispatcherTimer
    $script:StatusTimer.Interval = [TimeSpan]::FromSeconds(10)
    $script:StatusTimer.Add_Tick({ $script:StatusTimer.Stop(); $script:UI.TxtStatus.Text = '' })
    $script:WorkTimer = New-Object Windows.Threading.DispatcherTimer
    $script:WorkTimer.Interval = [TimeSpan]::FromMilliseconds(200)
    $script:WorkTimer.Add_Tick({ Watch-Work })
    $ui.Logo.Source = Get-AssetImage 'Folder-Compare-And-Sync.png'
    $ui.TxtLeft.Text = $script:Settings.Left; $ui.TxtRight.Text = $script:Settings.Right; $ui.TxtSkip.Text = $script:Settings.Skip
    $ui.ChkTolerant.IsChecked = $script:Settings.Tolerant -ne 'False'
    $ui.CmbLook.SelectedIndex = switch ($script:Settings.Look) { 'Light' { 0 } 'Dark' { 1 } default { 2 } }
    $ui.CmbLook.Add_SelectionChanged({
            $script:Settings.Look = @('Light', 'Dark', 'System')[$ui.CmbLook.SelectedIndex]; Save-AppSetting
            Set-Status 'The new look is used the next time the app starts.' 'Soft'
        })
    $ui.BtnLeft.Add_Click({ Invoke-Safely { Select-Folder 'Left' } })
    $ui.BtnRight.Add_Click({ Invoke-Safely { Select-Folder 'Right' } })
    $ui.BtnSwap.Add_Click({ $t = $script:UI.TxtLeft.Text; $script:UI.TxtLeft.Text = $script:UI.TxtRight.Text; $script:UI.TxtRight.Text = $t })
    $ui.BtnCompare.Add_Click({ Invoke-Safely { Start-Compare } })
    $ui.BtnSync.Add_Click({ Invoke-Safely { Start-Copy @($script:Rows | Where-Object { $_.State -match '^(Only|Newer)' }) 'Both' 'Sync both ways copies everything missing or older on either side, and deletes nothing.' } })
    $ui.BtnCancel.Add_Click({ $script:Sync.Cancel = $true; $script:UI.TxtWork.Text = 'Stopping...' })
    $ui.CmbPairs.Add_SelectionChanged({
            if ($script:Loading) { return }
            $i = $script:UI.CmbPairs.SelectedItem; $script:UI.BtnRemovePair.IsEnabled = $null -ne $i
            if ($i) { $script:UI.TxtLeft.Text = $i.Tag.Left; $script:UI.TxtRight.Text = $i.Tag.Right; $script:UI.TxtSkip.Text = [string]$i.Tag.Skip }
        })
    $ui.BtnSavePair.Add_Click({ Invoke-Safely { Invoke-SavePair } })
    $ui.BtnRemovePair.Add_Click({ Invoke-Safely { Invoke-RemovePair } })
    foreach ($k in $script:StateNames.Keys) { $ui["F$k"].Add_Click({ Invoke-Safely { Set-View $this.Tag } }) }
    $ui.BtnTickAll.Add_Click({ foreach ($r in $script:ViewRows) { $r.Tick = $true }; Update-ActionButtons })
    $ui.BtnTickNone.Add_Click({ foreach ($r in $script:ViewRows) { $r.Tick = $false }; Update-ActionButtons })
    $ui.RowList.AddHandler([Windows.Controls.Primitives.ToggleButton]::ClickEvent, [Windows.RoutedEventHandler]{ Update-ActionButtons })
    $menu = New-Object Windows.Controls.ContextMenu
    foreach ($side in 'Left', 'Right') {
        $mi = New-Object Windows.Controls.MenuItem; $mi.Header = "Open its folder on the $($side.ToLower())"; $mi.Tag = $side
        $mi.Add_Click({ Invoke-Safely { Open-RowFolder $this.Tag } })
        [void]$menu.Items.Add($mi)
    }
    $ui.RowList.ContextMenu = $menu
    $ui.RowList.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Space' -and $s.SelectedItems.Count) { $on = -not $s.SelectedItems[0].Tick; foreach ($r in $s.SelectedItems) { $r.Tick = $on }; $e.Handled = $true; Update-ActionButtons } })
    $ui.HPath.Add_Click({ Set-Sort 'Path' }); $ui.HSize.Add_Click({ Set-Sort 'Size' }); $ui.HDate.Add_Click({ Set-Sort 'Date' })
    $ui.BtnToRight.Add_Click({ Invoke-Safely { Start-Copy (Get-Ticked) 'Right' 'Copy the ticked files from the left to the right.' } })
    $ui.BtnToLeft.Add_Click({ Invoke-Safely { Start-Copy (Get-Ticked) 'Left' 'Copy the ticked files from the right to the left.' } })
    $ui.BtnRecycleLeft.Add_Click({ Invoke-Safely { Start-Recycle 'Left' } })
    $ui.BtnRecycleRight.Add_Click({ Invoke-Safely { Start-Recycle 'Right' } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About $window })
    $window.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help } elseif ($e.Key -eq 'F5' -and -not $script:Sync.Busy) { $e.Handled = $true; Invoke-Safely { Start-Compare } } })
    $window.Add_Closing({ param($s, $e)
            if ($script:Sync.Busy) {
                if (Show-AppMessage 'Still working. Stop and close?' -YesText 'Stop and close' -NoText 'Keep going') { $script:Sync.Cancel = $true } else { $e.Cancel = $true }
            }
        })
    Show-Summary
    Set-View 'OnlyLeft'
    Update-PairList ''
    $window.Add_ContentRendered({ if ($env:FCS_TEST_HOOK) { Invoke-Safely { . $env:FCS_TEST_HOOK } } })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}
