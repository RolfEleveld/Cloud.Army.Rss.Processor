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

function ConvertTo-AbsoluteCloudArmyUrl {
    param(
        [string]$Url,
        [string]$SiteRoot = 'https://cloud.army'
    )

    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -eq '$undefined') {
        return $null
    }
    if ($Url -match '^https?://') {
        return $Url
    }
    if ($Url.StartsWith('/')) {
        return "$SiteRoot$Url"
    }
    return "$SiteRoot/$Url"
}

function ConvertTo-RssText {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ''
    }

    $normalized = ($Text -replace '\s+', ' ').Trim()
    return [System.Net.WebUtility]::HtmlEncode($normalized)
}

function ConvertFrom-DurationLabel {
    param([string]$DurationLabel)

    if ([string]::IsNullOrWhiteSpace($DurationLabel)) {
        return $null
    }

    $hours = 0
    $minutes = 0
    if ($DurationLabel -match '(\d+)\s*hr') {
        $hours = [int]$Matches[1]
    }
    if ($DurationLabel -match '(\d+)\s*min') {
        $minutes = [int]$Matches[1]
    }

    $totalSeconds = ($hours * 3600) + ($minutes * 60)
    if ($totalSeconds -le 0) {
        return $null
    }
    return $totalSeconds
}

function Get-AudioContentLength {
    param([string]$AudioUrl)

    if ([string]::IsNullOrWhiteSpace($AudioUrl)) {
        return $null
    }

    try {
        $response = Invoke-WebRequest -Uri $AudioUrl -Method Head -MaximumRedirection 5 -ErrorAction Stop
        $length = $response.Headers['Content-Length']
        if ($length) {
            return [string]$length
        }
    }
    catch {
        Write-Verbose "Could not read content length for $AudioUrl : $($_.Exception.Message)"
    }

    return $null
}

function Test-HasRemoteAudioUrl {
    param($Item)

    return $Item.audioUrl -and $Item.audioUrl -ne '$undefined'
}

function Get-LocalEpisodeMp3Path {
    param([int]$EpisodeNumber)

    return Join-Path (Get-Location) ('{0}.mp3' -f $EpisodeNumber)
}

function Get-PublishedFeedBaseUrl {
    return 'https://raw.githubusercontent.com/RolfEleveld/Cloud.Army.Rss.Processor/xml'
}

function Get-PublishedEpisodeImageUrl {
    param([int]$EpisodeNumber)

    return '{0}/{1}.jpg' -f (Get-PublishedFeedBaseUrl), $EpisodeNumber
}

function Get-PublishedEpisodeAudioUrl {
    param([int]$EpisodeNumber)

    return '{0}/{1}.mp3' -f (Get-PublishedFeedBaseUrl), $EpisodeNumber
}

function Save-EpisodeArtworkJpeg {
    param(
        [int]$EpisodeNumber,
        [string]$SourceUrl
    )

    if ([string]::IsNullOrWhiteSpace($SourceUrl)) {
        return $null
    }

    $jpgPath = Join-Path (Get-Location) ('{0}.jpg' -f $EpisodeNumber)
    $downloadPath = Join-Path $env:TEMP ('cloudarmy-episode-{0}-art' -f $EpisodeNumber)
    $ffmpeg = Get-Command ffmpeg -ErrorAction SilentlyContinue

    try {
        Invoke-WebRequest -Uri $SourceUrl -OutFile $downloadPath -UseBasicParsing -MaximumRedirection 5 -ErrorAction Stop
        if ($ffmpeg) {
            & $ffmpeg.Source -y -i $downloadPath -vf 'scale=1400:1400:flags=lanczos,format=yuvj420p' -frames:v 1 -update 1 -q:v 3 $jpgPath | Out-Null
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path $jpgPath)) {
                throw "FFmpeg could not convert artwork for episode $EpisodeNumber"
            }
        }
        elseif ($SourceUrl -match '\.jpe?g($|\?)') {
            Copy-Item -Path $downloadPath -Destination $jpgPath -Force
        }
        else {
            throw "FFmpeg is required to convert artwork for episode $EpisodeNumber"
        }

        Write-Verbose "Saved episode $EpisodeNumber artwork to $jpgPath"
        return Get-PublishedEpisodeImageUrl -EpisodeNumber $EpisodeNumber
    }
    catch {
        Write-Warning "Could not save artwork for episode ${EpisodeNumber}: $($_.Exception.Message)"
        if (Test-Path $jpgPath) {
            return Get-PublishedEpisodeImageUrl -EpisodeNumber $EpisodeNumber
        }
        return $SourceUrl
    }
    finally {
        Remove-Item $downloadPath -Force -ErrorAction SilentlyContinue
    }
}

function Get-LocalMp3DurationSeconds {
    param([string]$Mp3Path)

    $ffprobe = Get-Command ffprobe -ErrorAction SilentlyContinue
    if (-not $ffprobe) {
        return $null
    }

    try {
        $durationText = & $ffprobe.Source -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $Mp3Path
        if ($LASTEXITCODE -eq 0 -and $durationText) {
            $seconds = [double]$durationText
            if ($seconds -gt 0) {
                return [int][Math]::Round($seconds)
            }
        }
    }
    catch {
        Write-Verbose "Could not read MP3 duration for $Mp3Path : $($_.Exception.Message)"
    }

    return $null
}

function Import-PreviousFeedEpisodes {
    param(
        [Parameter(Mandatory = $true)]
        [xml]$PreviousFeed,
        [hashtable]$Map
    )

    foreach ($item in @($PreviousFeed.rss.channel.item)) {
        if (-not $item) { continue }
        $episodeNumber = $null
        if ($item.title -match '^(\d+)\s+') {
            $episodeNumber = [int]$Matches[1]
        }
        if ($null -eq $episodeNumber -or $Map.ContainsKey($episodeNumber)) { continue }

        $durationNode = $item.ChildNodes | Where-Object { $_.LocalName -eq 'duration' } | Select-Object -First 1
        $imageNode = $item.ChildNodes | Where-Object { $_.Prefix -eq 'itunes' -and $_.LocalName -eq 'image' } | Select-Object -First 1
        $imageHref = $null
        if ($imageNode) {
            $imageHref = $imageNode.GetAttribute('href')
            if (-not $imageHref) { $imageHref = $imageNode.InnerText }
        }

        $guidValue = $null
        if ($item.guid) {
            $guidValue = [string]$item.guid.InnerText
        }

        $Map[$episodeNumber] = [pscustomobject]@{
            Guid     = $guidValue
            Duration = if ($durationNode) { [string]$durationNode.InnerText } else { $null }
            Length   = [string]$item.enclosure.length
            Image    = $imageHref
        }
    }
}

function Get-PreviousFeedEpisodeMap {
    param([string]$FeedPath = 'feed.rss')

    $map = @{}

    try {
        $publishedFeed = (git show origin/xml:feed.rss 2>$null) -join "`n"
        if ($publishedFeed) {
            [xml]$publishedXml = $publishedFeed
            Import-PreviousFeedEpisodes -PreviousFeed $publishedXml -Map $map
        }
    }
    catch {
        Write-Verbose "Could not read published xml-branch feed metadata: $($_.Exception.Message)"
    }

    if (Test-Path -Path $FeedPath) {
        try {
            [xml]$previousFeed = Get-Content -Path $FeedPath -Raw
            Import-PreviousFeedEpisodes -PreviousFeed $previousFeed -Map $map
        }
        catch {
            Write-Verbose "Could not read previous feed metadata: $($_.Exception.Message)"
        }
    }

    return $map
}

function Get-CloudArmyPodcastPageData {
    [CmdletBinding()]
    param(
        [string]$PageUri = 'https://cloud.army/podcast/'
    )

    Write-Verbose "Downloading podcast page $PageUri"
    $page = (Invoke-WebRequest -Uri $PageUri -UseBasicParsing -MaximumRedirection 5 -ErrorAction Stop).Content

    $feedTitle = 'CloudArmy Podcast'
    if ($page -match '<title[^>]*>([^<]+)</title>') {
        $pageTitle = [System.Net.WebUtility]::HtmlDecode($Matches[1]).Trim()
        if ($pageTitle) {
            $feedTitle = 'CloudArmy Podcast'
        }
    }

    $description = 'Understanding Consumer Neuroscience — conversations on behavioural science, creativity, research, and decision-making, hosted by Richard Campbell.'
    if ($page -match '<meta\s+name="description"\s+content="([^"]+)"') {
        $description = [System.Net.WebUtility]::HtmlDecode($Matches[1]).Trim()
    }

    $jsonStart = $page.IndexOf('[{\"slug\":\"')
    if ($jsonStart -lt 0) {
        throw "Episode JSON data feed was not found on $PageUri"
    }

    $escapedSlice = $page.Substring($jsonStart, [Math]::Min(250000, $page.Length - $jsonStart))
    $jsonSlice = ConvertFrom-JsEscapedString -Text $escapedSlice
    $jsonEnd = Get-JsonArrayEndIndex -JsonText $jsonSlice
    if ($jsonEnd -lt 0) {
        throw "Episode JSON data feed on $PageUri could not be parsed"
    }

    $json = $jsonSlice.Substring(0, $jsonEnd + 1)
    # Next.js can emit raw line breaks inside summary strings; keep them JSON-safe.
    $json = $json -replace "`r`n", '\n' -replace "`n", '\n' -replace "`r", '\n'

    $parsedEpisodes = ConvertFrom-Json -InputObject $json
    $episodes = @($parsedEpisodes)
    if ($episodes.Count -eq 1 -and $episodes[0] -is [System.Array]) {
        $episodes = @($episodes[0])
    }
    if ($episodes.Count -eq 0) {
        throw "Episode JSON data feed on $PageUri contained no episodes"
    }

    Write-Verbose "Loaded $($episodes.Count) episodes from website JSON data feed"

    return [pscustomobject]@{
        PageUri     = $PageUri
        FeedTitle   = $feedTitle
        Description = $description
        Episodes    = $episodes
    }
}

function Get-RSSEntryForPageDataItem {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)]
        [PSObject]$Item,

        [hashtable]$PreviousEpisodes = @{}
    )

    process {
        $localMp3Path = Get-LocalEpisodeMp3Path -EpisodeNumber ([int]$Item.number)
        $hasLocalMp3 = Test-Path -Path $localMp3Path
        if (-not (Test-HasRemoteAudioUrl -Item $Item) -and -not $hasLocalMp3) {
            Write-Warning "Skipping episode $($Item.number) '$($Item.title)' because the JSON data feed has no audio URL and no local $($Item.number).mp3 file is present"
            return
        }
        if ([string]::IsNullOrWhiteSpace($Item.summary)) {
            Write-Warning "Episode $($Item.number) '$($Item.title)' is missing summary in the JSON data feed"
        }
        if ([string]::IsNullOrWhiteSpace($Item.image)) {
            Write-Warning "Episode $($Item.number) '$($Item.title)' is missing image in the JSON data feed"
        }

        $previous = $null
        if ($PreviousEpisodes.ContainsKey([int]$Item.number)) {
            $previous = $PreviousEpisodes[[int]$Item.number]
        }

        $itemTitle = ConvertTo-RssText -Text ("{0} {1}" -f $Item.number, $Item.title)
        $itemSummary = ConvertTo-RssText -Text $Item.summary
        $itemLink = ConvertTo-AbsoluteCloudArmyUrl -Url ("/podcast/episode/{0}/" -f $Item.slug)
        $itemDate = [datetime]::ParseExact([string]$Item.publishedAt, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal)
        $itemGuid = if ($previous -and $previous.Guid) { $previous.Guid } else { [string]$Item.slug }
        $sourceImage = ConvertTo-AbsoluteCloudArmyUrl -Url $Item.image
        if (-not $sourceImage -and $previous -and $previous.Image) {
            $sourceImage = $previous.Image
        }
        $itemImage = Save-EpisodeArtworkJpeg -EpisodeNumber ([int]$Item.number) -SourceUrl $sourceImage
        if (-not $itemImage) {
            $itemImage = $sourceImage
        }

        $itemDuration = $null
        $itemLength = $null
        if (Test-HasRemoteAudioUrl -Item $Item) {
            $itemAudio = [string]$Item.audioUrl
            $itemLength = Get-AudioContentLength -AudioUrl $itemAudio
        }
        else {
            $itemAudio = Get-PublishedEpisodeAudioUrl -EpisodeNumber ([int]$Item.number)
            $itemLength = [string](Get-Item -Path $localMp3Path).Length
            $itemDuration = Get-LocalMp3DurationSeconds -Mp3Path $localMp3Path
            Write-Verbose "Using local audio file $($Item.number).mp3 as $itemAudio for episode $($Item.number)"
        }

        if (-not $itemDuration -and $previous -and $previous.Duration) {
            $itemDuration = $previous.Duration
        }
        if (-not $itemDuration) {
            $itemDuration = ConvertFrom-DurationLabel -DurationLabel $Item.durationLabel
        }

        if (-not $itemLength -and $previous -and $previous.Length) {
            $itemLength = $previous.Length
        }
        if (-not $itemLength) {
            $itemLength = '0'
        }

        $subtitleSource = if ($Item.summary) { $Item.summary } else { $Item.title }
        if ($subtitleSource.Length -gt 255) {
            $subtitleSource = $subtitleSource.Substring(0, 252).TrimEnd() + '...'
        }
        $itemSubtitle = ConvertTo-RssText -Text $subtitleSource

        $rssItem = @(
            '<item>'
            "<title>$itemTitle</title>"
            "<description>$itemSummary</description>"
            "<itunes:subtitle>$itemSubtitle</itunes:subtitle>"
            "<itunes:summary>$itemSummary</itunes:summary>"
            "<pubDate>$($itemDate.ToString('yyyy-MM-ddTHH:mm:ssZ'))</pubDate>"
            "<itunes:duration>$itemDuration</itunes:duration>"
            "<itunes:episode>$($Item.number)</itunes:episode>"
            "<itunes:season>$($Item.season)</itunes:season>"
            "<enclosure url=""$itemAudio"" length=""$itemLength"" type=""audio/mpeg""/>"
            "<guid isPermaLink=""false"">$itemGuid</guid>"
            "<link>$itemLink</link>"
            '<itunes:explicit>no</itunes:explicit>'
            "<itunes:image href=""$itemImage""/>"
            '<itunes:author>Cloud.Army</itunes:author>'
            '</item>'
        ) -join ''

        Write-Verbose "Item $itemTitle added to feed with image $itemImage"
        return $rssItem
    }
}

function Get-RSSFeedFromCloudArmyWebSite {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string]$CustomFeedIconUrl = $null,
        [int]$MaxEpisodes = 50,
        [string]$PreviousFeedPath = 'feed.rss'
    )

    $pageData = Get-CloudArmyPodcastPageData
    $feedIconUrl = if ($CustomFeedIconUrl) {
        $CustomFeedIconUrl
    }
    else {
        'https://image.simplecastcdn.com/images/34f8c09c-10f7-49c5-bead-5168cb3e8394/b31a104e-a28a-4fb6-980b-28cab2bb503d/ucn-logo-image.jpg'
    }

    $itemCollection = @($pageData.Episodes | Sort-Object -Property number -Descending)
    if ($MaxEpisodes -gt 0) {
        $itemCollection = @($itemCollection | Select-Object -First $MaxEpisodes)
    }

    $previousEpisodes = Get-PreviousFeedEpisodeMap -FeedPath $PreviousFeedPath
    $pageDate = [datetime]::UtcNow
    $latestPublished = $itemCollection |
        Where-Object {
            $_.publishedAt -and (
                (Test-HasRemoteAudioUrl -Item $_) -or
                (Test-Path -Path (Get-LocalEpisodeMp3Path -EpisodeNumber ([int]$_.number)))
            )
        } |
        Sort-Object { [datetime]$_.publishedAt } -Descending |
        Select-Object -First 1
    if ($latestPublished) {
        $pageDate = [datetime]::ParseExact([string]$latestPublished.publishedAt, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal)
    }

    $encodedTitle = ConvertTo-RssText -Text $pageData.FeedTitle
    $encodedDescription = ConvertTo-RssText -Text $pageData.Description
    $encodedPageUri = ConvertTo-RssText -Text $pageData.PageUri
    $encodedIcon = ConvertTo-RssText -Text $feedIconUrl

    $rssOpen = @"
<?xml version="1.0" encoding="UTF-8"?><rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:atom="http://www.w3.org/2005/Atom"><channel><title>$encodedTitle</title><link>$encodedPageUri</link><description>$encodedDescription</description><itunes:summary>$encodedDescription</itunes:summary><itunes:author>Cloud.Army</itunes:author><itunes:owner><itunes:name>$encodedTitle</itunes:name><itunes:email>info@cloud.army</itunes:email></itunes:owner><language>en</language><image><url>$encodedIcon</url><title>$encodedTitle</title><link>$encodedPageUri</link><width>764</width><height>764</height></image><itunes:image href="$encodedIcon"/><atom:link href="https://raw.githubusercontent.com/RolfEleveld/Cloud.Army.Rss.Processor/xml/feed.rss" rel="self" type="application/rss+xml"/><copyright>© Cloud.Army</copyright><pubDate>$($pageDate.ToString('yyyy-MM-ddTHH:mm:ssZ'))</pubDate><itunes:category text="Technology"/><itunes:category text="Business"/><itunes:explicit>no</itunes:explicit>
"@

    $rssItems = foreach ($item in $itemCollection) {
        Get-RSSEntryForPageDataItem -Item $item -PreviousEpisodes $previousEpisodes
    }

    $rss = $rssOpen + ($rssItems -join '') + '</channel></rss>'
    Write-Verbose "RSS feed created with length $($rss.Length)"
    return $rss
}

try {
    Write-Host 'Generating CloudArmy Podcast RSS feed...'
    $rssContent = Get-RSSFeedFromCloudArmyWebSite -Verbose
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText((Join-Path (Get-Location) 'feed.rss'), $rssContent, $utf8NoBom)
    Write-Host 'RSS feed successfully created: feed.rss'
    Write-Host "Feed length: $($rssContent.Length) characters"
}
catch {
    Write-Error "Failed to generate RSS feed: $($_.Exception.Message)"
    exit 1
}
