# Test the switcher shortcuts

1. Open Terminal. Paste this command and press Return. Quit any other window switcher you use, and open two apps, such as Finder and Terminal. Hold Command and tap Tab to see what the built-in macOS switcher looks like. Press Escape before releasing Command.

   ```sh
   cd /Users/muhtadi/Developer/alternative-tab/spikes/cmdtab
   ./run.sh --build
   ```

2. Run `./run.sh --cmd` and look for a line starting with `Ready for Cmd+Tab`. If Terminal reports an Accessibility error, run `./run.sh --request-access`. Open **System Settings → Privacy & Security → Accessibility**, turn on **CmdTab Spike**, and run `./run.sh --cmd` again. If the app is missing, click **+** and add `CmdTab Spike.app` from the folder above. If macOS attributes the direct launch to Terminal, run `./run.sh --launch-app --request-access`, then add or enable **CmdTab Spike** and run `./run.sh --launch-app --cmd`. Use **Privacy & Security → Input Monitoring** if macOS requests that permission or the tap starts but logs no keys after Accessibility is enabled.

3. Keep Command held until the end of this sequence. Press and release Tab twice, hold Shift and press and release Tab once, then release Shift and Command. Look for these timestamped lines in Terminal or in `cmdtab.log` in the same folder.

   ```text
   open
   next
   previous
   commit
   ```

   Hold Command again, tap Tab, press Escape, then release Command. Expect `open` and `cancel` with no following `commit`. During both sequences, watch for the built-in row of app icons and any unexpected change of the frontmost app. This spike shows its output in the log. If the row appears or the log misses a step, record the result. Click back into Terminal and press **Control+C** to stop the spike. If you used `--launch-app`, open a second Terminal tab and run `kill -TERM NNN`, replacing `NNN` with the number shown after `pid=` in the startup line.

4. Run `./run.sh --cmd --hid` and repeat step 3 to compare the HID tap. If the tap cannot start, record the error and move on. Then run `./run.sh --cmd --private` and repeat step 3. If you needed `--launch-app` in step 2, put it before the other flags in each launch command. Expect both hotkeys to report `enabled=false` at startup. Test Cmd+Shift+Tab as the first chord too. Expect `open direction=previous`, followed by `commit` when you release Command. The best result is a complete log with no macOS switcher and no change of frontmost app. Stop the spike and check that Terminal reports `Restored original native hotkey settings.` Try Cmd+Tab again to confirm the built-in switcher is back.

5. Run `./run.sh --option`. Repeat step 3 with **Option** in place of Command. Expect the same five action names. While this mode is running, also try **Cmd+Tab** and confirm the built-in switcher still appears. Stop the spike as in step 3.

6. If Cmd+Tab stays disabled after a crash, open a new Terminal tab, go to the folder in step 1, and run `./run.sh --restore`. Try Cmd+Tab again. If recovery fails, save your work, sign out from the Apple menu, and sign back in to start a new session. If a saved-state file still blocks another run, try `./run.sh --restore` again and keep any error it prints.
