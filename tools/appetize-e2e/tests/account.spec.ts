import { test, expect } from '@appetize/playwright'

// Task 1 of the Appetize trial: a session starts on the account and the app draws something.
test('a session starts and shows the app', async ({ session }) => {
  const shot = await session.screenshot()
  expect(shot.data.length).toBeGreaterThan(0)
})
