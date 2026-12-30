# Cloud.Army.Rss.Processor

This repository builds a podcast RSS feed for the CloudArmy show *Understanding Consumer Neuroscience*. Podcast apps cannot subscribe to the website pages directly, so the processor reads the public episode data published on [cloud.army/podcast](https://cloud.army/podcast/) and writes a standard RSS 2.0 feed with iTunes podcast tags.

The `main` branch holds the feed builder. Generated files such as `feed.rss`, recorded MP3 audio, and episode artwork are published on the `xml` branch. A scheduled Azure DevOps pipeline regenerates those files on `xml` when the content changes. Podcast players can then subscribe to the published feed URL.

## Purpose

The CloudArmy website lists every episode with a title, summary, artwork, publish date, and media link. Those pages are meant for people browsing in a browser. Podcast catchers need a machine-readable feed that includes:

- a stable episode identifier
- an audio enclosure URL
- episode artwork
- a summary
- duration and file size

This processor turns the website episode data into that feed, including the per-episode image and summary from the JSON payload embedded in the podcast page.

## How it works

1. `Record-VideoEpisodeAudio.ps1` looks for episodes that have a YouTube id and no `audioUrl`. For each missing local file, it plays the video on the build machine, records the default playback device, and writes `<episode number>.mp3`.
2. `MakeFeed.ps1` downloads `https://cloud.army/podcast/`.
3. The script extracts the episode JSON array from the Next.js page payload. Each episode object includes fields such as `slug`, `title`, `number`, `season`, `summary`, `publishedAt`, `durationLabel`, `image`, `audioUrl`, and `youtubeId`.
4. Episodes are sorted newest first. For each episode that has an `audioUrl`, or a local `<episode number>.mp3`, the script writes an RSS `<item>` with:
   - title and episode number
   - `description` and `itunes:summary` copied from the JSON `summary`
   - `itunes:image` pointing at a unique JPEG copy of the JSON `image`, published as `<episode number>.jpg`
   - an audio enclosure using the JSON `audioUrl`, or the fully qualified URL of `<episode number>.mp3` on the published `xml` branch
   - a link to the episode page on cloud.army
5. Existing GUIDs and durations are reused from the previous `feed.rss`, and from the published `xml` branch feed when available, so podcast apps keep treating an episode as the same item after a rebuild.
6. Each episode image is downloaded from the website JSON URL and saved as `<episode number>.jpg`. The JPEG is scaled to 1400x1400 so podcast apps can show the unique episode artwork. WebP sources are converted during that step.
7. Remote audio file size is read with an HTTP `HEAD` request. Local MP3 size is read from the checked-in file, and duration is read with `ffprobe` when available.
8. The finished XML is written to `feed.rss`.
9. `Test-RSSFeed.ps1 -TestValidation` checks that the feed contains channel metadata and that every episode has an enclosure, image, and summary.

The Azure pipeline in `azure-pipeline-cloud.army.feed.rss.updater.yml` runs every day at midnight on the self-hosted `HomePool` agent. It records any missing video-only episode audio, regenerates `feed.rss`, compares a checksum with the previous file, and commits plus pushes to `xml` only when the feed, MP3 files, or episode JPEG artwork changed.

Published feed:

```text
https://raw.githubusercontent.com/RolfEleveld/Cloud.Army.Rss.Processor/xml/feed.rss
```

Recorded episode audio is published next to that feed, and the enclosure uses the fully qualified file URL:

```text
https://raw.githubusercontent.com/RolfEleveld/Cloud.Army.Rss.Processor/xml/31.mp3
```

Podcast apps need that absolute URL to download the episode from the published feed.

## Video-only episodes

Podcast RSS items need an audio enclosure. Some newer episodes are published as video first. Episode 31, *Financial Disclosure and Neuroscience with Ziba Goddard*, currently has a YouTube URL (`youtubeId` / embed) and no `audioUrl`.

When the website JSON provides a video URL and does not provide an audio-only URL, the processor records the audio on the build machine:

1. Playwright opens the YouTube watch page in headed Microsoft Edge and starts playback.
2. A WASAPI loopback recorder captures the default Windows playback device to a temporary WAV file.
3. FFmpeg encodes that WAV as `<episode number>.mp3` in the repository root.
4. `MakeFeed.ps1` includes the episode and sets the enclosure URL to `https://raw.githubusercontent.com/RolfEleveld/Cloud.Army.Rss.Processor/xml/<episode number>.mp3`.

The recording runs in real time, so a 25-minute episode occupies the agent for about 25 minutes. The build agent needs a logged-on desktop session, an audible default playback device, and no other audio playing on that device during capture. Existing `<episode number>.mp3` files are reused unless `-Force` is passed.

Playwright can open and play the video. It does not transcode media by itself. The MP3 is produced by capturing playback audio and encoding it with FFmpeg.

If a video-only episode has no local MP3 yet, `MakeFeed.ps1` skips that episode and writes a warning.

## Dependencies

| Dependency | Why it is needed |
| --- | --- |
| PowerShell 7 (`pwsh`) | Runs `MakeFeed.ps1`, `Record-VideoEpisodeAudio.ps1`, and `Test-RSSFeed.ps1`. The Azure pipeline task is configured with `pwsh: true`. |
| Network access to `cloud.army` | Downloads the podcast page and episode artwork URLs. |
| Network access to the Simplecast CDN | Reads remote audio enclosure URLs and file sizes. |
| Network access to YouTube | Plays video-only episodes so their audio can be recorded. |
| Network access to the channel artwork URL | The feed references the public show image. |
| Node.js, Playwright, and Microsoft Edge | Opens and plays video-only episodes in a browser with the codecs YouTube needs. |
| FFmpeg / ffprobe | Encodes captured WAV audio as MP3, converts episode artwork to JPEG, and reads local MP3 duration. |
| Windows WASAPI playback device | Loopback capture records the default output device while the video plays. |
| Interactive desktop session | Headed Chromium playback and audible loopback capture need a logged-on Windows session. |
| Git | The pipeline commits an updated `feed.rss`, episode MP3 files, and episode JPEG artwork to the `xml` branch. `main` keeps the builder only. The generator also reads the published `xml` feed to preserve episode GUIDs. |
| Azure DevOps self-hosted agent (`HomePool`) | Runs the scheduled feed update. |

The website JSON is the source of truth. If CloudArmy changes the podcast page structure or stops embedding the episode array, `MakeFeed.ps1` will fail until the extractor is updated.

## Local use

Install the browser dependency once:

```powershell
npm install
```

Microsoft Edge must already be installed. Playwright uses that browser so YouTube playback can continue for the full episode.

Record audio for video-only episodes:

```powershell
pwsh -NoProfile -File .\Record-VideoEpisodeAudio.ps1
```

Generate the feed:

```powershell
pwsh -NoProfile -File .\MakeFeed.ps1
```

Validate the generated file:

```powershell
pwsh -NoProfile -File .\Test-RSSFeed.ps1 -TestValidation
```

Review `feed.rss`, any new `<episode number>.mp3` files, and the generated `<episode number>.jpg` artwork before publishing them on `xml`. Keep those generated files off `main`. A successful local run writes episode items that keep the website JSON summary and image. Video-only episodes appear in the feed after their MP3 has been recorded.

## Repository layout

| File | Role |
| --- | --- |
| `Record-VideoEpisodeAudio.ps1` | Plays video-only episodes and writes `<episode number>.mp3`. |
| `play-episode-video.js` | Playwright helper that opens YouTube and waits for playback to finish. |
| `WasapiLoopbackRecorder.cs` | Captures the default Windows playback device to WAV. |
| `MakeFeed.ps1` | Downloads the podcast page, reads the episode JSON, and writes `feed.rss`. |
| `Test-RSSFeed.ps1` | Validates the generated feed for podcast-player compatibility. |
| `feed.rss` | The generated RSS document, published on the `xml` branch. |
| `<episode number>.mp3` | Recorded audio for a video-only episode, published on `xml` and referenced by a fully qualified enclosure URL. |
| `<episode number>.jpg` | Unique episode artwork, published on `xml` next to the feed. |
| `package.json` | Node dependency list for Playwright. |
| `azure-pipeline-cloud.army.feed.rss.updater.yml` | Daily build that records missing episode audio, regenerates the feed, and publishes when it changes. |
| `LICENSE` | MIT license. |

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE).
