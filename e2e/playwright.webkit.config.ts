import { defineConfig, devices } from '@playwright/test';
import base from './playwright.config';

// WebKit with the iPhone 14 profile (Safari's engine, a phone's viewport, touch). Used by
// `scripts/check.sh webkit` through e2e/run.sh with YAP_E2E_WEBKIT=1, which runs it in Playwright's
// own image so no browser has to be installed on the host.
export default defineConfig({
  ...base,
  // The base config's launch options (a Chromium channel, for the host-map option) do not apply.
  use: { ...base.use, ...devices['iPhone 14'], channel: undefined, launchOptions: {} },
  projects: [{ name: 'webkit-iphone-14', use: { ...devices['iPhone 14'] } }],
});
