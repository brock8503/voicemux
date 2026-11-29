import { defineConfig } from '@playwright/test'

// Appetize runs the simulator; this runner only drives it. BUILD_ID picks the uploaded build ('demo' is Appetize's
// sample app, for checking the account and the client before VoiceMux is uploaded).
export default defineConfig({
  testDir: './tests',
  timeout: 120_000,
  workers: 1,
  reporter: [['line'], ['html', { open: 'never' }]],
  use: {
    trace: 'retain-on-failure',
    baseURL: 'https://appetize.io',
    // @ts-expect-error Appetize's session config.
    config: {
      buildId: process.env.BUILD_ID ?? 'demo',
      device: process.env.APPETIZE_DEVICE ?? 'iphone16pro',
    },
  },
})
