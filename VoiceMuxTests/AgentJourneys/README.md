# Agent journeys

Each agent UI test (`VoiceMuxUITests/AgentUITests.swift`, `AgentE2ETests.swift`) comes in two versions:

- **Fast, here:** an in-process twin on the real root model, tool router and approval coordinator, with the UI test's
  bundled agent script and its tmux. It runs in the unit tests, so it is part of the gate that verifies and lands
  every change. Its doc comment names its original (`/// AgentUITests.testX: ...`).
- **Slow, full:** the XCUITest original, unchanged. It runs nightly (`ci.yml`'s schedule) and by hand, and checks what
  only the real screen can: gestures, layout, frames, focus and the keyboard.

An original whose twin was proven to pin the same behaviour is retired: a small break in the app code it guards turned
both it and its twin red, and both went green without it. Its twin then says `Replaces the retired UI test ...`
instead of naming a live original; the retired ones are listed at the end.

A twin reads what its original reads from the source the view draws from: the dock's text from `AgentDockSummary`,
an approval card from `AgentApprovalCardStore`, the voice screen from `AgentVoiceView`'s helpers, outlines from
`AgentHighlightModel`. A tap becomes the call the view makes for it. `AgentJourneyHarness.swift` builds the journey:
the seeded `ui-test` session on `UI Test Server`, recorded control calls, a fixed microphone answer, and the UI tests'
`VOICEMUX_UI_TEST_AGENT_*` settings.

`scripts/check_agent_journey_map.sh` fails when an original has neither a twin nor a reason below, so a new agent UI
test gets one or the other.

## Timing

| | Agent UI tests (XCUITest) | Agent journeys (in-process) |
|--|--|--|
| One test | 17 to 40 s (Mac to CI runner) | 0.004 to 0.6 s |
| All of them | about 20 min on a Mac, more than 60 min on a CI runner | 2.3 s on a Mac, 37 tests |

## XCUITest only

| Original | Why |
|----------|-----|
| `AgentUITests.testIdleBarAndTheNavigationAreAtTheTop` | Layout: where the bar and the navigation sit on screen. |
| `AgentUITests.testDockStaysAboveKeyboardToolbar` | Layout over the keyboard. |
| `AgentUITests.testSwipeDownHidesWithoutEnding` | A swipe on the drawer. |
| `AgentUITests.testExpandedDrawerShowsToolCardsInOrder` | Layout: the cards' order on screen. |
| `AgentUITests.testOnScreenReturnAddsLineAndSendButtonSends` | Typing on the keyboard. |
| `AgentUITests.testTerminalStaysInteractiveBehindMediumDetent` | Hit-testing the terminal behind the sheet. |
| `AgentUITests.testComposerDraftSurvivesDocking` | Typing, and a swipe to dock. |
| `AgentUITests.testDrawerTakesTheKeyboardFromTheComposeBar` | Keyboard focus moving between text fields. |
| `AgentUITests.testSessionSwitcherDocksTheDrawerFirst` | The sheet presenters dock the drawer; the switcher is view state. |
| `AgentUITests.testConnectionSetupDocksTheDrawerFirst` | The sheet presenters dock the drawer. |
| `AgentUITests.testNewMessagesPillAppearsWhenScrolledUp` | A finger scroll; SwiftUI's scroll phase only follows a real drag. |
| `AgentUITests.testAgentSettingsFieldsExist` | Scrolling the Settings form. |
| `AgentUITests.testDebugWidgetLauncherAppearsWhenEnabled` | Launch arguments and the widget overlay. |
| `AgentUITests.testDebugWidgetShowsSetupNoteWithoutAgentConfiguration` | Launch arguments and the widget overlay. |
| `AgentUITests.testTapToReviewScrollsToTheCard` | Scroll position: the card on screen. |
| `AgentUITests.testMinimizeOnHomeReturnsToTheAskBar` | Hit-testing the Ask bar after the cover goes. |
| `AgentUITests.testHighlightDropsWhenPaneFrameDisappears` | The outline follows the pane's frame in the overlay. |
| `AgentUITests.testOffscreenActionShowsChipAndJumps` | Layout of the off-screen chip. |
| `AgentUITests.testOffscreenChipShowsInTheDrawerWithoutResizingTheTerminal` | Frames: the terminal's size under the drawer. |
| `AgentUITests.testAgentOpensSessionFromHome` | Typing the question; the open itself is twinned by `HomeJourneyTests.testJ1OpenSessionFromHomeThenAskAboutIt`. |
| `AgentUITests.testHomeAlertShowsAtOnceOverTheDrawer` | An alert's place over the drawer, and drags. |
| `AgentE2ETests.testJ6VoiceModeCaptionsAndApprovalTap` | The Run button on screen after the drawer opens; the approval is twinned by `ApprovalJourneyTests.testApprovalInVoiceModeRequiresTap`. |
| `AgentE2ETests.testJ8BackgroundEndsTextConversation` | The app going to the background and back. |
| `AgentE2ETests.testJ9DraculaThemeAgentUI` | A screenshot of the themed drawer. |
| `AgentE2ETests.testJ10ActionsAreHighlightedWhileTheyRun` | Typing, a swipe and outlines on screen; outlines are twinned by `HighlightJourneyTests`. |
| `AgentUITests.testDraggingTheDrawerUpStartsVoice` | The drag's detent change reaching voice is `AgentDrawerView`'s private handling; `AgentSheetDetentsTests` pins only the decision. |
| `AgentUITests.testDraggingUpWithoutTheMicrophoneStaysInTheDrawer` | The same private drag handling moves the sheet back to the drawer's height. |
| `AgentUITests.testDrawerSendWithNoAgentSaysSetUpAndKeepsTheText` | The drawer blocks Send in the view; the session path a twin could call is never reached. |
| `AgentUITests.testTheKeyboardKeepsTheDrawerAtMedium` | The composer's focus, which keeps the drawer at medium, is view state. |
| `AgentUITests.testOnlyOneLocationRowShowsAtEachHeight` | Breaking `AgentSheetChromeFade` turned only its unit test red: the sheet's height following is view code. |
| `AgentUITests.testFocusingAnotherWindowsHiddenPaneNeverShowsItsActivePane` | A twin needs the harness to record tmux commands over a zoomed window; not written yet. |

## Retired originals

Each was deleted once its twin was mutation-proven (2026-12-19); the twin names it.

- `AgentE2ETests.testJ1OpenSessionFromHomeThenAskAboutIt`
- `AgentE2ETests.testJ2ReadPaneAndAnswer`
- `AgentE2ETests.testJ3ApproveRunsCommand`
- `AgentE2ETests.testJ4DenyAndTypeFreely`
- `AgentE2ETests.testJ5SwitchSessionsKeepsConversation`
- `AgentE2ETests.testJ7TransportDropAndRelaunch`
- `AgentUITests.testApprovalInVoiceModeRequiresTap`
- `AgentUITests.testApproveRunsTheCommand`
- `AgentUITests.testAskBarOrbStartsVoiceMode`
- `AgentUITests.testAskBarWorksWithEmptyLibrary`
- `AgentUITests.testComposerDictationIsOffWhileVoiceIsLive`
- `AgentUITests.testDebugWidgetTurnedOffRemovesOverlayAndRestoresLaunchButton`
- `AgentUITests.testDeniedMicrophoneOpensTheDrawerWithTheBanner`
- `AgentUITests.testDenyNeverRunsAndAgentIsTold`
- `AgentUITests.testDockOrbStartsVoiceAndReopensItsScreen`
- `AgentUITests.testDockPersistsAcrossSessionSwitch`
- `AgentUITests.testDockShowsToolCaptionThenAnswer`
- `AgentUITests.testEndButtonEndsTheVoiceConversation`
- `AgentUITests.testHarnessLaunchesScriptedAgent`
- `AgentUITests.testHarnessRecordsControlCalls`
- `AgentUITests.testHomeRowShowsOpeningWhileTheAgentOpensIt`
- `AgentUITests.testLaunchButtonStartsScriptedConversation`
- `AgentUITests.testMCPApprovalRunAnswersTheHostServer`
- `AgentUITests.testMuteButtonMutesTheMicrophone`
- `AgentUITests.testNewWindowPulsesItsTab`
- `AgentUITests.testNoHighlightWhenOpenFails`
- `AgentUITests.testOpenSessionNeedingPasswordShowsSetupSheet`
- `AgentUITests.testOrbWithNoAgentSaysSetUpWithoutAskingForTheMicrophone`
- `AgentUITests.testPausedForACallShowsInTheDockAndResumes`
- `AgentUITests.testPausedForACallShowsInTheDrawerHeaderAndResumes`
- `AgentUITests.testReadPaneOutlinesFocusedPaneWithVerb`
- `AgentUITests.testStreamingAgentTextUpdatesSingleBubble`
- `AgentUITests.testSwipeDownOnHomeOpensTheDrawerOnHome`
- `AgentUITests.testSwipeDownReturnsToDrawer`
- `AgentUITests.testSwipingVoiceDownShowsTheDrawerAndKeepsTalking`
- `AgentUITests.testTappingTheWaitingBarOpensTheDrawerToType`
- `AgentUITests.testTypeFreelyInSettingsSkipsCardForTyping`
- `AgentUITests.testTypingIndicatorCoversWholePaste`
- `AgentUITests.testVoiceButtonInTheDrawerSwitchesToVoiceMode`
- `AgentUITests.testVoiceModeShowsCaptionsAndTicker`
- `AgentUITests.testVoiceTickerNamesTheTarget`
