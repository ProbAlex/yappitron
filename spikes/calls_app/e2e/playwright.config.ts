import { defineConfig } from '@playwright/test';

// Chromium 1255 is the cached build; Playwright 1.66 expects 1259, so point at the cached binary.
const executablePath =
  process.env.CHROME_PATH ??
  `${process.env.HOME}/.cache/ms-playwright/chromium-1255/chrome-linux64/chrome`;

export default defineConfig({
  testDir: '.',
  testMatch: '*.spec.ts',
  workers: 1,
  timeout: 300_000,
  reporter: [['list']],
  use: {
    headless: false, // needs DISPLAY (Xvfb); headless screen capture is not reliable
    launchOptions: {
      executablePath,
      args: [
        '--use-fake-ui-for-media-stream',
        '--use-fake-device-for-media-stream',
        '--auto-select-desktop-capture-source=Entire screen',
        '--auto-accept-this-tab-capture',
        '--enable-usermedia-screen-capturing',
        '--no-sandbox',
      ],
    },
  },
});
