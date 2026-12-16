# Dot Prompter

A small Windows app that keeps sending a message to Dot (or any chat) in the ChatGPT desktop app, for one or more accounts at the same time. Waits are random within a range you pick, and the message can be worded differently every time.

![Dot Prompter](docs/screenshot.png)

## Use

1. Install the ChatGPT desktop app from the Microsoft Store.
2. Double-click `Add-Shortcuts.vbs` once, then open **Dot Prompter** from your desktop or the Start menu. Run it again if you move this folder.
3. Type your message, set the chat name and the shortest and longest wait in minutes, and press **Start**.

Closing the window keeps it running in the tray. Right-click the tray icon to quit. **Start with Windows** opens it at login and resumes the accounts that were running.

### More accounts

"My account" is your normal ChatGPT app. Press **Add account** for each other person: a separate ChatGPT window opens, they sign in once, and it stays signed in. Sign in to one new account at a time. Every account has its own message, chat, waits and Start button, and **Open ChatGPT** shows its window.

### Default message

New accounts start with the default message. If you change or delete it, press **Default** to put it back. To change the default itself, edit `message` under `$AccountDefaults` in `AutoPrompter.ps1`.

### Different wording

- **Reword each time** adds a random greeting and sign-off and swaps common phrases ("make sure" / "ensure"). It is word lists, not AI; edit them in `Variations.ps1`.
- Write your own options as `{keep going|carry on|keep at it}`. They can be nested.
- **Examples** shows what would be sent without sending it.

## How it works

Each added account runs its own copy of the ChatGPT app with its own data folder, so sign-ins never mix. The folders are in `DotPrompter\accounts` in your user folder; set `accountsFolder` in `config.json` to move them (not into AppData). They hold sign-ins, so don't share them.

Added accounts send in the background: the app talks to that account's ChatGPT page directly, so its window can stay minimized and your keyboard, mouse, clipboard and focus are left alone. This uses Chromium's DevTools connection on a random port that only this PC can reach. Any program running on this PC could use it while that window is open, so don't use this on a computer you don't trust.

"My account", the normal ChatGPT app, can't work that way. It is brought to the front for a few seconds while the message is pasted and sent, then your clipboard and window are restored. To avoid that, use **Add account** for yourself too and remove "My account" from the list. Accounts that are due together take turns. It needs Windows PowerShell 5.1, which comes with Windows, and nothing else.

## Notes

- Each account's sends count toward that account's own ChatGPT limits.
- OpenAI's terms don't allow sharing accounts or getting around limits, and an account can be suspended for it. Get each person's OK first. Random waits and wording are for variety, not protection.
- The PC has to stay on; the app keeps it awake while running. "My account" also needs it unlocked.
- A new account has to be clicked through ChatGPT's welcome screens once before it can send.
- Each extra account uses a few hundred MB of disk, plus memory while its window is open.
- Running several copies of ChatGPT is not an official feature, so an app update could break it.

The font is [Roboto](https://github.com/googlefonts/roboto-2) (Apache 2.0, see `fonts/LICENSE.txt`).
