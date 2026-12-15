# Manual tests

What the automated tests cannot check: things on screen, in a real Claude Code session. Run them after `make install`, with Tocsin open. Each step says what you should see.

## Banners (plan step 6.3)

Default settings: yellow and orange banners stay 5 s, red ones block for 120 s, 3 banners at most, top right.

1. **Yellow.** Ask Claude to run `python3 -c "print(1)"`. A yellow banner appears top right with the project, `Bash` and the command, `python3` highlighted. It goes after 5 s, and the Dock badge shows 1. Bring Tocsin's window to the front: the badge goes.
2. **Hover and close.** Run it again and keep the pointer on the banner: it stays. Move away: it goes 5 s later. Run it once more and click ×: it goes, and the badge does not change.
3. **Focus.** While a banner shows, type in the terminal: the typing stays there. Clicking the banner's buttons does not move the keyboard focus either.
4. **Red, Allow.** Ask Claude to run `git push --dry-run`. A red banner shows `git push` highlighted and counts down from 2:00. The command waits. Click Allow: it runs, and the banner goes.
5. **Red, Deny.** Same, then Deny: Claude reports that it was denied by the user in Tocsin.
6. **Red, ×.** Same, then ×: the terminal asks at once ("the Tocsin app could not ask you: its banner was closed").
7. **Red, timeout.** Set `"red_timeout_seconds": 15` in `~/Library/Application Support/Tocsin/settings.json`, then ask for `git push --dry-run` and do not answer. After 15 s, the banner turns grey ("Answer in the terminal") and the terminal asks. The grey banner goes 5 s later and the badge counts it. Put the setting back.
8. **Interrupted.** Ask for `git push --dry-run`, then press Esc in Claude Code while the banner counts down: it turns grey, "No longer waiting".
9. **Parallel red calls.** Ask Claude to run `git push --dry-run` and `git fetch --dry-run` in parallel, as two tool calls. Two red banners appear, each with its own countdown. Allow one and deny the other: each call gets its own answer.
10. **Queue.** Ask Claude to run six yellow commands one after the other, quickly (for example `python3 -c "print(1)"` six times). Three banners show, with "+3 pending" below. Each one waiting starts its 5 s only when it gets a place. A red call arriving meanwhile goes to the top.
11. **Details.** On any banner, Details shows the full command, the rules matched, Claude's description and the folder. Less folds it back.
12. **Settings.** In `settings.json`, try `"position": "bottom-left"`, `"max_visible": 2` and `"width": 500`. Banners follow at the next one, after Tocsin reads the file again (on relaunch until the settings window exists in 7.4).
