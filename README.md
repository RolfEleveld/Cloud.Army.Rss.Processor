# Cloud.Army.Rss.Processor

This repository builds a podcast RSS feed for the CloudArmy show *Understanding Consumer Neuroscience*. Podcast apps cannot subscribe to the website pages directly, so the processor reads the public episode data published on [cloud.army/podcast](https://cloud.army/podcast/) and writes a standard RSS 2.0 feed with iTunes podcast tags.

The `main` branch holds the feed builder. The generated `feed.rss` file is published on the `xml` branch. A scheduled Azure DevOps pipeline regenerates that file on `xml` when the content changes. Podcast players can then subscribe to the published feed URL.

## Purpose

The CloudArmy website lists every episode with a title, summary, artwork, publish date, and media link. Those pages are meant for people browsing in a browser. Podcast catchers need a machine-readable feed that includes:

- a stable episode identifier
- an audio enclosure URL, or a video link when the episode is video-only
- episode artwork
- a summary
- duration and file size

This processor turns the website episode data into that feed, including the per-episode image and summary from the JSON payload embedded in the podcast page.

## How it works

1. `MakeFeed.ps1` downloads `https://cloud.army/podcast/`.
2. The script extracts the episode JSON array from the Next.js page payload. Each episode object includes fields such as `slug`, `title`, `number`, `season`, `summary`, `publishedAt`, `durationLabel`, `image`, `audioUrl`, and `youtubeId`.
3. Episodes are sorted newest first. For each episode that has an `audioUrl` or a `youtubeId`, the script writes an RSS `<item>` with:
   - title and episode number
   - `description` and `itunes:summary` copied from the JSON `summary`
   - `itunes:image` pointing at the original website image, using a JPEG URL when that original JPEG is available
   - an audio enclosure using the JSON `audioUrl`, or a YouTube watch link when the episode is video-only
   - a link to the episode page on cloud.army, or to the YouTube video when there is no audio enclosure
4. Existing GUIDs and durations are reused from the previous `feed.rss`, and from the published `xml` branch feed when available, so podcast apps keep treating an episode as the same item after a rebuild.
5. Episode artwork is not downloaded or republished. The feed uses the original `cloud.army` image URL. If the JSON image is WebP or PNG, the script checks for a sibling `.jpg` file and uses that JPEG when it exists.
6. Remote audio file size is read with an HTTP `HEAD` request.
7. The finished XML is written to `feed.rss`.
8. `Test-RSSFeed.ps1 -TestValidation` checks that the feed contains channel metadata and that every episode has an image, a summary, and either an audio enclosure or a YouTube link.

The Azure pipeline in `azure-pipeline-cloud.army.feed.rss.updater.yml` runs every day at midnight on the self-hosted `HomePool` agent. It regenerates `feed.rss`, compares a checksum with the previous file, and commits plus pushes to `xml` only when the feed changed.

Published feed:

```text
https://raw.githubusercontent.com/RolfEleveld/Cloud.Army.Rss.Processor/xml/feed.rss
```

## Video-only episodes

Some newer episodes are published as video first. Episode 31, *Financial Disclosure and Neuroscience with Ziba Goddard*, currently has a YouTube URL (`youtubeId` / embed) and no `audioUrl`.

When the website JSON provides a YouTube id and does not provide an audio-only URL, the processor does not convert the video to MP3. It includes the episode in the feed and marks it with the original YouTube watch link:

```text
https://www.youtube.com/watch?v=<youtubeId>
```

That URL is written to the item `<link>`, and the same watch link is added to the episode description and summary.

## Dependencies

| Dependency | Why it is needed |
| --- | --- |
| PowerShell 7 (`pwsh`) | Runs `MakeFeed.ps1` and `Test-RSSFeed.ps1`. The Azure pipeline task is configured with `pwsh: true`. |
| Network access to `cloud.army` | Downloads the podcast page and checks original episode artwork URLs. |
| Network access to the Simplecast CDN | Reads remote audio enclosure URLs and file sizes. |
| Network access to the channel artwork URL | The feed references the public show image. |
| Git | The pipeline commits an updated `feed.rss` to the `xml` branch. `main` keeps the builder only. The generator also reads the published `xml` feed to preserve episode GUIDs. |
| Azure DevOps self-hosted agent (`HomePool`) | Runs the scheduled feed update. |

The website JSON is the source of truth. If CloudArmy changes the podcast page structure or stops embedding the episode array, `MakeFeed.ps1` will fail until the extractor is updated.

## Local use

Generate the feed:

```powershell
pwsh -NoProfile -File .\MakeFeed.ps1
```

Validate the generated file:

```powershell
pwsh -NoProfile -File .\Test-RSSFeed.ps1 -TestValidation
```

Review `feed.rss` before publishing it on `xml`. Keep that generated file off `main`. A successful local run writes episode items that keep the website JSON summary and original image URL. Video-only episodes appear in the feed with a YouTube watch link.

## Repository layout

| File | Role |
| --- | --- |
| `MakeFeed.ps1` | Downloads the podcast page, reads the episode JSON, and writes `feed.rss`. |
| `Test-RSSFeed.ps1` | Validates the generated feed for podcast-player compatibility. |
| `feed.rss` | The generated RSS document, published on the `xml` branch. |
| `azure-pipeline-cloud.army.feed.rss.updater.yml` | Daily build that regenerates the feed and publishes it when it changes. |
| `LICENSE` | MIT license. |

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE).
