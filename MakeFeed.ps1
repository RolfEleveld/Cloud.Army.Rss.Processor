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

function Test-HasYouTubeId {
    param($Item)

    return $Item.youtubeId -and $Item.youtubeId -ne '$undefined'
}

function Get-YouTubeWatchUrl {
    param([string]$YouTubeId)

    return 'https://www.youtube.com/watch?v={0}' -f $YouTubeId
}

function Test-RemoteUrlExists {
    param([string]$Url)

    if ([string]::IsNullOrWhiteSpace($Url)) {
        return $false
    }

    try {
        $response = Invoke-WebRequest -Uri $Url -Method Head -UseBasicParsing -MaximumRedirection 5 -ErrorAction Stop
        return [int]$response.StatusCode -ge 200 -and [int]$response.StatusCode -lt 400
    }
    catch {
        return $false
    }
}

function Get-OriginalEpisodeImageUrl {
    param([string]$SourceUrl)

    $absoluteUrl = ConvertTo-AbsoluteCloudArmyUrl -Url $SourceUrl
    if (-not $absoluteUrl) {
        return $null
    }

    if ($absoluteUrl -match '\.jpe?g($|\?)') {
        return $absoluteUrl
    }

    $jpegCandidate = $absoluteUrl -replace '\.(webp|png)($|\?)', '.jpg$2'
    if ($jpegCandidate -ne $absoluteUrl -and (Test-RemoteUrlExists -Url $jpegCandidate)) {
        Write-Verbose "Using original JPEG artwork $jpegCandidate"
        return $jpegCandidate
    }

    Write-Verbose "No original JPEG artwork found for $absoluteUrl; using the source image URL"
    return $absoluteUrl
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
        $hasAudio = Test-HasRemoteAudioUrl -Item $Item
        $hasVideo = Test-HasYouTubeId -Item $Item
        if (-not $hasAudio -and -not $hasVideo) {
            Write-Warning "Skipping episode $($Item.number) '$($Item.title)' because the JSON data feed has no audio URL and no YouTube id"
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
        $videoUrl = $null
        if (-not $hasAudio -and $hasVideo) {
            $videoUrl = Get-YouTubeWatchUrl -YouTubeId ([string]$Item.youtubeId)
        }
        $summaryText = [string]$Item.summary
        if ($videoUrl) {
            $summaryText = ('{0} Watch the video: {1}' -f $summaryText, $videoUrl).Trim()
        }
        $itemSummary = ConvertTo-RssText -Text $summaryText
        $itemLink = if ($videoUrl) { $videoUrl } else { ConvertTo-AbsoluteCloudArmyUrl -Url ("/podcast/episode/{0}/" -f $Item.slug) }
        $itemDate = [datetime]::ParseExact([string]$Item.publishedAt, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal)
        $itemGuid = if ($previous -and $previous.Guid) { $previous.Guid } else { [string]$Item.slug }
        $sourceImage = ConvertTo-AbsoluteCloudArmyUrl -Url $Item.image
        if (-not $sourceImage -and $previous -and $previous.Image) {
            $sourceImage = $previous.Image
        }
        $itemImage = Get-OriginalEpisodeImageUrl -SourceUrl $sourceImage
        if (-not $itemImage) {
            $itemImage = $sourceImage
        }

        $itemDuration = $null
        $itemLength = $null
        $itemAudio = $null
        if ($hasAudio) {
            $itemAudio = [string]$Item.audioUrl
            $itemLength = Get-AudioContentLength -AudioUrl $itemAudio
        }
        elseif ($videoUrl) {
            Write-Verbose "Using YouTube video link $videoUrl for episode $($Item.number)"
        }

        if (-not $itemDuration -and $previous -and $previous.Duration) {
            $itemDuration = $previous.Duration
        }
        if (-not $itemDuration) {
            $itemDuration = ConvertFrom-DurationLabel -DurationLabel $Item.durationLabel
        }

        if ($hasAudio) {
            if (-not $itemLength -and $previous -and $previous.Length) {
                $itemLength = $previous.Length
            }
            if (-not $itemLength) {
                $itemLength = '0'
            }
        }

        $subtitleSource = if ($Item.summary) { $Item.summary } else { $Item.title }
        if ($subtitleSource.Length -gt 255) {
            $subtitleSource = $subtitleSource.Substring(0, 252).TrimEnd() + '...'
        }
        $itemSubtitle = ConvertTo-RssText -Text $subtitleSource

        $rssItemParts = @(
            '<item>'
            "<title>$itemTitle</title>"
            "<description>$itemSummary</description>"
            "<itunes:subtitle>$itemSubtitle</itunes:subtitle>"
            "<itunes:summary>$itemSummary</itunes:summary>"
            "<pubDate>$($itemDate.ToString('yyyy-MM-ddTHH:mm:ssZ'))</pubDate>"
            "<itunes:duration>$itemDuration</itunes:duration>"
            "<itunes:episode>$($Item.number)</itunes:episode>"
            "<itunes:season>$($Item.season)</itunes:season>"
        )
        if ($hasAudio) {
            $rssItemParts += "<enclosure url=""$itemAudio"" length=""$itemLength"" type=""audio/mpeg""/>"
        }
        $rssItemParts += @(
            "<guid isPermaLink=""false"">$itemGuid</guid>"
            "<link>$itemLink</link>"
            '<itunes:explicit>no</itunes:explicit>'
            "<itunes:image href=""$itemImage""/>"
            '<itunes:author>Cloud.Army</itunes:author>'
            '</item>'
        )

        Write-Verbose "Item $itemTitle added to feed with image $itemImage"
        return ($rssItemParts -join '')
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
                (Test-HasYouTubeId -Item $_)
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
