# ChatGPT Auto Prompter

Sends the same custom message to a chat in the ChatGPT desktop app (default: **Dot**) on a repeating timer.

## Use

1. Keep the ChatGPT app open (minimized is fine).
2. Double-click `Start-AutoPrompter.vbs`.
3. Type your message, set the chat name and the interval, and press **Start**. It sends one right away, then every N minutes.
4. Closing the window keeps it running in the tray (near the clock). Right-click the tray icon to **Stop** or **Quit**.

Tick **Start with Windows** to have it launch at login and start sending on its own.

## How it works

Windows UI Automation finds the ChatGPT window, clicks the chat in the sidebar, focuses the message box, pastes the message and presses Enter. It types only after confirming that ChatGPT's message box has focus. Afterwards it puts back your clipboard, the window you were using, and ChatGPT's minimized state.

While it is running it keeps the PC and screen awake, because Windows can't type into a sleeping or locked PC.

## Notes

- Each send briefly brings ChatGPT to the front, so it can interrupt typing in another app at that moment.
- Every send counts against ChatGPT's Dot usage limit. On Plus the daily limit runs out fast at short intervals.
- Settings live in `config.json` and history in `prompter.log`. Git ignores both.
- One-shot test: `powershell -STA -ExecutionPolicy Bypass -File AutoPrompter.ps1 -SendOnce "hello"`
