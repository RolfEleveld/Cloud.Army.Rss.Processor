const { chromium } = require('playwright');

function parseArgs(argv) {
  const args = {
    url: '',
    durationMs: 0,
    headed: true
  };

  for (let i = 2; i < argv.length; i++) {
    const key = argv[i];
    const value = argv[i + 1];
    if (key === '--url') {
      args.url = value;
      i++;
    } else if (key === '--duration-ms') {
      args.durationMs = Number(value);
      i++;
    } else if (key === '--headless') {
      args.headed = false;
    }
  }

  if (!args.url) {
    throw new Error('Missing --url');
  }

  return args;
}

async function addYouTubeConsentCookies(context) {
  await context.addCookies([
    { name: 'CONSENT', value: 'YES+', domain: '.youtube.com', path: '/' },
    { name: 'SOCS', value: 'CAISNQgDEitib3FfaWRlbnRpdHlmcm9udGVuZHVpc2VydmVyXzIwMjQwMzE5LjA4X3AwGgJlbiACGgYIgJnSrwY', domain: '.youtube.com', path: '/' }
  ]);
}

async function dismissConsent(page) {
  const consent = page.locator('text=Before you continue to YouTube');
  if (!(await consent.count())) {
    return;
  }

  const accept = page.getByRole('button', { name: 'Accept all' });
  if (await accept.count()) {
    await accept.first().click({ timeout: 3000 }).catch(async () => {
      await page.locator('button:has-text("Accept all")').first().click({ force: true });
    });
    await page.waitForTimeout(1500);
  }
}

async function getVideoState(page) {
  return page.evaluate(() => {
    const video = document.querySelector('video.html5-main-video') || document.querySelector('video');
    const consent = !!(document.body && document.body.innerText.includes('Before you continue to YouTube'));
    if (!video) {
      return { found: false, paused: true, ended: false, currentTime: 0, duration: 0, muted: true, consent };
    }
    return {
      found: true,
      paused: video.paused,
      ended: video.ended,
      currentTime: video.currentTime,
      duration: video.duration || 0,
      muted: video.muted,
      consent
    };
  });
}

async function ensurePlaying(page) {
  await dismissConsent(page);

  const unmute = page.locator('button.ytp-unmute, .ytp-unmute');
  if (await unmute.count()) {
    await unmute.first().click({ force: true }).catch(() => {});
  }

  const state = await getVideoState(page);
  if (!state.found || state.paused) {
    const playButton = page.locator('button.ytp-large-play-button, button.ytp-play-button[aria-label="Play"]');
    if (await playButton.count()) {
      await playButton.first().click({ force: true }).catch(() => {});
    } else {
      await page.keyboard.press('k').catch(() => {});
    }
  }

  await page.evaluate(() => {
    const video = document.querySelector('video.html5-main-video') || document.querySelector('video');
    if (video) {
      video.muted = false;
      video.volume = 1;
      const playResult = video.play();
      if (playResult && typeof playResult.catch === 'function') {
        playResult.catch(() => {});
      }
    }
  }).catch(() => {});
}

async function waitForPlaybackEnd(page, durationMs) {
  const started = Date.now();
  const timeoutMs = Math.max(durationMs + 30000, 45000);
  let lastTime = 0;
  let stalledChecks = 0;
  let lastLog = 0;

  while (Date.now() - started < timeoutMs) {
    const state = await getVideoState(page);
    if (Date.now() - lastLog >= 30000) {
      console.log(`playback ${state.currentTime.toFixed(1)}/${state.duration.toFixed(1)} paused=${state.paused} muted=${state.muted} consent=${state.consent}`);
      lastLog = Date.now();
    }

    if (state.found && (state.ended || (state.duration > 0 && state.currentTime >= state.duration - 0.5))) {
      console.log(`playback finished at ${state.currentTime.toFixed(1)}s`);
      return state;
    }

    const playbackError = await page.locator('text=Something went wrong').count();
    if (playbackError) {
      console.log('YouTube playback error detected, reloading');
      await page.reload({ waitUntil: 'domcontentloaded', timeout: 60000 });
      await page.waitForTimeout(1500);
      await ensurePlaying(page);
    }

    if (state.consent || !state.found || state.paused || state.muted) {
      await ensurePlaying(page);
    }

    if (state.found && state.currentTime <= lastTime + 0.05) {
      stalledChecks += 1;
      if (stalledChecks >= 5) {
        await ensurePlaying(page);
        stalledChecks = 0;
      }
    } else {
      stalledChecks = 0;
      lastTime = state.currentTime;
    }

    await page.waitForTimeout(1000);
  }

  throw new Error('Timed out waiting for video playback to finish.');
}

(async () => {
  const args = parseArgs(process.argv);
  const browser = await chromium.launch({
    channel: 'msedge',
    headless: !args.headed,
    ignoreDefaultArgs: ['--enable-automation'],
    args: [
      '--autoplay-policy=no-user-gesture-required',
      '--disable-blink-features=AutomationControlled',
      '--disable-backgrounding-occluded-windows',
      '--disable-renderer-backgrounding',
      '--disable-background-timer-throttling',
      '--disable-features=PreloadMediaEngagementData,MediaEngagementBypassAutoplayPolicies'
    ]
  });

  const context = await browser.newContext({ viewport: { width: 1280, height: 800 } });
  await addYouTubeConsentCookies(context);
  const page = await context.newPage();
  await page.goto(args.url, { waitUntil: 'domcontentloaded', timeout: 60000 });
  await page.bringToFront();
  await dismissConsent(page);
  await page.waitForTimeout(1500);
  await ensurePlaying(page);

  const startState = await getVideoState(page);
  if (!startState.found) {
    throw new Error('YouTube video element was not found.');
  }

  console.log(`playback started ${startState.currentTime.toFixed(1)}/${startState.duration.toFixed(1)} paused=${startState.paused} muted=${startState.muted} consent=${startState.consent}`);
  await waitForPlaybackEnd(page, args.durationMs || Math.round((startState.duration || 0) * 1000));
  await browser.close();
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
