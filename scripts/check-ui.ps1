param(
    [string]$Executable = 'artifacts/release/MouseMoverApp.exe',
    [string]$Screenshot
)
$ErrorActionPreference = 'Stop'
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class NativeUiCheck {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetLayeredWindowAttributes(IntPtr hwnd, out uint key, out byte alpha, out uint flags);
    [DllImport("user32.dll")] public static extern int MapWindowPoints(IntPtr from, IntPtr to, ref Rect rect, uint points);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr hwnd, int id);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint msg, IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW", CharSet=CharSet.Unicode)] static extern IntPtr ReadTextTimeout(IntPtr hwnd, uint msg, IntPtr size, StringBuilder text, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW", CharSet=CharSet.Unicode)] static extern IntPtr WriteTextTimeout(IntPtr hwnd, uint msg, IntPtr w, string text, uint flags, uint timeout, out IntPtr result);
    const uint AbortIfHung = 2, MessageTimeoutMs = 3000;
    static IntPtr MessageResult(IntPtr sent, IntPtr result, uint msg) {
        if (sent == IntPtr.Zero) throw new InvalidOperationException("Native UI message 0x" + msg.ToString("X") + " failed or timed out");
        return result;
    }
    public static IntPtr SendMessage(IntPtr hwnd, uint msg, IntPtr w, IntPtr l) {
        IntPtr result;
        return MessageResult(SendMessageTimeout(hwnd,msg,w,l,AbortIfHung,MessageTimeoutMs,out result),result,msg);
    }
    public static IntPtr ReadText(IntPtr hwnd, uint msg, IntPtr size, StringBuilder text) {
        IntPtr result;
        return MessageResult(ReadTextTimeout(hwnd,msg,size,text,AbortIfHung,MessageTimeoutMs,out result),result,msg);
    }
    public static IntPtr WriteText(IntPtr hwnd, uint msg, IntPtr w, string text) {
        IntPtr result;
        return MessageResult(WriteTextTimeout(hwnd,msg,w,text,AbortIfHung,MessageTimeoutMs,out result),result,msg);
    }
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string title);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
    [DllImport("user32.dll")] public static extern IntPtr GetSubMenu(IntPtr menu, int position);
    [DllImport("user32.dll")] public static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll")] public static extern uint GetMenuItemID(IntPtr menu, int position);
    [DllImport("user32.dll")] public static extern uint GetMenuState(IntPtr menu, uint item, uint flags);
}
'@
function Require([bool]$Condition, [string]$Message) { if (!$Condition) { throw $Message } }
function Wait-Ui([scriptblock]$Condition, [string]$Message, [int]$TimeoutMs = 5000) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        if (& $Condition) { return }
        Start-Sleep -Milliseconds 25
    } while ($timer.ElapsedMilliseconds -lt $TimeoutMs)
    throw $Message
}
function Get-AppWindow([Diagnostics.Process]$App) {
    Wait-Ui {
        $App.Refresh()
        if ($App.HasExited) { throw "App exited before showing a window (exit code $($App.ExitCode))" }
        $App.MainWindowHandle -ne 0
    } 'App did not show its main window' 10000
    $App.MainWindowHandle
}
function Get-PopupWindow([int]$AppId) {
    $popup = [IntPtr]::Zero
    while ($true) {
        $popup = [NativeUiCheck]::FindWindowEx(0,$popup,'#32768',$null)
        if ($popup -eq 0) { return [IntPtr]::Zero }
        [uint32]$ownerId = 0
        $null = [NativeUiCheck]::GetWindowThreadProcessId($popup,[ref]$ownerId)
        if ($ownerId -eq $AppId -and [NativeUiCheck]::IsWindowVisible($popup)) { return $popup }
    }
}
function Require-MenuItems([IntPtr]$Menu, [int[]]$Ids, [int]$Selected) {
    Require ([NativeUiCheck]::GetMenuItemCount($Menu) -eq $Ids.Count) "Wrong number of menu items for commands $Ids"
    for ($index = 0; $index -lt $Ids.Count; $index++) {
        $id = $Ids[$index]
        Require ([NativeUiCheck]::GetMenuItemID($Menu,$index) -eq $id) "Menu item $index must expose command $id"
        $state = [NativeUiCheck]::GetMenuState($Menu,$id,0)
        Require (($state -band 3) -eq 0) "Menu command $id must be enabled"
        Require ((($state -band 8) -ne 0) -eq ($id -eq $Selected)) "Menu command $id has the wrong checkmark (expected selected command $Selected)"
    }
}
function Require-SettingsMenu([Diagnostics.Process]$App, [IntPtr]$WindowHandle, [int]$Mode, [int]$Idle, [int]$Repeat, [int]$Direction, [bool]$Transparent) {
    $gear = [NativeUiCheck]::GetDlgItem($WindowHandle,117)
    if ($gear -eq 0 -or ![NativeUiCheck]::PostMessage($gear,0xF5,0,0)) { throw 'Could not activate the settings gear' }
    try {
        Wait-Ui { (Get-PopupWindow $App.Id) -ne 0 } 'Settings gear did not open a native popup menu'
        $popup = Get-PopupWindow $App.Id
        # MN_GETHMENU retrieves the menu belonging to this popup window.
        $menu = [NativeUiCheck]::SendMessage($popup,0x1E1,0,0)
        Require ($menu -ne 0) 'Could not inspect the native settings menu'
        Require ([NativeUiCheck]::GetMenuItemCount($menu) -eq 5) 'Settings menu must expose four submenus and the transparency toggle'
        Require-MenuItems ([NativeUiCheck]::GetSubMenu($menu,0)) @(601,602) $Mode
        Require-MenuItems ([NativeUiCheck]::GetSubMenu($menu,1)) @(201,203,205,210) $Idle
        Require-MenuItems ([NativeUiCheck]::GetSubMenu($menu,2)) @(230,260,320,500) $Repeat
        Require-MenuItems ([NativeUiCheck]::GetSubMenu($menu,3)) @(604,605,606,607) $Direction
        Require ([NativeUiCheck]::GetMenuItemID($menu,4) -eq 603) 'Transparency toggle is missing from the settings menu'
        $state = [NativeUiCheck]::GetMenuState($menu,603,0)
        Require (($state -band 3) -eq 0 -and ((($state -band 8) -ne 0) -eq $Transparent)) 'Transparency menu item has the wrong state'
    } finally {
        # WM_CANCELMODE dismisses this app's menu without sending desktop input.
        $null = [NativeUiCheck]::PostMessage($WindowHandle,0x1F,0,0)
        Wait-Ui { (Get-PopupWindow $App.Id) -eq 0 } 'Settings popup did not close'
    }
}
function Text([IntPtr]$Handle) {
    $buffer = [Text.StringBuilder]::new(256)
    $null = [NativeUiCheck]::ReadText($Handle,0xD,$buffer.Capacity,$buffer)
    $buffer.ToString()
}
function Click([IntPtr]$Handle) { $null = [NativeUiCheck]::SendMessage($Handle,0xF5,0,0) }
function F10 {
    [NativeUiCheck]::keybd_event(0x79,0,0,[UIntPtr]::Zero)
    [NativeUiCheck]::keybd_event(0x79,0,2,[UIntPtr]::Zero)
}
$executablePath = (Resolve-Path -LiteralPath $Executable).Path
$settingsTestDir = Join-Path ([IO.Path]::GetTempPath()) ("AzuSanpo-ui-check-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $settingsTestDir | Out-Null
function Start-UiApp {
    $start = [Diagnostics.ProcessStartInfo]::new($executablePath)
    $start.UseShellExecute = $false
    $start.EnvironmentVariables['LOCALAPPDATA'] = $settingsTestDir
    [Diagnostics.Process]::Start($start)
}
$process = $null
$failed = $true
try {
    $process = Start-UiApp
    $window = Get-AppWindow $process
    Require ((Text $window) -eq 'AZu Sanpo') 'Window title differs'
    Require (([NativeUiCheck]::GetWindowLong($window,-20) -band 8) -ne 0) 'Window is not topmost'
    Require (([NativeUiCheck]::GetWindowLong($window,-16) -band 0x70000) -eq 0) 'Window allows resize/minimize/maximize'
    $button = [NativeUiCheck]::GetDlgItem($window,100)
    $check = [NativeUiCheck]::GetDlgItem($window,103)
    $minutes = [NativeUiCheck]::GetDlgItem($window,104)
    $seconds = [NativeUiCheck]::GetDlgItem($window,105)
    $hours = [NativeUiCheck]::GetDlgItem($window,111)
    $settingsButton = [NativeUiCheck]::GetDlgItem($window,117)
    Require ([NativeUiCheck]::GetDlgItem($window,115) -eq 0) 'Status prefix must be removed'
    # Countdown feedback shares the native checkbox caption, keeping three rows.
    $label = $check
    $client = [NativeUiCheck+Rect]::new()
    Require ([NativeUiCheck]::GetClientRect($window,[ref]$client)) 'No client bounds'
    $scale = [NativeUiCheck]::GetDpiForWindow($window)/96.0
    Require (($client.Right/$scale) -le 310 -and ($client.Bottom/$scale) -le 116) 'Three-row window must stay compact (max 310 x 116 logical pixels)'
    $rows = @()
    $buttonBounds = $null
    foreach ($id in @(100,102,103)) {
        $handle = [NativeUiCheck]::GetDlgItem($window,$id)
        $bounds = [NativeUiCheck+Rect]::new()
        Require ($handle -ne 0 -and [NativeUiCheck]::GetWindowRect($handle,[ref]$bounds)) "Missing row control $id"
        $null = [NativeUiCheck]::MapWindowPoints(0,$window,[ref]$bounds,2)
        Require ($bounds.Left -ge 0 -and $bounds.Top -ge 0 -and $bounds.Right -le $client.Right -and $bounds.Bottom -le $client.Bottom) "Row $id is clipped"
        if ($id -eq 100) {
            Require (($bounds.Bottom-$bounds.Top)/$scale -ge 35) 'Primary button must be at least 36 logical pixels high'
            $buttonBounds = $bounds
        }
        $rows += $bounds.Top
    }
    Require (@($rows | Sort-Object -Unique).Count -eq 3) 'Expected exactly three compact rows'
    $iconBounds = [NativeUiCheck+Rect]::new()
    Require ($settingsButton -ne 0 -and [NativeUiCheck]::GetWindowRect($settingsButton,[ref]$iconBounds)) 'Missing settings gear'
    $null = [NativeUiCheck]::MapWindowPoints(0,$window,[ref]$iconBounds,2)
    Require ($iconBounds.Left -ge $buttonBounds.Right -and $iconBounds.Right -le $client.Right) 'Background icon must fit beside the primary button'
    Require ([Math]::Abs(($iconBounds.Top+$iconBounds.Bottom-$buttonBounds.Top-$buttonBounds.Bottom)/2) -le 3*$scale) 'Background icon must align with the primary button'
    Require (([NativeUiCheck]::GetWindowLong($settingsButton,-16) -band 0x10000) -ne 0) 'Settings gear must support keyboard focus'
    $detailBounds = [NativeUiCheck+Rect]::new()
    Require ([NativeUiCheck]::GetWindowRect([NativeUiCheck]::GetDlgItem($window,114),[ref]$detailBounds)) 'Missing idle information'
    $null = [NativeUiCheck]::MapWindowPoints(0,$window,[ref]$detailBounds,2)
    Require ([Math]::Abs($detailBounds.Top-$rows[1]) -le 3*$scale) 'Status and time must share a row'
    Require ($detailBounds.Right -le $client.Right -and $detailBounds.Bottom -le $client.Bottom) 'Idle information is clipped'
    $inBounds = [NativeUiCheck+Rect]::new()
    $inLabel = [NativeUiCheck]::GetDlgItem($window,116)
    Require ($inLabel -ne 0 -and [NativeUiCheck]::GetWindowRect($inLabel,[ref]$inBounds)) 'Missing In countdown'
    $null = [NativeUiCheck]::MapWindowPoints(0,$window,[ref]$inBounds,2)
    Require ([Math]::Abs($inBounds.Top-$rows[1]) -le 3*$scale -and $inBounds.Right -le $client.Right) 'In countdown must fit the status row'
    Require ((Text ([NativeUiCheck]::GetDlgItem($window,114))) -eq 'IDLE 00:00:00') 'Initial IDLE must show hours, minutes and seconds'
    Require ((Text $inLabel) -eq 'In 03:00') 'Initial In countdown must show three minutes'
    foreach ($handle in @($hours,$minutes,$seconds)) {
        $bounds = [NativeUiCheck+Rect]::new()
        Require ([NativeUiCheck]::GetWindowRect($handle,[ref]$bounds)) 'Missing duration field bounds'
        $null = [NativeUiCheck]::MapWindowPoints(0,$window,[ref]$bounds,2)
        Require ([Math]::Abs($bounds.Top-$rows[2]) -le 3*$scale) 'Duration fields must share the checkbox row'
        Require ($bounds.Right -le $client.Right -and $bounds.Bottom -le $client.Bottom) 'Duration field is clipped'
    }
    Require ((Text $button) -eq 'Start (F10)') 'Startup button differs'
    Require ((Text $hours) -eq '3' -and (Text $minutes) -eq '0' -and (Text $seconds) -eq '0') 'Default duration differs'
    Require ((Text $label) -eq 'Stop after') 'Countdown not initially off'
    Require ((Text $settingsButton) -eq 'Settings') 'Settings gear must have an accessible action name'
    if ($Screenshot) {
        Add-Type -AssemblyName System.Drawing
        $rect = [NativeUiCheck+Rect]::new()
        Require ([NativeUiCheck]::GetWindowRect($window,[ref]$rect)) 'Could not read render bounds'
        $bitmap = [Drawing.Bitmap]::new($rect.Right-$rect.Left,$rect.Bottom-$rect.Top)
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        $dc = $graphics.GetHdc()
        try { Require ([NativeUiCheck]::PrintWindow($window,$dc,2)) 'Native window render failed' }
        finally { $graphics.ReleaseHdc($dc); $graphics.Dispose() }
        try {
            $imagePath = [IO.Path]::GetFullPath($Screenshot)
            New-Item -ItemType Directory -Force (Split-Path $imagePath -Parent) | Out-Null
            $bitmap.Save($imagePath,[Drawing.Imaging.ImageFormat]::Png)
        } finally { $bitmap.Dispose() }
    }
    Require-SettingsMenu $process $window 601 203 260 604 $false
    $null = [NativeUiCheck]::SendMessage($window,0x111,603,0)
    Require (([NativeUiCheck]::GetWindowLong($window,-20) -band 0x80000) -ne 0) 'Transparent background mode was not enabled'
    [uint32]$key = 0; [byte]$alpha = 0; [uint32]$flags = 0
    Require (![NativeUiCheck]::GetLayeredWindowAttributes($window,[ref]$key,[ref]$alpha,[ref]$flags)) 'Transparent mode must use a per-pixel surface, not color-key click-through holes'
    Require (([NativeUiCheck]::GetWindowLong($window,-20) -band 0x20) -eq 0) 'Controls must remain clickable in transparent mode'
    Require ((Text $settingsButton) -eq 'Settings') 'Gear action name changed'
    $null = [NativeUiCheck]::SendMessage($window,0x111,603,0)
    Require (([NativeUiCheck]::GetWindowLong($window,-20) -band 0x80000) -eq 0) 'Opaque background mode was not restored'
    $null = [NativeUiCheck]::SendMessage($window,0x111,205,0)
    Require ((Text $inLabel) -eq 'In 05:00') 'Five-minute idle setting did not update countdown'
    $null = [NativeUiCheck]::SendMessage($window,0x111,203,0)
    $null = [NativeUiCheck]::SendMessage($window,0x111,320,0)
    $null = [NativeUiCheck]::SendMessage($window,0x111,602,0)
    $settingsFile = Join-Path $settingsTestDir 'AZuSanpo/settings.conf'
    $directions = [ordered]@{ bottom_left = 605; top_right = 606; top_left = 604; bottom_right = 607 }
    foreach ($direction in $directions.Keys) {
        $null = [NativeUiCheck]::SendMessage($window,0x111,$directions[$direction],0)
        Require ((Get-Content -LiteralPath $settingsFile) -contains "direction=$direction") "Direction $direction was not saved"
        Require-SettingsMenu $process $window 602 203 320 $directions[$direction] $false
    }
    $settingsLines = Get-Content -LiteralPath $settingsFile
    Require ($settingsLines -contains 'repeat_seconds=120' -and $settingsLines -contains 'mode=random') 'Interval or movement mode was not saved'
    Require ((Text $button) -eq 'Start (F10)' -and (Text $hours) -eq '3' -and (Text $label) -eq 'Stop after') 'Background toggle changed monitoring or duration state'
    $minuteSpinner = [NativeUiCheck]::GetDlgItem($window,106)
    $secondSpinner = [NativeUiCheck]::GetDlgItem($window,107)
    $hourSpinner = [NativeUiCheck]::GetDlgItem($window,112)
    Require ([NativeUiCheck]::SendMessage($hourSpinner,0x46A,0,0) -eq $hours) 'Hour spinner has no edit buddy'
    Require ([NativeUiCheck]::SendMessage($minuteSpinner,0x46A,0,0) -eq $minutes) 'Minute spinner has no edit buddy'
    Require ([NativeUiCheck]::SendMessage($secondSpinner,0x46A,0,0) -eq $seconds) 'Second spinner has no edit buddy'
    Require (([NativeUiCheck]::SendMessage($hourSpinner,0x466,0,0).ToInt64() -band 0xffff) -eq 999) 'Hour range differs'
    Require (([NativeUiCheck]::SendMessage($minuteSpinner,0x466,0,0).ToInt64() -band 0xffff) -eq 59) 'Minute range differs'
    Require (([NativeUiCheck]::SendMessage($secondSpinner,0x466,0,0).ToInt64() -band 0xffff) -eq 59) 'Second range differs'
    Click $button
    Require ((Text $button) -eq 'Stop (F10)') 'Start did not start monitoring'
    Click $button
    Require ((Text $button) -eq 'Start (F10)') 'Stop did not stop'
    $null = [NativeUiCheck]::WriteText($hours,0xC,0,'1')
    Click $check
    Require ((Text $label) -in @('Stop 01:00:00','Stop 00:59:59')) 'Hour field did not set a one-hour countdown'
    $null = [NativeUiCheck]::SendMessage($window,0x111,603,0)
    $null = [NativeUiCheck]::SendMessage($window,0x111,603,0)
    Require ([NativeUiCheck]::SendMessage($check,0xF0,0,0).ToInt64() -eq 1) 'Background toggle changed checkbox state'
    Require ((Text $label) -in @('Stop 01:00:00','Stop 00:59:59')) 'Background toggle changed active countdown'
    Click $check
    $null = [NativeUiCheck]::WriteText($hours,0xC,0,'0')
    $null = [NativeUiCheck]::WriteText($minutes,0xC,0,'0')
    $null = [NativeUiCheck]::WriteText($seconds,0xC,0,'1')
    Click $check
    Wait-Ui { (Text $label) -eq 'Stop done' } 'One-second countdown did not expire before Start' 2500
    Click $button
    Require ((Text $button) -eq 'Stop (F10)' -and (Text $label) -ne 'Stop done') 'Start did not reset countdown'
    Click $button
    Require ((Text $label) -eq 'Stop ready') 'Manual stop must clear deadline'
    $null = [NativeUiCheck]::WriteText($seconds,0xC,0,'0')
    Require ((Text $label) -eq 'Set > 00:00') 'Zero duration differs'
    Click $check
    Require ((Text $label) -eq 'Stop after') 'Disabling countdown differs'
    # Inject the key instead of sending WM_HOTKEY, exercising OS registration.
    F10
    Wait-Ui { (Text $button) -eq 'Stop (F10)' } 'Global F10 did not start'
    F10
    Wait-Ui { (Text $button) -eq 'Start (F10)' } 'Global F10 did not stop'
    $null = [NativeUiCheck]::SendMessage($window,0x111,205,0)
    $null = [NativeUiCheck]::SendMessage($window,0x111,603,0)
    $null = $process.CloseMainWindow()
    Require ($process.WaitForExit(5000)) 'Window did not close before settings reload'
    $process.Dispose()
    $process = $null
    $process = Start-UiApp
    $window = Get-AppWindow $process
    Require ((Text ([NativeUiCheck]::GetDlgItem($window,116))) -eq 'In 05:00') 'Saved idle time was not restored'
    Require (([NativeUiCheck]::GetWindowLong($window,-20) -band 0x80000) -ne 0) 'Saved transparency was not restored'
    Require-SettingsMenu $process $window 602 205 320 607 $true
    $failed = $false
} finally {
    $forcedShutdown = $false
    if ($process -and !$process.HasExited) {
        $null = $process.CloseMainWindow()
        if (!$process.WaitForExit(5000)) {
            $process.Kill()
            $forcedShutdown = $true
        }
    }
    if ($process) { $process.Dispose() }
    $testRoot = [IO.Path]::GetFullPath($settingsTestDir)
    if ($testRoot.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath()),[StringComparison]::OrdinalIgnoreCase)) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
    if ($forcedShutdown -and !$failed) { throw 'Window did not shut down normally' }
}
'PASS three-row window, native settings menu and all four direction checkmarks, settings reload, transparency, Start/Stop, countdown, global F10'
