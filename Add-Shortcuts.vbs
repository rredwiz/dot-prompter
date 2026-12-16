' Double-click once to put Dot Prompter on the desktop and in the Start menu.
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
For Each place In Array("Desktop", "Programs")
  Set lnk = sh.CreateShortcut(sh.SpecialFolders(place) & "\Dot Prompter.lnk")
  lnk.TargetPath = sh.ExpandEnvironmentStrings("%WINDIR%") & "\System32\wscript.exe"
  lnk.Arguments = """" & dir & "\Start-AutoPrompter.vbs"""
  lnk.WorkingDirectory = dir
  lnk.IconLocation = dir & "\icon.ico"
  lnk.Description = "Dot Prompter"
  lnk.Save
Next
