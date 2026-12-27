# Voice and style

For everything a user reads: the READMEs, on-screen text, menus and messages.

## Who we're writing for

Someone who uses Claude and wants to see their usage at a glance. They don't care how the app gets the numbers.

## Rules

1. **Short sentences.** One idea each, under 15 words.
2. **Task-first headings.** Start with a verb, sentence case: "Install on Windows", "Start at login".
3. **3 to 7 steps per task.** One action per step.
4. **Benefits, not mechanics.** Say what the user sees or gets, not how the app does it.
5. **No internals in user text.** No endpoints, HTTP codes, tokens, file names, caches, polling or backoff. Code comments can explain the code.
6. **Requirements once.** One short list at the top.
7. **No hedging.** No "may", "should" or "often" unless it matters.
8. **Platform differences in a few words.** "Click the number in the tray (Mac: the menu bar)."
9. **Every sentence serves its step.** No asides, trivia or notes about how it was built or tested.
10. **State it and stop.** No closers, no "simply", "just", "seamless", "effortless", "powerful", "robust", "genuinely", "honestly", "under the hood".

## Messages in the app

| Say | Not |
|---|---|
| Sign in to Claude Code first. | No credentials file found |
| Open Claude Code to sign in again. | Token expired |
| Can't reach Claude. Trying again soon. | HTTP 503 from usage API |
| Busy. Trying again in 10 min. | Rate limited (429), backing off |

## Words we use

| Say | Not |
|---|---|
| usage | utilization, quota |
| limit | rate limit, cap |
| session | five_hour, 5h window |
| sign in | authenticate, log in, OAuth |
| tray (Windows), menu bar (Mac) | notification area, status item |
| widget | panel, overlay |

## House rules

- US English. No em or en dashes. Use a colon, a full stop or parentheses.
- Menu items and buttons in bold, spelled exactly as they appear.
- Times follow the computer's 12 or 24-hour setting.
- Screenshots use the sample data, never a real account.

Run `python tools/check_style.py` before committing. It fails on dashes and the banned words above.
