<#
.SYNOPSIS
    Podcast Catcher - subscribe to free podcasts, download new episodes and listen with resume.

.DESCRIPTION
    Follows podcast feeds (found with Apple's free podcast search, pasted as an RSS link or imported
    from an OPML file), checks them for new episodes, downloads episodes in the background into a
    folder for each show, and plays them with a player that remembers where you stopped.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Podcast Catcher v<version>\" release folders, their zips and
                                        "Podcast Catcher.lnk", made by Build.cmd (no exe)
    Settings, the shows you follow and where you stopped: %APPDATA%\Podcast Catcher
    Show pictures it keeps: %LOCALAPPDATA%\Podcast Catcher

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Podcast Catcher v<version>".
$script:AppName     = 'Podcast Catcher'
$script:AppVersion  = '1.03'
$script:Description = 'PowerShell/WPF tool for subscribing to podcasts, downloading new episodes and playing them with resume'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Podcast-Catcher'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Podcast-Catcher'   # taskbar ID; the shortcut made by New-PodcastCatcherShortcut.ps1 uses the same one
$script:UserAgent   = 'PodcastCatcher/1.01 (Windows)'   # how it names itself to podcast servers

# The app's one colour, fixed at build time (no colour setting in the app). Change it here only;
# the light and dark shades are worked out from it. tools\Make-Icon.ps1 -Colour draws the icon to match.
$script:AccentColour = '#0F6E8C'   # Peacock (chosen at build time; no colour setting in the app)
$script:FillColour   = '#0F6E8C'   # behind white text: 5.8:1, easy to read

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Podcast Catcher v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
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
       release folder (each version has its own). PC_DATA_DIR overrides it (for tests). #>
    if ($env:PC_DATA_DIR) { return $env:PC_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:LocalDir     = if ($env:PC_DATA_DIR) { Join-Path $env:PC_DATA_DIR 'Local' } else { Join-Path $env:LOCALAPPDATA $script:AppName }
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:ShowsPath    = Join-Path $script:DataDir 'podcasts.json'
$script:QueuePath    = Join-Path $script:DataDir 'downloads.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
$script:CoversDir    = Join-Path $script:LocalDir 'Covers'
foreach ($d in $script:DataDir, $script:LocalDir, $script:CoversDir) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Web.Extensions, Microsoft.VisualBasic

# Podcast servers only talk TLS 1.2 or newer; Windows PowerShell 5.1 may start with older ones only.
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { Write-Verbose 'TLS 1.2' }
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]'Tls13' } catch { Write-Verbose 'no TLS 1.3 here' }
[Net.ServicePointManager]::DefaultConnectionLimit = 16


# Folder picker: when this tool needs the user to choose a folder, use
#   $dlg = New-Object HomeTools.FolderDialog; $dlg.Description = '...'; if ($dlg.ShowDialog() -eq 'OK') { $dlg.SelectedPath }
# (Windows' own Explorer-style box), never System.Windows.Forms.FolderBrowserDialog.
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
#  Rows for the lists: they tell the screen when they change
# ---------------------------------------------------------------------------
if (-not ('PodcastCatcher.EpisodeRow' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
namespace PodcastCatcher {
    public class Bindable : INotifyPropertyChanged {
        public event PropertyChangedEventHandler PropertyChanged;
        protected void Changed(string name) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(name)); }
    }
    public class ShowRow : Bindable {
        public string Id { get; set; }
        public object Data { get; set; }
        public string SortKey { get; set; }
        private string title = ""; public string Title { get { return title; } set { title = value; Changed("Title"); } }
        private string author = ""; public string Author { get { return author; } set { author = value; Changed("Author"); } }
        private string status = ""; public string Status { get { return status; } set { status = value; Changed("Status"); } }
        private string newText = ""; public string NewText { get { return newText; } set { newText = value; Changed("NewText"); Changed("NewVisibility"); Changed("StatusVisibility"); } }
        public string NewVisibility { get { return string.IsNullOrEmpty(newText) ? "Collapsed" : "Visible"; } }
        public string StatusVisibility { get { return string.IsNullOrEmpty(newText) ? "Visible" : "Collapsed"; } }
        private string glyph = ""; public string Glyph { get { return glyph; } set { glyph = value; Changed("Glyph"); } }
        private string glyphFont = "Segoe UI"; public string GlyphFont { get { return glyphFont; } set { glyphFont = value; Changed("GlyphFont"); } }
        private object cover; public object Cover { get { return cover; } set { cover = value; Changed("Cover"); Changed("CoverVisibility"); Changed("PlaceholderVisibility"); } }
        public string CoverVisibility { get { return cover == null ? "Collapsed" : "Visible"; } }
        public string PlaceholderVisibility { get { return cover == null ? "Visible" : "Collapsed"; } }
    }
    public class EpisodeRow : Bindable {
        public string Key { get; set; }
        public object Data { get; set; }
        public object Show { get; set; }
        public bool HasFile { get; set; }
        private string title = ""; public string Title { get { return title; } set { title = value; Changed("Title"); } }
        private string info = ""; public string Info { get { return info; } set { info = value; Changed("Info"); } }
        private string state = ""; public string State { get { return state; } set { state = value; Changed("State"); Changed("StateVisibility"); } }
        public string StateVisibility { get { return string.IsNullOrEmpty(state) ? "Collapsed" : "Visible"; } }
        private string tip = ""; public string Tip { get { return tip; } set { tip = value; Changed("Tip"); } }
        private bool isNew; public bool IsNew { get { return isNew; } set { isNew = value; Changed("IsNew"); Changed("NewVisibility"); Changed("Weight"); } }
        public string NewVisibility { get { return isNew ? "Visible" : "Collapsed"; } }
        public string Weight { get { return isNew ? "SemiBold" : "Normal"; } }
        private bool played; public bool Played { get { return played; } set { played = value; Changed("Played"); Changed("TitleOpacity"); } }
        public double TitleOpacity { get { return played ? 0.6 : 1.0; } }
        private bool playing; public bool Playing { get { return playing; } set { playing = value; Changed("Playing"); Changed("PlayingVisibility"); Changed("PlayGlyph"); } }
        public string PlayingVisibility { get { return playing ? "Visible" : "Collapsed"; } }
        private bool paused; public bool PlayerPaused { get { return paused; } set { paused = value; Changed("PlayerPaused"); Changed("PlayGlyph"); } }
        public string PlayGlyph { get { return (playing && !paused) ? "" : ""; } }
        private string actionText = ""; public string ActionText { get { return actionText; } set { actionText = value; Changed("ActionText"); Changed("ActionVisibility"); } }
        public string ActionVisibility { get { return string.IsNullOrEmpty(actionText) ? "Collapsed" : "Visible"; } }
        private double progress; public double Progress { get { return progress; } set { progress = value; Changed("Progress"); } }
        private bool showProgress; public bool ShowProgress { get { return showProgress; } set { showProgress = value; Changed("ShowProgress"); Changed("ProgressVisibility"); } }
        public string ProgressVisibility { get { return showProgress ? "Visible" : "Collapsed"; } }
        private bool downloaded; public bool Downloaded { get { return downloaded; } set { downloaded = value; Changed("Downloaded"); Changed("DownloadedVisibility"); } }
        public string DownloadedVisibility { get { return downloaded ? "Visible" : "Collapsed"; } }
    }
    public class SearchRow : Bindable {
        public string FeedUrl { get; set; }
        public string ArtUrl { get; set; }
        public string BigArtUrl { get; set; }
        private string title = ""; public string Title { get { return title; } set { title = value; Changed("Title"); } }
        private string author = ""; public string Author { get { return author; } set { author = value; Changed("Author"); } }
        private string info = ""; public string Info { get { return info; } set { info = value; Changed("Info"); } }
        private object art; public object Art { get { return art; } set { art = value; Changed("Art"); } }
        private string buttonText = ""; public string ButtonText { get { return buttonText; } set { buttonText = value; Changed("ButtonText"); } }
        private bool canAdd; public bool CanAdd { get { return canAdd; } set { canAdd = value; Changed("CanAdd"); } }
    }
}
'@
}

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:Dot = [string][char]0x00B7
$script:Json = New-Object Web.Script.Serialization.JavaScriptSerializer
$script:Json.MaxJsonLength = [int]::MaxValue
$script:Json.RecursionLimit = 64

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

function Get-DefaultFolder {
    <# Where episodes go unless Settings says otherwise: the Podcasts folder in your Music folder. #>
    $music = [Environment]::GetFolderPath('MyMusic')
    if (-not $music) { $music = Join-Path $env:USERPROFILE 'Music' }
    return (Join-Path $music 'Podcasts')
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look         = 'System'   # Light, Dark or System (the same as Windows)
        Folder       = ''         # where episodes are saved; empty = Music\Podcasts
        CheckOnStart = $true      # look for new episodes when the app starts
        AutoDefault  = $false     # new subscriptions download new episodes by themselves
        Speed        = 1.0
        Volume       = 0.8
        Filter       = 'All'      # All, New, Downloaded, Unplayed or Started
        LastShow     = ''
        Window       = ''         # where the window was last: left,top,width,height,maximised
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                switch ($p.Name) {
                    { $_ -in 'Speed', 'Volume' } { try { $s[$p.Name] = [double]$p.Value } catch { Write-Verbose 'bad number' } }
                    { $_ -in 'CheckOnStart', 'AutoDefault' } { $s[$p.Name] = [bool]$p.Value }
                    default { $s[$p.Name] = [string]$p.Value }
                }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    if ($s.Speed -lt 0.5 -or $s.Speed -gt 2.5) { $s.Speed = 1.0 }
    if ($s.Volume -lt 0 -or $s.Volume -gt 1) { $s.Volume = 0.8 }
    if ($s.Filter -notin 'All', 'New', 'Downloaded', 'Unplayed', 'Started') { $s.Filter = 'All' }
    return $s
}

function Save-AppSetting {
    try {
        ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
    } catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

function Get-DownloadRoot {
    $f = [string]$script:Settings.Folder
    if ($f.Trim()) { return [Environment]::ExpandEnvironmentVariables($f.Trim()) }
    return (Get-DefaultFolder)
}

function Format-Clock([double]$Seconds) {
    <# 1:02:03 or 2:03 #>
    if ($Seconds -lt 0 -or [double]::IsNaN($Seconds)) { $Seconds = 0 }
    $t = [TimeSpan]::FromSeconds([Math]::Floor($Seconds))
    if ($t.TotalHours -ge 1) { return ('{0}:{1:00}:{2:00}' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds) }
    return ('{0}:{1:00}' -f $t.Minutes, $t.Seconds)
}

function Format-Length([double]$Seconds) {
    <# 1h 24m, 45m or 30s #>
    if ($Seconds -le 0) { return '' }
    $t = [TimeSpan]::FromSeconds([Math]::Round($Seconds))
    if ($t.TotalHours -ge 1) { return ('{0}h {1}m' -f [int][Math]::Floor($t.TotalHours), $t.Minutes) }
    if ($t.TotalMinutes -ge 1) { return ('{0}m' -f [int][Math]::Floor($t.TotalMinutes)) }
    return ('{0}s' -f $t.Seconds)
}

function Format-Size([double]$Bytes) {
    if ($Bytes -ge 1GB) { return ('{0:0.0} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:0.0} MB' -f ($Bytes / 1MB)) }
    return ('{0:0} KB' -f [Math]::Max(1, $Bytes / 1KB))
}

function Get-EpisodeDate($Ep) {
    <# The episode's date in local time, or $null. #>
    $t = [string]$Ep.Date
    if (-not $t) { return $null }
    try { return ([datetime]::Parse($t, $script:Inv, [Globalization.DateTimeStyles]::RoundtripKind)).ToLocalTime() } catch { return $null }  # deliberate: an episode with no readable date just shows none
}

function Get-SafeName([string]$Name, [int]$MaxLength = 120) {
    <# A name Windows allows for a file or folder: no \ / : * ? " < > |, no trailing dots, not too long. #>
    $bad = [IO.Path]::GetInvalidFileNameChars()
    $sb = New-Object Text.StringBuilder
    foreach ($c in ([string]$Name).ToCharArray()) { if ($bad -contains $c) { [void]$sb.Append(' ') } else { [void]$sb.Append($c) } }
    $clean = ($sb.ToString() -replace '\s+', ' ').Trim().TrimEnd('.', ' ')
    if ($clean.Length -gt $MaxLength) { $clean = $clean.Substring(0, $MaxLength).TrimEnd('.', ' ') }
    if (-not $clean) { $clean = 'Untitled' }
    if ($clean -match '^(CON|PRN|AUX|NUL|COM\d|LPT\d)(\..*)?$') { $clean = "_$clean" }
    return $clean
}

function Get-FileUri([string]$Path) {
    <# A file:// address that keeps # and % in file names (a plain [Uri] would cut a name at #). #>
    $p = $Path.Replace('%', '%25').Replace('#', '%23').Replace('\', '/')
    if ($Path.StartsWith('\\')) { return New-Object Uri ('file:' + $p) }
    return New-Object Uri ('file:///' + $p)
}

function Get-ShowId([string]$FeedUrl) {
    $md5 = [Security.Cryptography.MD5]::Create()
    $bytes = $md5.ComputeHash([Text.Encoding]::UTF8.GetBytes((Get-FeedKey $FeedUrl)))
    $md5.Dispose()
    return (($bytes[0..7] | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Get-FeedKey([string]$FeedUrl) {
    <# The same feed written slightly differently (http/https, a slash at the end) counts as the same. #>
    return (([string]$FeedUrl).Trim() -replace '^[a-z]+://', '' -replace '/+$', '').ToLowerInvariant()
}

function Get-EpisodeKey($Show, $Ep) { return "$($Show.Id)|$($Ep.Id)" }

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows, the default), used from the next start.
#  The colour is $script:AccentColour at the top; there is no colour setting.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
$script:StartLook = $script:Settings.Look
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'Light' { return $false }
        default {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # deliberate: the Windows light/dark setting cannot be read, so the light look
        }
    }
}
$script:Dark = Test-DarkLook
if ($env:PC_LOOK -eq 'Dark') { $script:Dark = $true } elseif ($env:PC_LOOK -eq 'Light') { $script:Dark = $false }   # only for screenshots
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.5); Select = (Get-Mix $script:AccentColour '#111619' 0.42); Hover = (Get-Mix $script:AccentColour '#111619' 0.2); Band = (Get-Mix $script:AccentColour '#111619' 0.16) }
} else {
    @{ Accent = $script:FillColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.18); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.08); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.1) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#111619'; Card = '#192024'; Line = '#2B353B'; ScrollThumb = '#2B353B'; Ink = '#E4ECEF'; Soft = '#97A6AD'; AccentInk = '#FFFFFF'
       Field = '#0E1316'; Good = '#5CC79A'; Warn = '#E8A93E'; Bad = '#F07178'; Shade = '#0B0F11' }
} else {
    @{ Page = '#F1F5F6'; Card = '#FFFFFF'; Line = '#D3DEE2'; ScrollThumb = '#7B8A90'; Ink = '#162126'; Soft = '#55666D'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1F7A4D'; Warn = '#9A5B00'; Bad = '#B3261E'; Shade = '#E2EBEE' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:Palette['Fill'] = $script:FillColour   # buttons, ticks and badges: white text on it stays readable in both looks
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('PcDwm' -as [type])) { Add-Type -Namespace '' -Name 'PcDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][PcDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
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
$script:AppIcon = Get-AssetImage 'Podcast-Catcher.ico'

# Shared styles: rounded buttons (normal, accent and round), slim scroll bars (as the Home Launcher's),
# text boxes, tick boxes, round choice buttons, drop-down lists, list rows, menus, sliders and progress bars.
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
      <Setter Property="Background" Value="{Fill}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Fill}"/><Setter Property="FontWeight" Value="SemiBold"/>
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
      <Setter Property="Padding" Value="10,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="SmallAccent" TargetType="Button" BasedOn="{StaticResource Accent}">
      <Setter Property="Padding" Value="10,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Round" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Width" Value="40"/><Setter Property="Height" Value="40"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="15"/><Setter Property="Margin" Value="3,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="20" RenderTransformOrigin="0.5,0.5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.92" ScaleY="0.92"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BigRound" TargetType="Button" BasedOn="{StaticResource Round}">
      <Setter Property="Width" Value="52"/><Setter Property="Height" Value="52"/><Setter Property="FontSize" Value="20"/><Setter Property="Foreground" Value="{AccentInk}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{Fill}" CornerRadius="26" RenderTransformOrigin="0.5,0.5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.94" ScaleY="0.94"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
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
    <Style x:Key="SlFill" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Height="4" CornerRadius="2" Background="{Accent}"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="SlThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Ellipse x:Name="E" Width="14" Height="14" Fill="{Accent}" Stroke="{Card}" StrokeThickness="2"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="E" Property="Width" Value="16"/><Setter TargetName="E" Property="Height" Value="16"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Slider">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="IsMoveToPointEnabled" Value="True"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Slider">
        <Grid Height="20" Background="Transparent">
          <Border Height="4" CornerRadius="2" Background="{Line}" VerticalAlignment="Center"/>
          <Track x:Name="PART_Track">
            <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource SlFill}" Command="Slider.DecreaseLarge"/></Track.DecreaseRepeatButton>
            <Track.Thumb><Thumb Style="{StaticResource SlThumb}"/></Track.Thumb>
            <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="Slider.IncreaseLarge"/></Track.IncreaseRepeatButton>
          </Track>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="4"/><Setter Property="Minimum" Value="0"/><Setter Property="Maximum" Value="100"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Grid>
          <Border x:Name="PART_Track" CornerRadius="2" Background="{Line}"/>
          <Border x:Name="PART_Indicator" CornerRadius="2" Background="{Accent}" HorizontalAlignment="Left"/>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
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
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,28,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="420" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
        <ControlTemplate.Triggers><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger></ControlTemplate.Triggers>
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
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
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
            <Setter TargetName="Ring" Property="Background" Value="{Fill}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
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
            <Setter TargetName="Box" Property="Background" Value="{Fill}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="Bd" Background="Transparent" CornerRadius="4" Padding="12,6"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="Bd" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Bd" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Separator">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Separator"><Border Height="1" Background="{Line}" Margin="6,4"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="520" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <CheckBox x:Name="MsgCheck" Margin="0,16,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText, [string]$CheckText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false; $script:MsgChecked = $false
    $chk = $w.FindName('MsgCheck')
    if ($CheckText) { $chk.Content = $CheckText; $chk.Visibility = 'Visible' }
    $yes.Add_Click({ $script:MsgAnswer = $true; $script:MsgChecked = [bool]$chk.IsChecked; [Windows.Window]::GetWindow($this).Close() })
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
  <StackPanel Margin="22" MaxWidth="500">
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
    <TextBlock x:Name="AboutCredit" Margin="0,4,0,0" Foreground="{Soft}" TextWrapping="Wrap"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Podcast-Catcher.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = "$script:Description."
    $w.FindName('AboutData').Text         = "Your settings, the shows you follow and where you stopped: $script:DataDir`nShow pictures it keeps: $script:LocalDir`nEpisodes are saved in: $(Get-DownloadRoot)"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  $script:Dot  MIT licence"
    $w.FindName('AboutCredit').Text       = "Podcast search by Apple's free iTunes Search API. Podcasts belong to their makers."
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Podcast Catcher follows the podcasts you like, finds their new episodes, downloads them into a folder for each show and plays them. It remembers where you stopped in every episode, so you can carry on later.
Everything it uses is free: no account, no sign-in and no paid services.
## Adding a podcast
1. Click Add a podcast.
2. Type a name (such as a show, a presenter or a subject) and press Enter or Search: it looks it up with Apple's free podcast search and shows what it finds, with pictures.
3. Click Subscribe beside the one you want. You can add several before you click Close.
If you already have a podcast's RSS feed link (most podcast websites show one, often as "RSS"), paste it into the box under the search and click Add.
When you subscribe, the newest episode is marked New, so the list isn't swamped with the show's whole back catalogue. Nothing is downloaded until you ask, unless you turn on "Download new episodes by itself" for that show.

=== Shows and episodes
## Your shows
- The list on the left shows every podcast you follow, with its picture and how many new episodes it has (or Up to date).
- New episodes at the top gathers the new episodes from all your shows in one list.
- Click a show to see its episodes on the right.
- Type in the box above the list to find a show or an episode by its name; Clear empties the box.
## Episodes
- Each episode shows its date and length, a New badge until you play it, and whether it's downloaded.
- Click Download to fetch it; while it downloads you see a progress bar, and the button becomes Pause (then Resume).
- Click the play button to play it: a downloaded episode plays from your PC, and one that isn't downloaded yet plays straight from the internet (streaming) without saving anything.
- The Show box picks All episodes, just New ones, Downloaded ones, ones Not played yet or ones you've Started. Big shows list 200 episodes at a time: click Show more at the bottom for the rest.
- Double-click an episode to play it. Hover over an episode to read what it's about.
## Right-click an episode
Right-click an episode for more: play, download, pause or cancel its download, mark it played or not played, mark it as not new, open its folder, move its file to the Recycle Bin or copy its link.
- Cancel the download stops it and throws away the part fetched so far.
- Copy the episode's link puts the episode's web address on the clipboard, ready to paste.

=== Downloads
## Checking for new episodes
- Check now looks at all your shows for new episodes. "Check this show" does just the one you're looking at.
- You can also right-click a show in the list: Check this show for new episodes does the same for that show, and Copy its feed link puts the show's RSS feed link on the clipboard.
- It also checks when the app starts, unless you turn that off in Settings. New episodes are marked New and counted beside each show.
## Downloads
- Downloads run in the background, two at a time, so you can keep using the app.
- The bar above the player shows what's downloading and how many are waiting, with Pause all (then Resume all) and Cancel all.
- A paused download carries on from where it stopped, and downloads that hadn't finished when you closed the app carry on the next time it starts.
- Each episode is saved as <your folder>\<Show>\<date> <Episode title>, such as Podcasts\My Show\2026-12-15 Episode 12.mp3. Characters Windows doesn't allow in file names are left out.
## Keeping and tidying up
For each show you can choose:
- Download new episodes by itself: when a check finds a new episode of this show, it's downloaded for you.
- Keep: All downloads, or only the newest 1, 3, 5, 10, 20 or 50. When a show has more downloaded episodes than that, the oldest ones are moved to the Recycle Bin (never deleted outright), so you can still Restore them from there. The episode playing now is never moved.
- Mark all as seen takes the New badge off all of a show's episodes.
- Unsubscribe stops following a show; its downloaded episodes stay in your folder unless you tick the box to move them to the Recycle Bin.

=== Playing
## The player
- The player at the bottom has -15s (back 15 seconds), play/pause and +30s (forward 30 seconds).
- A slider moves through the episode (drag it, or click where you want to go), with the time played and the time left.
- The speed (0.75x to 2x, keeping the normal pitch) and the volume.
## Carrying on where you stopped
Where you stopped is saved as you listen, when you pause and when you close the app. When you play an episode again, it carries on from there (going back a few seconds, so you don't miss a word). An episode you play to the end is marked Played.
## Keyboard
- Space: play or pause.
- Left arrow: back 15 seconds. Right arrow: forward 30 seconds.
- F1: this Help.
- The play/pause and next/previous keys on your keyboard work too while the window is in front. (Keys don't play or pause while you're typing in a box.)

=== More
## OPML
- Import OPML adds every podcast in an OPML file, the usual way podcast apps share a list of subscriptions; ones you already follow are skipped.
- Export OPML saves the podcasts you follow to an OPML file, to keep as a backup or to load into another podcast app.
## Settings
- The folder episodes are saved in (Browse picks it; Open shows it).
- Whether to check for new episodes when the app starts, and whether new subscriptions download new episodes by themselves.
- The look: Light, Dark or the same as Windows (the start setting), used from the next start.
- Settings stays open after Save; Close shuts it.
The folder starts as the Podcasts folder in your Music folder. If you change it, episodes you've already downloaded stay where they are and still play.
## Where your settings are kept
Your settings, the podcasts you follow, and where you stopped in each episode are kept on this PC in %APPDATA%\Podcast Catcher (settings.json, podcasts.json and downloads.json). The show pictures it keeps are in %LOCALAPPDATA%\Podcast Catcher. About shows the full paths.
The app only talks to Apple's podcast search (when you search) and to the podcasts' own servers.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as Playing. #>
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


#region BACKGROUND
# ---------------------------------------------------------------------------
#  Work done in the background, so the window never freezes. Each of these
#  script blocks runs in its own runspace, so it can't use the functions above:
#  it gets everything it needs as arguments and hands back a hashtable.
# ---------------------------------------------------------------------------
$script:Pool = [runspacefactory]::CreateRunspacePool(1, 6)
$script:Pool.Open()
$script:Jobs = New-Object Collections.ArrayList

function Start-BackgroundJob {
    param([scriptblock]$Script, [object[]]$Arguments, [scriptblock]$OnDone, $Data)
    $ps = [powershell]::Create()
    $ps.RunspacePool = $script:Pool
    [void]$ps.AddScript($Script.ToString())
    foreach ($a in $Arguments) { [void]$ps.AddArgument($a) }
    [void]$script:Jobs.Add([pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke(); OnDone = $OnDone; Data = $Data })
}

function Update-Jobs {
    <# Hands each finished job's answer to its OnDone. #>
    if (-not $script:Jobs.Count) { return }
    foreach ($j in @($script:Jobs)) {
        if (-not $j.Handle.IsCompleted) { continue }
        $script:Jobs.Remove($j)
        $result = $null
        try {
            $out = $j.PS.EndInvoke($j.Handle)
            if ($out.Count) { $result = $out[$out.Count - 1] }
            if (-not $result -and $j.PS.Streams.Error.Count) { $result = @{ Ok = $false; Error = [string]$j.PS.Streams.Error[0] } }
        } catch { $result = @{ Ok = $false; Error = $_.Exception.Message } }
        $j.PS.Dispose()
        try { & $j.OnDone $result $j.Data }
        catch { Write-AppLog "Background answer: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" }
    }
}

# Reads a podcast's RSS feed and hands back the show and its episodes.
$script:FeedBlock = {
    param([string]$Url, [string]$Agent)
    $ErrorActionPreference = 'Stop'
    function Get-Node($Node, [string]$Name) {
        if (-not $Node) { return $null }
        return $Node.SelectSingleNode("*[local-name()='$Name']")
    }
    function Get-Text($Node, [string]$Name) {
        $n = Get-Node $Node $Name
        if ($n) { return $n.InnerText.Trim() }
        return ''
    }
    function ConvertTo-Second([string]$Text) {
        $t = $Text.Trim()
        if (-not $t) { return 0.0 }
        $parts = $t -split ':'
        $total = 0.0
        foreach ($p in $parts) {
            $v = 0.0
            if (-not [double]::TryParse($p, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$v)) { return 0.0 }
            $total = $total * 60 + $v
        }
        return $total
    }
    function ConvertFrom-FeedDate([string]$Text) {
        <# RSS dates (Tue, 10 Dec 2026 06:00:00 GMT / +0000 / EST) and ISO dates, as UTC 'o' text. #>
        if (-not $Text) { return '' }
        $m = [regex]::Match($Text, '(\d{1,2})\s+([A-Za-z]{3})[A-Za-z]*\.?,?\s+(\d{2,4})(?:\s+(\d{1,2}):(\d{2})(?::(\d{2}))?)?\s*([+-]\d{2}:?\d{2}|[A-Za-z]{1,5})?')
        if ($m.Success) {
            $mon = [array]::IndexOf(@('jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'), $m.Groups[2].Value.ToLowerInvariant()) + 1
            if ($mon -ge 1) {
                $y = [int]$m.Groups[3].Value; if ($y -lt 100) { $y += 2000 }
                $off = [TimeSpan]::Zero
                $z = $m.Groups[7].Value.ToUpperInvariant()
                if ($z -match '^([+-])(\d{2}):?(\d{2})$') {
                    $off = New-Object TimeSpan ([int]$Matches[2]), ([int]$Matches[3]), 0
                    if ($Matches[1] -eq '-') { $off = $off.Negate() }
                } else {
                    $zones = @{ EST = -5; EDT = -4; CST = -6; CDT = -5; MST = -7; MDT = -6; PST = -8; PDT = -7; BST = 1; CET = 1; CEST = 2; AEST = 10; AEDT = 11 }
                    if ($zones.ContainsKey($z)) { $off = [TimeSpan]::FromHours($zones[$z]) }
                }
                try {
                    $dto = New-Object DateTimeOffset ($y, $mon, [int]$m.Groups[1].Value, [int]$m.Groups[4].Value, [int]$m.Groups[5].Value, [int]$m.Groups[6].Value, $off)
                    return $dto.UtcDateTime.ToString('o')
                } catch { Write-Verbose 'odd date' }
            }
        }
        $d = [DateTimeOffset]::MinValue
        if ([DateTimeOffset]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$d)) { return $d.UtcDateTime.ToString('o') }
        return ''
    }
    function ConvertTo-PlainText([string]$Html, [int]$Max = 1500) {
        if (-not $Html) { return '' }
        $t = [regex]::Replace($Html, '<(br|/p|/div|/li)[^>]*>', "`n", 'IgnoreCase')
        $t = [regex]::Replace($t, '<[^>]+>', '')
        $t = [Net.WebUtility]::HtmlDecode($t)
        $t = [regex]::Replace($t, '[ \t ]+', ' ')
        $t = [regex]::Replace($t, '\s*\n\s*(\n\s*)+', "`n`n").Trim()
        if ($t.Length -gt $Max) { $t = $t.Substring(0, $Max).TrimEnd() + '...' }
        return $t
    }
    try {
        $req = [Net.HttpWebRequest]::Create($Url)
        $req.UserAgent = $Agent
        $req.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
        $req.Timeout = 30000; $req.ReadWriteTimeout = 60000
        $req.Accept = 'application/rss+xml, application/xml, text/xml, */*'
        $resp = $req.GetResponse()
        $ms = New-Object IO.MemoryStream
        try { $resp.GetResponseStream().CopyTo($ms) } finally { $resp.Close() }
        $ms.Position = 0
        $rs = New-Object Xml.XmlReaderSettings
        $rs.DtdProcessing = [Xml.DtdProcessing]::Ignore; $rs.XmlResolver = $null; $rs.CheckCharacters = $false
        $doc = New-Object Xml.XmlDocument
        $doc.XmlResolver = $null
        try { $doc.Load([Xml.XmlReader]::Create($ms, $rs)) }
        catch { throw "That link isn't a podcast feed (it isn't an RSS feed: $($_.Exception.Message))" }
        $ch = $doc.SelectSingleNode("/*[local-name()='rss']/*[local-name()='channel']")
        if (-not $ch) { throw "That link isn't a podcast feed (there's no RSS channel in it)." }
        $image = ''
        foreach ($n in $ch.SelectNodes("*[local-name()='image']")) {
            if ($n.GetAttribute('href')) { $image = $n.GetAttribute('href'); break }
            $u = Get-Text $n 'url'
            if ($u -and -not $image) { $image = $u }
        }
        $author = Get-Text $ch 'author'
        if (-not $author) { $o = Get-Node $ch 'owner'; if ($o) { $author = Get-Text $o 'name' } }
        $desc = Get-Text $ch 'summary'
        if (-not $desc) { $desc = Get-Text $ch 'description' }
        $newUrl = Get-Text $ch 'new-feed-url'
        $eps = New-Object Collections.ArrayList
        foreach ($it in $ch.SelectNodes("*[local-name()='item']")) {
            $enc = Get-Node $it 'enclosure'
            if (-not $enc) { continue }
            $media = $enc.GetAttribute('url')
            if (-not $media) { continue }
            $id = Get-Text $it 'guid'
            if (-not $id) { $id = $media }
            $title = Get-Text $it 'title'
            if (-not $title) { $title = 'Untitled episode' }
            $size = 0.0
            [void][double]::TryParse($enc.GetAttribute('length'), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$size)
            $about = Get-Text $it 'summary'
            if (-not $about) { $about = Get-Text $it 'description' }
            if (-not $about) { $about = Get-Text $it 'encoded' }
            [void]$eps.Add(@{
                    Id    = [string]$id
                    Title = [string]([regex]::Replace($title, '\s+', ' '))
                    Date  = [string](ConvertFrom-FeedDate (Get-Text $it 'pubDate'))
                    Dur   = [double](ConvertTo-Second (Get-Text $it 'duration'))
                    Url   = [string]$media
                    Type  = [string]$enc.GetAttribute('type')
                    Size  = [double]$size
                    Desc  = [string](ConvertTo-PlainText $about)
                })
        }
        return @{
            Ok = $true; Title = [string](Get-Text $ch 'title'); Author = [string]$author; Image = [string]$image
            Link = [string](Get-Text $ch 'link'); Desc = [string](ConvertTo-PlainText $desc 600); NewUrl = [string]$newUrl
            Episodes = $eps
        }
    } catch {
        $msg = $_.Exception.Message
        if ($_.Exception.InnerException) { $msg = $_.Exception.InnerException.Message }
        return @{ Ok = $false; Error = [string]$msg }
    }
}

# Fetches a show's picture into the picture folder.
$script:CoverBlock = {
    param([string]$Url, [string]$Path, [string]$Agent)
    try {
        $wc = New-Object Net.WebClient
        $wc.Headers['User-Agent'] = $Agent
        $wc.DownloadFile($Url, "$Path.part")
        $wc.Dispose()
        if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
        Move-Item -LiteralPath "$Path.part" -Destination $Path
        return @{ Ok = $true }
    } catch { return @{ Ok = $false; Error = [string]$_.Exception.Message } }
}

# Apple's free podcast search (no key, no account).
$script:SearchBlock = {
    param([string]$Term, [string]$Agent)
    try {
        $u = 'https://itunes.apple.com/search?media=podcast&entity=podcast&limit=40&term=' + [Uri]::EscapeDataString($Term)
        $wc = New-Object Net.WebClient
        $wc.Headers['User-Agent'] = $Agent
        $wc.Encoding = [Text.Encoding]::UTF8
        $text = $wc.DownloadString($u)
        $wc.Dispose()
        $j = $text | ConvertFrom-Json
        $list = New-Object Collections.ArrayList
        foreach ($r in @($j.results)) {
            [void]$list.Add(@{
                    Title = [string]$r.collectionName; Author = [string]$r.artistName; Feed = [string]$r.feedUrl
                    Art = [string]$r.artworkUrl100; BigArt = [string]$r.artworkUrl600; Genre = [string]$r.primaryGenreName
                    Count = [int]$r.trackCount; Latest = [string]$r.releaseDate
                })
        }
        return @{ Ok = $true; Results = $list }
    } catch { return @{ Ok = $false; Error = [string]$_.Exception.Message } }
}

# Downloads one episode to <Target>.part, then renames it. Carries on from a .part
# file that's already there (a paused or interrupted download), when the server allows it.
$script:DownloadBlock = {
    param([string]$Url, [string]$Target, $State, [string]$Agent, [long]$Expect)
    $part = "$Target.part"
    $resp = $null; $fs = $null
    try {
        $dir = Split-Path -Parent $Target
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $start = [long]0
        if (Test-Path -LiteralPath $part) { $start = [long](Get-Item -LiteralPath $part).Length }
        $req = [Net.HttpWebRequest]::Create($Url)
        $req.UserAgent = $Agent; $req.Timeout = 30000; $req.ReadWriteTimeout = 60000; $req.AllowAutoRedirect = $true
        if ($start -gt 0) { $req.AddRange($start) }
        try { $resp = $req.GetResponse() }
        catch [Net.WebException] {
            $r = $_.Exception.Response
            if ($start -gt 0 -and $r -and [int]$r.StatusCode -eq 416) {
                # The .part file is already the whole episode.
                $r.Close()
                if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Force }
                Move-Item -LiteralPath $part -Destination $Target
                $State.Status = 'Done'
                return
            }
            throw
        }
        if ($start -gt 0) {
            # Carry on only if the server sends the rest of the same file. Some podcast hosts put different
            # adverts in each time, so a different total size means a different file: start again.
            $whole = [long]-1
            $cr = [string]$resp.Headers['Content-Range']
            if ($cr -match '/(\d+)\s*$') { $whole = [long]$Matches[1] }
            if ([int]$resp.StatusCode -ne 206 -or $Expect -le 0 -or $whole -ne $Expect) {
                $resp.Close()
                Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
                $start = [long]0
                $req = [Net.HttpWebRequest]::Create($Url)
                $req.UserAgent = $Agent; $req.Timeout = 30000; $req.ReadWriteTimeout = 60000; $req.AllowAutoRedirect = $true
                $resp = $req.GetResponse()
            }
        }
        $len = $resp.ContentLength
        $State.Total = if ($len -gt 0) { $len + $start } else { [long]-1 }
        $State.Done = $start
        $mode = if ($start -gt 0) { [IO.FileMode]::Append } else { [IO.FileMode]::Create }
        $fs = New-Object IO.FileStream ($part, $mode, [IO.FileAccess]::Write, [IO.FileShare]::Read)
        $in = $resp.GetResponseStream()
        $buf = New-Object byte[] 131072
        while ($true) {
            if ($State.Cancel -or $State.Pause) { break }
            $n = $in.Read($buf, 0, $buf.Length)
            if ($n -le 0) { break }
            $fs.Write($buf, 0, $n)
            $State.Done = $State.Done + $n
        }
        $fs.Close(); $fs = $null
        $resp.Close(); $resp = $null
        if ($State.Cancel) { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue; $State.Status = 'Cancelled'; return }
        if ($State.Pause) { $State.Status = 'Paused'; return }
        if ($State.Total -gt 0 -and $State.Done -lt $State.Total) { throw "The connection dropped before the end ($([Math]::Round($State.Done / 1MB, 1)) of $([Math]::Round($State.Total / 1MB, 1)) MB). Try again carries on from there." }
        if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Force }
        Move-Item -LiteralPath $part -Destination $Target
        $State.Status = 'Done'
    } catch {
        $msg = $_.Exception.Message
        if ($_.Exception.InnerException) { $msg = $_.Exception.InnerException.Message }
        $State.Error = [string]$msg
        $State.Status = 'Failed'
    } finally {
        if ($fs) { $fs.Close() }
        if ($resp) { $resp.Close() }
    }
}
#endregion BACKGROUND

#region SHOWS
# ---------------------------------------------------------------------------
#  The shows you follow: podcasts.json in the data folder. Each show is a
#  hashtable with its episodes (hashtables too) in Episodes, newest first.
# ---------------------------------------------------------------------------
$script:ShowDefaults = @{ Id = ''; Title = ''; Author = ''; FeedUrl = ''; ImageUrl = ''; CoverUrl = ''; Link = ''; Desc = ''; Keep = 0; Auto = $false; Checked = ''; Added = ''; Error = '' }
$script:EpisodeDefaults = @{ Id = ''; Title = ''; Date = ''; Dur = 0.0; Url = ''; Type = ''; Size = 0.0; Desc = ''; New = $false; File = ''; Pos = 0.0; Played = $false }

function New-Table($From, $Defaults) {
    <# A case-insensitive hashtable with every key of Defaults, filled from From. #>
    $h = [Collections.Hashtable]::new([StringComparer]::OrdinalIgnoreCase)   # ::new, not New-Object: no PowerShell wrapper, so the JSON writer can read it
    foreach ($k in $Defaults.Keys) { $h[$k] = $Defaults[$k] }
    if ($From) { foreach ($k in @($From.Keys)) { if ($k -ne 'Episodes') { $h[$k] = $From[$k] } } }
    return $h
}

function Import-Show {
    $list = [Collections.ArrayList]::new()
    if (-not (Test-Path -LiteralPath $script:ShowsPath)) { return , $list }
    try {
        $raw = $script:Json.DeserializeObject([IO.File]::ReadAllText($script:ShowsPath, [Text.Encoding]::UTF8))
        foreach ($d in @($raw)) {
            if (-not $d) { continue }
            $s = New-Table $d $script:ShowDefaults
            $s.Keep = [int]$s.Keep; $s.Auto = [bool]$s.Auto
            $eps = [Collections.ArrayList]::new()
            $rawEps = if ($d.ContainsKey('Episodes')) { $d['Episodes'] } else { @() }
            foreach ($e in @($rawEps)) {
                if (-not $e) { continue }
                $t = New-Table $e $script:EpisodeDefaults
                $t.Dur = [double]$t.Dur; $t.Pos = [double]$t.Pos; $t.Size = [double]$t.Size
                [void]$eps.Add($t)
            }
            $s.Episodes = $eps
            if ($s.Id -and $s.FeedUrl) { [void]$list.Add($s) }
        }
    } catch {
        Write-AppLog "podcasts.json couldn't be read: $($_.Exception.Message)"
        $keep = "$script:ShowsPath.unreadable-$((Get-Date).ToString('yyyyMMdd-HHmmss'))"
        try { Copy-Item -LiteralPath $script:ShowsPath -Destination $keep } catch { Write-Verbose 'copy' }
        $script:StartWarning = "Your list of podcasts couldn't be read, so it starts empty. The old file was kept as $keep."
    }
    return , $list
}

function Save-Show {
    <# Writes podcasts.json (to a .tmp file first, so a crash can't leave half a file). #>
    try {
        try { $text = $script:Json.Serialize($script:Shows) }
        catch {
            # A value still wrapped by PowerShell: unwrap everything and try again (slower, but always works).
            Write-AppLog "Saving the slow way: $($_.Exception.Message)"
            $plain = [Collections.ArrayList]::new()
            foreach ($s in $script:Shows) {
                $o = @{}
                foreach ($k in @($s.Keys)) { if ($k -ne 'Episodes') { $v = $s[$k]; if ($v -is [psobject]) { $v = $v.psobject.BaseObject }; $o[$k] = $v } }
                $eps = [Collections.ArrayList]::new()
                foreach ($e in $s.Episodes) {
                    $x = @{}
                    foreach ($k in @($e.Keys)) { $v = $e[$k]; if ($v -is [psobject]) { $v = $v.psobject.BaseObject }; $x[$k] = $v }
                    [void]$eps.Add($x)
                }
                $o['Episodes'] = $eps
                [void]$plain.Add($o)
            }
            $text = $script:Json.Serialize($plain)
        }
        $tmp = "$script:ShowsPath.tmp"
        [IO.File]::WriteAllText($tmp, $text, (New-Object Text.UTF8Encoding $false))
        if (Test-Path -LiteralPath $script:ShowsPath) { [IO.File]::Replace($tmp, $script:ShowsPath, [NullString]::Value) } else { [IO.File]::Move($tmp, $script:ShowsPath) }
        $script:Dirty = $false
        $script:LastSave = Get-Date
    } catch { Write-AppLog "podcasts.json couldn't be saved: $($_.Exception.Message)" }
}

function Set-Dirty { $script:Dirty = $true }

function Find-ShowByFeed([string]$FeedUrl) {
    $key = Get-FeedKey $FeedUrl
    foreach ($s in $script:Shows) { if ((Get-FeedKey $s.FeedUrl) -eq $key) { return $s } }
    return $null
}

function Get-NewCount($Show) {
    $n = 0
    foreach ($e in $Show.Episodes) { if ($e.New) { $n++ } }
    return $n
}

function Add-Podcast {
    <# Subscribes to a feed: adds it at once, then reads its episodes in the background. 'ok', 'have' or 'bad'. #>
    param([string]$FeedUrl, [string]$Title, [string]$ImageUrl)
    $url = ([string]$FeedUrl).Trim().Trim('"')
    if ($url -match '^(itpc|pcast|podcast|feed)://') { $url = $url -replace '^[a-z]+://', 'https://' }
    elseif ($url -notmatch '^https?://') {
        if ($url -match '^[\w.-]+\.[a-z]{2,}(/|$)') { $url = "https://$url" } else { return 'bad' }
    }
    if (Find-ShowByFeed $url) { return 'have' }
    $show = New-Table $null $script:ShowDefaults
    $show.Id = [string](Get-ShowId $url)
    $show.FeedUrl = $url
    $show.Title = if ($Title) { $Title } else { $url }
    $show.ImageUrl = [string]$ImageUrl
    $show.Auto = [bool]$script:Settings.AutoDefault
    $show.Added = (Get-Date).ToUniversalTime().ToString('o')
    $show.Episodes = [Collections.ArrayList]::new()
    [void]$script:Shows.Add($show)
    $script:ShowById[$show.Id] = $show
    New-ShowRowFor $show | Out-Null
    Update-ShowList
    Start-FeedCheck $show -First
    Request-Cover $show
    Write-AppLog "Subscribed: $url"
    return 'ok'
}

function New-EpisodeRecord($From) {
    $e = New-Table $null $script:EpisodeDefaults
    $e.Id = [string]$From.Id; $e.Title = [string]$From.Title; $e.Date = [string]$From.Date; $e.Dur = [double]$From.Dur
    $e.Url = [string]$From.Url; $e.Type = [string]$From.Type; $e.Size = [double]$From.Size; $e.Desc = [string]$From.Desc
    return $e
}

function Merge-Feed($Show, $Feed, [bool]$IsFirst) {
    <# Puts what a feed says into a show; returns the episodes that weren't there before. #>
    if ($Feed.Title) { $Show.Title = [string]$Feed.Title }
    $Show.Author = [string]$Feed.Author
    if ($Feed.Image) { $Show.ImageUrl = [string]$Feed.Image }
    $Show.Link = [string]$Feed.Link
    $Show.Desc = [string]$Feed.Desc
    if ($Feed.NewUrl -and $Feed.NewUrl -match '^https?://' -and -not (Find-ShowByFeed $Feed.NewUrl)) {
        Write-AppLog "$($Show.Title) has moved to $($Feed.NewUrl)"
        $Show.FeedUrl = [string]$Feed.NewUrl
    }
    $known = @{}
    foreach ($e in $Show.Episodes) { $known[[string]$e.Id] = $e }
    $added = [Collections.ArrayList]::new()
    foreach ($n in @($Feed.Episodes)) {
        if (-not $n) { continue }
        $old = $known[[string]$n.Id]
        if ($old) {
            # Keep your own things (New, downloaded file, where you stopped); take the feed's latest details.
            $old.Title = [string]$n.Title; $old.Url = [string]$n.Url; $old.Desc = [string]$n.Desc; $old.Type = [string]$n.Type
            if ($n.Date) { $old.Date = [string]$n.Date }
            if ([double]$n.Dur -gt 0 -and [double]$old.Dur -le 0) { $old.Dur = [double]$n.Dur }
            continue
        }
        $e = New-EpisodeRecord $n
        $e.New = -not $IsFirst
        [void]$added.Add($e)
        $known[[string]$e.Id] = $e
    }
    $all = @($Show.Episodes) + @($added)
    $sorted = [Collections.ArrayList]::new()
    foreach ($e in @($all | Sort-Object -Property @{ Expression = { [string]$_.Date }; Descending = $true })) { [void]$sorted.Add($e) }
    $Show.Episodes = $sorted
    if ($IsFirst -and $sorted.Count) { $sorted[0].New = $true }   # on subscribing, only the newest one is new
    $Show.Checked = (Get-Date).ToUniversalTime().ToString('o')
    $Show.Error = ''
    Set-Dirty
    return , $added
}

function Start-FeedCheck {
    param($Show, [switch]$First)
    if ($script:Checking.ContainsKey($Show.Id)) { return }
    $script:Checking[$Show.Id] = $true
    Update-ShowRow $Show
    Start-BackgroundJob $script:FeedBlock @($Show.FeedUrl, $script:UserAgent) { param($r, $d) Complete-FeedCheck $d.Show $r $d.First } @{ Show = $Show; First = [bool]$First }
}

function Complete-FeedCheck($Show, $Feed, [bool]$IsFirst) {
    [void]$script:Checking.Remove($Show.Id)
    if (-not $script:ShowById.ContainsKey($Show.Id)) { return }   # unsubscribed while it was being read
    $added = @()
    if (-not $Feed -or -not $Feed.Ok) {
        $msg = if ($Feed -and $Feed.Error) { [string]$Feed.Error } else { 'There was no answer.' }
        Write-AppLog "Couldn't read $($Show.FeedUrl): $msg"
        if ($IsFirst) {
            Remove-ShowNow $Show
            Set-Status "Couldn't add that podcast." 'Bad'
            [void](Show-AppMessage "Couldn't add $($Show.FeedUrl):`n`n$msg`n`nCheck the link is the podcast's RSS feed (not its web page), or search for the podcast by name instead.")
            return
        }
        $Show.Error = $msg
    } else {
        $added = Merge-Feed $Show $Feed $IsFirst
        if ($IsFirst) {
            Set-Status ('Subscribed to {0}: {1} episodes. The newest is marked New.' -f $Show.Title, $Show.Episodes.Count) 'Good'
            Update-ShowList
            if (-not $script:View -or $script:View -eq '*new') { Select-Show $Show.Id }
        } elseif ($added.Count) {
            Write-AppLog "$($Show.Title): $($added.Count) new episode(s)"
            if ($Show.Auto) { foreach ($e in $added) { Add-Download $Show $e } }
        }
        Request-Cover $Show
    }
    if ($script:CheckRun) {
        $script:CheckRun.Done++
        $script:CheckRun.Found += $added.Count
        if ($Show.Error) { $script:CheckRun.Failed++ }
    }
    Update-ShowRow $Show
    Update-NewRow
    Update-Summary
    if ($script:View -eq $Show.Id -or $script:View -eq '*new') { Update-EpisodeList -Keep }
    if ($script:View -eq $Show.Id) { Update-ShowHeader }
    Update-CheckState
}

function Start-CheckAll {
    if (-not $script:Shows.Count) { Set-Status 'Subscribe to a podcast first: click Add a podcast.'; return }
    if ($script:CheckRun) { return }
    $script:CheckRun = @{ Total = $script:Shows.Count; Done = 0; Found = 0; Failed = 0 }
    foreach ($s in @($script:Shows)) { Start-FeedCheck $s }
    Update-CheckState
}

function Update-CheckState {
    <# The Check now button and the status line while (and after) all shows are checked. #>
    $run = $script:CheckRun
    $ui = $script:UI
    if (-not $run) { return }
    if ($script:Checking.Count) {
        $ui.BtnCheck.IsEnabled = $false
        Set-Status ('Checking for new episodes... {0} of {1} shows done.' -f $run.Done, $run.Total)
        return
    }
    $script:CheckRun = $null
    $ui.BtnCheck.IsEnabled = $true
    $msg = switch ($run.Found) { 0 { 'No new episodes.' } 1 { '1 new episode.' } default { "$($run.Found) new episodes." } }
    $tone = if ($run.Found) { 'Good' } else { 'Soft' }
    if ($run.Failed) { $msg += " $($run.Failed) $(if ($run.Failed -eq 1) { "show couldn't" } else { "shows couldn't" }) be checked (see the show for why)."; $tone = 'Warn' }
    Set-Status ("Checked {0} {1} at {2}: {3}" -f $run.Total, $(if ($run.Total -eq 1) { 'show' } else { 'shows' }), (Get-Date).ToString('HH:mm'), $msg) $tone
}

function Get-CoverPath($Show) { return (Join-Path $script:CoversDir "$($Show.Id).img") }

function Get-CoverImage([string]$Path, [int]$Width = 240) {
    <# A small frozen copy of a picture (the file isn't kept open). #>
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        $img = New-Object Windows.Media.Imaging.BitmapImage
        $img.BeginInit()
        $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($Path))
        $img.DecodePixelWidth = $Width
        $img.CacheOption = 'OnLoad'
        $img.EndInit(); $img.Freeze()
        return $img
    } catch { Write-AppLog "Picture couldn't be read: $Path"; return $null }
}

function Request-Cover($Show) {
    <# Shows the show's picture, fetching it first if it's new or has changed. #>
    $path = Get-CoverPath $Show
    $have = Test-Path -LiteralPath $path
    if ($have -and -not $script:CoverImage.ContainsKey($Show.Id)) { $script:CoverImage[$Show.Id] = Get-CoverImage $path; Set-ShowCover $Show }
    if (-not $Show.ImageUrl -or ($have -and $Show.CoverUrl -eq $Show.ImageUrl) -or $script:CoverLoading.ContainsKey($Show.Id)) { return }
    $script:CoverLoading[$Show.Id] = $true
    Start-BackgroundJob $script:CoverBlock @($Show.ImageUrl, $path, $script:UserAgent) {
        param($r, $d)
        $s = $d.Show
        [void]$script:CoverLoading.Remove($s.Id)
        if ($r -and $r.Ok) {
            $s.CoverUrl = [string]$d.Url
            Set-Dirty
            $script:CoverImage[$s.Id] = Get-CoverImage (Get-CoverPath $s)
            Set-ShowCover $s
        } else { Write-AppLog "Picture for $($s.Title) couldn't be fetched: $(if ($r) { $r.Error })" }
    } @{ Show = $Show; Url = $Show.ImageUrl }
}

function Remove-ShowNow($Show) {
    <# Takes a show off the list (its files are dealt with by the caller). #>
    foreach ($d in @($script:Downloads | Where-Object { $_.Show -eq $Show })) { Stop-Download $d }
    [void]$script:Shows.Remove($Show)
    [void]$script:ShowById.Remove($Show.Id)
    [void]$script:ShowRowById.Remove($Show.Id)
    [void]$script:CoverImage.Remove($Show.Id)
    $cover = Get-CoverPath $Show
    if (Test-Path -LiteralPath $cover) { try { Remove-Item -LiteralPath $cover -Force } catch { Write-Verbose 'cover in use' } }
    if ($script:View -eq $Show.Id) { $script:View = '' }
    Set-Dirty
    Update-ShowList
    Update-NewRow
    Update-Summary
    if (-not $script:View) { Select-Show '*new' }
}

function Remove-Podcast($Show) {
    <# Unsubscribe: its downloads stay, unless the box is ticked (then they go to the Recycle Bin). #>
    if (-not $Show) { return }
    $files = @($Show.Episodes | Where-Object { $_.File -and (Test-Path -LiteralPath $_.File) })
    $text = "Unsubscribe from $($Show.Title)?`n`nIt won't be checked for new episodes any more."
    if ($files.Count) { $text += " Its $($files.Count) downloaded $(if ($files.Count -eq 1) { 'episode stays' } else { 'episodes stay' }) in your folder unless you tick the box." }
    $check = if ($files.Count) { 'Also move its downloaded episodes to the Recycle Bin' } else { '' }
    if (-not (Show-AppMessage $text -Title 'Unsubscribe' -YesText 'Unsubscribe' -NoText 'Cancel' -CheckText $check)) { return }
    if ($script:Now.Show -eq $Show) { Stop-Playback }
    $moved = 0
    if ($script:MsgChecked) {
        foreach ($e in $files) { if (Remove-EpisodeFile $Show $e -Quiet) { $moved++ } }
        $dir = Join-Path (Get-DownloadRoot) (Get-SafeName $Show.Title 80)
        if ((Test-Path -LiteralPath $dir) -and -not @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue).Count) { try { Remove-Item -LiteralPath $dir -Force } catch { Write-Verbose 'folder' } }
    }
    Write-AppLog "Unsubscribed: $($Show.FeedUrl)$(if ($moved) { " ($moved file(s) to the Recycle Bin)" })"
    Remove-ShowNow $Show
    Save-Show
    Set-Status ("Unsubscribed from {0}.{1}" -f $Show.Title, $(if ($moved) { " $moved downloaded $(if ($moved -eq 1) { 'episode' } else { 'episodes' }) moved to the Recycle Bin." } elseif ($files.Count) { ' Its downloads are still in your folder.' } else { '' })) 'Good'
}

function Remove-EpisodeFile {
    <# Moves an episode's file to the Recycle Bin (never deleted outright). $true if it went. #>
    param($Show, $Ep, [switch]$Quiet)
    $file = [string]$Ep.File
    if (-not $file) { return $false }
    if ($script:Now.Ep -eq $Ep -and -not $script:Now.Stream) { Stop-Playback }
    if (Test-Path -LiteralPath $file) {
        try { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($file, 'OnlyErrorDialogs', 'SendToRecycleBin') }
        catch {
            Write-AppLog "Recycle Bin failed for $file : $($_.Exception.Message)"
            if (-not $Quiet) { Set-Status "Couldn't move it to the Recycle Bin: $($_.Exception.Message)" 'Bad' }
            return $false
        }
    }
    Write-AppLog "Moved to the Recycle Bin: $file"
    $Ep.File = ''
    Set-Dirty
    Update-EpisodeRowFor $Show $Ep
    if (-not $Quiet) { Set-Status "Moved $($Ep.Title) to the Recycle Bin. Open the Recycle Bin and Restore it if you change your mind." 'Good' }
    return $true
}

function Invoke-KeepLimit($Show) {
    <# Keep: only the newest N downloads of a show; older ones go to the Recycle Bin. #>
    $keep = [int]$Show.Keep
    if ($keep -le 0) { return }
    $have = @($Show.Episodes | Where-Object { $_.File -and (Test-Path -LiteralPath $_.File) })
    if ($have.Count -le $keep) { return }
    $moved = 0
    foreach ($e in $have[$keep..($have.Count - 1)]) {
        if ($script:Now.Ep -eq $e) { continue }
        if (Remove-EpisodeFile $Show $e -Quiet) { $moved++ }
    }
    if ($moved) { Write-AppLog "$($Show.Title): kept the newest $keep downloads, $moved older moved to the Recycle Bin" }
}

function Import-Opml {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = 'Import podcasts from an OPML file'
    $dlg.Filter = 'OPML files (*.opml;*.xml)|*.opml;*.xml|All files (*.*)|*.*'
    if (-not $dlg.ShowDialog($script:Window)) { return }
    $rs = New-Object Xml.XmlReaderSettings
    $rs.DtdProcessing = [Xml.DtdProcessing]::Ignore; $rs.XmlResolver = $null
    $doc = New-Object Xml.XmlDocument
    $doc.XmlResolver = $null
    $reader = [Xml.XmlReader]::Create($dlg.FileName, $rs)
    try { $doc.Load($reader) }
    catch { [void](Show-AppMessage "That file couldn't be read as OPML:`n`n$($_.Exception.Message)"); return }
    finally { $reader.Close() }
    $added = 0; $had = 0; $bad = 0
    foreach ($o in $doc.SelectNodes("//*[local-name()='outline']")) {
        $url = $o.GetAttribute('xmlUrl'); if (-not $url) { $url = $o.GetAttribute('xmlurl') }
        if (-not $url) { continue }
        $title = $o.GetAttribute('text'); if (-not $title) { $title = $o.GetAttribute('title') }
        switch (Add-Podcast $url $title '') { 'ok' { $added++ } 'have' { $had++ } default { $bad++ } }
    }
    $msg = if ($added) { "Adding $added $(if ($added -eq 1) { 'podcast' } else { 'podcasts' }) from the file. Each one shows its episodes as soon as they've been read." } else { 'There were no new podcasts in that file.' }
    if ($had) { $msg += "`n`n$had you already follow $(if ($had -eq 1) { 'was' } else { 'were' }) left as they are." }
    if ($bad) { $msg += "`n`n$bad $(if ($bad -eq 1) { "link wasn't" } else { "links weren't" }) a web address and $(if ($bad -eq 1) { 'was' } else { 'were' }) skipped." }
    [void](Show-AppMessage $msg -Title 'Import OPML')
}

function Export-Opml {
    if (-not $script:Shows.Count) { Set-Status 'There are no podcasts to export yet.'; return }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Title = 'Export your podcasts as an OPML file'
    $dlg.Filter = 'OPML files (*.opml)|*.opml'
    $dlg.FileName = 'Podcast Catcher subscriptions.opml'
    if (-not $dlg.ShowDialog($script:Window)) { return }
    $doc = New-Object Xml.XmlDocument
    [void]$doc.AppendChild($doc.CreateXmlDeclaration('1.0', 'UTF-8', $null))
    $root = $doc.CreateElement('opml'); $root.SetAttribute('version', '2.0'); [void]$doc.AppendChild($root)
    $head = $doc.CreateElement('head'); [void]$root.AppendChild($head)
    $t = $doc.CreateElement('title'); $t.InnerText = "$script:AppName subscriptions"; [void]$head.AppendChild($t)
    $dc = $doc.CreateElement('dateCreated'); $dc.InnerText = (Get-Date).ToUniversalTime().ToString('r'); [void]$head.AppendChild($dc)
    $body = $doc.CreateElement('body'); [void]$root.AppendChild($body)
    foreach ($s in ($script:Shows | Sort-Object { $_.Title })) {
        $o = $doc.CreateElement('outline')
        $o.SetAttribute('type', 'rss'); $o.SetAttribute('text', $s.Title); $o.SetAttribute('title', $s.Title); $o.SetAttribute('xmlUrl', $s.FeedUrl)
        if ($s.Link) { $o.SetAttribute('htmlUrl', $s.Link) }
        [void]$body.AppendChild($o)
    }
    $doc.Save($dlg.FileName)
    Set-Status "Saved $($script:Shows.Count) podcasts to $($dlg.FileName)." 'Good'
}
#endregion SHOWS

#region DOWNLOADS
# ---------------------------------------------------------------------------
#  The download queue: two at a time, in the background. downloads.json keeps
#  the ones still to do, so they carry on next time.
# ---------------------------------------------------------------------------
$script:Downloads = New-Object Collections.ArrayList
$script:MaxDownloads = 2

function Get-Download([string]$Key) {
    foreach ($d in $script:Downloads) { if ($d.Key -eq $Key) { return $d } }
    return $null
}

function Get-EpisodeExtension($Ep) {
    $ok = '.mp3', '.m4a', '.mp4', '.m4v', '.aac', '.ogg', '.oga', '.opus', '.wav', '.flac', '.mov', '.wma'
    try {
        $ext = [IO.Path]::GetExtension(([Uri]$Ep.Url).AbsolutePath).ToLowerInvariant()
        if ($ok -contains $ext) { return $ext }
    } catch { Write-Verbose 'odd link' }
    switch -Regex ([string]$Ep.Type) {
        'mpeg|mp3' { return '.mp3' }
        'm4a|audio/mp4|aac' { if ($_ -match 'aac$') { return '.aac' } else { return '.m4a' } }
        'video/mp4' { return '.mp4' }
        'ogg' { return '.ogg' }
        'opus' { return '.opus' }
        'wav' { return '.wav' }
    }
    return '.mp3'
}

function Get-EpisodeTarget($Show, $Ep) {
    <# <folder>\<Show>\<yyyy-mm-dd> <Episode title>.<ext>, with names Windows allows. #>
    $folder = Join-Path (Get-DownloadRoot) (Get-SafeName $Show.Title 80)
    $dt = Get-EpisodeDate $Ep
    $date = if ($dt) { $dt.ToString('yyyy-MM-dd') } else { 'No date' }
    $ext = Get-EpisodeExtension $Ep
    $room = [Math]::Max(20, [Math]::Min(120, 245 - $folder.Length - 1 - 11 - $ext.Length - 4))
    $base = "$date $(Get-SafeName $Ep.Title $room)"
    $path = Join-Path $folder "$base$ext"
    # Another episode of the show already saved under the same name: add a number.
    $n = 2
    while (@($Show.Episodes | Where-Object { $_ -ne $Ep -and $_.File -ieq $path }).Count) { $path = Join-Path $folder "$base ($n)$ext"; $n++ }
    return $path
}

function Add-Download($Show, $Ep) {
    if (-not $Ep.Url) { Set-Status "$($Ep.Title) has no file to download." 'Warn'; return }
    if ($Ep.File -and (Test-Path -LiteralPath $Ep.File)) { return }
    $key = Get-EpisodeKey $Show $Ep
    $d = Get-Download $key
    if ($d) {
        if ($d.State -in 'Paused', 'Failed') { $d.State = 'Queued'; $d.Error = '' }
    } else {
        [void]$script:Downloads.Add(@{ Key = $key; Show = $Show; Ep = $Ep; State = 'Queued'; Sync = $null; PS = $null; Handle = $null; Error = ''; Target = '' })
    }
    Start-NextDownload
    Save-Queue
    Update-EpisodeRowFor $Show $Ep
    Update-DownloadBar
}

function Start-NextDownload {
    $running = @($script:Downloads | Where-Object { $_.State -eq 'Running' }).Count
    foreach ($d in @($script:Downloads)) {
        if ($running -ge $script:MaxDownloads) { break }
        if ($d.State -ne 'Queued') { continue }
        $d.Target = Get-EpisodeTarget $d.Show $d.Ep
        $expect = if ($d.Sync -and [long]$d.Sync.Total -gt 0) { [long]$d.Sync.Total } elseif ($d.Total) { [long]$d.Total } else { [long]-1 }
        $d.Sync = [hashtable]::Synchronized(@{ Done = [long]0; Total = [long]-1; Cancel = $false; Pause = $false; Status = 'Running'; Error = '' })
        $ps = [powershell]::Create()
        [void]$ps.AddScript($script:DownloadBlock.ToString()).AddArgument([string]$d.Ep.Url).AddArgument($d.Target).AddArgument($d.Sync).AddArgument($script:UserAgent).AddArgument($expect)
        $d.PS = $ps
        $d.Handle = $ps.BeginInvoke()
        $d.State = 'Running'
        $running++
        Update-EpisodeRowFor $d.Show $d.Ep
    }
}

function Update-DownloadJob {
    <# Every tick: progress for the running downloads, and what to do when one ends. #>
    if (-not $script:Downloads.Count) { return }
    $changed = $false
    foreach ($d in @($script:Downloads)) {
        if ($d.State -ne 'Running') { continue }
        if (-not $d.Handle.IsCompleted) { Update-EpisodeRowFor $d.Show $d.Ep; continue }
        try { [void]$d.PS.EndInvoke($d.Handle) } catch { if (-not $d.Sync.Error) { $d.Sync.Error = $_.Exception.Message } }
        $d.PS.Dispose(); $d.PS = $null; $d.Handle = $null
        $changed = $true
        switch ([string]$d.Sync.Status) {
            'Done' {
                $script:Downloads.Remove($d)
                $d.Ep.File = [string]$d.Target
                Set-Dirty
                Write-AppLog "Downloaded: $($d.Target)"
                Set-Status "Downloaded $($d.Ep.Title)." 'Good'
                Invoke-KeepLimit $d.Show
                Update-NewCount $d.Show
            }
            'Paused' { $d.State = 'Paused' }
            'Cancelled' { $script:Downloads.Remove($d) }
            default {
                $d.State = 'Failed'
                $d.Error = if ($d.Sync.Error) { [string]$d.Sync.Error } else { 'It stopped for no reason Windows gave.' }
                Write-AppLog "Download failed: $($d.Ep.Url) : $($d.Error)"
                Set-Status "Couldn't download $($d.Ep.Title): $($d.Error)" 'Bad'
            }
        }
        Update-EpisodeRowFor $d.Show $d.Ep
    }
    if ($changed) { Start-NextDownload; Save-Queue; Update-Summary }
    Update-DownloadBar
}

function Suspend-Download($D) {
    if ($D.State -eq 'Running') { $D.Sync.Pause = $true }   # the job stops at the next block and keeps its .part file
    elseif ($D.State -eq 'Queued') { $D.State = 'Paused' }
    Save-Queue
    Update-EpisodeRowFor $D.Show $D.Ep
    Update-DownloadBar
}

function Resume-Download($D) {
    if ($D.State -in 'Paused', 'Failed') { $D.State = 'Queued'; $D.Error = '' }
    Start-NextDownload
    Save-Queue
    Update-EpisodeRowFor $D.Show $D.Ep
    Update-DownloadBar
}

function Stop-Download($D) {
    <# Cancel: forgets the download and its half-done .part file. #>
    if ($D.State -eq 'Running') { $D.Sync.Cancel = $true; return }   # the job deletes its .part file and Update-DownloadJob forgets it
    $script:Downloads.Remove($D)
    $target = if ($D.Target) { $D.Target } else { Get-EpisodeTarget $D.Show $D.Ep }
    if (Test-Path -LiteralPath "$target.part") { try { Remove-Item -LiteralPath "$target.part" -Force } catch { Write-Verbose 'part in use' } }
    Save-Queue
    Update-EpisodeRowFor $D.Show $D.Ep
    Update-DownloadBar
}

function Save-Queue {
    try {
        $list = [Collections.ArrayList]::new()
        foreach ($d in $script:Downloads) {
            if ($d.State -eq 'Failed') { continue }
            $state = if ($d.State -eq 'Paused' -or ($d.State -eq 'Running' -and $d.Sync.Pause -and -not $script:Closing)) { 'Paused' } else { 'Queued' }
            $total = if ($d.Sync -and [long]$d.Sync.Total -gt 0) { [long]$d.Sync.Total } elseif ($d.Total) { [long]$d.Total } else { [long]-1 }
            [void]$list.Add(@{ Show = [string]$d.Show.Id; Episode = [string]$d.Ep.Id; State = $state; Total = $total })
        }
        [IO.File]::WriteAllText($script:QueuePath, $script:Json.Serialize($list), (New-Object Text.UTF8Encoding $false))
    } catch { Write-AppLog "downloads.json couldn't be saved: $($_.Exception.Message)" }
}

function Restore-Queue {
    <# The downloads that hadn't finished last time carry on. #>
    if (-not (Test-Path -LiteralPath $script:QueuePath)) { return }
    try {
        foreach ($q in @($script:Json.DeserializeObject([IO.File]::ReadAllText($script:QueuePath, [Text.Encoding]::UTF8)))) {
            if (-not $q) { continue }
            $s = $script:ShowById[[string]$q['Show']]
            if (-not $s) { continue }
            $e = $null
            foreach ($x in $s.Episodes) { if ($x.Id -eq [string]$q['Episode']) { $e = $x; break } }
            if (-not $e -or ($e.File -and (Test-Path -LiteralPath $e.File))) { continue }
            $state = if ([string]$q['State'] -eq 'Paused') { 'Paused' } else { 'Queued' }
            $total = [long]-1
            if ($q.ContainsKey('Total')) { try { $total = [long]$q['Total'] } catch { Write-Verbose 'size' } }
            [void]$script:Downloads.Add(@{ Key = (Get-EpisodeKey $s $e); Show = $s; Ep = $e; State = $state; Sync = $null; PS = $null; Handle = $null; Error = ''; Target = ''; Total = $total })
        }
    } catch { Write-AppLog "downloads.json couldn't be read: $($_.Exception.Message)" }
    if ($script:Downloads.Count) { Start-NextDownload; Update-DownloadBar }
}

function Update-DownloadBar {
    <# The strip above the player: what's downloading, how far, and how many are waiting. #>
    $ui = $script:UI
    if (-not $ui) { return }
    $all = @($script:Downloads)
    if (-not $all.Count) { $ui.BarDownloads.Visibility = 'Collapsed'; return }
    $ui.BarDownloads.Visibility = 'Visible'
    $running = @($all | Where-Object { $_.State -eq 'Running' })
    $waiting = @($all | Where-Object { $_.State -eq 'Queued' }).Count
    $paused = @($all | Where-Object { $_.State -eq 'Paused' }).Count
    $failed = @($all | Where-Object { $_.State -eq 'Failed' }).Count
    if ($running.Count) {
        $d = $running[0]
        $done = [double]$d.Sync.Done; $total = [double]$d.Sync.Total
        $ui.TxtDlTitle.Text = "$($d.Ep.Title)  $script:Dot  $($d.Show.Title)"
        if ($total -gt 0) { $ui.PrgDownload.IsIndeterminate = $false; $ui.PrgDownload.Value = 100 * $done / $total }
        else { $ui.PrgDownload.Value = 0 }
        $ui.PrgDownload.Visibility = 'Visible'
    } else {
        $ui.TxtDlTitle.Text = if ($paused) { 'Downloads paused' } elseif ($failed) { "Some downloads didn't work" } else { 'Getting ready...' }
        $ui.PrgDownload.Visibility = 'Collapsed'
    }
    $bits = @()
    if ($running.Count) { $bits += "$($running.Count) downloading" }
    if ($waiting) { $bits += "$waiting waiting" }
    if ($paused) { $bits += "$paused paused" }
    if ($failed) { $bits += "$failed failed (right-click to try again)" }
    $ui.TxtDlCount.Text = $bits -join "  $script:Dot  "
    $ui.BtnDlPause.Content = if ($running.Count -or $waiting) { 'Pause all' } else { 'Resume all' }
}
#endregion DOWNLOADS

#region PLAYER
# ---------------------------------------------------------------------------
#  The player: Windows' own MediaPlayer. A downloaded episode plays from its
#  file; one that isn't downloaded plays straight from the internet.
# ---------------------------------------------------------------------------
$script:Player = New-Object Windows.Media.MediaPlayer
$script:Now = @{ Show = $null; Ep = $null; Opening = $false; PendingPos = 0.0; Playing = $false; Stream = $false }

function Get-PlayPos {
    if ($script:Now.Opening) { return [double]$script:Now.PendingPos }
    return $script:Player.Position.TotalSeconds
}

function Get-PlayLength {
    $p = $script:Player
    if (-not $script:Now.Opening -and $p.NaturalDuration.HasTimeSpan) { return $p.NaturalDuration.TimeSpan.TotalSeconds }
    if ($script:Now.Ep) { return [double]$script:Now.Ep.Dur }
    return 0.0
}

function Save-NowPlaying {
    <# Remembers where you are in the episode playing now (and marks it played near the end). #>
    $n = $script:Now
    if (-not $n.Ep -or $n.Opening) { return }
    $pos = Get-PlayPos
    $len = Get-PlayLength
    if ($len -gt 60 -and $pos -ge $len - 20) { $n.Ep.Played = $true; $n.Ep.Pos = 0.0 }
    else { $n.Ep.Pos = [Math]::Round($pos, 1) }
    Set-Dirty
}

function Start-Episode($Show, $Ep) {
    <# Plays an episode from where you stopped (or the start), from its file or from the internet. #>
    if (-not $Ep) { return }
    $n = $script:Now
    if ($n.Ep -eq $Ep -and ($n.Playing -or $n.Opening)) { return }
    if ($n.Ep -eq $Ep -and -not $n.Opening -and $script:Player.Source) { Resume-Playback; return }
    $old = $n.Ep; $oldShow = $n.Show
    if ($old) { Save-NowPlaying; $script:Player.Stop() }
    $file = [string]$Ep.File
    $local = $file -and (Test-Path -LiteralPath $file)
    if (-not $local -and -not $Ep.Url) { Set-Status "$($Ep.Title) has nothing to play." 'Warn'; return }
    $pos = if (-not $Ep.Played -and [double]$Ep.Pos -gt 5) { [double]$Ep.Pos - 3 } else { 0.0 }
    if ($Ep.Played) { $Ep.Played = $false; $Ep.Pos = 0.0 }
    if ($Ep.New) { $Ep.New = $false; Update-NewCount $Show }
    $n.Show = $Show; $n.Ep = $Ep; $n.Opening = $true; $n.PendingPos = $pos; $n.Playing = $false; $n.Stream = -not $local
    $uri = if ($local) { Get-FileUri $file } else { [Uri]$Ep.Url }
    $script:Player.Open($uri)
    Set-Status $(if ($local) { "Playing $($Ep.Title)." } else { "Playing $($Ep.Title) from the internet (it isn't downloaded)." })
    Set-Dirty
    if ($old) { Update-EpisodeRowFor $oldShow $old }
    Update-EpisodeRowFor $Show $Ep
    Update-PlayerUi
}

function Resume-Playback {
    $n = $script:Now
    if (-not $n.Ep) { return }
    if ($n.Opening) { return }
    if (-not $script:Player.Source) { Start-Episode $n.Show $n.Ep; return }
    $script:Player.Play()
    $script:Player.SpeedRatio = [double]$script:Settings.Speed
    $n.Playing = $true
    Update-EpisodeRowFor $n.Show $n.Ep
    Update-PlayerUi
}

function Suspend-Playback {
    $n = $script:Now
    if (-not $n.Ep -or $n.Opening) { return }
    $script:Player.Pause()
    $n.Playing = $false
    Save-NowPlaying
    Set-Status "Paused $($n.Ep.Title) at $(Format-Clock (Get-PlayPos)). Play carries on from there."
    Update-EpisodeRowFor $n.Show $n.Ep
    Update-PlayerUi
}

function Stop-Playback {
    $n = $script:Now
    if (-not $n.Ep) { return }
    Save-NowPlaying
    $script:Player.Close()
    $old = $n.Ep; $oldShow = $n.Show
    $n.Ep = $null; $n.Show = $null; $n.Playing = $false; $n.Opening = $false
    Update-EpisodeRowFor $oldShow $old
    Update-PlayerUi
}

function Switch-Playback {
    <# Play/pause: with nothing open, plays the episode that's picked. #>
    $n = $script:Now
    if (-not $n.Ep) {
        $row = $script:UI.LstEpisodes.SelectedItem
        if ($row) { Start-Episode $row.Show $row.Data }
        return
    }
    if ($n.Playing) { Suspend-Playback } else { Resume-Playback }
}

function Move-PlayPos([double]$Delta) {
    $n = $script:Now
    if (-not $n.Ep -or $n.Opening) { return }
    $len = Get-PlayLength
    $pos = [Math]::Max(0, (Get-PlayPos) + $Delta)
    if ($len -gt 0) { $pos = [Math]::Min($pos, [Math]::Max(0, $len - 1)) }
    $script:Player.Position = [TimeSpan]::FromSeconds($pos)
    Update-PlayerUi
}
#endregion PLAYER


#region FORMS
# ---------------------------------------------------------------------------
#  Add a podcast: search by name, or paste a feed link
# ---------------------------------------------------------------------------
$script:AddXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="860" Height="760" MinWidth="640" MinHeight="520" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="22,14,22,16">
    <StackPanel DockPanel.Dock="Top">
      <TextBlock Text="Search for a podcast" Style="{StaticResource Section}" Margin="0,4,0,6"/>
      <DockPanel>
        <Button x:Name="AdSearch" DockPanel.Dock="Right" Content="Search" Style="{StaticResource Accent}" MinWidth="90" Margin="6,0,0,0" IsDefault="True"/>
        <Button x:Name="AdClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" IsEnabled="False" ToolTip="Empty the search box"/>
        <Grid>
          <TextBox x:Name="AdTerm" Height="34" ToolTip="A podcast's name, a presenter or a subject"/>
          <StackPanel x:Name="AdTermHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
            <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
            <TextBlock Text="A podcast's name, a presenter or a subject" Foreground="{Soft}" VerticalAlignment="Center"/>
          </StackPanel>
        </Grid>
      </DockPanel>
      <TextBlock x:Name="AdStatus" Foreground="{Soft}" FontSize="12.5" Margin="0,8,0,6" TextWrapping="Wrap" Text="Searches Apple's free podcast directory. Nothing is needed: no account, no key."/>
    </StackPanel>
    <StackPanel DockPanel.Dock="Bottom">
      <TextBlock Text="Or paste a podcast's RSS feed link" Style="{StaticResource Section}" Margin="0,14,0,6"/>
      <DockPanel>
        <Button x:Name="AdAddLink" DockPanel.Dock="Right" Content="Add" Style="{StaticResource SmallAccent}" MinWidth="70" Margin="6,0,0,0" IsEnabled="False"/>
        <Button x:Name="AdClearLink" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" IsEnabled="False" ToolTip="Empty the box"/>
        <TextBox x:Name="AdLink" Height="32" ToolTip="Such as https://example.com/podcast/feed.xml"/>
      </DockPanel>
      <DockPanel Margin="0,16,0,0">
        <Button x:Name="AdClose" DockPanel.Dock="Right" Content="Close" MinWidth="90" Margin="0" IsCancel="True"/>
        <TextBlock x:Name="AdMessage" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
      </DockPanel>
    </StackPanel>
    <Border BorderBrush="{Line}" BorderThickness="1" CornerRadius="8" Padding="4">
      <Grid>
        <ListBox x:Name="AdResults" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled" VirtualizingPanel.ScrollUnit="Pixel">
          <ListBox.ItemTemplate><DataTemplate>
            <DockPanel>
              <Button DockPanel.Dock="Right" Uid="Sub" Content="{Binding ButtonText}" IsEnabled="{Binding CanAdd}" Style="{StaticResource SmallAccent}" MinWidth="100" VerticalAlignment="Center" Margin="10,0,0,0"/>
              <Border DockPanel.Dock="Left" Width="64" Height="64" CornerRadius="6" Background="{Fill}" Margin="0,0,12,0" ClipToBounds="True">
                <Border CornerRadius="6"><Border.Background><ImageBrush ImageSource="{Binding Art}" Stretch="UniformToFill"/></Border.Background></Border>
              </Border>
              <StackPanel VerticalAlignment="Center">
                <TextBlock Text="{Binding Title}" FontWeight="SemiBold" FontSize="15" TextTrimming="CharacterEllipsis"/>
                <TextBlock Text="{Binding Author}" Foreground="{Soft}" TextTrimming="CharacterEllipsis" Margin="0,1,0,0"/>
                <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
              </StackPanel>
            </DockPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>
        <TextBlock x:Name="AdEmpty" Text="Type a name above and press Enter." Foreground="{Soft}" HorizontalAlignment="Center" VerticalAlignment="Center" TextWrapping="Wrap" TextAlignment="Center" Margin="30" IsHitTestVisible="False"/>
      </Grid>
    </Border>
  </DockPanel>
</Window>
'@

function Show-AddPodcast {
    $w = New-XamlWindow $script:AddXaml $script:Window
    $w.Title = 'Add a podcast'
    $f = @{}
    foreach ($n in 'AdTerm', 'AdTermHint', 'AdSearch', 'AdClear', 'AdStatus', 'AdResults', 'AdEmpty', 'AdLink', 'AdAddLink', 'AdClearLink', 'AdClose', 'AdMessage') { $f[$n] = $w.FindName($n) }
    $rows = New-Object Collections.ObjectModel.ObservableCollection[object]
    $f.AdResults.ItemsSource = $rows
    $say = { param([string]$Text, [string]$Tone = 'Good') $f.AdMessage.Foreground = Get-Brush $Tone; $f.AdMessage.Text = $Text }
    $f.AdTerm.Add_TextChanged({
            $f.AdClear.IsEnabled = [bool]$f.AdTerm.Text
            $f.AdTermHint.Visibility = if ($f.AdTerm.Text) { 'Collapsed' } else { 'Visible' }
        })
    $f.AdClear.Add_Click({ $f.AdTerm.Clear(); [void]$f.AdTerm.Focus() })
    $f.AdLink.Add_TextChanged({ $has = [bool]$f.AdLink.Text.Trim(); $f.AdClearLink.IsEnabled = $has; $f.AdAddLink.IsEnabled = $has })
    $f.AdClearLink.Add_Click({ $f.AdLink.Clear(); [void]$f.AdLink.Focus() })
    # Enter in the link box adds the link, not a search.
    $f.AdLink.Add_GotKeyboardFocus({ $f.AdSearch.IsDefault = $false; $f.AdAddLink.IsDefault = $true })
    $f.AdTerm.Add_GotKeyboardFocus({ $f.AdAddLink.IsDefault = $false; $f.AdSearch.IsDefault = $true })

    $search = {
        $term = $f.AdTerm.Text.Trim()
        if (-not $term) { [void]$f.AdTerm.Focus(); return }
        if ($term -match '^(https?|itpc|pcast|feed)://') { $f.AdLink.Text = $term; $f.AdTerm.Clear(); & $say 'That looks like a feed link, so it went in the box below: click Add.' 'Soft'; return }
        $f.AdSearch.IsEnabled = $false
        $f.AdStatus.Foreground = Get-Brush 'Soft'
        $f.AdStatus.Text = "Searching for $term..."
        $script:SearchSeq++
        Start-BackgroundJob $script:SearchBlock @($term, $script:UserAgent) {
            param($r, $d)
            if ($d.Seq -ne $script:SearchSeq -or -not $d.Window.IsVisible) { return }   # a newer search, or the window has closed
            $ff = $d.Fields
            $ff.AdSearch.IsEnabled = $true
            $d.Rows.Clear()
            if (-not $r -or -not $r.Ok) {
                $ff.AdStatus.Foreground = Get-Brush 'Bad'
                $ff.AdStatus.Text = "The search didn't work: $(if ($r) { $r.Error } else { 'no answer' }). Is the PC online?"
                $ff.AdEmpty.Visibility = 'Visible'; $ff.AdEmpty.Text = 'Nothing to show.'
                return
            }
            foreach ($x in @($r.Results)) {
                if (-not $x) { continue }
                $row = New-Object PodcastCatcher.SearchRow
                $row.Title = $x.Title; $row.Author = $x.Author; $row.FeedUrl = $x.Feed; $row.ArtUrl = $x.Art; $row.BigArtUrl = $x.BigArt
                $bits = @()
                if ($x.Genre) { $bits += $x.Genre }
                if ([int]$x.Count -gt 0) { $bits += "$($x.Count) episodes" }
                if ($x.Latest) { try { $bits += 'latest ' + ([datetime]::Parse($x.Latest, $script:Inv)).ToString('d MMM yyyy') } catch { Write-Verbose 'date' } }
                if (-not $x.Feed) { $bits += "Apple doesn't share its feed, so it can't be added" }
                $row.Info = $bits -join "  $script:Dot  "
                if (-not $x.Feed) { $row.ButtonText = 'Not available'; $row.CanAdd = $false }
                elseif (Find-ShowByFeed $x.Feed) { $row.ButtonText = 'Subscribed'; $row.CanAdd = $false }
                else { $row.ButtonText = 'Subscribe'; $row.CanAdd = $true }
                if ($x.Art) {
                    try {
                        $img = New-Object Windows.Media.Imaging.BitmapImage
                        $img.BeginInit(); $img.UriSource = [Uri]$x.Art; $img.DecodePixelWidth = 128; $img.EndInit()
                        $row.Art = $img
                    } catch { Write-Verbose 'art' }
                }
                $d.Rows.Add($row)
            }
            $n = $d.Rows.Count
            $ff.AdStatus.Foreground = Get-Brush 'Soft'
            $ff.AdStatus.Text = if ($n) { "$n found for $($d.Term). Click Subscribe beside the one you want." } else { "Nothing found for $($d.Term). Try fewer or different words." }
            $ff.AdEmpty.Visibility = if ($n) { 'Collapsed' } else { 'Visible' }
            $ff.AdEmpty.Text = 'Nothing found.'
        } @{ Seq = $script:SearchSeq; Fields = $f; Rows = $rows; Term = $term; Window = $w }
    }
    $f.AdSearch.Add_Click({ Invoke-Safely $search })
    $f.AdResults.AddHandler([Windows.Controls.Button]::ClickEvent, [Windows.RoutedEventHandler] {
            param($s, $e)
            $b = $e.OriginalSource
            if (-not ($b -is [Windows.Controls.Button]) -or $b.Uid -ne 'Sub') { return }
            $row = $b.DataContext
            Invoke-Safely {
                switch (Add-Podcast $row.FeedUrl $row.Title $row.BigArtUrl) {
                    'ok' { $row.ButtonText = 'Subscribed'; $row.CanAdd = $false; & $say "Subscribed to $($row.Title). Its episodes are being read now." }
                    'have' { $row.ButtonText = 'Subscribed'; $row.CanAdd = $false; & $say "You already follow $($row.Title)." 'Soft' }
                    default { & $say "That podcast's feed link isn't a web address." 'Bad' }
                }
            }
        })
    $f.AdAddLink.Add_Click({
            Invoke-Safely {
                switch (Add-Podcast $f.AdLink.Text '' '') {
                    'ok' { & $say 'Added. Its episodes are being read now: it shows in your list in a moment.'; $f.AdLink.Clear() }
                    'have' { & $say 'You already follow that podcast.' 'Soft' }
                    default { & $say "That isn't a web address. A feed link starts with https:// (or http://)." 'Bad' }
                }
            }
        })
    $f.AdClose.Add_Click({ $w.Close() })
    $w.Add_ContentRendered({ [void]$f.AdTerm.Focus() })
    [void]$w.ShowDialog()
}

# ---------------------------------------------------------------------------
#  Settings: stays open after Save (house rule); Cancel becomes Close.
# ---------------------------------------------------------------------------
$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="660" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock Text="Where episodes are saved" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="StOpen" DockPanel.Dock="Right" Content="Open" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Show the folder in File Explorer"/>
      <Button x:Name="StBrowse" DockPanel.Dock="Right" Content="Browse" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Pick the folder"/>
      <Button x:Name="StClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box (back to the Podcasts folder in your Music folder)"/>
      <TextBox x:Name="StFolder" Height="32"/>
    </DockPanel>
    <TextBlock x:Name="StFolderInfo" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,6,0,0"/>
    <TextBlock Text="New episodes" Style="{StaticResource Section}"/>
    <CheckBox x:Name="StCheckStart" Content="Check all my podcasts for new episodes when the app starts"/>
    <CheckBox x:Name="StAutoDefault" Content="New subscriptions download their new episodes by themselves" Margin="0,10,0,0"/>
    <TextBlock Text="Each show has its own switch for this too, above its episodes. Only episodes that come out after you subscribe are downloaded, never a show's back catalogue." Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="28,4,0,0"/>
    <TextBlock Text="Look" Style="{StaticResource Section}"/>
    <StackPanel Orientation="Horizontal">
      <RadioButton x:Name="StLight" Content="Light" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StDark" Content="Dark" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StSystem" Content="The same as Windows" GroupName="Look" Margin="0,4,0,0"/>
    </StackPanel>
    <TextBlock Text="The look is used the next time the app starts." Foreground="{Soft}" FontSize="12" Margin="0,10,0,0"/>
    <DockPanel Margin="0,20,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="BtnCancel" Content="Cancel" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="StMessage" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-Settings {
    $w = New-XamlWindow $script:SettingsXaml $script:Window
    $w.Title = 'Settings'
    $f = @{}
    foreach ($n in 'StFolder', 'StFolderInfo', 'StOpen', 'StBrowse', 'StClear', 'StCheckStart', 'StAutoDefault', 'StLight', 'StDark', 'StSystem', 'StMessage', 'BtnSave', 'BtnCancel') { $f[$n] = $w.FindName($n) }
    $f.StFolder.Text = [string]$script:Settings.Folder
    $f.StCheckStart.IsChecked = [bool]$script:Settings.CheckOnStart
    $f.StAutoDefault.IsChecked = [bool]$script:Settings.AutoDefault
    switch ($script:Settings.Look) { 'Dark' { $f.StDark.IsChecked = $true } 'Light' { $f.StLight.IsChecked = $true } default { $f.StSystem.IsChecked = $true } }
    $say = { param([string]$Text, [string]$Tone = 'Good') $f.StMessage.Foreground = Get-Brush $Tone; $f.StMessage.Text = $Text }
    $info = {
        $t = $f.StFolder.Text.Trim()
        $f.StClear.IsEnabled = [bool]$f.StFolder.Text
        if (-not $t) { $f.StFolderInfo.Foreground = Get-Brush 'Soft'; $f.StFolderInfo.Text = "Empty, so episodes go in $(Get-DefaultFolder). Each show gets its own folder inside it."; return }
        $full = [Environment]::ExpandEnvironmentVariables($t)
        if (-not [IO.Path]::IsPathRooted($full)) { $f.StFolderInfo.Foreground = Get-Brush 'Bad'; $f.StFolderInfo.Text = 'Give the whole path, such as D:\Podcasts.'; return }
        if (Test-Path -LiteralPath $full -PathType Container) { $f.StFolderInfo.Foreground = Get-Brush 'Soft'; $f.StFolderInfo.Text = 'Each show gets its own folder inside it.' }
        else { $f.StFolderInfo.Foreground = Get-Brush 'Warn'; $f.StFolderInfo.Text = "That folder isn't there yet: it's made when the first episode downloads." }
    }
    & $info
    $f.StFolder.Add_TextChanged({ & $info; $f.StMessage.Text = '' })
    $f.StClear.Add_Click({ $f.StFolder.Clear(); [void]$f.StFolder.Focus() })
    $f.StBrowse.Add_Click({
            $dlg = New-Object HomeTools.FolderDialog
            $dlg.Description = 'Pick the folder for your podcast episodes'
            $cur = $f.StFolder.Text.Trim()
            $dlg.SelectedPath = if ($cur) { [Environment]::ExpandEnvironmentVariables($cur) } else { Get-DefaultFolder }
            if ($dlg.ShowDialog($w) -eq 'OK' -and $dlg.SelectedPath) { $f.StFolder.Text = $dlg.SelectedPath }
        })
    $f.StOpen.Add_Click({
            $t = $f.StFolder.Text.Trim()
            $p = if ($t) { [Environment]::ExpandEnvironmentVariables($t) } else { Get-DefaultFolder }
            if (Test-Path -LiteralPath $p -PathType Container) { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$p`"" }
            else { & $say "That folder isn't there yet." 'Warn' }
        })
    foreach ($c in $f.StCheckStart, $f.StAutoDefault, $f.StLight, $f.StDark, $f.StSystem) { $c.Add_Click({ $f.StMessage.Text = '' }) }
    $f.BtnCancel.Add_Click({ $w.Close() })
    $f.BtnSave.Add_Click({
            Invoke-Safely {
                $t = $f.StFolder.Text.Trim()
                if ($t -and -not [IO.Path]::IsPathRooted([Environment]::ExpandEnvironmentVariables($t))) { & $say 'The folder needs a whole path, such as D:\Podcasts.' 'Bad'; return }
                $oldRoot = Get-DownloadRoot
                $script:Settings.Folder = $t
                $script:Settings.CheckOnStart = [bool]$f.StCheckStart.IsChecked
                $script:Settings.AutoDefault = [bool]$f.StAutoDefault.IsChecked
                $script:Settings.Look = if ($f.StDark.IsChecked) { 'Dark' } elseif ($f.StLight.IsChecked) { 'Light' } else { 'System' }
                Save-AppSetting
                $msg = 'Saved.'
                if ((Get-DownloadRoot) -ne $oldRoot) { $msg += ' New downloads go to the new folder; ones you have already stay where they are.' }
                if ($script:Settings.Look -ne $script:StartLook) { $msg += ' The new look is used the next time the app starts.' }
                & $say $msg
                $f.BtnCancel.Content = 'Close'
                Update-ShowHeader
            }
        })
    [void]$w.ShowDialog()
}
#endregion FORMS

#region SCREEN
# ---------------------------------------------------------------------------
#  Main window: your shows, the episodes of the one picked, downloads and the player
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1500" Height="950" MinWidth="1100" MinHeight="700" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
    <Style x:Key="ShowItem" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="0,0,0,0" CornerRadius="8" Padding="8" Margin="0,0,0,3"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="EpItem" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="12,10,8,10"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
  </Window.Resources>
  <DockPanel x:Name="Root">
    <!-- Top: name and the main buttons -->
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnAdd" Style="{StaticResource Accent}" ToolTip="Search for a podcast, or paste its feed link">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE710;" FontFamily="Segoe MDL2 Assets" FontSize="12" VerticalAlignment="Center" Margin="0,1,8,0"/><TextBlock Text="Add a podcast"/></StackPanel>
          </Button>
          <Button x:Name="BtnCheck" ToolTip="Look at all your podcasts for new episodes">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE72C;" FontFamily="Segoe MDL2 Assets" FontSize="12" VerticalAlignment="Center" Margin="0,1,8,0"/><TextBlock Text="Check now"/></StackPanel>
          </Button>
          <Button x:Name="BtnImport" Content="Import OPML" ToolTip="Add the podcasts listed in an OPML file (from another podcast app)"/>
          <Button x:Name="BtnExport" Content="Export OPML" Margin="0" ToolTip="Save the podcasts you follow to an OPML file"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="36" Height="36" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Podcast Catcher" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Bottom: status and buttons -->
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,8">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnSettings" Content="Settings" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}" ToolTip="F1"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>

    <!-- The player -->
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,12,18,10">
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="360"/><ColumnDefinition Width="*"/><ColumnDefinition Width="300"/></Grid.ColumnDefinitions>
        <DockPanel VerticalAlignment="Center">
          <Grid Width="60" Height="60" Margin="0,0,12,0">
            <Border CornerRadius="6" Background="{Fill}"><TextBlock Text="&#xE720;" FontFamily="Segoe MDL2 Assets" FontSize="24" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
            <Border CornerRadius="6" x:Name="NowCover" Visibility="Collapsed"><Border.Background><ImageBrush x:Name="NowCoverBrush" Stretch="UniformToFill"/></Border.Background></Border>
          </Grid>
          <StackPanel VerticalAlignment="Center">
            <TextBlock x:Name="TxtNowTitle" Text="Nothing playing" FontWeight="SemiBold" FontSize="15" TextTrimming="CharacterEllipsis"/>
            <TextBlock x:Name="TxtNowShow" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis" Margin="0,2,0,0" Text="Pick an episode and press play"/>
          </StackPanel>
        </DockPanel>
        <StackPanel Grid.Column="1" Margin="16,0">
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
            <Button x:Name="BtnBack" Style="{StaticResource Round}" Width="58" FontFamily="Segoe UI" FontSize="13" FontWeight="SemiBold" Content="-15s" ToolTip="Back 15 seconds (Left arrow)"/>
            <Button x:Name="BtnPlay" Style="{StaticResource BigRound}" Content="&#xE768;" Margin="10,0" ToolTip="Play or pause (Space)"/>
            <Button x:Name="BtnFwd" Style="{StaticResource Round}" Width="58" FontFamily="Segoe UI" FontSize="13" FontWeight="SemiBold" Content="+30s" ToolTip="Forward 30 seconds (Right arrow)"/>
          </StackPanel>
          <DockPanel Margin="0,6,0,0">
            <TextBlock x:Name="TxtPos" DockPanel.Dock="Left" Width="64" Foreground="{Soft}" FontSize="12.5" VerticalAlignment="Center" Text="0:00"/>
            <TextBlock x:Name="TxtLeft" DockPanel.Dock="Right" Width="64" TextAlignment="Right" Foreground="{Soft}" FontSize="12.5" VerticalAlignment="Center" ToolTip="Time left"/>
            <Slider x:Name="SldSeek" Minimum="0" Maximum="1" Margin="8,0" ToolTip="Drag or click to move through the episode"/>
          </DockPanel>
        </StackPanel>
        <Grid Grid.Column="2" VerticalAlignment="Center">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
          <TextBlock Text="Speed" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <ComboBox x:Name="CmbSpeed" Grid.Column="1" Width="110" HorizontalAlignment="Left" ToolTip="How fast it plays. Voices keep their normal pitch.">
            <ComboBoxItem Content="0.75x" Tag="0.75"/><ComboBoxItem Content="0.9x" Tag="0.9"/><ComboBoxItem Content="1x" Tag="1"/><ComboBoxItem Content="1.1x" Tag="1.1"/>
            <ComboBoxItem Content="1.25x" Tag="1.25"/><ComboBoxItem Content="1.5x" Tag="1.5"/><ComboBoxItem Content="1.75x" Tag="1.75"/><ComboBoxItem Content="2x" Tag="2"/>
          </ComboBox>
          <TextBlock Grid.Row="1" Text="&#xE767;" FontFamily="Segoe MDL2 Assets" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,10,10,0" ToolTip="Volume"/>
          <Slider x:Name="SldVolume" Grid.Row="1" Grid.Column="1" Minimum="0" Maximum="1" Width="190" HorizontalAlignment="Left" Margin="0,10,0,0" ToolTip="Volume"/>
        </Grid>
      </Grid>
    </Border>

    <!-- Downloads -->
    <Border x:Name="BarDownloads" DockPanel.Dock="Bottom" Background="{Band}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,8" Visibility="Collapsed">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnDlPause" Content="Pause all" Style="{StaticResource Small}"/>
          <Button x:Name="BtnDlCancel" Content="Cancel all" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock DockPanel.Dock="Left" Text="&#xE896;" FontFamily="Segoe MDL2 Assets" FontSize="16" Foreground="{Accent}" VerticalAlignment="Center" Margin="0,0,12,0"/>
        <TextBlock x:Name="TxtDlCount" DockPanel.Dock="Right" Foreground="{Soft}" FontSize="12.5" VerticalAlignment="Center" Margin="12,0,16,0"/>
        <StackPanel VerticalAlignment="Center">
          <TextBlock x:Name="TxtDlTitle" TextTrimming="CharacterEllipsis" FontSize="13"/>
          <ProgressBar x:Name="PrgDownload" Margin="0,5,0,0" Height="5"/>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Shows and episodes -->
    <Grid Margin="16,12,16,12">
      <Grid.ColumnDefinitions><ColumnDefinition Width="400"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <Border Style="{StaticResource Card}">
        <DockPanel>
          <DockPanel DockPanel.Dock="Top" Margin="12,12,12,8">
            <Button x:Name="BtnClearSearch" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" IsEnabled="False" ToolTip="Empty the search box (Esc)"/>
            <Grid>
              <TextBox x:Name="TxtSearch" Height="32" ToolTip="Find a show by its name or who makes it, or an episode by its title"/>
              <StackPanel x:Name="TxtSearchHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
                <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
                <TextBlock Text="Find a show or episode" Foreground="{Soft}" VerticalAlignment="Center"/>
              </StackPanel>
            </Grid>
          </DockPanel>
          <Grid>
            <ListBox x:Name="LstShows" BorderThickness="0" Background="Transparent" Padding="6,0,4,8" ItemContainerStyle="{StaticResource ShowItem}"
                     ScrollViewer.HorizontalScrollBarVisibility="Disabled">
              <ListBox.ContextMenu>
                <ContextMenu>
                  <MenuItem x:Name="MnuShowCheck" Header="Check this show for new episodes"/>
                  <MenuItem x:Name="MnuShowSeen" Header="Mark all as seen"/>
                  <MenuItem x:Name="MnuShowFolder" Header="Open its folder"/>
                  <MenuItem x:Name="MnuShowLink" Header="Copy its feed link"/>
                  <Separator/>
                  <MenuItem x:Name="MnuShowRemove" Header="Unsubscribe..."/>
                </ContextMenu>
              </ListBox.ContextMenu>
              <ListBox.ItemTemplate><DataTemplate>
                <DockPanel>
                  <Grid DockPanel.Dock="Left" Width="56" Height="56" Margin="0,0,12,0">
                    <Border CornerRadius="6" Background="{Fill}" Visibility="{Binding PlaceholderVisibility}">
                      <TextBlock Text="{Binding Glyph}" FontFamily="{Binding GlyphFont}" FontSize="22" FontWeight="SemiBold" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                    </Border>
                    <Border CornerRadius="6" Visibility="{Binding CoverVisibility}"><Border.Background><ImageBrush ImageSource="{Binding Cover}" Stretch="UniformToFill"/></Border.Background></Border>
                  </Grid>
                  <StackPanel VerticalAlignment="Center">
                    <TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="{Binding Author}" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis" Margin="0,1,0,0"/>
                    <Grid Margin="0,4,0,0">
                      <Border Background="{Fill}" CornerRadius="9" Padding="8,1" HorizontalAlignment="Left" Visibility="{Binding NewVisibility}">
                        <TextBlock Text="{Binding NewText}" Foreground="{AccentInk}" FontSize="11.5" FontWeight="SemiBold"/>
                      </Border>
                      <TextBlock Text="{Binding Status}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Visibility="{Binding StatusVisibility}"/>
                    </Grid>
                  </StackPanel>
                </DockPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </Grid>
        </DockPanel>
      </Border>

      <Border Grid.Column="2" Style="{StaticResource Card}">
        <Grid>
          <DockPanel x:Name="PanelShow" Margin="18,16,10,8">
            <!-- The show -->
            <DockPanel DockPanel.Dock="Top" Margin="0,0,8,0">
              <Grid DockPanel.Dock="Left" Width="128" Height="128" Margin="0,0,18,0" VerticalAlignment="Top">
                <Border CornerRadius="8" Background="{Fill}"><TextBlock x:Name="HdGlyph" FontSize="44" FontWeight="SemiBold" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
                <Border CornerRadius="8" x:Name="HdCover" Visibility="Collapsed"><Border.Background><ImageBrush x:Name="HdCoverBrush" Stretch="UniformToFill"/></Border.Background></Border>
              </Grid>
              <StackPanel>
                <TextBlock x:Name="HdTitle" FontSize="21" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                <TextBlock x:Name="HdAuthor" Foreground="{Soft}" TextTrimming="CharacterEllipsis" Margin="0,1,0,0"/>
                <TextBlock x:Name="HdInfo" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,4,0,0"/>
                <TextBlock x:Name="HdDesc" FontSize="13" TextWrapping="Wrap" TextTrimming="CharacterEllipsis" MaxHeight="38" LineHeight="19" Margin="0,6,0,0"/>
                <WrapPanel x:Name="HdButtons" Margin="0,10,0,0">
                  <Button x:Name="BtnShowCheck" Content="Check this show" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Look for new episodes of this show now"/>
                  <Button x:Name="BtnShowSeen" Content="Mark all as seen" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Take the New badge off every episode here"/>
                  <Button x:Name="BtnShowFolder" Content="Open folder" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Show the folder its episodes are saved in"/>
                  <Button x:Name="BtnShowSite" Content="Website" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Open the podcast's website"/>
                  <Button x:Name="BtnShowRemove" Content="Unsubscribe" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Stop following this podcast"/>
                </WrapPanel>
              </StackPanel>
            </DockPanel>
            <!-- What to show and the show's own choices -->
            <Border DockPanel.Dock="Top" Background="{Band}" CornerRadius="8" Padding="12,8" Margin="0,8,8,8">
              <DockPanel>
                <StackPanel DockPanel.Dock="Left" Orientation="Horizontal">
                  <TextBlock Text="Show" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,0,8,0"/>
                  <ComboBox x:Name="CmbFilter" Width="170">
                    <ComboBoxItem Content="All episodes" Tag="All"/><ComboBoxItem Content="New" Tag="New"/><ComboBoxItem Content="Downloaded" Tag="Downloaded"/>
                    <ComboBoxItem Content="Not played yet" Tag="Unplayed"/><ComboBoxItem Content="Started" Tag="Started"/>
                  </ComboBox>
                  <Button x:Name="BtnDownloadNew" Content="Download all new" Style="{StaticResource Small}" Margin="10,0,0,0" ToolTip="Download every New episode in this list"/>
                </StackPanel>
                <StackPanel x:Name="PanelShowOptions" Orientation="Horizontal" HorizontalAlignment="Right">
                  <CheckBox x:Name="ChkAuto" Content="Download new episodes by itself" VerticalAlignment="Center" Margin="0,0,18,0" ToolTip="When a check finds a new episode of this show, download it"/>
                  <TextBlock Text="Keep" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,0,8,0"/>
                  <ComboBox x:Name="CmbKeep" Width="170" ToolTip="Older downloads of this show go to the Recycle Bin">
                    <ComboBoxItem Content="All downloads" Tag="0"/><ComboBoxItem Content="The newest 1" Tag="1"/><ComboBoxItem Content="The newest 3" Tag="3"/>
                    <ComboBoxItem Content="The newest 5" Tag="5"/><ComboBoxItem Content="The newest 10" Tag="10"/><ComboBoxItem Content="The newest 20" Tag="20"/><ComboBoxItem Content="The newest 50" Tag="50"/>
                  </ComboBox>
                </StackPanel>
              </DockPanel>
            </Border>
            <Button x:Name="BtnMore" DockPanel.Dock="Bottom" Style="{StaticResource Small}" HorizontalAlignment="Center" Margin="0,8,0,4" Visibility="Collapsed"/>
            <Grid>
              <ListBox x:Name="LstEpisodes" BorderThickness="0" Background="Transparent" ItemContainerStyle="{StaticResource EpItem}"
                       ScrollViewer.HorizontalScrollBarVisibility="Disabled" VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.ScrollUnit="Pixel" Margin="0,0,0,0">
                <ListBox.ContextMenu>
                  <ContextMenu>
                    <MenuItem x:Name="MnuPlay" Header="Play"/>
                    <MenuItem x:Name="MnuDownload" Header="Download"/>
                    <MenuItem x:Name="MnuPause" Header="Pause the download"/>
                    <MenuItem x:Name="MnuCancel" Header="Cancel the download"/>
                    <Separator/>
                    <MenuItem x:Name="MnuPlayed" Header="Mark played"/>
                    <MenuItem x:Name="MnuSeen" Header="Mark as not new"/>
                    <MenuItem x:Name="MnuFolder" Header="Show the file in its folder"/>
                    <MenuItem x:Name="MnuCopy" Header="Copy the episode's link"/>
                    <Separator/>
                    <MenuItem x:Name="MnuDelete" Header="Move the downloaded file to the Recycle Bin..."/>
                  </ContextMenu>
                </ListBox.ContextMenu>
                <ListBox.ItemTemplate><DataTemplate>
                  <DockPanel ToolTip="{Binding Tip}" ToolTipService.ShowDuration="60000" ToolTipService.InitialShowDelay="700">
                    <Button DockPanel.Dock="Left" Uid="Play" Style="{StaticResource Round}" Width="38" Height="38" Margin="0,0,10,0" Content="{Binding PlayGlyph}" ToolTip="Play (from where you stopped)" VerticalAlignment="Center"/>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center" Margin="10,0,0,0">
                      <StackPanel Orientation="Horizontal" Visibility="{Binding DownloadedVisibility}" VerticalAlignment="Center" Margin="0,0,6,0">
                        <TextBlock Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Good}" VerticalAlignment="Center" Margin="0,1,6,0"/>
                        <TextBlock Text="Downloaded" Foreground="{Good}" FontSize="12.5" VerticalAlignment="Center"/>
                      </StackPanel>
                      <Button Uid="Act" Content="{Binding ActionText}" Visibility="{Binding ActionVisibility}" Style="{StaticResource Small}" MinWidth="96" Margin="0"/>
                    </StackPanel>
                    <StackPanel VerticalAlignment="Center">
                      <DockPanel>
                        <Border DockPanel.Dock="Left" Background="{Fill}" CornerRadius="8" Padding="7,0,7,1" Margin="0,0,8,0" VerticalAlignment="Center" Visibility="{Binding NewVisibility}">
                          <TextBlock Text="New" Foreground="{AccentInk}" FontSize="11" FontWeight="SemiBold"/>
                        </Border>
                        <TextBlock DockPanel.Dock="Left" Text="&#xE995;" FontFamily="Segoe MDL2 Assets" FontSize="13" Foreground="{Accent}" VerticalAlignment="Center" Margin="0,0,8,0" Visibility="{Binding PlayingVisibility}" ToolTip="Playing now"/>
                        <TextBlock Text="{Binding Title}" FontWeight="{Binding Weight}" Opacity="{Binding TitleOpacity}" TextTrimming="CharacterEllipsis" FontSize="14.5"/>
                      </DockPanel>
                      <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/>
                      <TextBlock Text="{Binding State}" Foreground="{Accent}" FontSize="12.5" TextTrimming="CharacterEllipsis" Margin="0,2,0,0" Visibility="{Binding StateVisibility}"/>
                      <ProgressBar Value="{Binding Progress}" Margin="0,5,0,0" Height="5" MaxWidth="420" HorizontalAlignment="Stretch" Visibility="{Binding ProgressVisibility}"/>
                    </StackPanel>
                  </DockPanel>
                </DataTemplate></ListBox.ItemTemplate>
              </ListBox>
              <StackPanel x:Name="PanelNoEpisodes" VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="460" Visibility="Collapsed">
                <TextBlock x:Name="TxtNoEpisodes" TextWrapping="Wrap" TextAlignment="Center" Foreground="{Soft}" FontSize="15" LineHeight="22"/>
              </StackPanel>
            </Grid>
          </DockPanel>
          <StackPanel x:Name="PanelWelcome" VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="520" Visibility="Collapsed">
            <Image x:Name="ImgWelcome" Width="96" Height="96" Margin="0,0,0,16" RenderOptions.BitmapScalingMode="HighQuality"/>
            <TextBlock Text="Welcome to Podcast Catcher" FontSize="22" FontWeight="SemiBold" HorizontalAlignment="Center"/>
            <TextBlock TextWrapping="Wrap" TextAlignment="Center" Foreground="{Soft}" FontSize="14.5" LineHeight="22" Margin="0,10,0,0"
                       Text="Search for a podcast by its name, or paste its RSS feed link, and subscribe. New episodes are found for you, downloaded when you ask (or by themselves), and played with a player that remembers where you stopped."/>
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,18,0,0">
              <Button x:Name="BtnWelcomeAdd" Content="Add a podcast" Style="{StaticResource Accent}"/>
              <Button x:Name="BtnWelcomeImport" Content="Import OPML" Margin="0"/>
            </StackPanel>
          </StackPanel>
        </Grid>
      </Border>
    </Grid>
  </DockPanel>
</Window>
'@

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.Foreground = Get-Brush $Tone
    $ui.TxtStatus.ToolTip = $Text
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

function Get-Glyph([string]$Title) {
    $t = ([string]$Title -replace '^(the|a|an)\s+', '').Trim()
    $m = [regex]::Match($t, '[\p{L}\p{N}]')
    if ($m.Success) { return $m.Value.ToUpperInvariant() }
    return '?'
}

function Get-SortKey([string]$Title) { return ([string]$Title -replace '^(the|a|an)\s+', '').ToLowerInvariant() }

function New-ShowRowFor($Show) {
    $row = New-Object PodcastCatcher.ShowRow
    $row.Id = $Show.Id; $row.Data = $Show
    $script:ShowRowById[$Show.Id] = $row
    Update-ShowRow $Show
    if ($script:CoverImage.ContainsKey($Show.Id)) { $row.Cover = $script:CoverImage[$Show.Id] }
    return $row
}

function Update-ShowRow($Show) {
    $row = $script:ShowRowById[$Show.Id]
    if (-not $row) { return }
    $row.Title = $Show.Title
    $row.SortKey = Get-SortKey $Show.Title
    $row.Author = $Show.Author
    $row.Glyph = Get-Glyph $Show.Title
    $n = Get-NewCount $Show
    if ($script:Checking.ContainsKey($Show.Id)) { $row.NewText = ''; $row.Status = $(if ($Show.Episodes.Count) { 'Checking for new episodes...' } else { 'Reading its episodes...' }) }
    elseif ($n) { $row.NewText = "$n new" }
    elseif ($Show.Error) { $row.NewText = ''; $row.Status = "Couldn't check it: $($Show.Error)" }
    else { $row.NewText = ''; $row.Status = 'Up to date' }
}

function Set-ShowCover($Show) {
    $img = $script:CoverImage[$Show.Id]
    $row = $script:ShowRowById[$Show.Id]
    if ($row) { $row.Cover = $img }
    if ($script:View -eq $Show.Id) { Update-ShowHeader }
    if ($script:Now.Show -eq $Show) { Update-PlayerUi }
}

function Update-NewRow {
    <# The "New episodes" row at the top of the list. #>
    $row = $script:NewRow
    $n = 0
    foreach ($s in $script:Shows) { $n += Get-NewCount $s }
    $row.Title = 'New episodes'
    $row.Author = 'From all your podcasts'
    if ($n) { $row.NewText = "$n new" } else { $row.NewText = ''; $row.Status = 'Nothing new' }
}

function Update-NewCount($Show) {
    <# After an episode's New badge changes: the show's row, New episodes, the summary and the header. #>
    if ($Show) { Update-ShowRow $Show }
    Update-NewRow
    Update-Summary
    if ($script:View -eq '*new' -or ($Show -and $script:View -eq $Show.Id)) { Update-ShowHeader }
    # Download all new only while the list still has a New episode that isn't downloaded.
    $ui = $script:UI
    if ($ui -and $ui.LstEpisodes.ItemsSource) {
        $left = @($ui.LstEpisodes.ItemsSource | Where-Object { $_.Data.New -and -not $_.Data.File }).Count
        $ui.BtnDownloadNew.Visibility = if ($left) { 'Visible' } else { 'Collapsed' }
    }
}

function Update-Summary {
    $ui = $script:UI
    if (-not $ui) { return }
    $shows = $script:Shows.Count
    $new = 0; $down = 0
    foreach ($s in $script:Shows) { foreach ($e in $s.Episodes) { if ($e.New) { $new++ }; if ($e.File) { $down++ } } }
    $bits = @("$shows $(if ($shows -eq 1) { 'podcast' } else { 'podcasts' })")
    $bits += "$new new $(if ($new -eq 1) { 'episode' } else { 'episodes' })"
    $bits += "$down downloaded"
    $ui.TxtSummary.Text = $bits -join "  $script:Dot  "
}

function Update-ShowList {
    <# The list on the left: New episodes first, then your shows A to Z, filtered by the search box. #>
    $ui = $script:UI
    $find = $ui.TxtSearch.Text.Trim()
    $script:ShowListLoading = $true
    try {
        $script:ShowRows.Clear()
        $script:ShowRows.Add($script:NewRow)
        foreach ($row in @($script:ShowRowById.Values | Sort-Object SortKey)) {
            $s = $row.Data
            if ($find) {
                $hit = ($s.Title -like "*$find*") -or ($s.Author -like "*$find*")
                if (-not $hit) { foreach ($e in $s.Episodes) { if ($e.Title -like "*$find*") { $hit = $true; break } } }
                if (-not $hit) { continue }
            }
            $script:ShowRows.Add($row)
        }
        $sel = if ($script:View -eq '*new') { $script:NewRow } elseif ($script:View) { $script:ShowRowById[$script:View] } else { $null }
        $ui.LstShows.SelectedItem = if ($sel -and $script:ShowRows.Contains($sel)) { $sel } else { $null }
    } finally { $script:ShowListLoading = $false }
    $ui.PanelWelcome.Visibility = if ($script:Shows.Count) { 'Collapsed' } else { 'Visible' }
    $ui.PanelShow.Visibility = if ($script:Shows.Count) { 'Visible' } else { 'Collapsed' }
}

function Select-Show([string]$Id) {
    $script:View = $Id
    $script:EpLimit = 200
    $script:Settings.LastShow = $Id
    Update-ShowList
    Update-ShowHeader
    Update-EpisodeList
}

function Update-ShowHeader {
    <# The top of the right-hand side: the show's picture, name, details and buttons. #>
    $ui = $script:UI
    if (-not $ui) { return }
    $script:Loading = $true
    try {
        if ($script:View -eq '*new' -or -not $script:View) {
            $n = 0; foreach ($s in $script:Shows) { $n += Get-NewCount $s }
            $ui.HdTitle.Text = 'New episodes'
            $ui.HdAuthor.Text = 'The episodes marked New, from all your podcasts, newest first'
            $ui.HdInfo.Text = "$n new $(if ($n -eq 1) { 'episode' } else { 'episodes' })  $script:Dot  $($script:Shows.Count) $(if ($script:Shows.Count -eq 1) { 'podcast' } else { 'podcasts' })"
            $ui.HdDesc.Text = 'Play one and it stops being New. Mark all as seen clears the list.'
            $ui.HdGlyph.Text = [string][char]0xE735; $ui.HdGlyph.FontFamily = 'Segoe MDL2 Assets'
            $ui.HdCover.Visibility = 'Collapsed'
            foreach ($b in $ui.BtnShowCheck, $ui.BtnShowFolder, $ui.BtnShowSite, $ui.BtnShowRemove) { $b.Visibility = 'Collapsed' }
            $ui.BtnShowSeen.Visibility = 'Visible'
            $ui.PanelShowOptions.Visibility = 'Collapsed'
            return
        }
        $s = $script:ShowById[$script:View]
        if (-not $s) { return }
        $ui.HdTitle.Text = $s.Title
        $ui.HdAuthor.Text = $s.Author
        $down = @($s.Episodes | Where-Object { $_.File }).Count
        $bits = @("$($s.Episodes.Count) episodes")
        if ($down) { $bits += "$down downloaded" }
        $new = Get-NewCount $s
        if ($new) { $bits += "$new new" }
        if ($s.Checked) { try { $bits += 'checked ' + (Format-When ([datetime]::Parse($s.Checked, $script:Inv, [Globalization.DateTimeStyles]::RoundtripKind)).ToLocalTime()) } catch { Write-Verbose 'date' } }
        if ($s.Error) { $bits += "couldn't check it last time: $($s.Error)" }
        $ui.HdInfo.Text = $bits -join "  $script:Dot  "
        $ui.HdDesc.Text = ($s.Desc -replace '\s+', ' ')
        $ui.HdDesc.ToolTip = if ($s.Desc) { $s.Desc } else { $null }
        $ui.HdGlyph.Text = Get-Glyph $s.Title; $ui.HdGlyph.FontFamily = 'Segoe UI'
        $img = $script:CoverImage[$s.Id]
        if ($img) { $ui.HdCoverBrush.ImageSource = $img; $ui.HdCover.Visibility = 'Visible' } else { $ui.HdCover.Visibility = 'Collapsed' }
        foreach ($b in $ui.BtnShowCheck, $ui.BtnShowSeen, $ui.BtnShowFolder, $ui.BtnShowRemove) { $b.Visibility = 'Visible' }
        $ui.BtnShowSite.Visibility = if ($s.Link -match '^https?://') { 'Visible' } else { 'Collapsed' }
        $ui.BtnShowCheck.IsEnabled = -not $script:Checking.ContainsKey($s.Id)
        $ui.PanelShowOptions.Visibility = 'Visible'
        $ui.ChkAuto.IsChecked = [bool]$s.Auto
        $ui.CmbKeep.SelectedIndex = 0
        for ($i = 0; $i -lt $ui.CmbKeep.Items.Count; $i++) { if ([int]$ui.CmbKeep.Items[$i].Tag -eq [int]$s.Keep) { $ui.CmbKeep.SelectedIndex = $i } }
    } finally { $script:Loading = $false }
}

function Format-When([datetime]$When) {
    $today = (Get-Date).Date
    if ($When.Date -eq $today) { return 'today ' + $When.ToString('HH:mm') }
    if ($When.Date -eq $today.AddDays(-1)) { return 'yesterday ' + $When.ToString('HH:mm') }
    return $When.ToString('d MMM yyyy HH:mm')
}

function Test-EpisodeShown($Ep, [string]$Filter, [string]$Find) {
    if ($Find -and -not ($Ep.Title -like "*$Find*")) { return $false }
    switch ($Filter) {
        'New' { return [bool]$Ep.New }
        'Downloaded' { return [bool]$Ep.File }
        'Unplayed' { return -not $Ep.Played }
        'Started' { return (-not $Ep.Played) -and [double]$Ep.Pos -gt 0 }
    }
    return $true
}

function Update-EpisodeList {
    <# The episodes on the right, for the show picked (or New episodes), the Show box and the search. -Keep holds the scroll place. #>
    param([switch]$Keep)
    $ui = $script:UI
    $find = $ui.TxtSearch.Text.Trim()
    $filter = $script:Settings.Filter
    $pairs = New-Object Collections.ArrayList
    if ($script:View -eq '*new' -or -not $script:View) {
        foreach ($s in $script:Shows) { foreach ($e in $s.Episodes) { if ($e.New -and (Test-EpisodeShown $e $filter $find)) { [void]$pairs.Add(@($s, $e)) } } }
        $sorted = @($pairs | Sort-Object -Property @{ Expression = { [string]$_[1].Date }; Descending = $true })
    } else {
        $s = $script:ShowById[$script:View]
        if ($s) { foreach ($e in $s.Episodes) { if (Test-EpisodeShown $e $filter $find) { [void]$pairs.Add(@($s, $e)) } } }
        $sorted = @($pairs)
    }
    $selKey = if ($ui.LstEpisodes.SelectedItem) { $ui.LstEpisodes.SelectedItem.Key } else { '' }
    $sv = $null
    if ($Keep) { $sv = Get-ScrollViewer $ui.LstEpisodes; $offset = if ($sv) { $sv.VerticalOffset } else { 0 } }
    $script:EpRowByKey = @{}
    $rows = New-Object Collections.ObjectModel.ObservableCollection[object]
    $count = 0
    foreach ($p in $sorted) {
        if ($count -ge $script:EpLimit) { break }
        $row = New-Object PodcastCatcher.EpisodeRow
        $row.Show = $p[0]; $row.Data = $p[1]; $row.Key = Get-EpisodeKey $p[0] $p[1]
        Update-EpisodeRow $row
        $rows.Add($row)
        $script:EpRowByKey[$row.Key] = $row
        $count++
    }
    $ui.LstEpisodes.ItemsSource = $rows
    if ($selKey -and $script:EpRowByKey[$selKey]) { $ui.LstEpisodes.SelectedItem = $script:EpRowByKey[$selKey] }
    if ($Keep -and $sv) { $ui.LstEpisodes.UpdateLayout(); $sv.ScrollToVerticalOffset($offset) }
    $more = $sorted.Count - $count
    if ($more -gt 0) { $ui.BtnMore.Content = "Show $([Math]::Min(200, $more)) more ($more not shown)"; $ui.BtnMore.Visibility = 'Visible' } else { $ui.BtnMore.Visibility = 'Collapsed' }
    $newHere = @($sorted | Where-Object { $_[1].New -and -not ($_[1].File) }).Count
    $ui.BtnDownloadNew.Visibility = if ($newHere) { 'Visible' } else { 'Collapsed' }
    if ($rows.Count) { $ui.PanelNoEpisodes.Visibility = 'Collapsed' }
    else {
        $ui.PanelNoEpisodes.Visibility = 'Visible'
        $ui.TxtNoEpisodes.Text = if ($find) { "No episodes here match `"$find`"." }
        elseif ($script:View -eq '*new' -or -not $script:View) { 'Nothing new. Check now looks for new episodes of all your podcasts.' }
        elseif ($script:Checking.ContainsKey($script:View) -and -not $script:ShowById[$script:View].Episodes.Count) { 'Reading its episodes...' }
        elseif ($filter -ne 'All') { 'No episodes of this kind. Pick All episodes in the Show box.' }
        else { 'This podcast has no episodes yet.' }
    }
}

function Get-ScrollViewer($Element) {
    $o = $Element
    while ($o -and -not ($o -is [Windows.Controls.ScrollViewer])) {
        if ([Windows.Media.VisualTreeHelper]::GetChildrenCount($o) -lt 1) { return $null }
        $o = [Windows.Media.VisualTreeHelper]::GetChild($o, 0)
    }
    return $o
}

function Update-EpisodeRow($Row) {
    $e = $Row.Data; $s = $Row.Show
    $bits = @()
    if ($script:View -eq '*new') { $bits += $s.Title }
    $dt = Get-EpisodeDate $e
    if ($dt) { $bits += $dt.ToString('d MMM yyyy') }
    if ([double]$e.Dur -gt 0) { $bits += Format-Length $e.Dur }
    $playingThis = $script:Now.Ep -eq $e
    if ($e.Played) { $bits += 'Played' }
    elseif ([double]$e.Pos -gt 0 -and [double]$e.Dur -gt 0 -and -not $playingThis) { $bits += "$(Format-Length ([double]$e.Dur - [double]$e.Pos)) left" }
    elseif ([double]$e.Pos -gt 0 -and -not $playingThis) { $bits += "started ($(Format-Clock $e.Pos) in)" }
    $Row.Title = $e.Title
    $Row.Info = $bits -join "  $script:Dot  "
    $Row.IsNew = [bool]$e.New
    $Row.Played = [bool]$e.Played
    $Row.Playing = $playingThis
    $Row.PlayerPaused = -not ($playingThis -and ($script:Now.Playing -or $script:Now.Opening))
    $tip = $e.Title
    if ($e.Desc) { $tip += "`n`n" + $e.Desc }
    $Row.Tip = $tip
    $d = Get-Download $Row.Key
    $hasFile = [bool]($e.File) -and -not $d
    $Row.HasFile = $hasFile
    $Row.Downloaded = $hasFile
    if ($d) {
        $done = 0.0; $total = -1.0
        if ($d.Sync) { $done = [double]$d.Sync.Done; $total = [double]$d.Sync.Total }
        $pct = if ($total -gt 0) { [Math]::Min(100, 100 * $done / $total) } else { 0 }
        switch ($d.State) {
            'Queued' { $Row.State = 'Waiting to download'; $Row.ActionText = 'Cancel'; $Row.ShowProgress = $false }
            'Running' {
                $Row.State = if ($d.Sync.Pause) { 'Pausing...' } elseif ($total -gt 0) { 'Downloading {0:0}%  ({1} of {2})' -f $pct, (Format-Size $done), (Format-Size $total) } elseif ($done -gt 0) { "Downloading ($(Format-Size $done))" } else { 'Starting the download...' }
                $Row.ActionText = 'Pause'; $Row.ShowProgress = $true; $Row.Progress = $pct
            }
            'Paused' { $Row.State = if ($total -gt 0) { 'Download paused at {0:0}%' -f $pct } else { 'Download paused' }; $Row.ActionText = 'Resume'; $Row.ShowProgress = $total -gt 0; $Row.Progress = $pct }
            'Failed' { $Row.State = "Download didn't work: $($d.Error)"; $Row.ActionText = 'Try again'; $Row.ShowProgress = $false }
        }
    } else {
        $Row.State = if ($playingThis -and $script:Now.Stream) { 'Playing from the internet' } else { '' }
        $Row.ShowProgress = $false
        $Row.ActionText = if ($hasFile -or -not $e.Url) { '' } else { 'Download' }
    }
}

function Update-EpisodeRowFor($Show, $Ep) {
    if (-not $Show -or -not $Ep -or -not $script:EpRowByKey) { return }
    $row = $script:EpRowByKey[(Get-EpisodeKey $Show $Ep)]
    if ($row) { Update-EpisodeRow $row }
}

function Update-PlayerUi {
    $ui = $script:UI
    if (-not $ui) { return }
    $n = $script:Now
    if (-not $n.Ep) {
        $ui.TxtNowTitle.Text = 'Nothing playing'; $ui.TxtNowShow.Text = 'Pick an episode and press play'
        $ui.NowCover.Visibility = 'Collapsed'
        $ui.BtnPlay.Content = [string][char]0xE768
        $ui.TxtPos.Text = '0:00'; $ui.TxtLeft.Text = ''
        $script:SettingSlider = $true; $ui.SldSeek.Value = 0; $script:SettingSlider = $false
        foreach ($b in $ui.BtnBack, $ui.BtnFwd) { $b.IsEnabled = $false }
        return
    }
    foreach ($b in $ui.BtnBack, $ui.BtnFwd) { $b.IsEnabled = -not $n.Opening }
    $ui.TxtNowTitle.Text = $n.Ep.Title
    $ui.TxtNowTitle.ToolTip = $n.Ep.Title
    $ui.TxtNowShow.Text = if ($n.Opening) { "$($n.Show.Title)  $script:Dot  opening..." } elseif ($n.Stream) { "$($n.Show.Title)  $script:Dot  from the internet" } else { $n.Show.Title }
    $img = $script:CoverImage[$n.Show.Id]
    if ($img) { $ui.NowCoverBrush.ImageSource = $img; $ui.NowCover.Visibility = 'Visible' } else { $ui.NowCover.Visibility = 'Collapsed' }
    $ui.BtnPlay.Content = if ($n.Playing) { [string][char]0xE769 } else { [string][char]0xE768 }
    $len = Get-PlayLength
    $pos = Get-PlayPos
    if (-not $script:Dragging) {
        $script:SettingSlider = $true
        $ui.SldSeek.Maximum = [Math]::Max(1, $len)
        $ui.SldSeek.Value = [Math]::Min($pos, $ui.SldSeek.Maximum)
        $script:SettingSlider = $false
        $ui.TxtPos.Text = Format-Clock $pos
    }
    $ui.TxtLeft.Text = if ($len -gt 0) { '-' + (Format-Clock ([Math]::Max(0, $len - $pos))) } else { '' }
}

function Invoke-Tick {
    <# Every 300 ms: background answers, downloads, the player bar, and saving. #>
    Update-Jobs
    Update-DownloadJob
    $n = $script:Now
    if ($n.Ep) { Update-PlayerUi }
    $script:TickCount++
    if ($n.Playing -and $script:TickCount % 33 -eq 0) { Save-NowPlaying }   # about every 10 seconds
    if ($script:Dirty -and ((Get-Date) - $script:LastSave).TotalSeconds -ge 10) { Save-Show }
}

function Get-RowFromSource($Source) {
    $o = $Source
    while ($o -and -not ($o -is [Windows.Controls.ListBoxItem])) {
        if ($o -is [Windows.Media.Visual] -or $o -is [Windows.Media.Media3D.Visual3D]) { $o = [Windows.Media.VisualTreeHelper]::GetParent($o) } else { $o = $o.Parent }
    }
    return $o
}

function Invoke-EpisodeAction($Row) {
    <# The button on an episode: Download, Pause, Resume, Try again or Cancel. #>
    $d = Get-Download $Row.Key
    if ($d) {
        switch ($d.State) {
            'Queued' { Stop-Download $d; Set-Status "Cancelled the download of $($Row.Data.Title)." }
            'Running' { Suspend-Download $d; Set-Status "Paused the download of $($Row.Data.Title)." }
            default { Resume-Download $d }
        }
    } else {
        Add-Download $Row.Show $Row.Data
        Set-Status "Downloading $($Row.Data.Title)..."
    }
    Update-EpisodeRow $Row
}

function Set-AllSeen {
    $shows = if ($script:View -eq '*new' -or -not $script:View) { @($script:Shows) } else { @($script:ShowById[$script:View]) }
    $n = 0
    foreach ($s in $shows) { if (-not $s) { continue }; foreach ($e in $s.Episodes) { if ($e.New) { $e.New = $false; $n++ } }; Update-ShowRow $s }
    Set-Dirty
    Update-NewRow; Update-Summary; Update-ShowHeader; Update-EpisodeList -Keep
    Set-Status $(if ($n) { "Took the New badge off $n $(if ($n -eq 1) { 'episode' } else { 'episodes' })." } else { 'There was nothing new.' })
}

function Open-ShowFolder($Show) {
    $dir = Join-Path (Get-DownloadRoot) (Get-SafeName $Show.Title 80)
    $file = @($Show.Episodes | Where-Object { $_.File -and (Test-Path -LiteralPath $_.File) } | Select-Object -First 1)
    if ($file.Count) { $dir = Split-Path -Parent $file[0].File }
    if (Test-Path -LiteralPath $dir) { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$dir`"" }
    else { Set-Status "Nothing has been downloaded from $($Show.Title) yet, so its folder isn't there." }
}
#endregion SCREEN


# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"   # name and version, so the title bar always shows which build is running
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, 1500)
    $window.Height = [Math]::Min($area.Height, 950)
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge $window.MinWidth -and $ht -ge $window.MinHeight -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    if ($script:AppIcon) { $window.Icon = $script:AppIcon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnAdd', 'BtnCheck', 'BtnImport', 'BtnExport', 'BtnSettings', 'BtnHelp', 'BtnAbout', 'TxtStatus',
                   'NowCover', 'NowCoverBrush', 'TxtNowTitle', 'TxtNowShow', 'BtnBack', 'BtnPlay', 'BtnFwd', 'TxtPos', 'TxtLeft', 'SldSeek', 'CmbSpeed', 'SldVolume',
                   'BarDownloads', 'BtnDlPause', 'BtnDlCancel', 'TxtDlCount', 'TxtDlTitle', 'PrgDownload',
                   'BtnClearSearch', 'TxtSearch', 'TxtSearchHint', 'LstShows', 'MnuShowCheck', 'MnuShowSeen', 'MnuShowFolder', 'MnuShowLink', 'MnuShowRemove',
                   'PanelShow', 'HdGlyph', 'HdCover', 'HdCoverBrush', 'HdTitle', 'HdAuthor', 'HdInfo', 'HdDesc', 'HdButtons',
                   'BtnShowCheck', 'BtnShowSeen', 'BtnShowFolder', 'BtnShowSite', 'BtnShowRemove', 'CmbFilter', 'BtnDownloadNew', 'PanelShowOptions', 'ChkAuto', 'CmbKeep',
                   'BtnMore', 'LstEpisodes', 'MnuPlay', 'MnuDownload', 'MnuPause', 'MnuCancel', 'MnuPlayed', 'MnuSeen', 'MnuFolder', 'MnuCopy', 'MnuDelete',
                   'PanelNoEpisodes', 'TxtNoEpisodes', 'PanelWelcome', 'ImgWelcome', 'BtnWelcomeAdd', 'BtnWelcomeImport') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $logo = Get-AssetImage 'Podcast-Catcher.png'
    $ui.ImgLogo.Source = $logo; $ui.ImgWelcome.Source = $logo

    # What's kept between runs.
    $script:Shows = Import-Show
    $script:ShowById = @{}
    foreach ($s in $script:Shows) { $script:ShowById[$s.Id] = $s }
    $script:ShowRowById = @{}
    $script:CoverImage = @{}
    $script:CoverLoading = @{}
    $script:Checking = @{}
    $script:CheckRun = $null
    $script:EpRowByKey = @{}
    $script:EpLimit = 200
    $script:SearchSeq = 0
    $script:TickCount = 0
    $script:Dirty = $false
    $script:LastSave = Get-Date
    $script:ShowRows = New-Object Collections.ObjectModel.ObservableCollection[object]
    $ui.LstShows.ItemsSource = $script:ShowRows
    $script:NewRow = New-Object PodcastCatcher.ShowRow
    $script:NewRow.Id = '*new'; $script:NewRow.Glyph = [string][char]0xE735; $script:NewRow.GlyphFont = 'Segoe MDL2 Assets'
    foreach ($s in $script:Shows) {
        $p = Get-CoverPath $s
        if (Test-Path -LiteralPath $p) { $script:CoverImage[$s.Id] = Get-CoverImage $p }
        [void](New-ShowRowFor $s)
    }
    Update-NewRow
    $start = [string]$script:Settings.LastShow
    $script:View = if ($start -and ($start -eq '*new' -or $script:ShowById.ContainsKey($start))) { $start } else { '*new' }

    # Speed, volume and the Show box from last time.
    $script:Loading = $true
    $ui.CmbSpeed.SelectedIndex = 2
    for ($i = 0; $i -lt $ui.CmbSpeed.Items.Count; $i++) { if ([Math]::Abs([double]::Parse([string]$ui.CmbSpeed.Items[$i].Tag, $script:Inv) - [double]$script:Settings.Speed) -lt 0.01) { $ui.CmbSpeed.SelectedIndex = $i } }
    $ui.SldVolume.Value = [double]$script:Settings.Volume
    $script:Player.Volume = [double]$script:Settings.Volume
    for ($i = 0; $i -lt $ui.CmbFilter.Items.Count; $i++) { if ($ui.CmbFilter.Items[$i].Tag -eq $script:Settings.Filter) { $ui.CmbFilter.SelectedIndex = $i } }
    $script:Loading = $false

    # The player's own events.
    $script:Player.Add_MediaOpened({
            Invoke-Safely {
                $n = $script:Now
                if (-not $n.Opening -or -not $n.Ep) { return }
                $n.Opening = $false
                $p = $script:Player
                if ($p.NaturalDuration.HasTimeSpan -and $p.NaturalDuration.TimeSpan.TotalSeconds -gt 0) {
                    $d = $p.NaturalDuration.TimeSpan.TotalSeconds
                    if ([Math]::Abs($d - [double]$n.Ep.Dur) -gt 2) { $n.Ep.Dur = [Math]::Round($d, 1); Set-Dirty }
                }
                $p.Position = [TimeSpan]::FromSeconds($n.PendingPos)
                $p.Play()
                $p.SpeedRatio = [double]$script:Settings.Speed
                $n.Playing = $true
                Update-EpisodeRowFor $n.Show $n.Ep
                Update-PlayerUi
            }
        })
    $script:Player.Add_MediaFailed({
            param($s, $e)
            $n = $script:Now
            $n.Opening = $false; $n.Playing = $false
            $what = if ($n.Ep) { $n.Ep.Title } else { 'the episode' }
            Write-AppLog "Couldn't play $what : $($e.ErrorException.Message)"
            Set-Status "Windows couldn't play $what`: $($e.ErrorException.Message)" 'Bad'
            if ($n.Ep) { Update-EpisodeRowFor $n.Show $n.Ep }
            Update-PlayerUi
        })
    $script:Player.Add_MediaEnded({
            Invoke-Safely {
                $n = $script:Now
                if (-not $n.Ep) { return }
                $n.Playing = $false
                $n.Ep.Played = $true; $n.Ep.Pos = 0.0
                Set-Dirty
                $script:Player.Stop()
                Set-Status "Finished $($n.Ep.Title)." 'Good'
                Update-EpisodeRowFor $n.Show $n.Ep
                Update-PlayerUi
            }
        })

    # Top buttons.
    $ui.BtnAdd.Add_Click({ Invoke-Safely { Show-AddPodcast } })
    $ui.BtnWelcomeAdd.Add_Click({ Invoke-Safely { Show-AddPodcast } })
    $ui.BtnCheck.Add_Click({ Invoke-Safely { Start-CheckAll } })
    $ui.BtnImport.Add_Click({ Invoke-Safely { Import-Opml } })
    $ui.BtnWelcomeImport.Add_Click({ Invoke-Safely { Import-Opml } })
    $ui.BtnExport.Add_Click({ Invoke-Safely { Export-Opml } })
    $ui.BtnSettings.Add_Click({ Invoke-Safely { Show-Settings } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })

    # Search box.
    $ui.TxtSearch.Add_TextChanged({
            $ui.BtnClearSearch.IsEnabled = [bool]$ui.TxtSearch.Text
            $ui.TxtSearchHint.Visibility = if ($ui.TxtSearch.Text) { 'Collapsed' } else { 'Visible' }
            $script:EpLimit = 200
            Invoke-Safely { Update-ShowList; Update-EpisodeList }
        })
    $ui.TxtSearch.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Escape' -and $ui.TxtSearch.Text) { $e.Handled = $true; $ui.TxtSearch.Clear() } })
    $ui.BtnClearSearch.Add_Click({ $ui.TxtSearch.Clear(); [void]$ui.TxtSearch.Focus() })

    # The list of shows.
    $ui.LstShows.Add_SelectionChanged({
            if ($script:ShowListLoading -or -not $ui.LstShows.SelectedItem) { return }
            $id = $ui.LstShows.SelectedItem.Id
            if ($id -eq $script:View) { return }
            Invoke-Safely { Select-Show $id }
        })
    $ui.LstShows.Add_PreviewMouseRightButtonDown({
            param($s, $e)
            $o = Get-RowFromSource $e.OriginalSource
            if ($o) { $o.IsSelected = $true }
        })
    $ui.LstShows.Add_ContextMenuOpening({ param($s, $e) if (-not $ui.LstShows.SelectedItem -or $ui.LstShows.SelectedItem.Id -eq '*new') { $e.Handled = $true } })
    $pickedShow = { if ($ui.LstShows.SelectedItem -and $ui.LstShows.SelectedItem.Id -ne '*new') { $ui.LstShows.SelectedItem.Data } else { $null } }
    $ui.MnuShowCheck.Add_Click({ $s = & $pickedShow; if ($s) { Invoke-Safely { Start-FeedCheck $s; Set-Status "Checking $($s.Title)..." } } })
    $ui.MnuShowSeen.Add_Click({ Invoke-Safely { Set-AllSeen } })
    $ui.MnuShowFolder.Add_Click({ $s = & $pickedShow; if ($s) { Invoke-Safely { Open-ShowFolder $s } } })
    $ui.MnuShowLink.Add_Click({ $s = & $pickedShow; if ($s) { [Windows.Clipboard]::SetText($s.FeedUrl); Set-Status "Copied the feed link of $($s.Title)." } })
    $ui.MnuShowRemove.Add_Click({ $s = & $pickedShow; if ($s) { Invoke-Safely { Remove-Podcast $s } } })

    # The show's buttons and choices.
    $current = { if ($script:View -and $script:View -ne '*new') { $script:ShowById[$script:View] } else { $null } }
    $ui.BtnShowCheck.Add_Click({ $s = & $current; if ($s) { Invoke-Safely { Start-FeedCheck $s; Update-ShowHeader; Set-Status "Checking $($s.Title)..." } } })
    $ui.BtnShowSeen.Add_Click({ Invoke-Safely { Set-AllSeen } })
    $ui.BtnShowFolder.Add_Click({ $s = & $current; if ($s) { Invoke-Safely { Open-ShowFolder $s } } })
    $ui.BtnShowSite.Add_Click({ $s = & $current; if ($s -and $s.Link -match '^https?://') { Start-Process $s.Link } })
    $ui.BtnShowRemove.Add_Click({ $s = & $current; if ($s) { Invoke-Safely { Remove-Podcast $s } } })
    $ui.ChkAuto.Add_Click({
            $s = & $current
            if (-not $s -or $script:Loading) { return }
            $s.Auto = [bool]$ui.ChkAuto.IsChecked
            Set-Dirty
            Set-Status $(if ($s.Auto) { "New episodes of $($s.Title) will download by themselves when they're found." } else { "New episodes of $($s.Title) won't download by themselves." })
        })
    $ui.CmbKeep.Add_SelectionChanged({
            $s = & $current
            if (-not $s -or $script:Loading -or -not $ui.CmbKeep.SelectedItem) { return }
            $keep = [int]$ui.CmbKeep.SelectedItem.Tag
            if ($keep -eq [int]$s.Keep) { return }
            $have = @($s.Episodes | Where-Object { $_.File -and (Test-Path -LiteralPath $_.File) }).Count
            if ($keep -gt 0 -and $have -gt $keep) {
                $extra = $have - $keep
                $ok = Show-AppMessage "$($s.Title) has $have downloaded episodes. Keeping the newest $keep moves the $extra older $(if ($extra -eq 1) { 'one' } else { 'ones' }) to the Recycle Bin now (you can Restore them from there)." -Title 'Keep fewer downloads' -YesText 'Move them' -NoText 'Cancel'
                if (-not $ok) {
                    $script:Loading = $true
                    for ($i = 0; $i -lt $ui.CmbKeep.Items.Count; $i++) { if ([int]$ui.CmbKeep.Items[$i].Tag -eq [int]$s.Keep) { $ui.CmbKeep.SelectedIndex = $i } }
                    $script:Loading = $false
                    return
                }
            }
            $s.Keep = [int]$keep
            Set-Dirty
            Invoke-Safely { Invoke-KeepLimit $s; Update-ShowHeader; Update-Summary }
            Set-Status $(if ($keep) { "Keeping the newest $keep downloads of $($s.Title)." } else { "Keeping all downloads of $($s.Title)." })
        })
    $ui.CmbFilter.Add_SelectionChanged({
            if ($script:Loading -or -not $ui.CmbFilter.SelectedItem) { return }
            $script:Settings.Filter = [string]$ui.CmbFilter.SelectedItem.Tag
            $script:EpLimit = 200
            Invoke-Safely { Update-EpisodeList }
        })
    $ui.BtnDownloadNew.Add_Click({
            Invoke-Safely {
                $n = 0
                foreach ($r in @($ui.LstEpisodes.ItemsSource)) { if ($r.Data.New -and -not $r.HasFile -and -not (Get-Download $r.Key)) { Add-Download $r.Show $r.Data; $n++ } }
                Set-Status $(if ($n) { "Downloading $n new $(if ($n -eq 1) { 'episode' } else { 'episodes' })..." } else { 'The new episodes here are downloaded or downloading already.' })
            }
        })
    $ui.BtnMore.Add_Click({ $script:EpLimit += 200; Invoke-Safely { Update-EpisodeList -Keep } })

    # The episodes: the buttons on each row, double-click, Enter and the right-click menu.
    $ui.LstEpisodes.AddHandler([Windows.Controls.Button]::ClickEvent, [Windows.RoutedEventHandler] {
            param($s, $e)
            $b = $e.OriginalSource
            if (-not ($b -is [Windows.Controls.Button])) { return }
            $row = $b.DataContext
            if (-not ($row -is [PodcastCatcher.EpisodeRow])) { return }
            $e.Handled = $true
            Invoke-Safely {
                switch ($b.Uid) {
                    'Play' { if ($script:Now.Ep -eq $row.Data -and ($script:Now.Playing -or $script:Now.Opening)) { Suspend-Playback } else { Start-Episode $row.Show $row.Data } }
                    'Act' { Invoke-EpisodeAction $row }
                }
            }
        })
    $ui.LstEpisodes.Add_MouseDoubleClick({
            param($s, $e)
            if ($e.OriginalSource -is [Windows.Controls.Button]) { return }
            $o = Get-RowFromSource $e.OriginalSource
            if ($o -and $o.DataContext) { Invoke-Safely { Start-Episode $o.DataContext.Show $o.DataContext.Data } }
        })
    $ui.LstEpisodes.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Enter' -and $ui.LstEpisodes.SelectedItem) { $e.Handled = $true; $r = $ui.LstEpisodes.SelectedItem; Invoke-Safely { Start-Episode $r.Show $r.Data } } })
    $ui.LstEpisodes.Add_PreviewMouseRightButtonDown({
            param($s, $e)
            $o = Get-RowFromSource $e.OriginalSource
            if ($o) { $o.IsSelected = $true }
        })
    $ui.LstEpisodes.Add_ContextMenuOpening({
            param($s, $e)
            $r = $ui.LstEpisodes.SelectedItem
            if (-not $r) { $e.Handled = $true; return }
            $d = Get-Download $r.Key
            $ui.MnuDownload.Visibility = if (-not $r.HasFile -and (-not $d -or $d.State -in 'Paused', 'Failed') -and $r.Data.Url) { 'Visible' } else { 'Collapsed' }
            $ui.MnuDownload.Header = if ($d -and $d.State -eq 'Failed') { 'Try the download again' } elseif ($d) { 'Carry on downloading' } else { 'Download' }
            $ui.MnuPause.Visibility = if ($d -and $d.State -in 'Running', 'Queued') { 'Visible' } else { 'Collapsed' }
            $ui.MnuCancel.Visibility = if ($d) { 'Visible' } else { 'Collapsed' }
            $ui.MnuPlayed.Header = if ($r.Data.Played) { 'Mark not played' } else { 'Mark played' }
            $ui.MnuSeen.Header = if ($r.Data.New) { 'Mark as not new' } else { 'Mark as new' }
            $ui.MnuFolder.Visibility = if ($r.HasFile) { 'Visible' } else { 'Collapsed' }
            $ui.MnuDelete.Visibility = if ($r.HasFile) { 'Visible' } else { 'Collapsed' }
            $ui.MnuCopy.Visibility = if ($r.Data.Url) { 'Visible' } else { 'Collapsed' }
        })
    $picked = { $ui.LstEpisodes.SelectedItem }
    $ui.MnuPlay.Add_Click({ $r = & $picked; if ($r) { Invoke-Safely { Start-Episode $r.Show $r.Data } } })
    $ui.MnuDownload.Add_Click({ $r = & $picked; if ($r) { Invoke-Safely { Add-Download $r.Show $r.Data } } })
    $ui.MnuPause.Add_Click({ $r = & $picked; if ($r) { $d = Get-Download $r.Key; if ($d) { Invoke-Safely { Suspend-Download $d } } } })
    $ui.MnuCancel.Add_Click({ $r = & $picked; if ($r) { $d = Get-Download $r.Key; if ($d) { Invoke-Safely { Stop-Download $d; Set-Status "Cancelled the download of $($r.Data.Title)." } } } })
    $ui.MnuPlayed.Add_Click({
            $r = & $picked
            if (-not $r) { return }
            $e = $r.Data
            if ($script:Now.Ep -eq $e) { Suspend-Playback }
            $e.Played = -not $e.Played; $e.Pos = 0.0
            if ($e.Played -and $e.New) { $e.New = $false; Update-NewCount $r.Show }
            Set-Dirty; Update-EpisodeRow $r
        })
    $ui.MnuSeen.Add_Click({
            $r = & $picked
            if (-not $r) { return }
            $r.Data.New = -not $r.Data.New
            Set-Dirty; Update-EpisodeRow $r; Update-NewCount $r.Show
        })
    $ui.MnuFolder.Add_Click({ $r = & $picked; if ($r -and $r.Data.File -and (Test-Path -LiteralPath $r.Data.File)) { Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$($r.Data.File)`"" } })
    $ui.MnuCopy.Add_Click({ $r = & $picked; if ($r -and $r.Data.Url) { [Windows.Clipboard]::SetText($r.Data.Url); Set-Status 'Copied the episode link.' } })
    $ui.MnuDelete.Add_Click({
            $r = & $picked
            if (-not $r) { return }
            if (-not (Show-AppMessage "Move the downloaded file of $($r.Data.Title) to the Recycle Bin?`n`nYou can Restore it from the Recycle Bin, or download it again." -Title 'Move to the Recycle Bin' -YesText 'Move it' -NoText 'Cancel')) { return }
            Invoke-Safely { [void](Remove-EpisodeFile $r.Show $r.Data); Update-ShowHeader; Update-Summary }
        })

    # The download bar.
    $ui.BtnDlPause.Add_Click({
            Invoke-Safely {
                $active = @($script:Downloads | Where-Object { $_.State -in 'Running', 'Queued' })
                if ($active.Count) { foreach ($d in $active) { Suspend-Download $d }; Set-Status 'Paused the downloads. Resume all carries on from where they stopped.' }
                else { foreach ($d in @($script:Downloads)) { Resume-Download $d }; Set-Status 'Carrying on with the downloads.' }
            }
        })
    $ui.BtnDlCancel.Add_Click({
            $n = $script:Downloads.Count
            if (-not $n) { return }
            if (-not (Show-AppMessage "Cancel all $n $(if ($n -eq 1) { 'download' } else { 'downloads' })? The parts already downloaded are thrown away." -Title 'Cancel downloads' -YesText 'Cancel them' -NoText 'Keep going')) { return }
            Invoke-Safely { foreach ($d in @($script:Downloads)) { Stop-Download $d }; Set-Status 'Cancelled the downloads.' }
        })

    # The player bar.
    $ui.BtnPlay.Add_Click({ Invoke-Safely { Switch-Playback } })
    $ui.BtnBack.Add_Click({ Invoke-Safely { Move-PlayPos -15 } })
    $ui.BtnFwd.Add_Click({ Invoke-Safely { Move-PlayPos 30 } })
    $script:Dragging = $false
    $seekTo = {
        $n = $script:Now
        if (-not $n.Ep -or $n.Opening) { return }
        $script:Player.Position = [TimeSpan]::FromSeconds($ui.SldSeek.Value)
        Update-PlayerUi
    }
    $ui.SldSeek.AddHandler([Windows.Controls.Primitives.Thumb]::DragStartedEvent, [Windows.Controls.Primitives.DragStartedEventHandler] { $script:Dragging = $true })
    $ui.SldSeek.AddHandler([Windows.Controls.Primitives.Thumb]::DragCompletedEvent, [Windows.Controls.Primitives.DragCompletedEventHandler] { $script:Dragging = $false; Invoke-Safely $seekTo })
    $ui.SldSeek.Add_ValueChanged({
            if ($script:SettingSlider) { return }
            if ($script:Dragging) { $ui.TxtPos.Text = Format-Clock $ui.SldSeek.Value; return }
            Invoke-Safely $seekTo
        })
    $ui.SldVolume.Add_ValueChanged({
            if ($script:Loading) { return }
            $script:Player.Volume = $ui.SldVolume.Value
            $script:Settings.Volume = [Math]::Round($ui.SldVolume.Value, 2)
        })
    $ui.CmbSpeed.Add_SelectionChanged({
            if ($script:Loading -or -not $ui.CmbSpeed.SelectedItem) { return }
            $script:Settings.Speed = [double]::Parse([string]$ui.CmbSpeed.SelectedItem.Tag, $script:Inv)
            if ($script:Now.Playing) { $script:Player.SpeedRatio = $script:Settings.Speed }
        })

    # Keys: Space play/pause, Left/Right back 15 / forward 30, media keys, F1 Help.
    $window.Add_PreviewKeyDown({
            param($s, $e)
            if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help; return }
            switch ($e.Key) {
                'MediaPlayPause' { $e.Handled = $true; Invoke-Safely { Switch-Playback }; return }
                'MediaNextTrack' { $e.Handled = $true; Invoke-Safely { Move-PlayPos 30 }; return }
                'MediaPreviousTrack' { $e.Handled = $true; Invoke-Safely { Move-PlayPos -15 }; return }
            }
            $focus = [Windows.Input.Keyboard]::FocusedElement
            if ($focus -is [Windows.Controls.TextBox] -or $focus -is [Windows.Controls.ComboBox] -or $focus -is [Windows.Controls.ComboBoxItem]) { return }
            if ([Windows.Input.Keyboard]::Modifiers -ne [Windows.Input.ModifierKeys]::None) { return }
            switch ($e.Key) {
                'Space' { $e.Handled = $true; Invoke-Safely { Switch-Playback } }
                'Left' { if ($script:Now.Ep) { $e.Handled = $true; Invoke-Safely { Move-PlayPos -15 } } }
                'Right' { if ($script:Now.Ep) { $e.Handled = $true; Invoke-Safely { Move-PlayPos 30 } } }
            }
        })

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(300)
    $timer.Add_Tick({ try { Invoke-Tick } catch { Write-AppLog "Tick: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" } })

    $window.Add_ContentRendered({
            Invoke-Safely {
                Update-Summary
                Select-Show $script:View
                Update-PlayerUi
                Restore-Queue
                $timer.Start()
                foreach ($s in $script:Shows) { Request-Cover $s }
                if ($script:StartWarning) { Set-Status $script:StartWarning 'Bad' }
                elseif (-not $script:Shows.Count) { Set-Status 'Click Add a podcast to subscribe to your first one.' }
                elseif ($script:Settings.CheckOnStart -and -not $env:PC_NO_CHECK) { Start-CheckAll }
                else { Set-Status 'Ready. Check now looks for new episodes.' }
                if ($env:PC_TEST_HOOK) { . $env:PC_TEST_HOOK }
            }
        })
    $window.Add_Closing({
            $script:Closing = $true
            try { Save-NowPlaying; $script:Player.Close() } catch { Write-Verbose 'player' }
            # Unfinished downloads stop here and carry on next time (their .part files are kept).
            foreach ($d in @($script:Downloads)) { if ($d.State -eq 'Running' -and $d.Sync) { $d.Sync.Pause = $true } }
            Save-Queue
            $b = $window.RestoreBounds
            if ($b.Width -gt 0 -and $b.Height -gt 0) {
                $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            }
            Save-AppSetting
            Save-Show
            $timer.Stop()
        })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
    try { $script:Pool.Close() } catch { Write-Verbose 'pool' }
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void](Show-AppMessage "$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath" -Owner $null)
    exit 1
}
