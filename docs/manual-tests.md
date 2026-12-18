# Manual tests

What the automated tests cannot check: things on screen, in a real Claude Code session. Run them after `make install`, with Tocsin open. Each step says what you should see.

## Banners (plan step 6.3)

Default settings: yellow and orange banners stay 5 s, red ones block for 120 s, 3 banners at most, top right.

1. **Yellow.** Ask Claude to run `python3 -c "print(1)"`. A yellow banner appears top right with the project, `Bash` and the command, `python3` highlighted. It goes after 5 s, and the Dock badge shows 1. Bring Tocsin's window to the front: the badge goes.
2. **Hover and close.** Run it again and keep the pointer on the banner: it stays. Move away: it goes 5 s later. Run it once more and click ×: it goes, and the badge does not change.
3. **Focus.** While a banner shows, type in the terminal: the typing stays there. Clicking the banner's buttons does not move the keyboard focus either.
4. **Red, Allow.** Ask Claude to run `git push --dry-run`. A red banner shows `git push` highlighted and counts down from 2:00. The command waits. Click Allow: it runs, and the banner goes.
5. **Red, Deny.** Same, then Deny: Claude reports that it was denied by the user in Tocsin.
6. **Red, ×.** Same, then ×: the terminal asks at once ("the Tocsin app could not ask for a decision: its banner was closed").
7. **Red, timeout.** Set `"red_timeout_seconds": 15` in `~/Library/Application Support/Tocsin/settings.json`, then ask for `git push --dry-run` and do not answer. After 15 s, the banner turns grey ("Answer in the terminal") and the terminal asks. The grey banner goes 5 s later and the badge counts it. Put the setting back.
8. **Interrupted.** Ask for `git push --dry-run`, then press Esc in Claude Code while the banner counts down: it turns grey, "No longer waiting".
9. **Parallel red calls.** Ask Claude to run `git push --dry-run` and `git fetch --dry-run` in parallel, as two tool calls. Two red banners appear, each with its own countdown. Allow one and deny the other: each call gets its own answer.
10. **Queue.** Ask Claude to run six yellow commands one after the other, quickly (for example `kill -0 $$` six times, which only checks that the shell exists). Three banners show, with "+3 pending" below. Each one waiting starts its 5 s only when it gets a place. A red call arriving meanwhile goes to the top.
11. **Details.** On any banner, Details shows the full command, the rules matched, Claude's description and the folder. Less folds it back. Step 6.4 below covers the full details view.
12. **Settings.** In `settings.json`, try `"position": "bottom-left"`, `"max_visible": 2` and `"width": 500`. Banners follow at the next one, after Tocsin reads the file again (on relaunch until the settings window exists in 7.4).

## Details and Always allow (plan step 6.4)

1. **Details.** Ask Claude to run `git push --dry-run`. Open Details on the red banner: the full command with a copy button, each rule with a dot of its level and its culprit, Claude's description, Claude's last message before the call (a spinner first, if the transcript is long), then project, folder, session, time and mode. A script finding reads `file:line culprit`, for example `train.py:42 rm -rf`.
2. **Always allow, exact command.** Same command; click "Always allow…". Three scopes show, "This exact command, in <project>" selected. Confirm: the call runs, and `~/Library/Application Support/Tocsin/allowlist.json` has one `exact-command` entry. Ask for the same command again: an orange banner, not red, with Revoke.
3. **Revoke.** Click Revoke on that orange banner: it reads "Revoked", the entry is gone from `allowlist.json`, and the next identical command is red again.
4. **Rule scopes.** Always allow `git push --dry-run` with "The rule git.push, in <project>": `git push --dry-run origin main` is orange in this project and red in another. With "everywhere", it is orange in both. Revoke afterwards.
5. **Cancel.** "Always allow…" then Cancel: back to Allow and Deny, nothing written.
6. **Tool protection.** Ask Claude to run `touch ~/.claude/settings.json` (harmless: it only updates the date): the banner is red with no "Always allow…", and Details says tool protection can never be always allowed. Deny it.
7. **Damaged allowlist.** Put `{` in `allowlist.json`, then use Always allow: the banner says the file cannot be read and nothing was saved, and Allow and Deny still work. Restore the file.
8. **Use count.** After step 2, each orange banner for that command adds one to `use_count` in `allowlist.json`.
9. **Scripts are normal.** Ask Claude to run `python3 -c "print(1)"`: no banner. Then a script containing `os.system("mv a b")`: a yellow banner with `file:line mv`. Then `cat > /tmp/t.py <<'EOF' … EOF && python3 /tmp/t.py` for a new file: yellow, "not found, not analyzed".

## Stop process (plan step 6.5)

1. **Stop.** Ask Claude to run `sleep 600` in the background (the Bash tool's background option). A yellow banner shows Stop. Click it: "Looking for the process…", then "Stopped" after about 3 s. `pgrep -fl "sleep 600"` finds nothing.
2. **Force.** Ask Claude to run `trap '' TERM; sleep 600` in the background. Stop: after 3 s, "Failed: still running" with Force. Force: "Stopped".
3. **Several matches.** Ask Claude to start `sleep 601` in the background twice. Stop on either banner lists both by PID and start time; pick one, and only that one stops.
4. **Already finished.** Ask Claude to run `sleep 5` in the background, wait 10 s, then Stop: "Already finished".
5. **From the main window.** Start `sleep 602` in the background and let its banner go. In the main window, the call's row has Stop; the result shows under the row.
6. **Banner holds still.** While "Looking for the process…" or the choice list shows, the banner does not go away, even with the pointer elsewhere.
7. **Nothing else is touched.** During steps 1 to 5, Claude Code keeps running and other terminals are untouched.

## Protections off (plan step 6.5b)

1. **Off by default.** In the main window, "Protections off" is unchecked; `git push --dry-run` gives a red banner that waits.
2. **On.** Check it: a red warning shows under it. Ask Claude for `git push --dry-run`: a red banner reading "Not blocked", gone after the yellow duration; the command ran without waiting. In the main window, its row says "Not blocked". `red.jsonl` has a decision `allow` from `protections-off`.
3. **Tool protection still blocks.** With it on, ask Claude for `touch ~/.claude/settings.json`: the red banner waits for Allow or Deny. Deny it.
4. **Back on.** Uncheck it: `git push --dry-run` waits again.
8. **Stop goes away by itself.** Ask Claude to run `sleep 20` in the background. Its banner and its row show Stop; after 20 s, Stop is gone from the row without any click.
9. **Running view.** Start `sleep 603` and `sleep 604` in the background. The main window's "Running (2)" view lists both, each with Stop. Stop one: it leaves the list and the count drops to 1. A foreground `sleep 10` appears there after about 2 s and leaves when it ends.

## Copy and expand

1. **Copy from a banner.** On any banner, drag over part of the command: it is selected. ⌘C, then paste in a text editor: the selected part only. ⌘A then ⌘C copies the whole visible line.
2. **The terminal keeps the keyboard.** While a banner shows, click its buttons (Details, Allow, Deny): typing still goes to the terminal. Only a click inside the command text moves the keyboard to the banner; a click in the terminal brings it back.
3. **Details.** Open Details: the full command, Claude's description and last message can be selected and copied the same way.
4. **Main window.** Click a row: it opens on the details, with the full command. Select any part of it and copy with ⌘C. Click the row again to fold it.

## Desktop icon and menu bar (plan step 6.6)

1. **Desktop icon.** After `make install`, the Tocsin icon sits at the top right of the desktop, under every window. Show the desktop (or move windows away): it is there, on every Space.
2. **Badge color.** Let a yellow banner expire: the icon's badge shows 1 on yellow. Then let an orange one expire: 2 on orange. Open the main window: the badge goes.
3. **Click and drag.** A click opens the main window. Drag the icon elsewhere: it follows; quit and reopen Tocsin: it comes back to the same place.
4. **Toggles.** In the main window, uncheck "Show on the desktop": the icon goes; check it: it comes back. Check "Show in the menu bar": a bell appears, with the unseen count in the badge color, and its menu opens Tocsin or quits it. Uncheck it: the bell goes.
5. **Dock.** The Dock icon still shows the unseen count, and its toggle still works.

## Locked rules and their warnings

1. In Claude Code, ask for `touch ~/.claude/settings.json`. The red banner has no "Always allow…".
2. Click Allow: the banner does not answer yet. A warning says the command can change Claude Code's settings or hooks, or Tocsin, with Cancel and Allow anyway. Your typing stays in the terminal.
3. Click Cancel: the warning goes and Deny and Allow come back. Click Allow, then Allow anyway: the command runs.
4. Ask again and click Deny: it is denied at once, with no warning.
5. Ask for `git push --dry-run` (red, not locked): Allow answers at once, with no warning.
6. Ask for `pkill -x TocsinNothingMatches` (no process has that exact name, so it would stop nothing): red, no "Always allow…", and Allow shows the warning about stopping Tocsin. Cancel, then Deny.
7. Ask for `crontab -l`: normal, no banner. Then ask for `crontab -e`, click Allow: the warning is about things running on their own outside Claude Code. Cancel, then Deny.
8. Ask for `diskutil eraseDisk APFS Test disk99`, click Allow: the warning is about lasting changes. Cancel, then Deny. Never click Allow anyway here.
9. In a terminal, run `pgrep -x Tocsin` and note the number. Ask Claude for `kill -0 <that number>` (signal 0 only checks the process exists, it stops nothing): red, with the warning about stopping Tocsin. Cancel, then Deny. `kill -0 1` stays yellow.
10. Turn on Override Protections in the main window, then ask for item 6 again: it still waits for an answer. Turn it off again.

## History (plan step 7.1)

1. After `make install`, open Tocsin and click History: today's calls and earlier ones of this month, newest first.
2. **Rows.** A click on a row opens its details (full command, rules, Claude's message); a second click closes it. Older days show the date, today only the time.
3. **Levels.** Click Normal: normal calls go. Click it again: they come back. The count at the bottom follows.
4. **Search.** Type `git push`: only calls with both words remain. Type a rule id (`fs.rm`) or a word of a description: they are found too. Accents and case do not matter.
5. **Project, session, date.** Pick a project, then a session (named by project, time and id), then "Today" and "Between dates" with two dates: each narrows the list. "Clear filters" brings everything back.
6. **Earlier months.** When an older month exists, a "Load <month>" button sits under the list; it adds that month. Otherwise the list ends with "Every journal is loaded."
7. **Export.** With a filter on, Export > CSV…: save, open the file in Numbers or a text editor: one line per shown call, oldest first, localized column names. Export > Markdown…: a title and a table, commands as code.
8. **Running and General.** Running lists the calls still running, with Stop. General holds the language, the Dock, desktop and menu bar icons, and Override Protections, which still work.
9. **Stop in the history.** Only calls still running show Stop; a denied call or an old one never does.

## Running, Files and web, Always allowed (plan step 7.2)

1. **Order.** The sidebar reads General, History, Running, Files and web, Always allowed, and the window opens on General.
2. **Running, a call.** Ask Claude to run `sleep 600` in the background. Running shows it as a call, with Stop; Stop ends it and the row goes.
3. **Running, other processes.** Quit Tocsin, ask Claude to run `sleep 900` in the background, then open Tocsin and go to Running: the sleep appears under "Other processes from Claude Code", with its start time and PID. Stop ends it; within 3 seconds the row goes.
4. **Only while visible.** With Running open, check in Activity Monitor that Tocsin uses a little CPU every 3 seconds at most. Go to another page, or minimize the window: Tocsin's CPU drops back to 0.
5. **Files and web.** Ask Claude to edit a file and to fetch a web page: they appear there, not the commands. The filters and export work as in History.
6. **Always allowed.** Use "Always allow…" on a red banner (for example `git push --dry-run`, "this exact command"): the entry appears with its scope, project and creation date. Run the command again: the use count goes up. Revoke it: it goes, and the command is red again.

## Rules editor (plan step 7.3)

1. Open Rules. Type `git push origin main` in Test a command, keep the folder, and press Test: red, `git.push`.
2. Drag the `git push` chip from Red to Yellow. The result turns yellow by itself, and the bar at the bottom says the changes are not saved. Ask Claude Code to run `git push --dry-run`: still a red banner, since nothing is saved. Deny it.
3. Press Save (⌘S). Ask again: a yellow banner this time. Drag `git push` back to Red and save.
4. Add a rule with the + of the Yellow column: pattern `terraform apply`. Test `terraform apply -auto-approve`: yellow, `custom.terraform-apply`. Try the pattern `-x` alone: refused with the reason, nothing added. Click the new chip, then Delete the rule.
5. Expand "Script content", test `python3 train.py`, and paste `import os` then `os.system("git push --force")` on the next line: red, culprit `train.py:2 git push`. The File field offers `train.py` by itself.
6. The locked rules close the Red column with a lock: they cannot be dragged, and their details have no level or Delete. Tool protection, in Smart rules, has no switch or level to change.
7. Switch off "Starting something in the background", test `nohup sleep 1 &`: no `smart.background`. Discard changes.
8. Add `~/scratch` to Safe paths, and `*.secret` to Secret paths; try `$WORK/x`: refused. In a terminal, `touch /tmp/notes.secret`, then test `cat /tmp/notes.secret`: red, secret read (only an existing file counts). Remove both and discard.
9. Reset to defaults…: a confirmation, then the page says the default rules apply and `~/Library/Application Support/Tocsin/rules.json` is gone.
10. Write `{` into that `rules.json` by hand and reopen the page: an orange warning says the defaults apply, and Save stays off. Reset to defaults clears it.
11. In French, the descriptions of the rules (tooltips, details, smart rules, test results) are in French.

## Settings (plan step 7.4)

1. Tocsin > Settings… (⌘,) opens the main window on General. The sidebar ends with Banners and Logs, under a line.
2. Banners: set yellow banners to 2 s, ask Claude Code for `sed -i '' 's/a/b/' x.txt` (yellow): the banner goes after about 2 s, counted only while it shows and the pointer is not on it. Set it back to 5.
3. Set the red blocking timeout to 20 s, ask for `git push --dry-run` and do not answer: after 20 s the banner turns grey and the terminal asks. Set it back to 120. Switch on the sound for red banners: Play gives the sound, and the next red banner plays it.
4. Set "At most" to 1 banner, ask for three yellow commands at once in one message: one banner and "+2 pending". Set it back to 3.
5. Pick each preset and ask for a yellow command each time: the banner shows in that corner or center.
6. Place…: a sample banner with a dashed outline appears where banners go. Drag it to the middle of the screen (to another screen if one is connected), press Done: the preset reads "Placed by hand", and the next banner shows there. Place… then Cancel changes nothing.
7. Move the width and height sliders: the preview follows at once, and so does the sample while placing. A real banner then has that size.
8. Change the red color with the color picker: the preview, the next banners, the desktop badge and the history dots take it. Default colors brings the colors back.
9. Logs: the folder path, the days of journals and their size; Open in Finder shows the folder. Export all journals… saves a zip that opens to a `logs` folder of month folders holding day folders.
10. With a day folder older than the retention made by hand (`mkdir -p ~/Library/Application\ Support/Tocsin/logs/2020-01/2020-01-15`), set Keep journals for 1 month: a confirmation names the days it deletes, and Delete removes them. Put 6 months back.
11. Rules > Script inspection: set the time budget to 0 and the largest file to 0: each shows its warning. Set the file count to 1, and test `python3 main.py` on a script that imports two local files: yellow, "not fully analyzed". Default budgets, then Discard changes.
12. Make a script loop: `a.py` with `import b` and `b.py` with `import a` and `import os; os.system("git push")`, depth Unlimited: Test `python3 a.py` answers at once, red, `b.py:… git push`. Discard changes.

## Onboarding, launch at login and uninstall (plan step 8.1)

1. Quit Tocsin, delete `~/Library/Application Support/Tocsin/settings.json`, and open Tocsin: the welcome screen shows, not the main window. Pick English, then Français: the texts change at once.
2. Continue: the four levels with their colors. Continue: the hooks show as installed after `make install`. Continue: "Open Tocsin at login" is on. Start: the main window opens on General, and macOS says a login item was added.
3. System Settings > General > Login Items lists Tocsin. Log out and back in (or restart): Tocsin runs, its icons show, its window does not.
4. General > Open at login off: Tocsin leaves Login Items. On again: it comes back. Remove it in System Settings, then reopen the General page after a relaunch: the switch is off.
5. Close the welcome screen before Start (delete `settings.json` again first): the main window opens, and the welcome screen shows again at the next launch.
6. Hooks from the app: run `"$HOME/Library/Application Support/Tocsin/bin/tocsin-hook" uninstall-hooks`, then open General: "not installed" with Install the hooks. Install: "Done", with the backup's name, and `check-hooks` says installed. Ask Claude Code for `git push --dry-run`: a red banner.
7. Uninstall from the app: General > Uninstall Tocsin…, Keep the journals on, Uninstall. The app quits. Then: no Tocsin entry in `~/.claude/settings.json` (`grep tocsin-hook ~/.claude/settings.json` prints nothing), nothing in Login Items, no `~/Applications/Tocsin.app`, `~/Library/Application Support/Tocsin` holds only `logs/`, and `~/Library/Preferences/io.github.baptistepras.tocsin.plist` is gone.
8. `make install` again, open Tocsin (the welcome screen shows, since the settings went), finish it with Open at login on. Then `make uninstall`: the same checks as in 7, and the Application Support folder is gone too. `make install` again to keep using Tocsin.

## Hook health and Repair (plan step 8.2)

Run the commands of 3 to 5 in a normal terminal: while the binary is missing or failing, Claude Code blocks every command.

1. With Tocsin running and healthy, close its window. Remove the entries: `"$HOME/Library/Application Support/Tocsin/bin/tocsin-hook" uninstall-hooks`. About 2 s later the main window opens with an orange strip, "not installed", and Install the hooks. Install: the strip goes, General says installed.
2. Change one entry by hand in `~/.claude/settings.json` (for example the `timeout` of the `Stop` hook, from 30 to 31) and save: the strip says the hooks are not as this version installs them, with Repair. Repair puts 30 back, and the previous file is backed up.
3. Rename the binary: `mv ~/Library/Application\ Support/Tocsin/bin/tocsin-hook{,.off}`. The window opens with a red strip: the binary is missing, with Repair and Remove the hooks. Repair: the binary is back (`ls` the bin folder), the strip goes, and a `git push --dry-run` from Claude Code gives a red banner. Remove the `.off` copy.
4. Rename it again, then Remove the hooks: the strip turns orange, "not installed", and Claude Code runs commands again without Tocsin. Install the hooks to finish.
5. Overwrite the binary with a script that fails: `printf '#!/bin/sh\nexit 1\n' > ~/Library/Application\ Support/Tocsin/bin/tocsin-hook`. A red strip, "fails its self-test", with its output. Repair puts the app's binary back.
6. Quit Tocsin, remove the entries from a terminal, open Tocsin: the window opens with the orange strip. Log in again with the entries missing: Tocsin opens its window although it was opened at login.
7. While nothing changes, Activity Monitor shows Tocsin at 0 % CPU: no polling.

## Log retention and compression (plan step 8.3)

1. After `make install`, open Tocsin: `ls ~/Library/Application\ Support/Tocsin/logs/2026-12` shows day folders (`2026-12-18`…) and no more `all.jsonl` there. The History page shows the same calls as before.
2. Logs: Keep journals for 6 months, Compress older journals off; the usage counts days.
3. Make old days by hand: `for d in 2026-12-01 2026-12-02; do mkdir -p ~/Library/Application\ Support/Tocsin/logs/2026-12/$d && echo '{}' > ~/Library/Application\ Support/Tocsin/logs/2026-12/$d/all.jsonl; done`. Switch on compression after 1 day: their `all.jsonl` become `all.jsonl.gz` (and so do the other past days), today's stays plain. The History page still shows those days' calls.
4. Keep 3 days with compress after 48 hours: accepted. Keep 1 month, then compress after 4 weeks: refused, with the reason, and nothing changes. Put compression back to 1 day.
5. Keep 2 days: a confirmation names the days it deletes; Delete removes them, Cancel keeps everything. Put back 6 months.
6. Hand-edit `settings.json` to `"retention": {"value": 1, "unit": "months"}, "compress": true, "compress_after": {"value": 4, "unit": "weeks"}` and relaunch: the Logs page says compression is off, and nothing new is compressed.
7. Ask Claude Code for `git push --dry-run` and allow it: in today's `red.jsonl`, the decision and post lines hold no command, only `ref`, `tool_use_id` and their own fields; the History shows the call whole.
8. Put the Mac to sleep and wake it: a pass runs (with compression after 1 hour, yesterday's journals become `.gz` on wake). No timer: Tocsin stays at 0 % CPU at rest.

## Emergency exit drill (plan step 8.5)

Run every command here in a normal terminal, not in Claude Code: while the hook is missing, Claude Code blocks every command.

1. Quit Tocsin, so that it cannot repair anything. Rename the binary: `mv ~/Library/Application\ Support/Tocsin/bin/tocsin-hook{,.off}`. Ask Claude Code to run `echo hi`: it is blocked, with a `posix_spawn` error.
2. Run `"$HOME/Library/Application Support/Tocsin/bin/tocsin-unhook"`: it lists the entries it removed and the backup's name. In the same Claude Code session, with no restart, `echo hi` runs.
3. Put the binary back (`mv ~/Library/Application\ Support/Tocsin/bin/tocsin-hook{.off,}`) and run `"$HOME/Library/Application Support/Tocsin/bin/tocsin-hook" install-hooks`: Claude Code's `git push --dry-run` is red again once Tocsin is open.
4. Run `"$HOME/Library/Application Support/Tocsin/bin/tocsin-hook" uninstall-hooks`: the same as 2, with the binary present. Then `install-hooks` again.
5. Break the settings file on purpose in a copy: `cp ~/.claude/settings.json /tmp/s.json && printf '{' >> /tmp/s.json`, then `sh scripts/tocsin-unhook /tmp/s.json` from the repository: it refuses, and `/tmp/s.json` is unchanged. Delete `/tmp/s.json`.
6. By hand: add `"disableAllHooks": true` at the top level of `~/.claude/settings.json`: the next `git push --dry-run` runs with no banner and no line in the History page. Remove the line: the banners come back.

## Install from a clean clone (plan step 8.5)

1. `make uninstall`, then clone the repository into a new folder and follow the README's Install section word for word: `make install` ends without error and prints the change to `~/.claude/settings.json`.
2. Open `~/Applications/Tocsin.app`: the welcome screen, then the checks of the onboarding section above.
3. In Claude Code, `git push --dry-run` gives a red banner; `ls` gives nothing on screen and a line in the History page.
4. Follow the README's Uninstall section: everything it lists is gone. `make install` from the usual clone to keep using Tocsin.

## Interface texts (plan step 8.5)

1. In English, then in French (General > Language), visit every page, open the welcome screen (delete `settings.json` first), and read each text: none addresses the reader ("you", "tu", "vous"), each makes sense, and dates and times follow the chosen language.
2. Logs: with one day of journals, the usage says "1 day", not "1 days". Banners: at most 1 banner reads "At most 1 banner at once".
3. Logs > Compression: the row reads "Compress journals older than".
