# Builds a differently worded version of a message each time. No AI: just random picks.
#
#   {a|b|c}    in a message picks one option at random. Options can be nested.
#   auto vary  adds a random opener and sign-off, and swaps common phrases for equivalents.

$script:Rng = New-Object System.Random

$script:Openers = @(
    'Hey!', 'Hi!', 'Hello!', 'Hey there!', 'Hi there!', 'Hello again!', 'Hi again!', 'Hey again!',
    'Hey {chat}!', 'Hi {chat}!', 'Hello {chat}!', 'Hi again {chat}!',
    'Quick reminder.', 'Just a reminder.', 'Friendly reminder.', 'Small reminder.', 'Another reminder.',
    'Quick note.', 'Quick message.', 'Checking in.', 'Just checking in.', 'Checking in again.', 'Quick check-in.',
    'Me again.', "It's me again."
)

$script:Closers = @(
    'Thanks!', 'Thank you!', 'Thanks a lot!', 'Thanks so much!', 'Many thanks!', 'Thanks again!', 'Thank you so much!',
    'Thanks {chat}!', 'Thank you {chat}!', 'Cheers!', 'Much appreciated!', 'Appreciate it!', 'Really appreciate it!',
    'Thanks in advance!', "That's all!", "That's it for now!", 'Talk soon!', 'Great, thanks!'
)

# Only swaps that keep the meaning the same wherever the phrase appears.
$script:Swaps = @{
    'keep working'        = @('keep going', 'carry on working', 'continue working', 'keep at it')
    'keep going'          = @('keep working', 'carry on', 'keep at it')
    'make sure to'        = @('be sure to', 'remember to', "don't forget to")
    'make sure'           = @('ensure', 'make certain', 'be sure')
    'remember to'         = @('make sure to', 'be sure to', "don't forget to")
    "don't forget to"     = @('make sure to', 'be sure to', 'remember to')
    'at all times'        = @('the whole time', 'at every point', 'throughout')
    'reply with'          = @('respond with', 'answer with', 'send back')
    'let me know'         = @('tell me')
    'as soon as possible' = @('as soon as you can', 'ASAP')
    'keep all six sub-agents running' = @('have all six sub-agents running', 'make sure all six sub-agents are running', 'keep all six of your sub-agents running')
    'do not reply to this message'    = @("don't reply to this message", 'no reply to this message', 'please do not reply to this message')
    'stay completely silent'          = @('stay fully silent', 'just stay silent', 'remain completely silent')
    'right now'           = @('now', 'right away', 'straight away')
}

function Get-RandomItem($items) { return $items[$script:Rng.Next($items.Count)] }

function Set-FirstUpper([string]$text) {
    if (-not $text) { return $text }
    return $text.Substring(0, 1).ToUpper() + $text.Substring(1)
}

function Expand-Choices([string]$text) {
    # Innermost {a|b} first, so nesting works. Braces without a | are left alone.
    $pattern = '\{([^{}|]*(?:\|[^{}|]*)+)\}'
    while ($true) {
        $m = [regex]::Match($text, $pattern)
        if (-not $m.Success) { return $text }
        $pick = Get-RandomItem ($m.Groups[1].Value.Split('|'))
        $text = $text.Substring(0, $m.Index) + $pick + $text.Substring($m.Index + $m.Length)
    }
}

function New-MessageVariant([string]$template, [string]$chat, [bool]$autoVary) {
    $text = (Expand-Choices $template).Trim()
    # Leave /commands and @mentions exactly as typed.
    if (-not $autoVary -or -not $text -or $text -match '^[/@]') { return $text }

    # One pass over the text, longest phrase first, so a swapped phrase is never swapped again.
    $phrases = $script:Swaps.Keys | Sort-Object Length -Descending | ForEach-Object { [regex]::Escape($_) }
    $text = [regex]::Replace($text, '(?i)\b(?:' + ($phrases -join '|') + ')\b', {
        param($m)
        $pick = Get-RandomItem (@($m.Value) + $script:Swaps[$m.Value.ToLower()])
        if ([char]::IsUpper($m.Value[0])) { return Set-FirstUpper $pick }
        return $pick
    })

    $opener = ''; $closer = ''
    if ($script:Rng.NextDouble() -lt 0.8) { $opener = Get-RandomItem $script:Openers }
    # A message that already signs off keeps its own ending.
    if ($text -notmatch '(?i)\b(great work|thanks|thank you)[.!]*$' -and $script:Rng.NextDouble() -lt 0.7) { $closer = Get-RandomItem $script:Closers }
    if (-not $chat) { $opener = $opener.Replace(' {chat}', ''); $closer = $closer.Replace(' {chat}', '') }

    if ($opener) { $text = $opener.Replace('{chat}', $chat) + ' ' + (Set-FirstUpper $text) }
    if ($closer) {
        if ($text -match '[\p{L}\p{N})"'']$') { $text += '.' }
        $text += ' ' + $closer.Replace('{chat}', $chat)
    }
    return $text
}

function New-UniqueMessage([string]$template, [string]$chat, [bool]$autoVary, $recent) {
    # Avoids anything in $recent; a message with too few versions eventually has to repeat.
    for ($i = 0; $i -lt 60; $i++) {
        $text = New-MessageVariant $template $chat $autoVary
        if (-not $recent.Contains($text)) { break }
    }
    [void]$recent.Remove($text)
    $recent.Add($text)
    while ($recent.Count -gt 200) { $recent.RemoveAt(0) }
    return $text
}
