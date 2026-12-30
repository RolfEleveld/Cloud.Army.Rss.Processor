[CmdletBinding()]
param(
    [int]$EpisodeNumber = 0,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $repoRoot

function ConvertFrom-JsEscapedString {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Text
    )

    $builder = New-Object System.Text.StringBuilder
    $index = 0
    while ($index -lt $Text.Length) {
        $char = $Text[$index]
        if ($char -eq '\' -and ($index + 1) -lt $Text.Length) {
            $next = $Text[$index + 1]
            if ($next -eq '"') {
                [void]$builder.Append('"')
                $index += 2
                continue
            }
            if ($next -eq '\') {
                [void]$builder.Append('\')
                $index += 2
                continue
            }
            if ($next -eq '/') {
                [void]$builder.Append('/')
                $index += 2
                continue
            }
            if ($next -eq 'n') {
                [void]$builder.Append('\n')
                $index += 2
                continue
            }
            if ($next -eq 'r') {
                [void]$builder.Append('\r')
                $index += 2
                continue
            }
            if ($next -eq 't') {
                [void]$builder.Append('\t')
                $index += 2
                continue
            }
            if ($next -eq 'u' -and ($index + 5) -lt $Text.Length) {
                $hex = $Text.Substring($index + 2, 4)
                [void]$builder.Append([char][Convert]::ToInt32($hex, 16))
                $index += 6
                continue
            }
        }

        [void]$builder.Append($char)
        $index++
    }

    return $builder.ToString()
}

function Get-JsonArrayEndIndex {
    param(
        [Parameter(Mandatory = $true)]
        [string]$JsonText
    )

    $depth = 0
    $inString = $false
    $escaped = $false

    for ($i = 0; $i -lt $JsonText.Length; $i++) {
        $char = $JsonText[$i]
        if ($inString) {
            if ($escaped) {
                $escaped = $false
                continue
            }
            if ($char -eq '\') {
                $escaped = $true
                continue
            }
            if ($char -eq '"') {
                $inString = $false
            }
            continue
        }

        if ($char -eq '"') {
            $inString = $true
            continue
        }
        if ($char -eq '[') {
            $depth++
        }
        elseif ($char -eq ']') {
            $depth--
            if ($depth -eq 0) {
                return $i
            }
        }
    }

    return -1
}

function Get-EpisodeJsonFromPodcastPage {
    $page = (Invoke-WebRequest -Uri 'https://cloud.army/podcast/' -UseBasicParsing -MaximumRedirection 5).Content
    $jsonStart = $page.IndexOf('[{\"slug\":\"')
    if ($jsonStart -lt 0) {
        throw 'Episode JSON data feed was not found on the podcast page.'
    }

    $escapedSlice = $page.Substring($jsonStart, [Math]::Min(250000, $page.Length - $jsonStart))
    $jsonSlice = ConvertFrom-JsEscapedString -Text $escapedSlice
    $jsonEnd = Get-JsonArrayEndIndex -JsonText $jsonSlice
    if ($jsonEnd -lt 0) {
        throw 'Episode JSON data feed could not be parsed.'
    }

    $json = $jsonSlice.Substring(0, $jsonEnd + 1)
    $json = $json -replace "`r`n", '\n' -replace "`n", '\n' -replace "`r", '\n'
    return @($json | ConvertFrom-Json)
}

function Get-YouTubeDurationMs {
    param([string]$YouTubeId)

    $html = (Invoke-WebRequest -Uri "https://www.youtube.com/watch?v=$YouTubeId" -UseBasicParsing -UserAgent 'Mozilla/5.0').Content
    if ($html -match '"lengthSeconds":"(\d+)"') {
        return [int]$Matches[1] * 1000
    }
    if ($html -match '"approxDurationMs":"(\d+)"') {
        return [int]$Matches[1]
    }
    throw "Could not read YouTube duration for $YouTubeId"
}

function ConvertTo-Mp3File {
    param(
        [string]$WavPath,
        [string]$Mp3Path
    )

    $ffmpeg = Get-Command ffmpeg -ErrorAction Stop
    & $ffmpeg.Source -y -i $WavPath -af 'loudnorm=I=-16:TP=-1.5:LRA=11' -codec:a libmp3lame -q:a 2 $Mp3Path
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $Mp3Path)) {
        throw "FFmpeg failed to create $Mp3Path"
    }
}

function Get-AudioMaxVolumeDb {
    param([string]$AudioPath)

    $ffmpeg = Get-Command ffmpeg -ErrorAction Stop
    $output = & $ffmpeg.Source -i $AudioPath -af volumedetect -f null NUL 2>&1 | Out-String
    if ($output -match 'max_volume:\s*(-?[\d\.]+)\s*dB') {
        return [double]$Matches[1]
    }
    throw "Could not measure audio volume for $AudioPath"
}

function Enable-KeepAwake {
    if (-not ('CloudArmyKeepAwake' -as [type])) {
        Add-Type -TypeDefinition @"
using System.Runtime.InteropServices;
public static class CloudArmyKeepAwake {
    [DllImport("kernel32.dll")]
    public static extern uint SetThreadExecutionState(uint esFlags);
}
"@
    }
    # ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED
    [void][CloudArmyKeepAwake]::SetThreadExecutionState([uint32]2147483651)
}

function Disable-KeepAwake {
    if ('CloudArmyKeepAwake' -as [type]) {
        [void][CloudArmyKeepAwake]::SetThreadExecutionState([uint32]2147483648)
    }
}

function Get-PlaybackVolumeController {
    if (-not ('CloudArmyPlaybackVolume' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

[Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioEndpointVolume {
    int RegisterControlChangeNotify(IntPtr pNotify);
    int UnregisterControlChangeNotify(IntPtr pNotify);
    int GetChannelCount(out uint pnChannelCount);
    int SetMasterVolumeLevel(float fLevelDB, Guid pguidEventContext);
    int SetMasterVolumeLevelScalar(float fLevel, Guid pguidEventContext);
    int GetMasterVolumeLevel(out float pfLevelDB);
    int GetMasterVolumeLevelScalar(out float pfLevel);
    int SetChannelVolumeLevel(uint nChannel, float fLevelDB, Guid pguidEventContext);
    int SetChannelVolumeLevelScalar(uint nChannel, float fLevel, Guid pguidEventContext);
    int GetChannelVolumeLevel(uint nChannel, out float pfLevelDB);
    int GetChannelVolumeLevelScalar(uint nChannel, out float pfLevel);
    int SetMute([MarshalAs(UnmanagedType.Bool)] bool bMute, Guid pguidEventContext);
    int GetMute(out bool pbMute);
}

[Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice {
    int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
}

[Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator {
    int NotImpl1();
    int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppDevice);
}

[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
class MMDeviceEnumeratorComObject {}

public static class CloudArmyPlaybackVolume {
    private static IAudioEndpointVolume GetVolume() {
        var enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
        IMMDevice device;
        Marshal.ThrowExceptionForHR(enumerator.GetDefaultAudioEndpoint(0, 0, out device));
        Guid iid = typeof(IAudioEndpointVolume).GUID;
        object volumeObject;
        Marshal.ThrowExceptionForHR(device.Activate(ref iid, 23, IntPtr.Zero, out volumeObject));
        return (IAudioEndpointVolume)volumeObject;
    }

    public static float GetScalar() {
        float level;
        Marshal.ThrowExceptionForHR(GetVolume().GetMasterVolumeLevelScalar(out level));
        return level;
    }

    public static bool GetMute() {
        bool mute;
        Marshal.ThrowExceptionForHR(GetVolume().GetMute(out mute));
        return mute;
    }

    public static void SetScalar(float level) {
        Marshal.ThrowExceptionForHR(GetVolume().SetMasterVolumeLevelScalar(level, Guid.Empty));
    }

    public static void SetMute(bool mute) {
        Marshal.ThrowExceptionForHR(GetVolume().SetMute(mute, Guid.Empty));
    }
}
"@
    }
    return [CloudArmyPlaybackVolume]
}

if (-not ('WasapiLoopbackRecorder' -as [type])) {
    Add-Type -Path (Join-Path $repoRoot 'WasapiLoopbackRecorder.cs')
}

if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
    throw 'Node.js is required to play episode video in Playwright.'
}
if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
    throw 'FFmpeg is required to encode captured episode audio as MP3.'
}

if (-not (Test-Path (Join-Path $repoRoot 'node_modules\playwright'))) {
    Write-Host 'Installing Playwright package...'
    npm install --no-fund --no-audit
}

$edgePath = @(
    "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
    "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $edgePath) {
    throw 'Microsoft Edge is required to play YouTube episode video.'
}

$episodes = Get-EpisodeJsonFromPodcastPage
$videoEpisodes = @(
    $episodes | Where-Object {
        (-not $_.audioUrl -or $_.audioUrl -eq '$undefined') -and
        $_.youtubeId -and
        $_.youtubeId -ne '$undefined' -and
        ($EpisodeNumber -le 0 -or [int]$_.number -eq $EpisodeNumber)
    }
)

if ($videoEpisodes.Count -eq 0) {
    Write-Host 'No video-only episodes need audio capture.'
    return
}

Enable-KeepAwake
$volumeController = $null
$previousVolume = 0
$previousMute = $false
$volumeController = Get-PlaybackVolumeController
$previousVolume = $volumeController::GetScalar()
$previousMute = $volumeController::GetMute()
try {
    $volumeController::SetMute($false)
    $volumeController::SetScalar(1.0)
    Write-Host ("Playback volume raised from {0:P0} to 100% for capture." -f $previousVolume)
    foreach ($episode in $videoEpisodes) {
        $mp3Name = '{0}.mp3' -f $episode.number
        $mp3Path = Join-Path $repoRoot $mp3Name
        if ((Test-Path $mp3Path) -and -not $Force) {
            Write-Host "Using existing audio file $mp3Name"
            continue
        }

        $durationMs = Get-YouTubeDurationMs -YouTubeId $episode.youtubeId
        $watchUrl = 'https://www.youtube.com/watch?v={0}&autoplay=1' -f $episode.youtubeId
        $wavPath = Join-Path $env:TEMP ('cloudarmy-episode-{0}.wav' -f $episode.number)
        $playerOut = Join-Path $env:TEMP ('cloudarmy-episode-{0}-player.log' -f $episode.number)
        $playerErr = Join-Path $env:TEMP ('cloudarmy-episode-{0}-player.err.log' -f $episode.number)

        Write-Host ("Recording episode {0} '{1}' from {2}" -f $episode.number, $episode.title, $watchUrl)
        Write-Host ("Expected duration: {0:N1} minutes" -f ($durationMs / 60000))

        $recorder = [WasapiLoopbackRecorder]::new($wavPath)
        $player = $null
        try {
            $recorder.Start()
            Start-Sleep -Seconds 1

            $player = Start-Process -FilePath 'node' -ArgumentList @(
                (Join-Path $repoRoot 'play-episode-video.js'),
                '--url', $watchUrl,
                '--duration-ms', "$durationMs"
            ) -PassThru -NoNewWindow -RedirectStandardOutput $playerOut -RedirectStandardError $playerErr
            $null = $player.Handle

            $timeoutMs = $durationMs + 120000
            if (-not $player.WaitForExit($timeoutMs)) {
                try { $player.Kill() } catch { }
                throw "Video playback timed out for episode $($episode.number)"
            }
            $player.Refresh()
            if ($player.ExitCode -ne 0) {
                if (Test-Path $playerErr) {
                    Get-Content $playerErr | Write-Host
                }
                throw "Video playback failed for episode $($episode.number) with exit code $($player.ExitCode)"
            }

            Start-Sleep -Seconds 2
        }
        finally {
            $recorder.Stop()
            $recorder.Dispose()
        }

        if (Test-Path $playerOut) {
            Get-Content $playerOut | Write-Host
        }

        if (-not (Test-Path $wavPath) -or (Get-Item $wavPath).Length -lt 10000) {
            throw "Captured WAV for episode $($episode.number) is missing or too small."
        }

        $maxVolumeDb = Get-AudioMaxVolumeDb -AudioPath $wavPath
        Write-Host ("Captured WAV max volume: {0:N1} dB" -f $maxVolumeDb)
        if ($maxVolumeDb -lt -40) {
            throw "Captured audio for episode $($episode.number) looks silent. Check that the build machine has an audible default playback device and that the video actually played."
        }

        ConvertTo-Mp3File -WavPath $wavPath -Mp3Path $mp3Path
        $ffprobe = Get-Command ffprobe -ErrorAction SilentlyContinue
        if ($ffprobe) {
            $mp3Duration = [double](& $ffprobe.Source -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $mp3Path)
            $expectedSeconds = $durationMs / 1000
            Write-Host ("Encoded MP3 duration: {0:N1}s (expected about {1:N1}s)" -f $mp3Duration, $expectedSeconds)
            if ($mp3Duration -lt ($expectedSeconds * 0.9)) {
                throw "Recorded MP3 for episode $($episode.number) is too short ($([Math]::Round($mp3Duration, 1))s)."
            }
        }
        Remove-Item $wavPath -Force -ErrorAction SilentlyContinue
        Write-Host ("Wrote {0} ({1:N1} MB)" -f $mp3Name, ((Get-Item $mp3Path).Length / 1MB))
    }
}
finally {
    if ($volumeController) {
        $volumeController::SetScalar($previousVolume)
        $volumeController::SetMute($previousMute)
        Write-Host ("Playback volume restored to {0:P0}." -f $previousVolume)
    }
    Disable-KeepAwake
}
