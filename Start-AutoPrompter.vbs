' Launches ChatGPT Auto Prompter without a console window.
' Double-click to open. Pass -AutoStart to begin sending right away (used by the startup shortcut).
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
args = ""
For Each a In WScript.Arguments
  args = args & " " & a
Next
cmd = "powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\AutoPrompter.ps1""" & args
CreateObject("WScript.Shell").Run cmd, 0, False
