# claude-usage-tray

A Windows tray icon that shows how much of your Claude subscription session you've used.

It reads the Claude Code login from `~\.claude\.credentials.json` and asks `api.anthropic.com/api/oauth/usage` for your usage once a minute. The rabbit icon shows the 5-hour session percentage and changes colour at 50%, 75% and 90%. Clicking it shows session and weekly usage and when each one resets.

The idea comes from [claudebar](https://github.com/mryll/claudebar), a Waybar module for Omarchy.

## Use

1. Log in to Claude Code once.
2. Double-click `Start-ClaudeUsageTray.vbs`.
3. To launch it at login, click the icon and pick **Start with Windows**.

To print your usage once in a terminal:

```powershell
powershell -File ClaudeUsageTray.ps1 -Once
```

## Settings

These are at the top of `ClaudeUsageTray.ps1`:

- `$PollSeconds`: how often to check, in seconds.
- `$ShowRemaining`: set to `$true` to show the percentage left instead of the percentage used.

The app only reads the token. It never refreshes it. If the token expires, the icon shows `!` until you open Claude Code again.
