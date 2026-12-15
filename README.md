# Dot Prompter

A small Windows app that sends the same custom message to Dot (or any chat) in the ChatGPT desktop app on a repeating timer.

![Dot Prompter](docs/screenshot.png)

## Use

1. Keep the ChatGPT desktop app open (minimized is fine).
2. Double-click `Start-AutoPrompter.vbs`.
3. Type your message, set the chat name and how many minutes between sends, and press **Start**.

Closing the window keeps it running in the tray. Right-click the tray icon to stop or quit. Tick **Start with Windows** to have it launch and start sending at login.

## How it works

It uses Windows UI Automation to open the chat in ChatGPT's sidebar, focus the message box, paste the message and press Enter. Afterwards it restores your clipboard and the window you were using. It needs Windows PowerShell 5.1, which comes with Windows, and nothing else.

## Notes

- Every send counts toward ChatGPT's Dot usage limit.
- The PC has to stay on and unlocked. The app keeps it awake while running.
- Each send brings ChatGPT to the front for about a second.
