# claude-usage-tray

A Windows tray icon that shows how much of your Claude subscription session you've used.

It reads the Claude Code login from `~\.claude\.credentials.json` and asks `api.anthropic.com/api/oauth/usage` for your usage once a minute. The rabbit icon shows the 5-hour session percentage and changes colour at 50%, 75% and 90%. Left-click it for a dark card with session and weekly bars and when each one resets. Right-click it for Refresh, the claude.ai usage page, Start with Windows and Exit.

The idea comes from [claudebar](https://github.com/mryll/claudebar), a Waybar module for Omarchy.

## Use

1. Log in to Claude Code once.
2. Double-click `Start-ClaudeUsageTray.vbs`.
3. To launch it at login, right-click the icon and pick **Start with Windows**.

To print your usage once in a terminal:

```powershell
powershell -File ClaudeUsageTray.ps1 -Once
```

## Settings

These are at the top of `ClaudeUsageTray.ps1`:

- `$PollSeconds`: how often to check, in seconds.
- `$ShowRemaining`: set to `$true` to show the percentage left instead of the percentage used.
- `$StaleMinutes`: how long to keep showing the last numbers when updates fail, before the icon turns to `!`.

## When updates fail

The app only reads the token. It never refreshes it, so it can't break your Claude Code login.

If the token expires or the server refuses requests, the rabbit keeps the last numbers. It fades after 5 minutes without an update and turns to `!` after 30. It recovers by itself within a minute of you opening Claude Code.

When the server answers "429 Too Many Requests", the app waits 2, 4, 8 and then 15 minutes between tries. It goes back to once a minute after a success.

Errors are logged to `%LOCALAPPDATA%\ClaudeUsageTray\errors.log`.

To save the card as a PNG, for checking the layout:

```powershell
powershell -STA -File ClaudeUsageTray.ps1 -Snapshot card.png
```
