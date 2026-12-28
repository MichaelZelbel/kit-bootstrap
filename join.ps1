# =============================================================================
# kit-bootstrap / join.ps1   -   "I already have a mission control. This Windows PC is another machine."
#
# The Windows half of join.sh. It exists because the CREATE installer in the
# book's kit only runs on a rented Linux server, which left every reader working
# on a Windows laptop with no way to join their own mission control. The maintainer hit the same gap
# on 2026-08-09, one day before a business trip.
#
# Self-contained on purpose: a Windows reader downloads one file and runs it. It
# does not need lib.sh, which is bash.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File join.ps1 [C:\path\to\your\godspeed]
#   powershell -ExecutionPolicy Bypass -File join.ps1 -Only menerio     just connect Menerio
#   powershell -ExecutionPolicy Bypass -File join.ps1 -Only gmail       retired: refreshes the mail tool and says so
#
# Or dot-source it to reuse the one function (this is how the mission control's own device
# bootstrap calls it, so the wiring lives in ONE place per D-092):
#   . .\join.ps1 -AsLibrary ; Join-KitMemory -Godspeed 'C:\godspeed'
#
# Safe to run as many times as you like. It never deletes a memory.
# Junctions, not symlinks: a junction needs no administrator rights on Windows.
# =============================================================================
param(
    [string]$Godspeed,
    # Which AI tools may be synced from this PC, as a comma list (e.g. claude,codex).
    # '-' means none. The default '(auto)' means "no choice made this run": keep what
    # this device already has recorded, or every syncable tool found here.
    [string]$Sources = '(auto)',
    # Run ONE step and leave the rest of this PC alone. The only step so far is
    # 'menerio': ask about Menerio, store the key, give every assistant here the
    # connection. Connect-KitMenerioOnly says what it runs and why it exists.
    [string]$Only,
    [switch]$AsLibrary
)
# Started from PowerShell 7, Windows PowerShell 5.1 inherits its module path and cannot find Get-FileHash: use its own.
if($PSVersionTable.PSEdition -eq 'Desktop' -and $env:PSModulePath -match '(?i)[\\/]PowerShell[\\/](7[^\\/;]*|Modules)([\\/;]|$)'){$env:PSModulePath=(@((Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WindowsPowerShell\Modules'),$(if([Environment]::GetEnvironmentVariable('PSModulePath','Machine')){[Environment]::GetEnvironmentVariable('PSModulePath','Machine')}else{(Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules')+';'+(Join-Path $PSHOME 'Modules')}))|Where-Object{$_}) -join ';'}

# git waits for ever on a connection that is open but sends nothing. Two minutes without a single byte
# end the download, and the step says what it could not fetch (the same two values are in lib.sh).
if(-not $env:GIT_HTTP_LOW_SPEED_LIMIT){$env:GIT_HTTP_LOW_SPEED_LIMIT='1'}
if(-not $env:GIT_HTTP_LOW_SPEED_TIME){$env:GIT_HTTP_LOW_SPEED_TIME='120'}

function Write-KbOk   { param($m) Write-Host "   ok: $m" }
function Write-KbWarn { param($m) Write-Warning $m }
function Write-KbSay  { param($m) Write-Host "`n== $m" -ForegroundColor Cyan }

function Set-KbTextFile {
    <#  Write a text file as UTF-8 with no byte-order mark.

        Not `Set-Content -Encoding utf8NoBOM`, which only exists in PowerShell 7.
        Windows ships 5.1 and that is what a double-clicked installer runs under,
        so anything here that 7 alone understands fails on the machine of every
        person who has not gone looking for a newer PowerShell.

        AllowEmptyString is not decoration. A mandatory [string[]] refuses an array
        holding a blank line, and every one of these files is prose with blank
        lines in it, so without it this function rejects its only real input. #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][AllowEmptyCollection()][string[]]$Lines = @()
    )
    [System.IO.File]::WriteAllLines($Path, $Lines, (New-Object System.Text.UTF8Encoding($false)))
    if (-not (Test-Path $Path)) { throw "could not write $Path" }
}

# raw.githubusercontent.com refuses anything below TLS 1.2, and Windows PowerShell
# 5.1 still defaults to older ones. Without this line every download here fails
# with a connection error that names nothing useful.
try {
    [Net.ServicePointManager]::SecurityProtocol =
        [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }

function Get-KitMemoryLinkPath {
    <#  Where Claude Code keeps the memory for this mission control folder. Derived from the
        path, never typed in, so it still works when the mission control sits somewhere else
        on the next machine. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $mangled = ($Godspeed -replace '[^a-zA-Z0-9]', '-').ToLower()
    Join-Path $HOME ".claude\projects\$mangled\memory"
}

function Update-KitFolderNames {
    <#  Rename an older mission control's folders to the names that say WHEN each one is read.

        The first shape of this system had context/ for what you write and memory/ for what
        your assistant writes. That describes who typed it, which nobody asks while working.
        The names now answer the question that decides everything: profile/ and rules/ every
        session, observations/ when the subject comes up, prompts/ only when you ask by name.

        Safe to run again, and safe on a mission control that never had the old names. It renames ONLY
        when the new name is absent, so a reader who already has both keeps both and is told,
        rather than having two folders silently merged. Nothing is ever deleted. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    foreach ($pair in @(@('context','profile'), @('memory','observations'))) {
        $old = Join-Path $Godspeed $pair[0]
        $new = Join-Path $Godspeed $pair[1]
        if (-not (Test-Path $old)) { continue }
        if (Test-Path $new) {
            # COUNT, do not guess. The old wording said "delete the empty one" and was
            # printed at a reader whose folders both held four files.
            $nOld = @(Get-ChildItem -LiteralPath $old -Force -ErrorAction SilentlyContinue).Count
            $nNew = @(Get-ChildItem -LiteralPath $new -Force -ErrorAction SilentlyContinue).Count
            Write-KbWarn "folders: you have both $($pair[0])\ ($nOld inside) and $($pair[1])\ ($nNew inside).
     They are one room under two names, and your assistant reads $($pair[1])\. Nothing was
     moved and nothing was lost. Move what you want to keep into $($pair[1])\, then delete
     $($pair[0])\."
            continue
        }
        $moved = $false
        if (Test-Path (Join-Path $Godspeed '.git')) {
            git -C $Godspeed ls-files --error-unmatch $pair[0] 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                git -C $Godspeed mv $pair[0] $pair[1] 2>&1 | Out-Null
                $moved = ($LASTEXITCODE -eq 0)
            }
        }
        if (-not $moved) { Move-Item $old $new }
        Write-KbOk "folders: $($pair[0])\ is now $($pair[1])\, which says when your assistant reads it"
    }
    # rules\ has never had another name, so it is always safe to make. The other two are
    # made ONLY when this mission control is not already keeping them under their old name. Creating
    # them regardless is precisely how the duplicate room got built.
    New-Item -ItemType Directory -Force (Join-Path $Godspeed 'rules') | Out-Null
    foreach ($pair in @(@('context','profile'), @('memory','observations'))) {
        if (-not (Test-Path (Join-Path $Godspeed $pair[0]))) {
            New-Item -ItemType Directory -Force (Join-Path $Godspeed $pair[1]) | Out-Null
        }
    }
}

function Get-KitRoomTwin {
    <#  If this mission control already keeps that room under its OTHER name, return that other name.

        context\ and profile\ are the same room, and so are memory\ and observations\.
        Measured on a real existing mission control during Run 2: the top-up found no profile\, so it
        copied the starter's in beside a context\ that already held the same four
        filenames, and the next run then complained about a duplicate it had made itself.
        Answers in both directions, so it is safe to ask about either spelling. #>
    param([Parameter(Mandatory)][string]$Godspeed, [Parameter(Mandatory)][string]$Name)
    foreach ($pair in @(@('context','profile'), @('memory','observations'))) {
        if ($Name -eq $pair[1] -and (Test-Path (Join-Path $Godspeed $pair[0]))) { return $pair[0] }
        if ($Name -eq $pair[0] -and (Test-Path (Join-Path $Godspeed $pair[1]))) { return $pair[1] }
    }
    return ''
}

function Initialize-KitMemoryIndex {
    param([Parameter(Mandatory)][string]$Godspeed)
    Update-KitFolderNames -Godspeed $Godspeed
    $mem = Join-Path $Godspeed 'observations'
    New-Item -ItemType Directory -Force $mem | Out-Null
    $idx = Join-Path $mem 'MEMORY.md'
    if (Test-Path $idx) { return }
    $lines = @(
        '# What I remember, and where it goes'
        ''
        'Your assistant loads this page every session, so it is short on purpose.'
        ''
        '**The rules are not here.** They live in `rules/`, one file per rule with the'
        'whole story, and the short version of every one of them is compiled into'
        '`AGENTS.md`, which your assistant reads before anything else.'
        ''
        '**What it works out about you goes here**, one file per fact, and it opens one'
        'only when the subject comes up. That is why this page stays small while the'
        'folder behind it can grow as large as it likes.'
        ''
        '**The four folders, and the only thing that separates them is WHEN they are read:**'
        ''
        '    profile/       what it knows because you told it ...... every session'
        '    rules/         how it should behave .................... compiled into AGENTS.md'
        '    observations/  what it worked out on its own ........... when the subject comes up'
        '    prompts/       what you typed to an AI ................. never, unless you ask'
        ''
        'All of it lives in your mission control folder rather than inside one AI tool, so every'
        'assistant on every one of your machines reads the same thing.'
        ''
        'Write a new one here as `some-fact.md`, with a `name` and a one-line'
        '`description` at the top so a session can tell whether to open it.'
    )
    Set-KbTextFile -Path $idx -Lines $lines
    Write-KbOk "memory: created the page at $idx"
}

function Join-KitMemory {
    <#  Point the assistant's private memory folder at the mission control's observations/ folder,
        which is where what an assistant works out on its own belongs, so one memory is
        shared by every machine and every assistant. #>
    param([Parameter(Mandatory)][string]$Godspeed)

    # The index belongs to the mission control, not to any one tool, so it is seeded even
    # when the link below is skipped.
    Initialize-KitMemoryIndex -Godspeed $Godspeed

    # Only for a PC that actually has Claude Code, and whose owner has not
    # switched it off. Before this guard, a PC that had never seen Claude Code
    # got a fabricated ~\.claude profile folder out of nowhere. The functions it
    # leans on live a little further down this file.
    if (-not (Test-KitAiTool 'claude')) {
        Write-KbOk "memory: Claude Code is not on this PC, so there is no memory folder to share yet. Run this again once it is installed."
        return
    }
    if (@((Get-KitEnabledSources) -split ',' | ForEach-Object { $_.Trim() }) -notcontains 'claude') {
        Write-KbOk "memory: you chose not to sync Claude Code on this PC, so its memory folder was left alone."
        return
    }

    $mem  = Join-Path $Godspeed 'observations'
    $link = Get-KitMemoryLinkPath -Godspeed $Godspeed

    $item = Get-Item $link -Force -ErrorAction SilentlyContinue
    if ($item -and $item.LinkType) {
        # A link pointing at the WRONG mission control is the failure that looks like success:
        # the assistant keeps writing memories into a folder nobody syncs any more.
        $target = @($item.Target)[0]
        if ($target -and ((Resolve-Path $target -ErrorAction SilentlyContinue).Path -eq (Resolve-Path $mem).Path)) {
            Write-KbOk "memory: already shared with $mem"
            return
        }
        Write-KbWarn "memory: the link pointed at $target, not at this mission control. Repointing it."
        (Get-Item $link -Force).Delete()
    }
    elseif ($item) {
        # Real memories from before this ran. Carry them in, then move the folder
        # aside with a timestamp. Never delete: a memory nobody can get back is the
        # one thing this whole design exists to prevent.
        Get-ChildItem $link -File | Where-Object { -not (Test-Path (Join-Path $mem $_.Name)) } |
            ForEach-Object { Copy-Item $_.FullName $mem; Write-KbOk "memory: carried over $($_.Name)" }
        $stash = "$link.replaced-$(Get-Date -Format yyyyMMddHHmmss)"
        Move-Item $link $stash
        Write-KbOk "memory: your old folder is kept at $stash (delete it once you are happy)"
    }

    New-Item -ItemType Directory -Force (Split-Path $link -Parent) | Out-Null
    New-Item -ItemType Junction -Path $link -Target $mem | Out-Null
    Write-KbOk "memory: $link now points at $mem, so every machine shares it"
}

# =============================================================================
# WHICH AI TOOLS LIVE ON THIS PC, AND WHICH OF THEM MAY BE SYNCED
#
# The Windows twin of the same section in lib.sh: same ids, same order, same
# words, so a person moving between machines is told the same story. Added
# 2026-08-11, because before this the installer wired sync with no detection,
# no disclosure and no choice: it created a Claude Code memory link on PCs that
# had never seen Claude Code, and the harvest read Codex's conversation logs
# and pushed them to the mission control's repository without one sentence saying so.
#
#   DETECTED  the tool leaves files on this PC, so we can see it is here.
#   SYNCABLE  this kit can read what the person typed to it: Claude Code
#             (memory + prompts), Codex (prompts), Hermes (prompts).
#             Everything else is shown with the reason it is not.
#   ENABLED   the person said yes. Recorded per device in ~\.godspeed\device.env as
#             GODSPEED_PROMPT_SOURCES. The value "-" means NONE: a Windows
#             environment variable cannot hold an empty string, so none needs a
#             spelling that survives one.
# =============================================================================

$script:KitSupportedSources = @('claude', 'codex', 'hermes', 'opencode')
# What a PC that never recorded a choice keeps reading: the sources that existed
# before there was a choice, and never one added since (OpenCode arrived
# 2026-09-21). A new source is read only where its owner ticked it.
$script:KitLegacyDefaultSources = @('claude', 'codex', 'hermes')

function Get-KitHome {
    <#  KB_HOME wins so the test suite can hand these functions a pretend home
        folder instead of reading (or writing into) the real one. #>
    if ($env:KB_HOME) { return $env:KB_HOME }
    return $HOME
}

function Test-KitAiTool {
    <#  Is this AI tool really installed on this PC? Each fingerprint is the
        program itself or the place the tool keeps its own conversations, never
        merely a folder with the tool's name. Until 2026-09-21 a folder was
        enough, and the wizard listed tools nobody had: skill installers make
        .copilot\skills, .gemini\skills, .cursor\skills and .config\opencode\skills
        for every assistant they know of, and Google Antigravity keeps its
        settings in .gemini, so "Gemini CLI" showed on a PC that never had it.
        KB_ASSUME_TOOLS is the test override: a comma list of ids to report as
        present, or "-" for a PC with nothing. #>
    param([Parameter(Mandatory)][string]$Id)
    if ($env:KB_ASSUME_TOOLS) {
        return ((($env:KB_ASSUME_TOOLS -split ',') | ForEach-Object { $_.Trim() }) -contains $Id)
    }
    $h = Get-KitHome
    $cmd = { param($n) [bool](Get-Command $n -CommandType Application -ErrorAction SilentlyContinue) }
    switch ($Id) {
        'claude'   { return ((& $cmd 'claude') -or (Test-Path (Join-Path $h '.claude\projects')) -or
                             (Test-Path (Join-Path $h '.claude.json'))) }
        'codex'    { return ((& $cmd 'codex') -or (Test-Path (Join-Path $h '.codex\sessions')) -or
                             (Test-Path (Join-Path $h '.codex\auth.json')) -or
                             (Test-Path (Join-Path $h '.codex\config.toml'))) }
        # config.yaml is the marker every install has. The old marker, a
        # profiles\ subfolder, missed any install still on its default profile,
        # and the old location, ~\.hermes, is not where Windows keeps it - which
        # between them made Hermes invisible on the machine of the person
        # writing the book about it. HERMES_HOME wins because that is where a
        # relocated install actually lives.
        'hermes'   { foreach ($d in @($env:HERMES_HOME,
                         $(if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'hermes' }),
                         (Join-Path $h '.hermes'))) {
                         if ($d -and (Test-Path (Join-Path $d 'config.yaml'))) { return $true }
                     }
                     return $false }
        # Its conversation database. OpenCode keeps it in the same place on
        # every system, Windows included.
        'opencode' { $data = if ($env:XDG_DATA_HOME) { $env:XDG_DATA_HOME } else { Join-Path $h '.local\share' }
                     return ((& $cmd 'opencode') -or (Test-Path (Join-Path $data 'opencode\opencode.db'))) }
        'cursor'   { return ((& $cmd 'cursor') -or
                             ($env:LOCALAPPDATA -and (Test-Path (Join-Path $env:LOCALAPPDATA 'Programs\cursor\Cursor.exe'))) -or
                             ($env:APPDATA -and (Test-Path (Join-Path $env:APPDATA 'Cursor\User')))) }
        'copilot'  { return ((& $cmd 'copilot') -or (Test-Path (Join-Path $h '.copilot\session-state')) -or
                             (Test-Path (Join-Path $h '.copilot\history-session-state'))) }
        'gemini'   { return ((& $cmd 'gemini') -or (Test-Path (Join-Path $h '.gemini\tmp')) -or
                             (Test-Path (Join-Path $h '.gemini\settings.json'))) }
        'openclaw' { return ((& $cmd 'openclaw') -or (Test-Path (Join-Path $h '.openclaw\openclaw.json'))) }
    }
    return $false
}

function Get-KitAiToolInfo {
    <#  sync|Human name|   "sync" is what this kit can copy TODAY: memory+prompts,
        prompts, or none. A tool whose conversations live only on its maker's
        servers (Claude Desktop, Perplexity Comet) is not on this roster at all:
        there is nothing on the PC to copy, so naming it on a page about copying
        told the person nothing they could act on. #>
    param([Parameter(Mandatory)][string]$Id)
    switch ($Id) {
        'claude'   { return 'memory+prompts|Claude Code|' }
        'codex'    { return 'prompts|Codex|' }
        'hermes'   { return 'prompts|Hermes|' }
        'opencode' { return 'prompts|OpenCode|' }
        'cursor'   { return 'none|Cursor|' }
        'copilot'  { return 'none|GitHub Copilot|' }
        'gemini'   { return 'none|Gemini CLI|' }
        'openclaw' { return 'none|OpenClaw|' }
    }
    return $null
}

function Find-KitAiTools {
    <#  One line per AI tool found on this PC:  id|sync|Human name|
        Fixed order, copyable-first, so every caller (the report below, the
        wizard's checklist) shows the same list in the same order. #>
    foreach ($id in @('claude', 'codex', 'hermes', 'opencode', 'cursor', 'copilot', 'gemini', 'openclaw')) {
        if (Test-KitAiTool $id) { "$id|$(Get-KitAiToolInfo $id)" }
    }
}

function Get-KitDeviceEnvValue {
    param([Parameter(Mandatory)][string]$Name)
    $p = Join-Path (Get-KitHome) '.godspeed\device.env'
    if (-not (Test-Path $p)) { return $null }
    $val = $null
    foreach ($line in @(Get-Content $p -ErrorAction SilentlyContinue)) {
        $l = $line -replace '^\s*export\s+', ''
        if ($l -match '^\s*#') { continue }
        $m = [regex]::Match($l, '^\s*' + [regex]::Escape($Name) + '\s*=(.*)$')
        if ($m.Success) { $val = $m.Groups[1].Value.Trim().Trim('"').Trim("'") }
    }
    return $val
}

function Get-KitEnabledSources {
    <#  Which syncable tools the person said yes to, as a comma list ('' = none).
        Who decides, in order: KB_SYNC_SOURCES this run, the choice recorded on
        this device, and only then the tools every machine read before there
        was a choice ($script:KitLegacyDefaultSources), where they are found. #>
    $v = $env:KB_SYNC_SOURCES
    if ($null -eq $v) { $v = Get-KitDeviceEnvValue 'GODSPEED_PROMPT_SOURCES' }
    if ($null -eq $v) {
        $found = @()
        foreach ($id in $script:KitLegacyDefaultSources) { if (Test-KitAiTool $id) { $found += $id } }
        return ($found -join ',')
    }
    if ($v.Trim() -eq '-') { return '' }
    return $v
}

function Set-KitPromptSources {
    <#  Record the choice on this device, in ~\.godspeed\device.env rather than in the
        mission control, because the mission control travels to every machine and this is a fact about
        one of them. #>
    param([AllowEmptyString()][string]$Value = '')
    if ($Value.Trim() -eq '-') { $Value = '' }
    $dir = Join-Path (Get-KitHome) '.godspeed'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $f = Join-Path $dir 'device.env'
    $lines = @()
    if (Test-Path $f) { $lines = @(Get-Content $f) }
    $found = $false
    $lines = @($lines | ForEach-Object {
        if ($_ -match '^\s*GODSPEED_PROMPT_SOURCES=') { $found = $true; "GODSPEED_PROMPT_SOURCES=$Value" } else { $_ }
    })
    if (-not $found) { $lines += "GODSPEED_PROMPT_SOURCES=$Value" }
    Set-Content -Path $f -Value $lines -Encoding ascii
    Write-KbOk "recorded your choice on this device: GODSPEED_PROMPT_SOURCES=$Value (in $f)"
}

function Set-KitPromptSince {
    <#  THE MOMENT THIS PC BEGAN SAVING NEW CHATS (2026-10-12). The Windows twin of
        kb_write_prompt_since in lib.sh. Every new conversation with an AI app on this PC is
        saved from then on, ticked or not; the "Your conversations" boxes decide only whether
        a tool's chats from BEFORE that moment come in too. Until 2026-10-12 an unticked box
        meant the tool was never read at all, and the book tells every reader to leave them
        all unticked, so no reader ever had a conversation saved. Recorded once, as
        GODSPEED_PROMPT_SINCE in ~\.godspeed\device.env, never moved afterwards. Returns $true
        when it wrote the line now. #>
    if ($null -ne (Get-KitDeviceEnvValue 'GODSPEED_PROMPT_SINCE')) { return $false }
    $dir = Join-Path (Get-KitHome) '.godspeed'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $f = Join-Path $dir 'device.env'
    $lines = @()
    if (Test-Path $f) { $lines = @(Get-Content $f) }
    $lines += 'GODSPEED_PROMPT_SINCE=' + [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
    Set-Content -Path $f -Value $lines -Encoding ascii
    return $true
}

function Write-KitSyncReport {
    <#  The truth about this PC, built from what was detected and chosen, never
        from the promise. This is what the completion screen prints. Worded
        around what actually happens, copying conversations, because the old
        "not syncable" read as "does not work with your mission control", which was never
        meant. Since 2026-10-12 every new conversation is saved (Set-KitPromptSince) and the
        choice decides only about the older ones, so the report says both, in that order. #>
    $on = @((Get-KitEnabledSources) -split ',' | Where-Object { $_ })
    $saved = @(); $older = @(); $off = @(); $other = @()
    foreach ($line in @(Find-KitAiTools)) {
        $p = $line -split '\|', 4
        if ($p.Count -lt 3) { continue }
        $id = $p[0]; $sync = $p[1]; $name = $p[2]
        if ($sync -eq 'none') {
            $other += $name
        } elseif ($on -contains $id) {
            if ($sync -eq 'memory+prompts') { $saved += "  - ${name}: what you type to it and its answers, and its memory folder" }
            else { $saved += "  - ${name}: what you type to it, and its answers" }
            $older += $name
        } else {
            $saved += "  - ${name}: what you type to it, and its answers"
            $off += $name
        }
    }
    if ($saved.Count -gt 0) {
        Write-Host "Every new conversation on this PC is saved in your mission control from now on:"
        $saved | ForEach-Object { Write-Host $_ }
    } else {
        Write-Host "Every new conversation on this PC is saved in your mission control from now on,"
        Write-Host "  with Hermes, Claude Code, Codex or OpenCode, as soon as one of them is here."
    }
    if ($older.Count -gt 0) {
        Write-Host "Older conversations brought in as well: $($older -join ', ')."
    }
    if ($off.Count -gt 0) {
        Write-Host "Older conversations left out, as you chose: $($off -join ', ')."
        Write-Host "  To bring them in too, run the installer again and tick them."
    }
    if ($other.Count -gt 1) {
        Write-Host "Also on this PC: $($other -join ', '). You can open your mission control folder in them like in any"
        Write-Host "  other assistant; only their conversations cannot be copied into the mission control yet."
    } elseif ($other.Count -eq 1) {
        Write-Host "Also on this PC: $($other[0]). You can open your mission control folder in it like in any"
        Write-Host "  other assistant; only its conversations cannot be copied into the mission control yet."
    }
}

# =============================================================================
# FINDING A GODSPEED THAT IS ALREADY HERE, AND PUTTING ITS COMMANDS WITHIN REACH
#
# Added 2026-08-09. `godspeed map` on the Windows work PC answered with a file path
# from the rented server, and fixing the tool itself only got halfway: there was
# no `godspeed` command on that machine at all. The server has one because its deploy
# script copies the tools into /usr/local/bin. Nothing did the same for a laptop.
# =============================================================================

function Test-KitGodspeed {
    <#  Is this a mission control, or just a folder called mission control? Checked before every answer so
        discovery cannot hand back an empty directory that matched on its name. #>
    param([string]$Dir)
    if (-not $Dir -or -not (Test-Path (Join-Path $Dir '.git'))) { return $false }
    return ((Test-Path (Join-Path $Dir 'memory')) -or (Test-Path (Join-Path $Dir 'AGENTS.md')) -or
            (Test-Path (Join-Path $Dir 'CLAUDE.md')))
}

function Get-KitDefaultGodspeedDir {
    <#  Where a new mission control goes when nobody said: the top of the user folder, the same
        sentence on every OS (D-179, 2026-09-01). C:\godspeed stays a power option a person
        types in, never the suggestion. #>
    return (Join-Path $HOME 'godspeed')
}

function Get-KitCloudSyncedParents {
    <#  The folders a cloud drive syncs by default. OneDrive's folder backup takes
        Desktop, Documents and Pictures, and on newer Windows Music and Videos too.
        GetFolderPath follows the redirection when backup is already on, so this finds
        the folder wherever OneDrive moved it. The OneDrive roots come last, for a path
        typed straight into them. #>
    $out = @()
    foreach ($k in 'Desktop', 'MyDocuments', 'MyPictures', 'MyMusic', 'MyVideos') {
        $p = $null
        try { $p = [Environment]::GetFolderPath($k) } catch { $p = $null }
        if ($p) { $out += $p }
    }
    foreach ($v in @($env:OneDrive, $env:OneDriveConsumer, $env:OneDriveCommercial)) {
        if ($v) { $out += $v }
    }
    return $out
}

function Get-KitGodspeedPathRefusal {
    <#  One plain sentence when the path is a place a mission control must not go, else $null.
        The rule is D-179's: never under a folder a cloud drive syncs, because a synced
        git folder gets its history corrupted (lock files copied mid-write, duplicate
        conflict copies). The drive root, C:\godspeed, is allowed on purpose. #>
    param([string]$Path)
    if (-not $Path -or -not $Path.Trim()) {
        return "a mission control needs a folder path, for example $(Get-KitDefaultGodspeedDir)"
    }
    $want = (Get-KitRealPath $Path).TrimEnd('\')
    foreach ($parent in Get-KitCloudSyncedParents) {
        $p = (Get-KitRealPath $parent).TrimEnd('\')
        if (-not $p) { continue }
        if ($want.Equals($p, [System.StringComparison]::OrdinalIgnoreCase) -or
            $want.StartsWith($p + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            return "$p is backed up by a cloud drive, and a synced mission control gets its history corrupted. Put it at $(Get-KitDefaultGodspeedDir) instead, or at C:\godspeed if you want the shortest path."
        }
    }
    return $null
}

function Test-KitSamePath {
    <#  Do these two paths name the same folder? Windows case, trailing slashes and
        junctions all have to be settled before two mission control paths can be compared, and the
        comparison was inlined in three places before this function existed. #>
    param([string]$A, [string]$B)
    if (-not $A -or -not $B) { return $false }
    return (Get-KitRealPath $A).TrimEnd('\').Equals(
            (Get-KitRealPath $B).TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-KitBeside {
    <#  Is this run putting a mission control BESIDE the one this computer already works from,
        instead of making it the one this computer works from?

        WHY THIS EXISTS. Exactly five things on a Windows account answer the question
        "which mission control does this computer work from": the GODSPEED_DIR line in ~\.godspeed\device.env,
        the GODSPEED_DIR user environment variable, the two scheduled jobs, and Hermes'
        terminal.cwd. Every other wiring step is either inside the mission control folder or keyed
        by the mission control's own path (the assistant memory link mangles the path into its
        folder name, and Install-KitGodspeedCli writes nothing at all for a mission control that ships
        no commands), so it cannot collide. Before this switch existed, a second mission control on
        one machine took all five, and the first mission control's daily jobs went quiet with
        nothing on screen to say so: the same failure as a renamed folder
        (observations/a-renamed-folder-silences-every-tool-that-hardcoded-it).

        Who wants it: anyone keeping a work mission control beside a personal one, a reader trying
        the book's mission control before moving into it, and a screen recording that has to show a
        clean mission control on a machine that already carries a full one.

        An environment variable rather than a parameter threaded through five
        functions, matching KB_SYNC_SOURCES and KB_HERMES_BIN: the installer makes the
        choice once, every wiring step reads it wherever it lands, and a test sets it
        in one place. #>
    return ($env:KB_BESIDE -eq '1')
}

function Find-KitGodspeed {
    <#  The mission control already installed on this machine, or $null. A machine that has one
        knows where it is in more than one way, so look before asking the reader.
        Plain foreach loops on purpose: `return` inside a ForEach-Object only ends
        that one item, so a pipeline here would keep searching after it had won. #>
    param([string]$Hint)

    foreach ($c in @($Hint, $env:GODSPEED_DIR, $env:GODSPEED)) {
        if (Test-KitGodspeed $c) { return (Resolve-Path $c).Path }
    }
    # A machine joined once before already told us: the assistant's memory folder is
    # a junction straight into the mission control. Read where it points. The folder's own name is
    # no help - every one of : \ . and a space became the same dash on the way in.
    $projects = @(Get-ChildItem (Join-Path $HOME '.claude\projects') -Directory -ErrorAction SilentlyContinue)
    foreach ($p in $projects) {
        $item = Get-Item (Join-Path $p.FullName 'memory') -Force -ErrorAction SilentlyContinue
        if (-not $item -or -not $item.LinkType) { continue }
        $t = @($item.Target)[0]
        if (-not $t) { continue }
        $d = Split-Path $t -Parent
        if (Test-KitGodspeed $d) { return (Resolve-Path $d).Path }
    }

    # The 'godspeed' names are where readers installed before the 2026-09-22 rename. A person who
    # already has one keeps working without moving anything.
    foreach ($c in @((Join-Path $HOME 'godspeed'), 'C:\godspeed', (Join-Path $HOME 'Documents\godspeed'),
                     (Join-Path $HOME 'dev\godspeed'))) {
        if (Test-KitGodspeed $c) { return (Resolve-Path $c).Path }
    }
    return $null
}

function Invoke-KitGit {
    <#  git, with its chatter silenced and with no power to abort the run.

        WHY THIS EXISTS. setup-godspeed.ps1 sets $ErrorActionPreference = 'Stop', and PowerShell
        7.3 and newer turn ANY line a native program writes to stderr into a terminating
        error ($PSNativeCommandUseErrorActionPreference, on by default). git writes plenty
        of ordinary progress there. On 2026-09-03 the line "Applied autostash." stopped the
        installer dead, halfway through, on a mission control whose only sin was an edited file that had
        not been committed yet. A reader who has written something in their mission control, which is
        the entire point of owning one, would have hit exactly that. Redirecting with 2>$null
        does not help: the error is raised before the redirection is considered.

        $LASTEXITCODE is what decides whether git actually failed, and it survives this. #>
    param([Parameter(Mandatory, ValueFromRemainingArguments = $true)][string[]]$GitArgs)
    $eap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & git @GitArgs 2>&1 | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }
    } finally {
        $ErrorActionPreference = $eap
    }
}

function Update-KitGodspeed {
    <#  Bring an existing installation up to date. Never fatal: a machine with no
        network should still finish wiring itself and just say it is behind. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    if (-not (Test-Path (Join-Path $Godspeed '.git'))) {
        Write-KbWarn "$Godspeed is not a git folder, so there is nothing to pull. Continuing."
        return
    }
    # A mission control made on this machine five minutes ago has no remote yet, and telling
    # its owner it "could not pull" and "may be out of date" is alarming and
    # untrue: there is nowhere to be out of date FROM. Say the useful thing
    # instead, which is the step that would make their folder reach their other
    # machines.
    Invoke-KitGit -C $Godspeed remote get-url origin | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-KbOk "this mission control lives only on this computer for now. Give it a home on GitHub when you are ready, and it will travel to your other machines."
        return
    }
    $branch = @(Invoke-KitGit -C $Godspeed rev-parse --abbrev-ref HEAD)[0]
    if (-not $branch -or $branch -eq 'HEAD') { $branch = 'main' }
    Invoke-KitGit -C $Godspeed pull --rebase --autostash -q origin $branch | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-KbOk "updated your mission control to $(@(Invoke-KitGit -C $Godspeed log -1 --format='%h %s')[0])"
    } else {
        Write-KbWarn "could not pull (no network, or a conflict to sort out by hand). Continuing with the copy already on this machine, which may be out of date."
    }
}

function Get-KitGitBash {
    <#  `bash` on the Windows PATH is normally the WSL launcher, and WSL cannot open
        C:\godspeed\... the way these tools expect - it sees /mnt/c. Git Bash is the one
        that can. git is already a prerequisite, so derive it from where git is
        rather than trusting whatever PATH resolves. #>
    $git = (Get-Command git -ErrorAction SilentlyContinue).Source
    if ($git) {
        $root = Split-Path (Split-Path $git -Parent) -Parent
        foreach ($rel in 'bin\bash.exe', 'usr\bin\bash.exe') {
            $c = Join-Path $root $rel
            if (Test-Path $c) { return $c }
        }
    }
    foreach ($c in @("$env:ProgramFiles\Git\bin\bash.exe", "${env:ProgramFiles(x86)}\Git\bin\bash.exe")) {
        if (Test-Path $c) { return $c }
    }
    return $null
}

function Get-KitPython {
    <#  A python this PC will actually run, probed the way the mission control's own CLI probes it.
        Windows rarely has `python3`; it has `python`, or the `py` launcher, or neither. #>
    foreach ($c in 'python3', 'python', 'py') {
        $cmd = Get-Command $c -ErrorAction SilentlyContinue
        if (-not $cmd) { continue }
        # PROVE IT RUNS. Windows ships stubs at %LOCALAPPDATA%\Microsoft\WindowsApps named
        # python.exe and python3.exe that are not Python at all: they open the Microsoft Store
        # page. Get-Command finds them, they are first on PATH, and baking one into a command
        # gives somebody a shop instead of an answer, with nothing on screen explaining it.
        # Asking for a version separates the real one from the shop in about 200 milliseconds.
        $ok = $false
        try {
            $eap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            & $cmd.Source --version 2>&1 | Out-Null
            $ok = ($LASTEXITCODE -eq 0)
        } catch { $ok = $false } finally { $ErrorActionPreference = $eap }
        if ($ok) { return $cmd.Source }
    }
    return $null
}

# Saves a folder into the person's own PATH, the one every new terminal starts with. Only when the
# folder is inside their real profile: a test run with HOME pointed at a scratch folder used to
# write that scratch folder into the real PATH, where it stayed after the folder was gone
# (found on 2026-09-23). This session still gets the folder either way.
function Add-KitUserPath([string]$bin) {
    $real = [Environment]::GetFolderPath('UserProfile')
    if (-not $real -or -not ([IO.Path]::GetFullPath($bin)).StartsWith([IO.Path]::GetFullPath($real) + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (($userPath -split ';') -contains $bin) { return $false }
    $joined = if ($userPath) { "$bin;$userPath" } else { $bin }
    [Environment]::SetEnvironmentVariable('Path', $joined, 'User')
    return $true
}

function Add-KitInstalledCommands {
    <#  The names this installer wrote into ~\.local\bin, one per line in
        ~\.godspeed\installed-commands.txt. The uninstaller removes exactly these. The folder is
        shared with other programs (Claude Code keeps its own program there), so "everything in it"
        was never ours to take. Until 18 October 2026 nothing was recorded, and uninstalling left
        about twenty helpers there and the folder on PATH. #>
    param([string[]]$Names)
    $Names = @($Names | Where-Object { $_ })
    if ($Names.Count -eq 0) { return }
    $dir = Join-Path (Get-KitHome) '.godspeed'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $f = Join-Path $dir 'installed-commands.txt'
    $have = @()
    if (Test-Path -LiteralPath $f) { $have = @(Get-Content -LiteralPath $f | Where-Object { $_ }) }
    Set-Content -LiteralPath $f -Value @(@($have + $Names) | Sort-Object -Unique) -Encoding ascii
}

# The mark on every Git Bash launcher Install-KitGodspeedCli writes, so a later run knows the file
# is its own to replace and a kit program of the same name is not.
$script:KitCliShimMark = '# godspeed-cli-shim: runs the mission control command named below'
function Test-KitCliShim([string]$path) {
    try { return [bool](Select-String -LiteralPath $path -SimpleMatch $script:KitCliShimMark -Quiet -ErrorAction Stop) }
    catch { return $false }
}

function Install-KitGodspeedCli {
    <#  Put the mission control's own commands on this machine's PATH.

        ALL of them, not just `godspeed`. `godspeed memory search` is a wrapper that runs
        `mc-memory-lookup` by bare name, so a PATH holding only `godspeed` gives you a
        command that exists and then fails, which is the worst of the three states.
        Quiet on a mission control that ships no tools, which is every reader's mission control. #>
    param([Parameter(Mandatory)][string]$Godspeed)

    # WHERE THE COMMANDS ARE. A mission control that keeps its programs in a separate engine has
    # them at dev\godspeed-engine\agents\mc-cli, not at agents\mc-cli. Until 2026-10-11 only the
    # second place was looked at, so after the author's engine moved out (2026-09-22) this
    # returned without a word on every Windows machine and `godspeed` stopped being a command
    # there, while the installer reported success. Either place counts now, and a mission
    # control that HAS an engine but no commands in it is said out loud instead of skipped.
    $src = $null
    foreach ($c in @((Join-Path $Godspeed 'agents\mc-cli'), (Join-Path $Godspeed 'dev\godspeed-engine\agents\mc-cli'))) {
        if (Test-Path (Join-Path $c 'godspeed')) { $src = $c; break }
    }
    if (-not $src) {
        if (Test-Path (Join-Path $Godspeed 'dev\godspeed-engine')) {
            Write-KbWarn "commands: $Godspeed has an engine folder (dev\godspeed-engine) but no agents\mc-cli\godspeed in it, so the mission control commands were NOT installed. Pull the engine and run this again."
        }
        return
    }

    $bash = Get-KitGitBash
    if (-not $bash) {
        Write-KbWarn "could not find Git Bash, so the mission control commands were NOT installed. Install Git for Windows (winget install --id Git.Git) and run this again."
        return
    }

    $bin = Join-Path $HOME '.local\bin'
    New-Item -ItemType Directory -Force $bin | Out-Null
    $node = (Get-Command node -ErrorAction SilentlyContinue).Source
    $py   = Get-KitPython
    $n = 0
    $script:KitCliWritten = @()
    Get-ChildItem $src -File |
        Where-Object { ($_.Name -eq 'godspeed' -or $_.Name -like 'mc-*') -and $_.Extension -notin '.env', '.md' } |
        ForEach-Object {
            $target = $_.FullName -replace '\\', '/'
            # A NAME THE KIT'S OWN PROGRAMS ALREADY HOLD IS THEIRS. Install-KitGodspeedTools puts
            # real files in this folder (mc-due, mc-run, ...) and writes their launchers; a
            # command here of the same name must not take the launcher back, or the two
            # installers swap it on every run. Only a launcher this function wrote is replaced.
            $own = Join-Path $bin $_.Name
            if ((Test-Path $own) -and -not (Test-KitCliShim $own)) { return }
            # A kit launcher finds its program beside itself with %~dp0; one of ours never does.
            $ownCmd = "$own.cmd"
            if ((Test-Path $ownCmd) -and ((Get-Content -LiteralPath $ownCmd -Raw) -match '%~dp0')) { return }
            # WHICH RUNNER, read from the file's own first line.
            #
            # Every one of these got `bash "<file>" %*` until 2026-09-03, and 18 of the mission control's
            # own commands are Python or Node. bash does not honour a shebang in a file it is
            # handed as an argument, it just reads it as bash, so `mc-check-voice` answered
            # "import: command not found" and every one of those 18 was broken when typed by
            # name. It went unnoticed because the `godspeed` dispatcher runs its siblings through
            # its own interpreter and never through these shims.
            #
            # No bash twin: kb_install_godspeed_cli makes symlinks and chmods them, and a kernel
            # reads the shebang. Windows has no shebang, which is the whole reason a .cmd
            # wrapper exists here at all.
            $shebang = ''
            try { $shebang = [string](Get-Content -LiteralPath $_.FullName -TotalCount 1 -ErrorAction Stop) } catch { }
            # $posix is the same runner for the Git Bash launcher below: bash there is its own.
            $runner = "`"$bash`" `"$target`""
            $posix  = 'bash'
            if ($shebang -match '^#!.*\bnode\b') {
                if ($node) { $runner = "`"$node`" `"$target`""; $posix = $node -replace '\\', '/' }
                else { Write-KbWarn "commands: $($_.Name) needs Node.js and this PC has none, so it was left pointing at bash and will not run."; }
            } elseif ($shebang -match '^#!.*\bpy(thon3?)?\b') {
                if ($py) { $runner = "`"$py`" `"$target`""; $posix = $py -replace '\\', '/' }
                else { Write-KbWarn "commands: $($_.Name) needs Python and this PC has none, so it was left pointing at bash and will not run."; }
            }
            @('@echo off', "$runner %*") |
                Set-Content -Path (Join-Path $bin "$($_.Name).cmd") -Encoding ascii
            # AND ONE FOR GIT BASH (2026-10-11). Git Bash runs no .cmd by its bare name, so in the
            # terminal these commands are mostly typed in, `godspeed` was "command not found" even
            # where the .cmd existed. An extension-less shell launcher beside it, marked as ours so
            # the check above can tell it from a kit program of the same name.
            $sh = "#!/bin/sh`n$($script:KitCliShimMark)`nexec `"$posix`" `"$target`" `"`$@`"`n"
            [System.IO.File]::WriteAllText($own, $sh, (New-Object System.Text.UTF8Encoding $false))
            $script:KitCliWritten += @($_.Name, "$($_.Name).cmd")
            $n++
        }
    Add-KitInstalledCommands -Names $script:KitCliWritten

    if (Add-KitUserPath $bin) {
        Write-KbOk "added $bin to your PATH (open a new terminal for it to take)"
    }
    $env:Path = "$bin;$env:Path"
    Write-KbOk "commands: $n mission control tools now run from anywhere, e.g. godspeed map lovable"
}

function Set-KitGodspeedDirRecord {
    <#  Where the mission control is, in ~\.godspeed\device.env. Recorded the first time, and RE-RECORDED
        when the line names another folder: the daily jobs read this line to find the
        mission control, so a stale one after a move is a mission control that quietly files nothing
        (observations/a-renamed-folder-silences-every-tool-that-hardcoded-it). #>
    param([Parameter(Mandatory)][string]$Godspeed)
    if (Test-KitBeside) {
        $keep = Get-KitDeviceEnvValue 'GODSPEED_DIR'
        if ($keep) { Write-KbOk "device.env: GODSPEED_DIR still points at $keep. This mission control sits beside it." }
        return
    }
    $dir = Join-Path (Get-KitHome) '.godspeed'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $f = Join-Path $dir 'device.env'
    $recorded = Get-KitDeviceEnvValue 'GODSPEED_DIR'
    if (-not $recorded) {
        Add-Content -Path $f -Value "GODSPEED_DIR=$Godspeed" -Encoding ascii
        return
    }
    $same = (Get-KitRealPath $recorded).TrimEnd('\').Equals((Get-KitRealPath $Godspeed).TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)
    if ($same) { return }
    $lines = @(Get-Content $f | ForEach-Object { if ($_ -match '^\s*GODSPEED_DIR=') { "GODSPEED_DIR=$Godspeed" } else { $_ } })
    Set-Content -Path $f -Value $lines -Encoding ascii
    Write-KbOk "device.env: GODSPEED_DIR pointed at $recorded, not at this mission control. Re-pointed it."
}

function Test-KitTaskPointsAt {
    <#  Does every action of this scheduled task run in this mission control? A task registered for
        a mission control that has since moved reads back perfectly and fires hourly against a folder
        that is gone, and until 2026-09-02 the installer looked at its name, saw it, and
        said "already scheduled". The folder is what decides, so the folder is compared. #>
    param([Parameter(Mandatory)]$Task, [Parameter(Mandatory)][string]$Godspeed)
    $want = (Get-KitRealPath $Godspeed).TrimEnd('\')
    foreach ($a in $Task.Actions) {
        if (-not $a.WorkingDirectory) { return $false }
        $wd = (Get-KitRealPath $a.WorkingDirectory).TrimEnd('\')
        if (-not $wd.Equals($want, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    return $true
}

function Install-KitGodspeedTools {
    <#  Put the kit's own small programs on this PC. The Windows twin of
        kb_install_godspeed_tools in lib.sh.

        WHY THESE ARE NOT IN THE GODSPEED FOLDER. The mission control is a folder of text files
        and the book says so in its folder tour: "Nothing here needs a terminal." A
        Node program and a Python program sitting in it would be the first two
        things in there that are not text a person can read. So they are
        installed the way an assistant is installed, on the machine, and they
        write into the folder from outside.

        WHY THEY ARE NOT COPIED INTO A PRIVATE FOLDER EITHER. Before 2026-08-10
        the only copy of the prompt collector lived in one person's own mission control, so
        the program the book promises its readers existed nowhere they could get
        it. One copy, in the kit, installed identically on every machine.

        Quiet on a kit that ships no tools folder, which is every other product. #>
    param(
        [Parameter(Mandatory)][string]$Godspeed,
        [string]$ToolsRepo,
        [string]$ToolsPath = 'tools'
    )

    # A join does not retype the product. The kit the tools came from is written
    # down in ~\.godspeed\device.env the first time it is known (below, beside GODSPEED_DIR),
    # so a later run that names no kit refreshes them instead of skipping.
    if (-not $ToolsRepo) {
        $devEnv = Join-Path $HOME '.godspeed\device.env'
        if (Test-Path $devEnv) {
            $line = @(Get-Content $devEnv | Where-Object { $_ -match '^\s*GODSPEED_TOOLS_REPO=' })[0]
            if ($line) { $ToolsRepo = ($line -replace '^\s*GODSPEED_TOOLS_REPO=', '').Trim() }
        }
    }
    if (-not $ToolsRepo) { return }

    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("kb-tools-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        git clone --depth 1 --quiet $ToolsRepo $tmp 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-KbWarn "prompt archive: I could not fetch the kit's programs from $ToolsRepo, so the daily job has nothing to run yet. Check this PC can reach the internet and run this again."
            return
        }
        $src = Join-Path $tmp $ToolsPath
        if (-not (Test-Path $src)) { return }

        $bin = Join-Path $HOME '.local\bin'
        New-Item -ItemType Directory -Force $bin | Out-Null
        New-Item -ItemType Directory -Force (Join-Path $HOME '.godspeed') | Out-Null
        $n = 0
        $written = @()
        # A KIT SHIPS PRODUCTS, NOT ITS OWN TEST SUITE. Measured on a real install:
        # test-notebook-sync.sh and test-prompt-archive.sh were copied onto the reader's
        # PATH beside mc-due and mc-check-keys, so a reader could type a command that
        # runs the kit's tests against their own mission control without ever being told what it was.
        Get-ChildItem $src -File |
            Where-Object { $_.Extension -ne '.md' } |
            Where-Object { $_.Name -notlike 'test-*' -and $_.Name -notlike '*-test*' -and $_.Name -notlike '*_test*' } |
            ForEach-Object {
            # REMOVE FIRST, ALWAYS. Install-KitGodspeedCli puts links in this same folder that
            # point back into the mission control, and copying over a link writes THROUGH it, into the
            # mission control. That happened on the first live run and the only sign was a changed file
            # nobody asked to change. Deleting the name first means we always write a file.
            $dest = Join-Path $bin $_.Name
            Remove-Item $dest -Force -ErrorAction SilentlyContinue
            Copy-Item $_.FullName $dest -Force
            $written += $_.Name
            $n++
        }
        if ($n -eq 0) { return }

        # The launchers. A .cmd rather than a shortcut, because a scheduled task and a terminal
        # both understand one, and %~dp0 is how it finds its other half: the program sits in the
        # same folder and is never looked for anywhere else.
        #
        # ONE TABLE, BOTH PLATFORMS, and the bash twin in lib.sh carries the same list. Before
        # 2026-08-29 only the prompt collector got a launcher here, so on Windows mc-check-keys
        # and mc-compile-rules were extension-less shell scripts nothing could run, while the
        # book printed both as commands a reader types.
        foreach ($pair in @(
            @{ src = 'prompt-harvest.js'; cmd = 'mc-prompt-harvest' },
            @{ src = 'compile-rules.js';  cmd = 'mc-compile-rules'  },
            @{ src = 'check-keys.js';     cmd = 'mc-check-keys'     },
            @{ src = 'due.js';            cmd = 'mc-due'            },
            @{ src = 'goals.js';          cmd = 'mc-goals'          },
            @{ src = 'forecast.js';       cmd = 'mc-forecast'       },
            @{ src = 'work.js';           cmd = 'mc-work'           },
            # 2026-09-14: the work runner's CHECK line names mc-check-written, so without
            # this launcher no written piece of the mission control's own work could verify on Windows.
            @{ src = 'check-written.js';  cmd = 'mc-check-written'  },
            # 2026-09-30: the next-action recipe tells the assistant to run mc-check-moves, and
            # the clean-machine test found no Windows launcher for it since it shipped (09-24).
            @{ src = 'check-moves.js';    cmd = 'mc-check-moves'    }
        )) {
            if (-not (Test-Path (Join-Path $bin $pair.src))) { continue }
            @('@echo off', "node `"%~dp0$($pair.src)`" %*") |
                Set-Content -Path (Join-Path $bin ($pair.cmd + '.cmd')) -Encoding ascii
            $written += ($pair.cmd + '.cmd')
        }

        # THE TWO SHELL PROGRAMS NEED A DIFFERENT LAUNCHER, AND ON WINDOWS THEY NEED A SHELL.
        # mc-run and mc-decide are shell rather than Node, because their whole job is to start
        # another program and hand it a very long prompt. Windows cannot run one on its own, so
        # the .cmd hands it to the bash that arrives with Git, which this installer already
        # requires. Without this the file is copied here, looks installed, and does nothing at
        # all when typed, which is the exact failure mc-check-keys had before 2026-08-29.
        $gitBash = Get-KitGitBash
        foreach ($shellCmd in @('mc-run', 'mc-decide', 'mc-work-run')) {
            if (-not (Test-Path (Join-Path $bin $shellCmd))) { continue }
            if (-not $gitBash) {
                Write-Warning "$shellCmd was installed but Windows cannot run it without the bash that comes with Git. Install Git and run this again."
                continue
            }
            @('@echo off', "`"$gitBash`" `"%~dp0$shellCmd`" %*") |
                Set-Content -Path (Join-Path $bin ($shellCmd + '.cmd')) -Encoding ascii
            $written += ($shellCmd + '.cmd')
        }

        # THE TWO THAT ARRIVED WITH "CONNECT MENERIO ONCE" (2026-09-20). mc-menerio-connect
        # hands the one stored key to every assistant on this PC, and mc-search searches the
        # mission control. The kit ships each of them WITH a launcher, and that launcher is a shell file,
        # which Windows cannot run. So the .cmd is worked out from the launcher's own words:
        # when it says `exec node "$(dirname "$0")/<program>"`, the .cmd starts that program
        # with node directly, the way every other .cmd in this folder does. Anything else is
        # a real shell program and goes to Git Bash, like mc-run above. Reading the launcher
        # instead of guessing the program's name means the kit can rename the program and
        # this file does not have to hear about it.
        #
        # AN OLDER COPY OF THE KIT HAS NEITHER, and that is not an error: one line says so
        # and the run goes on. The line is only printed for a kit that ships the notebook
        # programs, so every other product using this file hears nothing about a service it
        # never offered. The bash twin carries the same two names and the same rule.
        foreach ($pair in @(
            @{ src = 'menerio-connect.js'; cmd = 'mc-menerio-connect' },
            @{ src = 'search.js';          cmd = 'mc-search'          }
        )) {
            $shipped = Join-Path $bin $pair.cmd
            $cmdFile = Join-Path $bin ($pair.cmd + '.cmd')
            $runLine = $null
            if (Test-Path $shipped) {
                $text = ''
                try { $text = [string](Get-Content -LiteralPath $shipped -Raw -ErrorAction Stop) } catch { }
                if ($text -match 'exec\s+(node|python3?)\s+"\$\(dirname "\$0"\)/([^"]+)"') {
                    $prog = $Matches[2]
                    if ($Matches[1] -eq 'node') { $runLine = "node `"%~dp0$prog`" %*" }
                    else {
                        $py = Get-KitPython
                        if ($py) { $runLine = "`"$py`" `"%~dp0$prog`" %*" }
                        else { Write-KbWarn "commands: $($pair.cmd) needs Python and this PC has none, so it was installed and will not run yet. Install Python and run this again." }
                    }
                } elseif ($gitBash) {
                    $runLine = "`"$gitBash`" `"%~dp0$($pair.cmd)`" %*"
                } else {
                    Write-Warning "$($pair.cmd) was installed but Windows cannot run it without the bash that comes with Git. Install Git and run this again."
                }
            } elseif (Test-Path (Join-Path $bin $pair.src)) {
                $runLine = "node `"%~dp0$($pair.src)`" %*"
            } elseif (Test-Path (Join-Path $bin 'mc-notebook-sync')) {
                Write-Host "   commands: this copy of the kit does not have $($pair.cmd) yet, so it was skipped. Run this again after the kit is updated."
            }
            if ($runLine) { @('@echo off', $runLine) | Set-Content -Path $cmdFile -Encoding ascii; $written += ($pair.cmd + '.cmd') }
        }

        # The rules compiler, which a reader types by hand rather than the schedule
        # running it. It was a Python program until 2026-08-21 and the book printed it as
        # a path inside the mission control, which is a folder this installer deliberately keeps free
        # of programs. Nobody had that path, and nothing here installs Python either, so
        # the one command Chapter 17 asks a reader to type worked for nobody. Node is
        # already a prerequisite, so it is a Node program with a .cmd, exactly like the
        # collector above. Without the .cmd a bare compile-rules.js silently does nothing
        # in PowerShell, which is worse than an error.
        $rulesJs = Join-Path $bin 'compile-rules.js'
        if (Test-Path $rulesJs) {
            @('@echo off', "node `"%~dp0compile-rules.js`" %*") |
                Set-Content -Path (Join-Path $bin 'mc-compile-rules.cmd') -Encoding ascii
            $written += 'mc-compile-rules.cmd'
        }
        Add-KitInstalledCommands -Names $written

        # Where the mission control is, recorded once, so a job started by the schedule with almost
        # no environment never has to guess. The programs read this file already.
        $devEnv = Join-Path (Get-KitHome) '.godspeed\device.env'
        Set-KitGodspeedDirRecord -Godspeed $Godspeed
        # And where the tools came from, so the next run can refresh them unprompted.
        $hasRepo = (Test-Path $devEnv) -and ((Get-Content $devEnv) -match '^\s*GODSPEED_TOOLS_REPO=')
        if (-not $hasRepo) { Add-Content -Path $devEnv -Value "GODSPEED_TOOLS_REPO=$ToolsRepo" -Encoding ascii }

        Update-KitPath
        [void](Add-KitUserPath $bin)
        $env:Path = "$bin;$env:Path"
        Write-KbOk "prompt archive: installed the program that files what you type to an AI, and its answers ($bin)"
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Write-KitHiddenLauncher {
    <#  Write the tiny .vbs that runs a console program with no visible window, and
        return its path.

        WHY EVERY SCHEDULED JOB MUST GO THROUGH THIS. A Windows scheduled task whose
        program is a console program (bash.exe, node.exe, python.exe) opens a terminal
        window in the owner's face every single time it fires. On a reader's PC that is
        an unexplained window flashing once an hour, forever, with nothing to click.
        The task's own "Hidden" setting does NOT prevent it: that hides the task in the
        Task Scheduler list, not the window the program opens.

        WHY IT IS A FUNCTION AND NOT A COPIED BLOCK. It was a copied block, in the
        prompt archive step only, and the notebook step written eight days later missed
        it: readers on Windows would have got exactly the window this file already knew
        how to avoid, and the maintainer found it flashing on a PC of his own on 2026-08-21. One
        copy, used by both. #>
    param([Parameter(Mandatory)][string]$Dir)
    New-Item -ItemType Directory -Force $Dir | Out-Null
    $vbs = Join-Path $Dir 'run-hidden.vbs'
    @(
        "' Run any console command with no visible window (written by the kit installer).",
        "' Usage: wscript run-hidden.vbs <workdir> <exe> [args...]",
        "' NEVER A BOX. Under wscript every error is a modal box that waits for a click, keeps wscript.exe",
        "' alive, and (tasks do not start a new instance) blocks the next run. So the two risky steps are",
        "' guarded: on failure one line goes to %USERPROFILE%\.godspeed\logs\run-hidden.log and the script",
        "' quits with a code Task Scheduler shows as Last Run Result: 2 = too few arguments,",
        "' 3 = working folder missing, 4 = program could not start. Never show a message box.",
        'Option Explicit',
        'Dim sh, i, cmd, a, wd',
        'If WScript.Arguments.Count < 2 Then WScript.Quit 2',
        'On Error Resume Next',
        'Set sh = CreateObject("WScript.Shell")',
        'If Err.Number <> 0 Then Fail 4, "create shell", Err.Number, Err.Description',
        'wd = WScript.Arguments(0)',
        'cmd = ""',
        'For i = 1 To WScript.Arguments.Count - 1',
        '  a = WScript.Arguments(i)',
        '  If InStr(a, " ") > 0 Then a = """" & a & """"',
        '  cmd = cmd & a & " "',
        'Next',
        'cmd = Trim(cmd)',
        'sh.CurrentDirectory = wd',
        'If Err.Number <> 0 Then Fail 3, "set working folder", Err.Number, Err.Description',
        'sh.Run cmd, 0, False',
        'If Err.Number <> 0 Then Fail 4, "start program", Err.Number, Err.Description',
        'WScript.Quit 0',
        '',
        'Sub Fail(code, stepName, errNum, errText)',
        '  Dim msg, dir, fso, f',
        '  On Error Resume Next',
        '  If errText = "" Then errText = "no description from Windows Script Host"',
        '  msg = Now & " | " & stepName & " failed | workdir=" & wd & " | cmd=" & cmd & " | " & errText & " (0x" & Hex(errNum) & "; 80070002 = file not found, 80070003 = folder not found)"',
        '  Err.Clear',
        '  Set fso = CreateObject("Scripting.FileSystemObject")',
        '  dir = sh.ExpandEnvironmentStrings("%USERPROFILE%") & "\.godspeed"',
        '  If Not fso.FolderExists(dir) Then fso.CreateFolder dir',
        '  dir = dir & "\logs"',
        '  If Not fso.FolderExists(dir) Then fso.CreateFolder dir',
        '  Set f = fso.OpenTextFile(dir & "\run-hidden.log", 8, True)',
        '  f.WriteLine msg',
        '  f.Close',
        '  Err.Clear',
        '  WScript.Quit code',
        'End Sub'
    ) | Set-Content -Path $vbs -Encoding ascii
    return $vbs
}

function Install-KitPromptHarvest {
    <#  Make this PC file what its owner types to an AI, by itself, every day.
        The Windows twin of kb_install_prompt_harvest in lib.sh: same promise,
        native mechanism. Linux and Mac get a line in cron; Windows gets a
        scheduled task, because that is what Windows has.

        WHY THIS BELONGS IN THE INSTALLER. The mission control keeps a drawer of everything
        he has typed to any assistant, so months later he can ask "how did I get
        that result in June" and be answered with the words he actually used.
        Filling it needs something on each machine to run once a day, and until
        2026-08-10 nothing installed it: one computer had a job because somebody
        typed one there by hand, and the rest had nothing. A wiring step you
        perform by hand only ever covers the machine you were sitting at.

        Quiet on a mission control that ships no harvester, which is every reader's mission control for
        now: nothing to schedule, so nothing to say.

        TaskName is a parameter so the test suite can register and remove its own
        task instead of touching the real one. #>
    param(
        [Parameter(Mandatory)][string]$Godspeed,
        [string]$TaskName = 'Godspeed prompt archive'
    )
    if (Test-KitBeside) {
        Write-KbOk "prompt archive: left the daily job where it is. This mission control sits beside the one this computer works from."
        return
    }

    # The installed program first, the mission control's own copy second. The second is only for a
    # mission control set up before the programs were installed on the machine, so nothing breaks
    # between the two.
    #
    # HISTORY, because this path was broken in the least visible way possible: the
    # string used to contain a literal BACKSPACE byte (".local<0x08>in"), the corpse of
    # a "\b" interpreted somewhere on its way into the file. It rendered as ".localin",
    # the installed program was never found, the function returned two lines down, and
    # NO Windows machine ever got the scheduled task. The tests missed it because they
    # only ever exercised the mc-copy fallback; they now cover this branch too.
    $installed = Join-Path (Get-KitHome) '.local\bin\prompt-harvest.js'
    $js = if (Test-Path $installed) { $installed } else { Join-Path $Godspeed 'bin\prompt-harvest.js' }
    if (-not (Test-Path $js)) { return }

    $node = (Get-Command node -ErrorAction SilentlyContinue).Source
    if (-not $node) {
        Write-KbWarn "prompt archive: Node.js is not on this computer, so what you type to an AI here (and its answers) cannot be filed. Install Node.js and run this again."
        return
    }
    if (-not (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue)) {
        Write-KbWarn "prompt archive: this Windows has no Task Scheduler commands, so nothing can run the daily job. Run it yourself when you want it: node `"$js`""
        return
    }

    # NEVER make node.exe the task's own executable: the task then flashes a terminal
    # window at the owner every hour it fires (reported 2026-08-18, on two of the maintainer's
    # machines). The job goes through wscript + a tiny .vbs launcher instead, which runs
    # the same command with its window hidden. The launcher is written here, next to the
    # collector, because a reader's mission control ships no such file. A task found running node
    # directly is from before this fix and gets replaced.
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existing -and $existing.Actions[0].Execute -match 'wscript') {
        if (Test-KitTaskPointsAt -Task $existing -Godspeed $Godspeed) {
            Write-KbOk "prompt archive: already scheduled on this computer"
            return
        }
        Write-KbOk "prompt archive: the daily job ran in $($existing.Actions[0].WorkingDirectory), not in this mission control. Re-pointing it."
    } elseif ($existing) {
        Write-KbOk "prompt archive: replacing the old job, which opened a visible window every hour"
    }
    if ($existing) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false }

    $vbs = Write-KitHiddenLauncher -Dir (Split-Path $js)

    try {
        # Hourly, not nightly, and the job does nothing if it already ran today. A fixed
        # time in the small hours is right for a server and wrong for a laptop that is shut.
        $action = New-ScheduledTaskAction -Execute 'wscript.exe' `
            -Argument "`"$vbs`" `"$Godspeed`" `"$node`" `"$js`" --once-a-day" -WorkingDirectory $Godspeed
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) `
            -RepetitionInterval (New-TimeSpan -Hours 1) -RepetitionDuration (New-TimeSpan -Days 3650)
        $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
            -Description 'Files what you type to an AI on this computer, and its answers, into your mission control.' -Force | Out-Null
        Write-KbOk "prompt archive: this computer now files what you type to an AI, and its answers, once a day"
    } catch {
        Write-KbWarn "prompt archive: I could not add the daily job to this computer's schedule ($($_.Exception.Message)). Run it by hand when you want it: node `"$js`""
    }
}

# =============================================================================
# THE THINGS A WINDOWS PC NEEDS BEFORE ANY OF THE ABOVE CAN WORK
#
# Added 2026-08-09. Everything above assumes git is already on the machine and an
# assistant is already installed. On a rented Linux server that is true, because
# the CREATE installer put them there. On somebody's own Windows laptop it is
# usually false, and until now the answer was "go install three things by hand
# first", which is not an installer, it is homework.
# =============================================================================

function Test-KitCommand { param([string]$Name) [bool](Get-Command $Name -ErrorAction SilentlyContinue) }

function Update-KitPath {
    <#  Re-read PATH from the registry into this process.

        A program installed one line ago is invisible to the next line without
        this: Windows hands every process its PATH at birth and never updates it.
        That is the difference between an installer that works and one that tells
        you to close the window and start again. #>
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user    = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = (@($machine, $user, $env:Path) | Where-Object { $_ }) -join ';'
}

function Install-KitWingetPackage {
    <#  Install one package with Windows' own package manager, quietly.
        Returns $true only when the command it provides is reachable afterwards,
        because "winget exited 0" and "the tool is usable" are not the same claim. #>
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Command,
        [Parameter(Mandatory)][string]$Human
    )
    if (Test-KitCommand $Command) { Write-KbOk "$Human is already here"; return $true }

    if (-not (Test-KitCommand 'winget')) {
        Write-KbWarn "$Human is missing and this PC has no App Installer, so I cannot fetch it. Install $Human by hand, then run this again."
        return $false
    }

    Write-Host "   installing $Human (this can take a few minutes)..."
    # --silent keeps the vendor's own wizard from popping up behind ours. The two
    # agreement flags stop winget stopping to ask a question nobody is there to answer.
    winget install --id $Id --exact --silent --disable-interactivity `
        --accept-source-agreements --accept-package-agreements 2>&1 | Out-Null
    Update-KitPath

    if (Test-KitCommand $Command) { Write-KbOk "$Human installed"; return $true }
    Write-KbWarn "$Human did not become usable after installing it. Sign out and in again, or install it by hand."
    return $false
}

function Confirm-KitHermes {
    <#  The assistant itself, since Batch AK (2026-09-01): Hermes is the taught
        path from Chapter 3, and Claude Code is Chapter 5's optional developer
        door. This installer has never installed anything with a window - the
        Claude desktop app was always the reader's own download - and Hermes
        Desktop ships its own hermes-setup.exe, so the job here is to CONFIRM
        Hermes is present and say where to get it when it is not, never to
        fetch an app behind the wizard's back. #>
    if ((Test-KitAiTool 'hermes') -or (Test-KitHermesHere)) {
        Write-KbOk "Hermes is here"
        return $true
    }
    # The Windows setup with the notebook brings a Hermes of its own, kept beside the notebook and
    # never on PATH, so the two checks above cannot see it. Until 18 October 2026 every such
    # install said twice that Hermes was missing while its own Hermes was already working, and the
    # Start menu's update entry told people to download a second one.
    if (Test-KitOwnHermes) {
        if (Get-KitOwnHermes) { Write-KbOk "Hermes is here (the one that came with Godspeed Mission Control)" }
        else { Write-KbOk "Hermes: this setup installs its own after the notebook, nothing to download" }
        return $true
    }
    Write-KbWarn "Hermes is not on this PC yet. Download it from https://hermes-agent.nousresearch.com , run its installer, then run this installer again so it can finish the wiring."
    return $false
}

function Test-KitOwnHermes {
    <#  Does this setup bring its own Hermes? setup-godspeed.ps1 -IntegratedNotebook says so with
        KB_OWN_HERMES=1: its Hermes is installed by ensure-hermes.ps1 into the notebook's state
        folder, and the steps below that talk to a Hermes on PATH have nothing to say then. #>
    return ($env:KB_OWN_HERMES -eq '1')
}

function Get-KitOwnHermes {
    <#  The program of the Hermes that came with the notebook, or $null while there is none yet.
        assistant.json is what ensure-hermes.ps1 writes once that Hermes works, in the notebook's
        state folder; setup-godspeed.ps1 names it in KB_OWN_HERMES_RECORD, because only
        windows/godspeed-folders.ps1 knows which folder that is (2.0.0-beta.11 renamed it). #>
    $file = $env:KB_OWN_HERMES_RECORD
    if (-not $file) { return $null }
    try {
        $a = Get-Content -LiteralPath $file -Raw -ErrorAction Stop | ConvertFrom-Json
        if ($a.verified -and $a.executable -and (Test-Path -LiteralPath $a.executable)) { return [string]$a.executable }
    } catch { }
    return $null
}

function Install-KitClaudeCode {
    <#  Claude Code, kept for Chapter 5's developer path. Install-KitPrereqs
        stopped calling this in Batch AK - the reader-facing installer confirms
        Hermes instead - but the function stays for the products and the
        developer chapter that still want it. Anthropic ships a Windows
        installer of their own, so use that rather than inventing a second way
        to install their product. #>
    if (Test-KitCommand 'claude') { Write-KbOk "Claude Code is already here"; return $true }

    Write-Host "   installing Claude Code..."
    $script = Join-Path $env:TEMP 'claude-install.ps1'
    try {
        Invoke-WebRequest -UseBasicParsing -Uri 'https://claude.ai/install.ps1' -OutFile $script -ErrorAction Stop
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script 2>&1 | Out-Null
    } catch {
        Write-KbWarn "could not fetch the Claude Code installer: $($_.Exception.Message)"
        return $false
    }
    # Its own install folder, in case PATH has not caught up inside this process.
    $env:Path = "$(Join-Path $HOME '.local\bin');$env:Path"
    Update-KitPath

    if (Test-KitCommand 'claude') { Write-KbOk "Claude Code installed"; return $true }
    Write-KbWarn "Claude Code did not become usable. Open a new terminal and run: claude --version"
    return $false
}

function Install-KitPrereqs {
    <#  Everything the mission control needs on a Windows PC. Reports what is still missing
        instead of stopping, because a half-wired machine that says which half is
        far more useful than one that quit on the first problem. #>
    Write-KbSay "Checking what this PC needs"
    $missing = @()

    # git: the mission control IS a git folder, and Git for Windows also brings Git Bash,
    # which is what the mission control's own commands run under.
    if (-not (Install-KitWingetPackage -Id 'Git.Git' -Command 'git' -Human 'Git')) { $missing += 'Git' }
    # node: several mission control tools are node programs (calling another machine's AI, for one).
    if (-not (Install-KitWingetPackage -Id 'OpenJS.NodeJS.LTS' -Command 'node' -Human 'Node.js')) { $missing += 'Node.js' }
    # Hermes, not Claude Code, since Batch AK: the book teaches Hermes from
    # Chapter 3, and a developer who wants Claude Code gets it in Chapter 5.
    if (-not (Confirm-KitHermes)) { $missing += 'Hermes' }

    return $missing
}

function Get-KitHeadShort {
    <#  The mission control's current commit, short, or $null when it has none yet. Never throws,
        even under 'Stop': a folder the installer made and nobody has committed in answers git
        with "Needed a single revision" on stderr, and under 'Stop' that line ended the whole
        update before it began (found by the clean-machine test, 2026-09-30). #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $eap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $h = & git -C $Godspeed rev-parse --short -q --verify HEAD 2>$null
        if ($LASTEXITCODE -eq 0 -and $h) { return [string]@($h)[0] }
        return $null
    } catch { return $null }
    finally { $ErrorActionPreference = $eap; $global:LASTEXITCODE = 0 }
}

function Get-KitSha256Lf {
    <#  The file's sha256 with Windows line endings taken out (every carriage-return byte
        dropped, byte for byte what `tr -d '\r'` does in kb_sha256_lf), so a recipe checked
        out with CRLF is still recognised as the version that shipped. #>
    param([Parameter(Mandatory)][string]$Path)
    $bytes = [byte[]]@([IO.File]::ReadAllBytes($Path) | Where-Object { $_ -ne 13 })
    $sha = [Security.Cryptography.SHA256]::Create()
    try { (@($sha.ComputeHash($bytes)) | ForEach-Object { $_.ToString('x2') }) -join '' } finally { $sha.Dispose() }
}

function Copy-KitStarterGodspeed {
    <#  Lay down a product's real starter folder, fetched from its own public
        repository.

        This function exists because of a bug worth remembering. The first version
        of New-KitGodspeed INVENTED a mission control: a short AGENTS.md written from scratch and an
        empty memory index. Meanwhile the book's kit already ships `starter-godspeed/`,
        a proper one with context/, skills/, procedures.md, decisions.md, inbox/
        and prompts/, which the chapters then walk the reader through filling in.
        So a reader who installed on a fresh PC would have got a folder that did
        not match the book they were holding, and every instruction like "open
        context/about-me.md" would have failed on a file that was not there.

        Nothing here may invent content that a product already ships. Generic on
        purpose: the caller says which repository and which folder, so this stays
        the shared floor rather than one book's private helper. #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$StarterRepo,
        [string]$StarterPath = 'starter-godspeed'
    )

    $starterRef = $env:GODSPEED_STARTER_REF
    if ($starterRef -and $starterRef -notmatch '^[a-fA-F0-9]{40}$') { return $false }
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("kit-starter-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        if ($starterRef) {
            # The bundle's starter is independent of the moving tools channel.
            # Suppress native stderr under Windows PowerShell 5.1's Stop mode;
            # exit codes decide whether the exact revision was fetched.
            $starterErrorPreference = $ErrorActionPreference
            try {
                $ErrorActionPreference = 'Continue'
                git init --quiet $tmp 2>&1 | Out-Null
                if ($LASTEXITCODE -ne 0) { return $false }
                git -C $tmp fetch --depth 1 --quiet $StarterRepo $starterRef 2>&1 | Out-Null
                if ($LASTEXITCODE -ne 0) { return $false }
                git -C $tmp checkout --detach --quiet FETCH_HEAD 2>&1 | Out-Null
                if ($LASTEXITCODE -ne 0) { return $false }
            } finally { $ErrorActionPreference = $starterErrorPreference }
        } else {
            git clone --depth 1 --quiet $StarterRepo $tmp 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { return $false }
        }

        $src = Join-Path $tmp $StarterPath
        if (-not (Test-Path $src)) { return $false }

        New-Item -ItemType Directory -Force $Path | Out-Null
        # -Force so hidden files come too, and never overwriting: a second run must
        # not tread on a sentence the person has already written about themselves.
        #
        # One exception: .gitignore GROWS. Every mission control already has one from day one,
        # so skip-if-present means a rule the starter learns later (the dev/ fence,
        # 2026-08-19) never reaches an existing mission control - and the miss is not stale
        # text but a whole nested repository committed into the mission control's history. For
        # that one file, append the starter's pattern lines the mission control does not
        # already have (comments and blanks skipped, so a re-run adds nothing twice).
        Get-ChildItem $src -Force | ForEach-Object {
            $dest = Join-Path $Path $_.Name
            # Never add a room this mission control already keeps under its other name, or the top-up
            # drops profile\ next to a perfectly good context\. See Get-KitRoomTwin.
            if (-not (Test-Path $dest) -and (Get-KitRoomTwin -Godspeed $Path -Name $_.Name)) {
                # nothing to do: the room is already here under its older name
            } elseif (-not (Test-Path $dest)) {
                Copy-Item $_.FullName $dest -Recurse -Force
            } elseif ($_.Name -eq '.gitignore' -and -not $_.PSIsContainer) {
                $have = @(Get-Content $dest -ErrorAction SilentlyContinue)
                $add = @(Get-Content $_.FullName | Where-Object { $_ -and $_ -notmatch '^\s*#' -and ($have -notcontains $_) })
                if ($add.Count) { Add-Content -Path $dest -Value $add }
            }
        }
        # A recipe the starter ships reaches an existing mission control too (2026-09-15). Every mission control has
        # a skills\ folder from day one, so skip-if-present at the top level would keep
        # next-action and work-item, which the book's Chapter 7 says every mission control has, from any
        # mission control made before they shipped. A recipe folder is copied only when the mission control's own
        # room holds no folder of that name, so a recipe the reader has edited is never
        # touched, and it goes into the room the recipes actually live in. Twin of the block
        # in kb_copy_starter_godspeed in lib.sh; change one, change both.
        $skillsSrc = Join-Path $src 'skills'
        if (Test-Path $skillsSrc) {
            $room = Get-KitSkillsRoom -Godspeed $Path
            Get-ChildItem $skillsSrc -Directory | ForEach-Object {
                if (-not (Test-Path (Join-Path $_.FullName 'SKILL.md'))) { return }
                $rdest = Join-Path $room $_.Name
                if (Test-Path $rdest) {
                    # A stock recipe is kept current (2026-09-30): the kit lists every SKILL.md it
                    # ever shipped in .shipped-sha256; a reader's copy equal to one of them was never
                    # edited and gets the new version. An edited copy matches none and is never
                    # touched. Twin of the block in kb_copy_starter_godspeed in lib.sh.
                    $recipeSrc = $_.FullName
                    $shipped = Join-Path $recipeSrc '.shipped-sha256'
                    $mine = Join-Path $rdest 'SKILL.md'
                    if ((Test-Path $shipped) -and (Test-Path $mine) -and
                        (@(Get-Content $shipped | ForEach-Object { $_.Trim() }) -contains (Get-KitSha256Lf -Path $mine))) {
                        Get-ChildItem $recipeSrc -Force | Copy-Item -Destination $rdest -Recurse -Force
                    }
                    return
                }
                New-Item -ItemType Directory -Force $room | Out-Null
                Copy-Item $_.FullName $rdest -Recurse -Force
            }
        }
        # A stop check the starter ships reaches an existing mission control too (2026-09-28): a
        # mission control made in Claude Code already has .claude\, so skip-if-present would keep the
        # deadline stop check from exactly those readers. A hook file only when none of that name
        # is there; settings.json only gains hook entries it does not carry. Twin of the block in
        # kb_copy_starter_godspeed in lib.sh; change one, change both.
        $hooksSrc = Join-Path $src '.claude\hooks'
        if (Test-Path $hooksSrc) {
            $hooksDest = Join-Path $Path '.claude\hooks'
            New-Item -ItemType Directory -Force $hooksDest | Out-Null
            Get-ChildItem $hooksSrc -File | ForEach-Object {
                $hd = Join-Path $hooksDest $_.Name
                if (-not (Test-Path $hd)) { Copy-Item $_.FullName $hd -Force }
            }
            $setSrc = Join-Path $src '.claude\settings.json'
            $setDest = Join-Path $Path '.claude\settings.json'
            if (Test-Path $setSrc) {
                if (-not (Test-Path $setDest)) { Copy-Item $setSrc $setDest -Force }
                elseif (Get-Command node -ErrorAction SilentlyContinue) {
                    $mergeJs = @'
const fs=require("fs");const [s,d]=process.argv.slice(1);let a,b;try{a=JSON.parse(fs.readFileSync(s,"utf8"));b=JSON.parse(fs.readFileSync(d,"utf8"));}catch(e){process.exit(0);}if(!b||typeof b!=="object"||Array.isArray(b))process.exit(0);const cmds=(g)=>[].concat(...(g||[]).map((x)=>(x&&x.hooks||[]).map((h)=>h&&h.command)));b.hooks=b.hooks||{};let n=0;for(const ev of Object.keys(a.hooks||{})){const have=new Set(cmds(b.hooks[ev]));for(const grp of a.hooks[ev]){if(cmds([grp]).every((c)=>have.has(c)))continue;b.hooks[ev]=(b.hooks[ev]||[]).concat([grp]);n++;}}if(n)fs.writeFileSync(d,JSON.stringify(b,null,2)+"\n");
'@
                    # Run from a file, never as `node -e <code>`: Windows PowerShell 5.1 (the one
                    # the .exe installer runs) strips the double quotes inside an argument to a
                    # native program, so the code arrived broken and the merge silently did
                    # nothing there (found 2026-09-30). From a file, argv gains the file name.
                    $mergeFile = Join-Path $tmp 'merge-hooks.js'
                    [IO.File]::WriteAllText($mergeFile, $mergeJs.Replace('process.argv.slice(1)', 'process.argv.slice(2)'))
                    & node $mergeFile $setSrc $setDest 2>$null | Out-Null
                }
            }
        }
        return $true
    } catch {
        return $false
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function New-KitGodspeed {
    <#  There is no mission control on this PC. Make one.

        Two shapes, because people arrive in two states: they already keep a mission control
        in a git repository somewhere and this is simply another machine, or they
        have nothing at all and today is day one.

        On day one the folder is copied from the product's own starter, never
        written from imagination. See Copy-KitStarterGodspeed for what that cost us. #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$RepoUrl,
        [string]$StarterRepo,
        [string]$StarterPath = 'starter-godspeed'
    )

    if (Test-Path $Path) {
        $hasFiles = @(Get-ChildItem $Path -Force -ErrorAction SilentlyContinue).Count -gt 0
        if ($hasFiles -and -not (Test-KitGodspeed $Path)) {
            throw "$Path already exists and has things in it, but it is not a mission control. Pick an empty folder, or one that does not exist yet."
        }
    }

    if ($RepoUrl) {
        Write-KbSay "Getting your mission control from $RepoUrl"
        New-Item -ItemType Directory -Force (Split-Path $Path -Parent) | Out-Null
        git clone $RepoUrl $Path
        if ($LASTEXITCODE -ne 0) {
            throw "Could not copy that repository. If it is a private one, sign in first (run: gh auth login) and try again. The address I tried was $RepoUrl"
        }
        Write-KbOk "your mission control is now at $Path"
        return
    }

    Write-KbSay "Starting a new mission control at $Path"
    New-Item -ItemType Directory -Force $Path | Out-Null

    $gotStarter = $false
    if ($StarterRepo) {
        Write-Host "   fetching the starter folder..."
        $gotStarter = Copy-KitStarterGodspeed -Path $Path -StarterRepo $StarterRepo -StarterPath $StarterPath
        if ($gotStarter) {
            Write-KbOk "your mission control starts with the real starter folder, the one the book fills in chapter by chapter"
        } else {
            # Loud, and with the way out in the same breath. A mission control of the wrong
            # shape sends somebody looking for files the book names and they do
            # not have, which is a worse hour than being told plainly here.
            Write-KbWarn @"
I could not fetch the starter folder from $StarterRepo
so I am making a bare mission control instead. It works, but it does NOT have the files the
book walks you through (context/, skills/, procedures.md and the rest).
To put that right: open $StarterRepo in a browser, use the green Code button ->
Download ZIP, and copy the starter-godspeed folder from inside it into $Path
"@
        }
    }

    if (-not (Test-Path (Join-Path $Path '.git'))) {
        git -C $Path init -q
        if ($LASTEXITCODE -ne 0) { throw "Could not start a git folder at $Path." }
    }
    Initialize-KitMemoryIndex -Godspeed $Path
    if ($gotStarter) { Write-KbOk "your mission control is now at $Path"; return }

    $agents = Join-Path $Path 'AGENTS.md'
    if (-not (Test-Path $agents)) {
        $starter = @(
            '# My mission control'
            ''
            'This folder is the brain my AI assistants share. Every assistant on every one'
            'of my machines reads this file first, so what I write here is what all of them'
            'know about how I want to work.'
            ''
            '## What is in here'
            ''
            '- `memory/` - what the assistants have learned about me, one file per fact.'
            '  `memory/MEMORY.md` is the list of them.'
            '- Anything else I want them to have: notes about me, about my work, about the'
            '  things I am building.'
            ''
            '## Keeping it on my other machines'
            ''
            'This folder is a git folder, so it travels the ordinary way: commit, push, and'
            'run the same installer on the next machine.'
        )
        Set-KbTextFile -Path $agents -Lines $starter
        Write-KbOk "wrote a starter $agents for you to make your own"
    }
    Write-KitExpiryRecord -Godspeed $Path
    Write-KitDueFolder -Godspeed $Path
    Write-KbOk "your mission control is now at $Path"
}

# =============================================================================
# YOUR NOTEBOOK: CONNECT IT ONCE, AND THE CONNECTION TRAVELS WITH THE FOLDER
#
# The Windows twins of the kb_*notebook* functions in lib.sh. When you change one
# side, change the other, and add the case to BOTH test.sh and test-windows.ps1.
#
# Added 2026-08-16. Before this, the installer had no credential step of any kind
# on either front door. The book promised that every computer you own
# reads the same mission control, and said nothing about the one thing that did NOT travel: the
# key to your notebook. A reader joining a second machine got their files and a
# notebook that was simply absent, with nothing anywhere saying so.
#
#   secrets\mc-secrets.env.age   your credentials, locked, INSIDE the mission control folder
#   secrets\mc-key.age           the key to that, locked with ONE passphrase
#   ~\.godspeed\age-key.txt            the unlocked key, on this PC only
#
# THE TRADE, said plainly: anyone with BOTH your mission control folder and your passphrase has
# your credentials. Same bargain as a password manager. Keep the folder private and
# put the passphrase in your password manager.
#
# KB_AGE / KB_AGE_KEYGEN are the test overrides, the same as KB_HOME further up.
# =============================================================================

# winget installs age as a symbolic link in WinGet\Links. The setup wizard is a 32-bit program, so
# its PowerShell is the 32-bit one, and that one cannot start a program through such a link ("No
# application is associated with the specified file"): the whole setup stopped there on a PC
# where age worked in every ordinary terminal. Run the file the link points at instead.
function Resolve-KitProgram([string]$Name) {
    $found = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $found) { return $Name }
    $item = Get-Item -LiteralPath $found.Source -ErrorAction SilentlyContinue
    if ($item -and $item.LinkType -eq 'SymbolicLink' -and $item.Target) {
        $target = @($item.Target)[0]
        if (-not [IO.Path]::IsPathRooted($target)) { $target = Join-Path (Split-Path -Parent $found.Source) $target }
        if (Test-Path -LiteralPath $target) { return $target }
    }
    return $found.Source
}
function Get-KitAge       { if ($env:KB_AGE) { return $env:KB_AGE } return (Resolve-KitProgram 'age') }
function Get-KitAgeKeygen { if ($env:KB_AGE_KEYGEN) { return $env:KB_AGE_KEYGEN } return (Resolve-KitProgram 'age-keygen') }
function Test-KitAge {
    [bool](Get-Command (Get-KitAge) -ErrorAction SilentlyContinue) -and
    [bool](Get-Command (Get-KitAgeKeygen) -ErrorAction SilentlyContinue)
}
function Install-KitAge {
    <#  Fetch the one program the locked store needs, at the moment it is needed. The
        Windows twin of kb_ensure_age in lib.sh.

        WHY HERE AND NOT IN Install-KitPrereqs. Most readers never connect Menerio, and a
        program that locks credentials has no business on the PC of somebody who has
        none. So it is fetched only after a reader has said yes, pasted a key, or opened
        a folder that already carries one. Before 2026-09-20 nothing fetched it at all: a
        reader said yes, pasted the key, and was told to go and install a program and
        start again, which is exactly the errand an installer exists to run.

        A stand-in named by KB_AGE is never "fixed" by installing the real one, so the
        test suite still never reaches winget. #>
    if (Test-KitAge) { return $true }
    if ($env:KB_AGE -or $env:KB_AGE_KEYGEN) { return $false }
    [void](Install-KitWingetPackage -Id 'FiloSottile.age' -Command 'age' -Human 'age (the small program that locks your key)')
    return (Test-KitAge)
}
function Get-KitGodspeedKeyPath {
    if ($env:GODSPEED_AGE_KEY) { return $env:GODSPEED_AGE_KEY }
    return (Join-Path (Get-KitHome) '.godspeed\age-key.txt')
}

function Test-KitInteractive {
    <#  Is there a person at a keyboard right now?

        age asks for a passphrase at the terminal ON PURPOSE and will not take one
        from a pipe or a variable. With no terminal it does not fail, it WAITS - so an
        install running unattended stops dead, with no message and no end, which is
        the worst of the three possible outcomes. Found by this kit's own test suite
        on 2026-08-16, where it hung for seven minutes on a case that was meant to
        return in a millisecond. The bash side has always had this guard (have_tty);
        this side did not.

        KB_UNATTENDED=1 says no without looking. The console a silent wizard opens IS
        interactive by both tests below, and nobody reads it: on 2026-09-30 the first
        silent install of a v2.16 .exe waited there for ever at the install-count question. #>
    if ($env:KB_UNATTENDED -eq '1') { return $false }
    try { return ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) }
    catch { return $false }
}

function Get-KitNotebookState {
    <#  connected  = this PC can already open the credentials in that folder
        sealed     = the folder carries them and the key, waiting for a passphrase
        locked-out = the folder carries credentials, this PC cannot open them, and there
                     is no sealed key to ask a passphrase for. Nothing may be written.
        none       = no notebook here yet, which is a complete way to own a mission control

        LOCKED-OUT IS THE ONE THAT MATTERS, and it was missing on the day this was
        written. Without it, a run on a machine that already had somebody's mission control read
        "I cannot open this" as "there is nothing here", took a new token and re-locked
        the whole store to THIS computer's key - shutting every other computer sharing
        that folder out of every credential in it at once, silently. It happened during
        testing and was survivable only because the file was committed. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $key   = Get-KitGodspeedKeyPath
    $store = Join-Path $Godspeed 'secrets\mc-secrets.env.age'
    if ((Test-Path $store) -and (Test-Path $key) -and (Test-KitAge)) {
        & (Get-KitAge) -d -i $key $store > $null 2>&1
        if ($LASTEXITCODE -eq 0) { return 'connected' }
    }
    if (Test-Path (Join-Path $Godspeed 'secrets\mc-key.age')) { return 'sealed' }
    if (Test-Path $store) { return 'locked-out' }
    return 'none'
}

function Unlock-KitGodspeedKey {
    <#  The SECOND computer, and every one after it. One passphrase, and every
        credential the folder carries is live here. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $key    = Get-KitGodspeedKeyPath
    $sealed = Join-Path $Godspeed 'secrets\mc-key.age'
    if (-not (Test-Path $sealed)) { return $false }
    if (Test-Path $key) { return $true }
    if (-not (Test-KitAge)) {
        Write-KbWarn "notebook: this PC needs the 'age' program to unlock your credentials. Install it (winget install --id FiloSottile.age) and run this again."
        return $false
    }
    if (-not (Test-KitInteractive)) {
        Write-KbWarn "notebook: this folder carries your connection, but I cannot ask for your passphrase here. Run the installer again from a terminal window."
        return $false
    }
    Write-Host ""
    Write-Host "This computer has no key yet, but your mission control folder carries one."
    Write-Host "Type your mission control passphrase to unlock every credential at once:"
    New-Item -ItemType Directory -Force (Split-Path $key -Parent) | Out-Null
    & (Get-KitAge) -d -o $key $sealed
    if ($LASTEXITCODE -eq 0 -and (Test-Path $key)) {
        Write-KbOk "notebook: unlocked. Nothing had to be carried to this computer."
        return $true
    }
    # A half-written key is worse than none: it looks like a connection and opens nothing.
    Remove-Item $key -ErrorAction SilentlyContinue
    Write-KbWarn "notebook: that passphrase did not open it, so nothing was changed. Your passphrase is in your password manager; run this again to try once more."
    return $false
}

function Protect-KitGodspeedKey {
    <#  The FIRST computer. Put the key INTO the folder, locked with one passphrase,
        so the next computer needs nothing carried to it. Refuses to seal a key that
        opens nothing, and proves the round trip before keeping the result: an
        unverified backup is not a backup, and the machine that would discover that
        is the new one, at the moment it has no other way in. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $key    = Get-KitGodspeedKeyPath
    $sealed = Join-Path $Godspeed 'secrets\mc-key.age'
    $store  = Join-Path $Godspeed 'secrets\mc-secrets.env.age'
    if (-not (Test-Path $key))  { return $false }
    if (Test-Path $sealed)      { return $true }
    if (-not (Test-KitAge))     { return $false }
    if (Test-Path $store) {
        & (Get-KitAge) -d -i $key $store > $null 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-KbWarn "notebook: the key on this PC does not open the credentials in that folder, so sealing it would produce a passphrase that unlocks nothing. Nothing changed."
            return $false
        }
    }
    if (-not (Test-KitInteractive)) {
        Write-KbWarn "notebook: I could not ask for a passphrase here, so your key was NOT put into the folder. Until it is, a second computer cannot pick up the connection. Run the installer again from a terminal window."
        return $false
    }
    Write-Host ""
    Write-Host "Choose a passphrase. This is the ONE thing you will type on your next computer,"
    Write-Host "and the one thing to put in your password manager. You will be asked twice."
    New-Item -ItemType Directory -Force (Join-Path $Godspeed 'secrets') | Out-Null
    & (Get-KitAge) -p -o $sealed $key
    if ($LASTEXITCODE -ne 0) {
        Remove-Item $sealed -ErrorAction SilentlyContinue
        Write-KbWarn "notebook: your key was NOT put into the folder, so a second computer cannot pick up the connection yet. Run this again to try once more."
        return $false
    }
    $check = Join-Path ([System.IO.Path]::GetTempPath()) ("kb-seal-" + [guid]::NewGuid().ToString('N').Substring(0,8))
    Write-Host ""
    Write-Host "Type the same passphrase once more, so I can prove it really opens:"
    & (Get-KitAge) -d -o $check $sealed
    $same = $false
    if ($LASTEXITCODE -eq 0 -and (Test-Path $check)) {
        $same = (Get-FileHash $check).Hash -eq (Get-FileHash $key).Hash
    }
    Remove-Item $check -ErrorAction SilentlyContinue
    if ($same) {
        Write-KbOk "notebook: your connection now travels with the folder. On your next computer, that passphrase is all you type."
        return $true
    }
    Remove-Item $sealed -ErrorAction SilentlyContinue
    Write-KbWarn "notebook: the two passphrases did not match, so nothing was kept. Run this again."
    return $false
}

function Save-KitNotebookToken {
    <#  Put one credential into the folder's locked store, making a key for this PC
        first if there is none. Merges: a store holding other credentials keeps them. #>
    param([Parameter(Mandatory)][string]$Godspeed, [Parameter(Mandatory)][string]$Token)
    if (-not (Test-KitAge)) {
        Write-KbWarn "notebook: this PC needs the 'age' program to keep a credential safely. Install it (winget install --id FiloSottile.age) and run this again."
        return $false
    }
    $key   = Get-KitGodspeedKeyPath
    $store = Join-Path $Godspeed 'secrets\mc-secrets.env.age'
    # NEVER re-lock a store this PC cannot already open. Writing it would encrypt the whole
    # thing to this machine's key and shut out every other computer sharing the folder -
    # all of them, from every credential, in one step and without a word.
    if (Test-Path $store) {
        $canOpen = $false
        if (Test-Path $key) { & (Get-KitAge) -d -i $key $store > $null 2>&1; $canOpen = ($LASTEXITCODE -eq 0) }
        if (-not $canOpen) {
            Write-KbWarn "notebook: that folder already carries credentials this PC cannot open, so I am not touching them. Unlock it first with the mission control passphrase, or point me at a different folder."
            return $false
        }
    }
    New-Item -ItemType Directory -Force (Split-Path $key -Parent) | Out-Null
    New-Item -ItemType Directory -Force (Join-Path $Godspeed 'secrets') | Out-Null
    if (-not (Test-Path $key)) {
        & (Get-KitAgeKeygen) -o $key > $null 2>&1
        if (-not (Test-Path $key)) { Write-KbWarn "notebook: I could not make a key on this PC."; return $false }
    }
    $recipient = (& (Get-KitAgeKeygen) -y $key 2>$null | Select-Object -First 1)
    if (-not $recipient) { Write-KbWarn "notebook: the key on this PC is not readable."; return $false }

    $lines = @()
    if (Test-Path $store) {
        $lines = @(& (Get-KitAge) -d -i $key $store 2>$null | Where-Object { $_ -notmatch '^MENERIO_' })
    }
    # One credential, one name. Menerio used to hand out a separate connector token
    # and API key, and this wrote the same value under both names so a reader still
    # pasted one thing. Since 2026-08-16 an API key with "Godspeed access" opens both
    # doors, so there is one name and nothing to reconcile.
    $lines += "MENERIO_API_KEY=$Token"
    $plain = Join-Path ([System.IO.Path]::GetTempPath()) ("kb-store-" + [guid]::NewGuid().ToString('N').Substring(0,8))
    Set-KbTextFile -Path $plain -Lines $lines
    & (Get-KitAge) -r $recipient -o $store $plain 2>$null
    $rc = $LASTEXITCODE
    Remove-Item $plain -ErrorAction SilentlyContinue
    if ($rc -eq 0) { Write-KbOk "notebook: your credential is kept inside your mission control folder, locked."; return $true }
    Write-KbWarn "notebook: I could not write the credential into your mission control folder."
    return $false
}

function Write-KitExpiryRecord {
    <#  The file that remembers WHEN each of your keys dies. The Windows twin of
        kb_seed_expiry_record in lib.sh.

        WHY IT EXISTS. A key is not just a thing you own, it is a thing with a lifespan,
        and the day it dies nothing announces it. The service simply starts saying no,
        and the message it gives back blames whatever asked rather than the date. Most
        keys never expire; the ones that do usually last a year, which is exactly long
        enough to have forgotten.

        WHY A FILE AND NOT A CALENDAR ENTRY. A calendar entry belongs to one account on
        one service. This travels in the folder with the key it is about, every computer
        reads it, the morning brief can read it, and mc-check-keys can read it. It also
        survives changing calendars, which people do.

        Never overwrites one that is already there, and holds no key: names, dates and
        links only. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $f = Join-Path $Godspeed 'secrets\expires.txt'
    if (Test-Path $f) { return }
    New-Item -ItemType Directory -Force (Join-Path $Godspeed 'secrets') | Out-Null
    # THE TEXT BELOW IS THE READER KIT'S COPY, BYTE FOR BYTE, and a test compares them.
    # There were THREE copies of this file and two of them had drifted: the bash twin and
    # this one both predated the @ convention that mc-check-keys implements, so a reader
    # with an established mission control was handed a page that did not document the thing their own
    # tool was doing. Only the new-godspeed path, which copies from the kit, was current. If
    # you change one, change all three, and the tests will say so.
    $lines = @(
        '# When your keys run out.',
        '#',
        '# Some keys last forever. Some die after a year, and on that morning nothing tells you:',
        '# whatever used the key simply stops working, and the error blames the wrong thing. This',
        '# file is how your mission control knows the date before you do.',
        '#',
        '# One key per line. Three things, separated by spaces:',
        '#',
        '#     NAME_OF_THE_KEY     the date it dies     the page you get a new one from',
        '#',
        '# Like this:',
        '#',
        '#     SOME_SERVICE_TOKEN  2027-03-14  https://example.com/account/tokens  # what it opens',
        '#',
        '# The date is written year first: 2027-03-14 is the 14th of March, 2027. Write `never`',
        '# instead of a date for a key you have checked and that does not expire. Write `-` instead',
        '# of a page when there is nowhere to go and get one, and put the steps in the words after',
        '# the # so the reminder still tells you what to do.',
        '#',
        '# The words after the # are for you. Say what the key opens, in your own words, because in',
        '# a year you will not remember what its name meant.',
        '#',
        '# A KEY THAT LIVES ON ONE COMPUTER. Nearly every key belongs in the locked store next door,',
        '# because putting it there once puts it on every computer you own. A few must not: a login',
        '# that belongs to one machine stops being that machine''s login the moment two machines share',
        '# it. Those keys are not in the store, so write down where they DO live, with an @, and read',
        '# it as the word "at":',
        '#',
        '#     SOME_LOGIN@/the/file/it/lives/in  2027-03-14  -  # what it opens, and how you renew it',
        '#',
        '# It is counted down exactly like every other line. The only difference is that `mc-check-keys`',
        '# knows not to go looking for it in your store, and so does not tell you it is missing.',
        '#',
        '# NEVER PUT A KEY ITSELF IN HERE. This file is plain text and travels with your folder.',
        '# Names, dates, file paths and links only. The keys themselves are locked, next door, or in',
        '# the one file the @ names.',
        '#',
        '# WHAT READS IT: your morning brief, which starts mentioning a key two months before it',
        '# dies (once a week), then every morning for the last fortnight, and every morning after',
        '# it has died. Changing the date here is the off switch. And `mc-check-keys`, any time',
        '# you want to ask.'
    )
    Set-KbTextFile -Path $f -Lines $lines
    Write-KbOk "keys: made secrets\expires.txt, where you write down when a key runs out"
}

function Write-KitDueFolder {
    <#  The room that holds everything in this person's life with a last day. The Windows twin of
        kb_seed_due_folder in lib.sh.

        WHY IT EXISTS. A calendar reminder fires on a date and knows nothing else, so it goes off
        about something already done, and once that has happened a few times a person stops
        reading reminders. The one that mattered then goes past too. This room is the other shape:
        a target, a deadline or both per thing, and how loud the mission control gets follows how much of the window between
        them is left.

        WHY IT IS SEEDED HERE AS WELL AS SHIPPED IN starter-godspeed/. Copy-KitStarterGodspeed tops up a mission control
        that already exists, which covers almost everybody, but it needs the network and the
        starter repository. This costs nothing and covers the reader whose top-up could not run.
        Same reason Write-KitExpiryRecord exists.

        THE TEXT BELOW IS A COPY OF teach-it-once-kit/starter-godspeed/due/README.md, byte for byte,
        and test.sh compares them. Two copies of one file is two places to fix a typo, and the one
        nobody edits is the one every reader ends up with. Change the kit's copy, then copy it here
        and into the kb_seed_due_folder twin in lib.sh.

        Never overwrites a README that is already there, and never touches an obligation file. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $f = Join-Path $Godspeed 'due\README.md'
    if (Test-Path $f) { return }
    New-Item -ItemType Directory -Force (Join-Path $Godspeed 'due') | Out-Null
    $lines = @(
        '# due - the things with a day'
        ''
        '**This room starts empty, and an empty one costs you nothing.** It fills the first time you tell'
        'your mission control about something with a day attached: a day you would like it done by, or a'
        'last day before it costs you. If you never do, you have an empty folder and you have'
        'lost nothing.'
        ''
        '## Why this is not a reminder'
        ''
        'A calendar reminder fires on a date and knows nothing else. It cannot tell whether you already did'
        'the thing, so it goes off afterwards, and after that happens a few times you stop reading'
        'reminders. Then one of them stops on its last occurrence whether or not the job got done, and that'
        'is the one that mattered.'
        ''
        'Everything in here is built to fix both halves of that.'
        ''
        '## Three dates, and you usually need only one'
        ''
        'Every thing in here can carry up to three dates:'
        ''
        '- **The day you can start.** Optional. If you leave it out, it is the day you add the thing.'
        '- **The day you would like it done.** A target, soft, like a date in a calendar. Missing it costs'
        '  you nothing.'
        '- **The day it starts costing you.** A deadline, hard: after it there is a fee, a fine, a lost'
        '  chance.'
        ''
        'It needs at least a target or a deadline. Many people only ever need the target.'
        ''
        '| What it has | What your mission control does |'
        '|---|---|'
        '| **A deadline only** | The window below: quiet at first, louder as the last day comes. After the last day your brief mentions it twice more, three days apart, then waits for your word; it stays open until you close it or drop it. |'
        '| **A target only** | Nothing until that day. One mention on the day. Once it has passed it never gets louder: the next morning it asks you once, "A new date, or as soon as you can?" A new date becomes the new target. "As soon as you can", or no answer at all, keeps it open with a gentle line in your brief about once a week, until you finish it or drop it. |'
        '| **Both** (a tax return: aim for the end of January, must by the end of February) | The deadline''s window, plus one mention on the target day. After the target it says you are past it and names the deadline. It does not ask for a new date, because the deadline decides. |'
        '| **Repeating** | A new window each time. The target sits at the same place inside every window. |'
        ''
        'In your morning''s three places, a target you have passed comes after every deadline, and it never'
        'gets louder than that one line. It is a wish you gave yourself, not a bill.'
        ''
        '## The window, for a deadline'
        ''
        'A deadline holds **the first day you can do the thing, and the last day you still can.** Not a due'
        'date. A window.'
        ''
        'How loud your mission control gets follows how much of the window is left, as a fraction:'
        ''
        '| Left of the window | Your mission control |'
        '|---|---|'
        '| more than half | says it once when the window opens, then at most monthly |'
        '| half to a quarter | a line in your brief about every fortnight |'
        '| a quarter to a tenth | its own line, near the top, about weekly |'
        '| the loud days at the end: a tenth of the window, never fewer than three days and never more than fourteen | every morning |'
        ''
        '**One rule, whether the window is a week or a year.** That is the whole reason you can have a'
        'hundred of these. There is nothing to tune per item, and if a thing feels like it needs its own'
        'setting, the window is wrong rather than the rule. A target adds no setting either: every target'
        'behaves the same way.'
        ''
        '## What a file looks like'
        ''
        'One file per thing, named however you like:'
        ''
        '```'
        'due/car-service.md'
        ''
        'TITLE:          Car service before the warranty runs out'
        'DONE-WHEN:      The car has been serviced at a garage the warranty accepts.'
        'COST-IF-MISSED: The warranty ends. A gearbox after that is mine to pay for.'
        'SELF-CHECK:     none'
        'SELF-CHECK-ARG:'
        'REPEATS:        yearly'
        'LINK:           https://example.com/book-a-service'
        'SOURCE:         me, 2026-08-29'
        ''
        '## Windows'
        'STRIP: 2026-09-01 2027-02-28'
        ''
        '## Log'
        '- 2026-08-29 created, window 2026-09-01 to 2027-02-28'
        '```'
        ''
        'A target is one more word on the window line. A present to buy before a birthday, with no'
        'deadline at all, reads `STRIP: 2026-04-20 - target 2026-05-10`: from the 20th of April, aiming for'
        'the 10th of May, and the `-` says there is no last day. With both, it is'
        '`STRIP: 2026-10-01 2027-02-28 target 2027-01-31`. When you give a new day after missing one, it is'
        'written beside the old one as `moved 2027-02-10`.'
        ''
        'Plain text. Read it, edit it, delete it. The program writes the same shape you would.'
        ''
        '**A repeating thing is ONE file that grows a new window each time**, never one file per occurrence.'
        'That is what keeps a hundred of these at a hundred files instead of thousands.'
        ''
        '## The four questions, asked once'
        ''
        'When you add one, answer four things and never be asked again:'
        ''
        '1. What is true when this is finished?'
        '2. Is there a day after which this costs you something, or is it a day you would like to have it'
        '   done by? (Or both. And if you cannot start yet, from when.)'
        '3. What does it cost you if it slips? Only asked when there is a deadline: a target costs nothing.'
        '4. **How could your mission control tell you did it, without asking you?**'
        ''
        'The fourth is the one that matters and the one everybody skips. Some things can answer it. A key is'
        'replaced when the date in `secrets/expires.txt` moves. A backup happened if the file is newer than'
        'the window. Those close themselves and never nag you again after you act, which is exactly the'
        'failure that kills every reminder app.'
        ''
        'Most things cannot answer it, and **that is a fine answer**. Nobody can tell your mission control that you'
        'submitted a timesheet into somebody else''s website. Those say so and wait for you to say the word.'
        'Ask the question anyway, every time, because knowing which kind a thing is changes what you build'
        'around it.'
        ''
        '## No date, not eligible'
        ''
        '`mc-due add` refuses anything that has neither a target nor a deadline, in those words. That'
        'refusal is the only thing between this folder and a to-do app you stop maintaining. "Someday" is'
        'not a target; "by the 10th of May" is.'
        ''
        '## Three states, and only three'
        ''
        '**open, done, dropped.** Done can happen by itself when there is a self check. **Dropped only ever'
        'comes from you**, which is why the command makes you type `--yes`.'
        ''
        '**Done is never written in here.** A file in this room is the plan. When a thing is finished,'
        'that is something that happened, so it goes where the things that happened go: a small file in'
        '`world/events/` that says `closes: [due/car-service]` and, on an `evidence:` line, what shows it'
        '(your words, a receipt, a commit). A drop is the same with `drops:`. Everything that asks "is this'
        'still open" works it out from those, so there is only one place the answer can live and nothing'
        'can disagree with it. Why: in the mission control this kit comes from, a post was approved and'
        'published in a working session, the memory wrote that down the same day, and the deadline file'
        'kept saying open, so the morning brief told its owner for five mornings that the finished work was'
        'waiting. `mc-due done` and `mc-due drop` write the event for you, and when your assistant finishes'
        'one of these with you in a session it closes it before the session ends.'
        ''
        'Something whose window closed without being done **stays open**. Nothing tidies it away, because'
        'for a deadline "nobody got to it" is the failure, not a quiet success. It does stop shouting:'
        'your brief mentions it twice more, three days apart, and then waits for your word, because the'
        'likeliest reason is that you did it and forgot to say so. The full list keeps showing it.'
        ''
        '## Your keys are already in here'
        ''
        'If you keep `secrets/expires.txt`, the record of your keys, `mc-due` reads it and treats each key as one of'
        'these. You never write a date in two places, and there is one thing nagging you rather than two'
        'that disagree. Moving the date in that file is still the off switch, and it is now also the proof:'
        'moving it forward is what replacing a key looks like from outside, so the reminder closes itself.'
        ''
        '## You do not need a calendar'
        ''
        'Not for any of this. If you do have one, your assistant can add **one entry per thing**, and one is'
        'the whole rule. For a deadline it goes on the day your mission control starts being loud, not on the day the thing dies, and'
        'the death date goes in the title so the single entry says both. For a target it goes on the target'
        'day, and a thing with both gets the target-day entry with the deadline in its title. Never two'
        'entries about one date: the day they disagree with each other you stop believing either.'
        ''
        'It comes out again when you finish, as long as the day has not passed yet. That is the part that'
        'makes one entry safe, because otherwise an entry you already acted on sits there being wrong. A day'
        'that has already gone by is left alone: it is a record of what happened.'
        ''
        'You can also go the other way and add one from your phone, by writing an event that says'
        '`mission control: from 1 Feb`. **The calendar never decides when you get nagged and never knows whether you'
        'acted.**'
        ''
        '## The commands'
        ''
        '```'
        'mc-due                     everything, loudest first'
        'mc-due today               at most three, which is what your morning brief reads'
        'mc-due add <name> ...      make one: --target, --to (the deadline), or both'
        'mc-due target <name> D     a new day you would like it done (or: asap, as soon as you can)'
        'mc-due done <name>         you did it (an event in world/events/ says so)'
        'mc-due drop <name> --yes   call it off; nothing is deleted'
        'mc-due check               run the self checks, close what is provably done'
        'mc-due state               which are open, and what closed the others'
        '```'
        ''
        'The card is `procedures/what-runs-out-and-when.md` in the kit. The guide: https://godspeedmissioncontrol.com/guide/deadlines'
    )
    Set-KbTextFile -Path $f -Lines $lines
    Write-KbOk "deadlines: made due\README.md, the room for everything with a last day"
}

function Write-KitMcpConfig {
    <#  The file that tells CLAUDE CODE where Menerio is, and nothing else.

        It used to say "your assistant", which was an over-claim the moment the book
        stopped being a Claude Code book. Hermes never reads a folder .mcp.json:
        checked in the Hermes source, there is not one reference to it. Codex does not
        read it either. So a mission control does NOT carry the other assistants' configuration and
        this file must not imply that it does.

        IT ALSO USED TO END BY TELLING THE READER TO RUN `hermes mcp add` BY HAND. That
        was the honest sentence while nothing else existed, and it was the opposite of
        what the owner asked for on 2026-09-20: "I connect Menerio ONCE and every way I
        use the mission control is connected." The kit's mc-menerio-connect now gives Hermes and
        Codex the same connection from the same stored key, and Connect-KitAssistants
        below runs it. So this function is only the floor: what Claude Code gets when the
        kit on this PC is too old to have that program.

        The file NAMES the credential rather than carrying it, so it holds no secret and
        is safe to keep in the folder. Never overwrites one you wrote. The ONE file it
        does replace is the starter's own empty one, {"mcpServers": {}}, because every
        mission control made from the starter has it, and "already there, left as you have it" over
        an empty file meant a connected reader whose Claude Code had no connection. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $f = Join-Path $Godspeed '.mcp.json'
    if (Test-Path $f) {
        $bare = ''
        try { $bare = ([string](Get-Content -LiteralPath $f -Raw -ErrorAction Stop)) -replace '\s', '' } catch { }
        if ($bare -ne '{"mcpServers":{}}') {
            Write-KbOk "notebook: .mcp.json is already there, left as you have it"
            return
        }
    }
    $lines = @(
        '{',
        '  "_comment": [',
        '    "THIS FILE IS READ BY CLAUDE CODE. It says where Menerio is, and it NAMES the",',
        '    "credential rather than carrying it. ${MENERIO_API_KEY} is read from this computer''s",',
        '    "environment when Claude Code starts, so this file holds no secret and is safe to",',
        '    "keep in the folder. The value itself lives locked in secrets/, and travels with the",',
        '    "folder to every computer you own.",',
        '    "Hermes and Codex do not read this file. They keep their own settings, and",',
        '    "`mc-menerio-connect` gives them the same connection from the same stored key.",',
        '    "The installer runs it for you. Run it again yourself after you add an assistant.",',
        '    "Delete this file if you do not use Claude Code. Nothing else in the book needs it."',
        '  ],',
        '  "mcpServers": {',
        '    "menerio": {',
        '      "url": "https://mcp.menerio.com",',
        '      "headers": {',
        '        "Authorization": "Bearer ${MENERIO_API_KEY}",',
        '        "Accept": "application/json, text/event-stream",',
        '        "Content-Type": "application/json"',
        '      }',
        '    }',
        '  }',
        '}'
    )
    Set-KbTextFile -Path $f -Lines $lines
    Write-KbOk "notebook: wrote $f for Claude Code, and it names your credential instead of carrying it."
}

function Connect-KitAssistants {
    <#  Connect Menerio ONCE, and every assistant on this PC has it. The Windows twin of
        kb_connect_assistants in lib.sh.

        WHY THIS EXISTS. Until 2026-09-20 the connect step stored the key, wrote
        .mcp.json for Claude Code, and then printed a command for the reader to type so
        Hermes had it too. Codex was not mentioned at all. Three assistants, three
        separate connections, and only one of them made by the installer. The owner's
        words: "I do not want to connect everything individually."

        The work is done by mc-menerio-connect, which lives in the kit beside the other
        programs. It reads the key from the locked store in the mission control, MERGES the
        connection into .mcp.json (so a file that already names other servers keeps
        them), writes Hermes' own settings and Codex's own settings, and prints one line
        for each. That report is shown to the reader exactly as it comes, because it says
        what really happened on THIS PC, and a sentence written here could only say what
        was hoped for.

        It is told where the mission control is three ways (--godspeed, GODSPEED_DIR, and the folder it starts
        in), because a mission control sitting beside another one is NOT the mission control in device.env, and a
        connection written into the wrong mission control reads exactly like one that worked.

        AN OLDER KIT HAS NO SUCH PROGRAM. Then Claude Code still gets its file, the way
        it always did, and one line says what is missing and how to get it.

        The error preference is lowered around the call for the reason Invoke-KitGit
        gives: setup-godspeed.ps1 runs with 'Stop', and a program that writes one ordinary
        line to stderr would otherwise end the whole install. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $tool = Join-Path (Get-KitHome) '.local\bin\mc-menerio-connect.cmd'
    $connected = ((Get-KitNotebookState -Godspeed $Godspeed) -eq 'connected')
    if (-not $connected -or -not (Test-Path $tool)) {
        Write-KitMcpConfig -Godspeed $Godspeed
        if ($connected) {
            Write-Host "   Menerio: this copy of the kit cannot connect Hermes and Codex for you yet. Run this installer again after the kit is updated, and it will."
        }
        return
    }

    # WHAT THE FIRST RUN WITH THE REAL PROGRAM SHOWED (2026-09-20). The program finishes its
    # whole report and THEN exits 1 when anything in it failed, a refused key included, so
    # "stopped early" was the wrong sentence, and the single step went on to print
    # "connected" straight under a refusal. $global:KbMenerioProblem carries the answer to
    # whoever prints the last line. The bash twin also takes MENERIO_API_KEY out of the
    # program's environment; here Set-KitNotebookEnv has just set it FROM the store, one
    # line before this function is called, so the two are already the same key.
    $global:KbMenerioProblem = $false
    Write-Host "   Menerio: giving every assistant on this PC the same connection"
    $eap = $ErrorActionPreference
    $godspeedDir0 = $env:GODSPEED_DIR
    $ErrorActionPreference = 'Continue'
    $env:GODSPEED_DIR = $Godspeed
    $rc = 1
    Push-Location -LiteralPath $Godspeed
    try {
        & $tool --godspeed $Godspeed 2>&1 | ForEach-Object { if ("$_") { Write-Host "   $_" } else { Write-Host "" } }
        $rc = $LASTEXITCODE
    } catch {
        Write-Host "   $($_.Exception.Message)"
    } finally {
        Pop-Location
        $env:GODSPEED_DIR = $godspeedDir0
        $ErrorActionPreference = $eap
    }
    if ($rc -ne 0) {
        $global:KbMenerioProblem = $true
        Write-KbWarn "Menerio: mc-menerio-connect found a problem, so something above is not working yet. Its own lines say what. When that is put right, run it again: mc-menerio-connect"
    }
    # The floor, for a program that reported and still left Claude Code without a file.
    if (-not (Test-Path (Join-Path $Godspeed '.mcp.json'))) { Write-KitMcpConfig -Godspeed $Godspeed }
}

# =============================================================================
# THE NOTEBOOK AND THE COPY OF YOUR GODSPEED ARE TWO CHOICES, NOT ONE (2026-09-21)
#
# The Windows twins of kb_device_env_set, kb_notebook_mirror, kb_notebook_runner_asks,
# kb_notebook_job_is_here, kb_choose_notebook_mirror and kb_offer_passphrase in lib.sh,
# and they exist for the same reason. Two readers who had never seen the book were given
# the Menerio chapter cold, and both refused to connect: connecting quietly started
# copying the whole mission control into an online account, and their mission controls hold client notes and
# patient notes. "Let my assistant keep notes online" and "put a copy of every file I own
# online" are different decisions, and the installer had made the second one for them
# under the name of the first.
#
# So the copy is its own question, asked after the notebook is connected, and its answer
# is no unless the reader says yes. The answer is a fact about ONE computer, so it lives
# in ~\.godspeed\device.env beside GODSPEED_DIR, as GODSPEED_NOTEBOOK_MIRROR=1 or =0. The kit's hourly
# runner reads that line, and neither sends nor fetches anything unless it says 1.
#
# A NO MEANS NOTHING MOVES, IN EITHER DIRECTION (second round of readers, 2026-09-21).
# The first version of this kept bringing the reader's people and facts DOWN into world\
# after a no, on the grounds that coming down sends nothing anywhere. The readers did not
# see it that way, and they were right again: "no" to a background copy means no
# background traffic with that account at all. The runner's DOWN half follows the same
# line as its UP half.
#
# THE JOB IS STILL INSTALLED ON A NO, because copying is not all it does: it keeps the
# folder fresh from its own repository and hands a replaced key to Hermes. After a no it
# is never described as Menerio copying, because it is not.
#
# KB_NOTEBOOK_TASK names the scheduled task, for the reason KB_CRONTAB exists in lib.sh:
# a name compiled into the code is a task no test can safely look at, and the author's
# own PC has the real one.
# =============================================================================

function Connect-KitMail {
    <# Tell every assistant on this PC that the mission control has a mail tool. Connects NO mailbox.

        WHY (2026-09-21, email plan). Email is optional and is never asked for during an
        install. When a reader later connects Gmail (asking an assistant, see lib.sh), every
        assistant should already know the tool, so nothing has to be wired by hand and no
        assistant needs its own Google sign-in. The entry holds no key: the tool reads the
        mission control's locked store itself. Runs on one ordinary PC; no server, no second machine.
        Never fails an install; an older kit without the tool is skipped. The bash twin is
        kb_wire_mail in lib.sh. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $tool = Join-Path (Get-KitHome) '.local\bin\mc-mail.js'
    if (-not (Test-Path $tool) -or -not (Test-KitCommand 'node')) { return }
    $eap = $ErrorActionPreference
    $godspeedDir0 = $env:GODSPEED_DIR
    $ErrorActionPreference = 'Continue'
    $env:GODSPEED_DIR = $Godspeed
    Push-Location -LiteralPath $Godspeed
    try {
        & node $tool setup 2>&1 | ForEach-Object { if ("$_") { Write-Host "   $_" } }
    } catch {
        Write-Host "   mail tool: $($_.Exception.Message)"
    } finally {
        Pop-Location
        $env:GODSPEED_DIR = $godspeedDir0
        $ErrorActionPreference = $eap
        $global:LASTEXITCODE = 0
    }
}

function Get-KitMailStatus {
    <#  What the mail tool says about this mission control's mailboxes (mc-mail status), or $null
        when it cannot tell: no tool, no Node.js, a failed answer, or no answer within
        $env:KB_MAIL_STATUS_MS milliseconds (default 20000). The Windows twin of kb_mail_status in
        lib.sh, and the one place Write-KitMailNote reaches the tool, so a test can stand in for it. #>
    param([string]$Godspeed)
    if (-not $Godspeed -or -not (Test-Path -LiteralPath $Godspeed)) { return $null }
    $tool = Join-Path (Get-KitHome) '.local\bin\mc-mail.js'
    if (-not (Test-Path -LiteralPath $tool) -or -not (Test-KitCommand 'node')) { return $null }
    $ms = 20000
    if ($env:KB_MAIL_STATUS_MS -match '^\d+$') { $ms = [int]$env:KB_MAIL_STATUS_MS }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = (Get-Command node -CommandType Application | Select-Object -First 1).Source
        $psi.Arguments = '"' + $tool + '" status'
        $psi.WorkingDirectory = $Godspeed
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $psi.EnvironmentVariables['GODSPEED_DIR'] = $Godspeed
        $p = [System.Diagnostics.Process]::Start($psi)
        $p.StandardInput.Close()
        $out = $p.StandardOutput.ReadToEndAsync()
        $null = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($ms)) { try { $p.Kill() } catch { }; return $null }
        $p.WaitForExit()
        if ($p.ExitCode -ne 0) { return $null }
        return $out.Result
    } catch { return $null }
}

function Write-KitMailNote {
    <#  One line at the end of an install about email, and only what is true. The Windows twin of
        kb_mail_note in lib.sh, where the story is: the mail tool is asked first, a connected
        mailbox is named, with none connected email is optional and the line says how to switch it
        on, and when the tool cannot tell nothing is said about email at all. #>
    param([string]$Godspeed)
    $text = Get-KitMailStatus -Godspeed $Godspeed
    if ($null -eq $text) { return }
    $connected = @(); $none = 0
    foreach ($line in ("$text" -split "`r?`n")) {
        if ($line -cmatch '^([A-Za-z0-9-]+): not connected') { $none++ }
        elseif ($line -cmatch '^([A-Za-z0-9-]+): connected \(([^)]*)\)') { $connected += $Matches[2] }
        elseif ($line -cmatch '^([A-Za-z0-9-]+): connected') { $connected += $Matches[1] }
    }
    if ($connected.Count -gt 0) {
        Write-Host "  * Email is connected: $($connected -join ', ')."
    } elseif ($none -gt 0) {
        Write-Host "  * Email is optional and not connected. When you want your mission control to read your Gmail"
        Write-Host "    and save draft replies there (it sends nothing; you press Send in Gmail), ask your assistant:"
        Write-Host "    Connect Gmail for me. How it works: https://godspeedmissioncontrol.com/guide/email"
    }
}

# =============================================================================
# THE GMAIL STEP, RETIRED (2026-09-22). The Windows twin of the block of the same name in
# lib.sh, which says why. An install or "Update my mission control" asks nothing about email;
# -Only gmail refreshes the kit's programs and recipes, tells every assistant about the
# mail tool, and says the old step is retired. It never quietly starts something else.
# =============================================================================

function Request-KitGmail {
    <# Retired: email is never offered during an install or an update. Kept, silent, for a
       caller that still names it. #>
    param([string]$Godspeed)
    return
}

function Show-KitGmailRetired {
    <# The three lines, the same words as kb_gmail_retired in lib.sh. #>
    Write-Host ""
    Write-Host "The Gmail step that registered your own Google app is retired, and nothing was changed."
    Write-Host "Email stays optional. When you want your mission control to read your Gmail and save drafts, ask your"
    Write-Host "assistant: Connect Gmail for me. How it works: https://godspeedmissioncontrol.com/guide/email"
}

function Connect-KitGmailOnly {
    <# -Only gmail. The Windows twin of kb_only_gmail in lib.sh. #>
    param([Parameter(Mandatory)][string]$Godspeed, [string]$ToolsRepo)
    Write-KbSay "Refreshing the mail tool for the mission control at $Godspeed"
    Install-KitGodspeedTools -Godspeed $Godspeed -ToolsRepo $ToolsRepo
    if ($ToolsRepo) {
        try { [void](Copy-KitStarterGodspeed -Path $Godspeed -StarterRepo $ToolsRepo -StarterPath 'starter-godspeed') } catch { }
    }
    Connect-KitMail -Godspeed $Godspeed
    Show-KitGmailRetired
}

function Get-KitNotebookTaskName { if ($env:KB_NOTEBOOK_TASK) { return $env:KB_NOTEBOOK_TASK } return 'Godspeed notebook sync' }

function Set-KitDeviceEnvValue {
    <#  One line in ~\.godspeed\device.env: replaced when it is there, added when it is not,
        every other line kept, the file made when there is none. #>
    param([Parameter(Mandatory)][string]$Name, [AllowEmptyString()][string]$Value = '')
    $dir = Join-Path (Get-KitHome) '.godspeed'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $f = Join-Path $dir 'device.env'
    $lines = @()
    if (Test-Path $f) { $lines = @(Get-Content $f) }
    $found = $false
    $pattern = '^\s*' + [regex]::Escape($Name) + '='
    $lines = @($lines | ForEach-Object {
        if ($_ -match $pattern) { $found = $true; "$Name=$Value" } else { $_ }
    })
    if (-not $found) { $lines += "$Name=$Value" }
    Set-Content -Path $f -Value $lines -Encoding ascii
}

function Get-KitNotebookMirror {
    <#  '1', '0', or $null when this PC has never been asked. #>
    $v = Get-KitDeviceEnvValue 'GODSPEED_NOTEBOOK_MIRROR'
    if ($v -eq '1' -or $v -eq '0') { return $v }
    return $null
}

function Test-KitNotebookRunnerAsks {
    <#  Does the notebook job on this PC read GODSPEED_NOTEBOOK_MIRROR before it sends anything?
        A copy of the kit from before 2026-09-21 does not: its job copies the mission control up every
        hour whatever device.env says. A "no" that the job ignores is worse than no
        question at all, so Install-KitNotebookSync refuses to schedule such a job on a no. #>
    $runner = Join-Path (Get-KitHome) '.local\bin\mc-notebook-sync'
    if (-not (Test-Path $runner)) { return $false }
    return [bool](Select-String -Path $runner -Pattern 'GODSPEED_NOTEBOOK_MIRROR' -SimpleMatch -Quiet -ErrorAction SilentlyContinue)
}

function Test-KitNotebookJobHere {
    <#  Is the hourly notebook job already registered for this account? #>
    return [bool](Get-ScheduledTask -TaskName (Get-KitNotebookTaskName) -ErrorAction SilentlyContinue)
}

function Select-KitNotebookMirror {
    <#  The second question. Asked once for each PC, after the notebook is connected.

          KB_NOTEBOOK_MIRROR=yes|no    answers it without asking, and always wins
          a line already in device.env is the answer, and nobody is asked again, EXCEPT
                                       under -Only menerio, which asks again with the old
                                       answer as the default, so a mind can be changed
          the hourly job already here, and no line
                                       this PC WAS copying, since before there was a
                                       question. It is written down as 1 and one line says
                                       so: turning a reader's search off without a word, on
                                       an update, would be its own kind of surprise
          no keyboard and no answer    no, and nothing is written, so the question is still
                                       there to be asked on the day somebody is #>
    param([Parameter(Mandatory)][string]$Godspeed)
    if ((Get-KitNotebookState -Godspeed $Godspeed) -ne 'connected') { return }
    $cur = Get-KitNotebookMirror
    $answer = $null
    if ($env:KB_NOTEBOOK_MIRROR -match '^([Yy]|1$)') { $answer = '1' }
    elseif ($env:KB_NOTEBOOK_MIRROR -match '^([Nn]|0$)') { $answer = '0' }

    if ($null -eq $answer) {
        if ($cur -and $env:KB_ONLY_MENERIO -ne '1') { return }
        if (-not $cur -and (Test-KitNotebookJobHere)) {
            Set-KitDeviceEnvValue -Name 'GODSPEED_NOTEBOOK_MIRROR' -Value '1'
            Write-Host "   notebook: this computer was already copying your mission control's files to Menerio for search, so that stays on. To turn it off, run the Menerio step again."
            return
        }
        if (-not (Test-KitInteractive)) { return }
        # THE SAME WORDS AS THE BASH TWIN, line for line. test.sh compares the two.
        Write-Host ""
        Write-Host "One more choice. Menerio can keep a copy of your mission control's text files, so your assistant"
        Write-Host "can search them by meaning and not only by exact word. The copy holds everything in"
        Write-Host "your mission control except dev/ and your locked keys. In return, the people and facts Menerio"
        Write-Host "holds for you are copied into your mission control's world/ folder as a safety copy. Say yes only"
        Write-Host "if you are happy for your mission control's files to be in your Menerio account. Your notebook"
        Write-Host "works either way."
        if ($cur -eq '1') {
            $yn = Read-Host "Copy your mission control's files to Menerio for search? (Y/n)"
            $answer = if ($yn -match '^[Nn]') { '0' } else { '1' }
        } else {
            $yn = Read-Host "Copy your mission control's files to Menerio for search? (y/N)"
            $answer = if ($yn -match '^[Yy]') { '1' } else { '0' }
        }
    }

    Set-KitDeviceEnvValue -Name 'GODSPEED_NOTEBOOK_MIRROR' -Value $answer
    if ($answer -eq '1') {
        Write-KbOk "notebook: your mission control's files are copied to Menerio when your mission control saves a version and once an hour. The people and facts Menerio holds for you come down into world/ once an hour. To stop both, run the Menerio step again and say no."
    } else {
        Write-KbOk "notebook: nothing is copied in either direction. Your mission control's files stay on this computer, and nothing is sent to Menerio or fetched from it in the background. Your assistant still saves and finds notes there when you ask it to."
    }
}

function Request-KitPassphrase {
    <#  The passphrase, only when it is wanted.

        WHY IT IS A QUESTION NOW. A first connect always ended in "Choose a passphrase",
        which locks this PC's key into the mission control folder so a SECOND computer can open it. A
        reader with one computer who only wanted a notebook was walked through a second
        secret, one chapter before the book itself calls that store optional. So it is
        asked, the answer is no unless they say yes, and a no is a finished state: the key
        is stored for this PC, Get-KitNotebookState answers 'connected', and no later run
        warns about it.

          KB_NOTEBOOK_PASSPHRASE=skip   no, without asking
          KB_NOTEBOOK_PASSPHRASE=ask    yes, without asking: go straight to the passphrase

        With nobody at the keyboard the answer is no. It used to be a yellow warning on
        every unattended install, about a second computer most readers never have. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    if (Test-Path (Join-Path $Godspeed 'secrets\mc-key.age')) { return }
    if (-not (Test-Path (Get-KitGodspeedKeyPath))) { return }
    $want = $false
    if ($env:KB_NOTEBOOK_PASSPHRASE -eq 'skip') { $want = $false }
    elseif ($env:KB_NOTEBOOK_PASSPHRASE -eq 'ask') { $want = $true }
    elseif (Test-KitInteractive) {
        # THE SAME WORDS AS THE BASH TWIN, line for line. test.sh compares the two.
        Write-Host ""
        Write-Host "Will you use this mission control on a second computer one day? If yes, you choose a passphrase"
        Write-Host "now, and that passphrase is all you type there. If not, skip this. You can do it"
        Write-Host "later by running this step again."
        $yn = Read-Host "Set a passphrase for a second computer now? (y/N)"
        $want = ($yn -match '^[Yy]')
    }
    if ($want) { [void](Protect-KitGodspeedKey -Godspeed $Godspeed); return }
    Write-KbOk "notebook: your key is stored for this computer. For a second computer later, run the Menerio step again and set a passphrase then."
}

function Install-KitNotebookSync {
    <#  On save, plus an hourly job. Both are quiet and cost nothing when no
        notebook is connected, which is why they are installed for every reader.

        WHAT THE JOB DOES DEPENDS ON THE READER'S ANSWER, and every line printed here has
        to be true for the answer they gave. It copies between the mission control and Menerio, in
        both directions, only when GODSPEED_NOTEBOOK_MIRROR=1. Without that it keeps the folder
        fresh from its repository and hands a replaced key to Hermes, and that is all.
        Before 2026-09-21 these lines said "your mission control now updates
        the notebook the moment you save a change" to everybody, which after a "no" is
        the exact sentence that lost two readers.

        AND A NO HAS TO BE A NO. A notebook job from an older copy of the kit never reads
        the setting and copies the mission control up regardless. On anything but a yes, such a job is
        not scheduled, and one this installer scheduled earlier is taken out again, with a
        line that says so. The reader goes without the fresh folder until the kit is
        updated, which is a small loss and the honest one.

        WHY A SCHEDULED TASK AND NOT cron: Windows has no cron. The book never
        mentioned Windows scheduling at all before 2026-08-16, which is how the
        prompt-archive job could be missing on every reader's PC and be noticed by
        nobody: there was no sentence anywhere saying a job should be there. #>
    param(
        [Parameter(Mandatory)][string]$Godspeed,
        [string]$TaskName = (Get-KitNotebookTaskName)
    )
    $bash = Get-KitGitBash
    $runner = Join-Path (Get-KitHome) '.local\bin\mc-notebook-sync'
    if (-not (Test-Path $runner)) { return }

    if ((Get-KitNotebookMirror) -eq '1') {
        $what = "a small job copies your mission control's files up to Menerio and brings your people and facts down into world/. It also keeps this folder fresh from its repository."
    } else {
        $what = "a small job keeps this folder fresh from its repository and hands a replaced key to Hermes. It copies nothing to Menerio and fetches nothing from it."
        if (-not (Test-KitNotebookRunnerAsks)) {
            # Only what this installer wrote is taken out: its own hook, known by its first
            # comment line, and its own scheduled task.
            $ownHook = Join-Path $Godspeed '.git\hooks\post-commit'
            if ((Test-Path $ownHook) -and (Select-String -Path $ownHook -Pattern '(Teach It Once)' -SimpleMatch -Quiet -ErrorAction SilentlyContinue) -and
                (Select-String -Path $ownHook -Pattern 'mc-notebook-sync' -SimpleMatch -Quiet -ErrorAction SilentlyContinue)) {
                Remove-Item $ownHook -Force -ErrorAction SilentlyContinue
            }
            if (-not (Test-KitBeside) -and (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) {
                Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
            }
            Write-Host "   mission control job: the job in this copy of the kit always copies your mission control's files to Menerio, and you have not said yes to that. So it is not scheduled on this computer. Run this again after the kit is updated."
            return
        }
    }
    # Said once, before the two places it runs from, so neither of those lines has to repeat it.
    Write-KbOk "mission control job: $what"

    # 1. On save. Git for Windows runs hooks through its own sh, so the same tiny
    #    hook works on both sides. It never blocks and never fails the save.
    $hookDir = Join-Path $Godspeed '.git\hooks'
    $hook = Join-Path $hookDir 'post-commit'
    if (Test-Path (Join-Path $Godspeed '.git')) {
        if (Test-Path $hook) {
            if (-not (Select-String -Path $hook -Pattern 'mc-notebook-sync' -Quiet -ErrorAction SilentlyContinue)) {
                Write-KbOk "mission control job: you already have a post-commit hook, so I left it alone."
            }
        } else {
            New-Item -ItemType Directory -Force $hookDir | Out-Null
            $posix = $runner -replace '\\', '/'
            Set-KbTextFile -Path $hook -Lines @(
                '#!/bin/sh',
                '# Run the mission control job the moment you save (Teach It Once).',
                '# Never blocks and never fails the save. It copies to Menerio only if you said yes:',
                '# that is the line GODSPEED_NOTEBOOK_MIRROR in ~/.godspeed/device.env.',
                ('"' + $posix + '" >/dev/null 2>&1 &'),
                'exit 0'
            )
            Write-KbOk "mission control job: it now runs the moment you save a change"
        }
    }

    # 2. The hourly catch-up, for whatever happened while the PC was asleep. A mission control
    #    sitting beside another one stops here: the hook above is inside this folder and
    #    is its own, but the hourly job is one name for the whole account.
    if (Test-KitBeside) {
        Write-KbOk "mission control job: left the hourly job where it is. This mission control sits beside the one this computer works from."
        return
    }
    # 2. The hourly catch-up, for whatever happened while the PC was asleep.
    if (-not $bash) {
        Write-KbWarn "mission control job: I could not find Git Bash, so the hourly job was not scheduled. The job still runs when you save a change."
        return
    }
    # NEVER make bash.exe the task's own executable: the task then flashes a terminal
    # window at the reader every hour it fires. It goes through wscript and the shared
    # launcher instead (see Write-KitHiddenLauncher). A task found starting bash
    # directly was registered before this fix and is replaced here, so a reader who
    # already installed gets the window taken away by re-running the installer.
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existing -and $existing.Actions[0].Execute -match 'wscript') {
        if (Test-KitTaskPointsAt -Task $existing -Godspeed $Godspeed) {
            Write-KbOk "mission control job: it already runs once an hour on this computer"
            return
        }
        Write-KbOk "mission control job: the hourly job ran in $($existing.Actions[0].WorkingDirectory), not in this mission control. Re-pointing it."
    } elseif ($existing) {
        Write-KbOk "mission control job: replacing the old hourly job, which opened a visible window every hour"
    }
    if ($existing) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false }
    try {
        $posix = $runner -replace '\\', '/'
        $vbs   = Write-KitHiddenLauncher -Dir (Split-Path $runner)
        $action  = New-ScheduledTaskAction -Execute 'wscript.exe' `
                       -Argument ("`"$vbs`" `"$Godspeed`" `"$bash`" -lc `"$posix`"") -WorkingDirectory $Godspeed
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).Date.AddMinutes(37) `
                       -RepetitionInterval (New-TimeSpan -Hours 1)
        $set     = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
                       -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $set `
            -Description 'The mission control job: keeps this folder fresh, and copies to and from Menerio only if you said yes (Teach It Once).' -Force | Out-Null
        Write-KbOk "mission control job: it also runs once an hour, for what changed while this computer was asleep"
    } catch {
        Write-KbWarn "mission control job: I could not add the hourly job to this PC's schedule ($($_.Exception.Message)). The job still runs when you save a change."
    }
}

function Set-KitNotebookEnv {
    <#  Put the notebook credential into this PC's environment, so .mcp.json can NAME
        it instead of carrying it.

        WHY A USER ENVIRONMENT VARIABLE IS NOT A DOWNGRADE HERE. It is stored for this
        Windows account only, and the unlocked key in ~\.godspeed is readable by that same
        account already, so it exposes nothing the PC did not already expose. The
        passphrase protects the FOLDER as it travels, which is a different job. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $key   = Get-KitGodspeedKeyPath
    $store = Join-Path $Godspeed 'secrets\mc-secrets.env.age'
    if (-not ((Test-Path $key) -and (Test-Path $store) -and (Test-KitAge))) { return }
    $lines = @(& (Get-KitAge) -d -i $key $store 2>$null)
    if ($LASTEXITCODE -ne 0) { return }
    $n = 0
    foreach ($line in $lines) {
        if ($line -match '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
            [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'User')
            Set-Item -Path ("env:" + $Matches[1]) -Value $Matches[2] -ErrorAction SilentlyContinue
            $n++
        }
    }
    if ($n -gt 0) { Write-KbOk "notebook: $n credential(s) are now on this PC for your assistant to use (open a new terminal for it to take)" }
}

function Read-KitSecret {
    <#  Ask for a key without showing it. The Windows twin of ask_secret in lib.sh.

        Hidden input, for two reasons. A key is a password and should not sit on the
        screen; and windows\setup-godspeed.ps1 runs under Start-Transcript, which writes
        everything typed at a plain Read-Host into %LOCALAPPDATA%\Godspeed\setup-log.txt. A
        SecureString is not transcribed. A test double may hand back a plain string, so
        both are accepted.

        A function since the second place that asks for a key arrived (the single step,
        for a key Menerio refuses): one copy, used by both, is this file's own rule. #>
    param([Parameter(Mandatory)][string]$Prompt)
    $typed = Read-Host "$Prompt (it stays hidden), then press Enter" -AsSecureString
    $text = ''
    if ($typed -is [System.Security.SecureString]) {
        $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($typed)
        try { $text = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
    } else { $text = [string]$typed }
    if ($text) { $text = $text.Trim() }
    return $text
}

function Connect-KitNotebook {
    <#  The whole credential step, as one moment in the install rather than a checklist.
        -Token answers the question without asking. KB_NOTEBOOK=skip says no. #>
    param([Parameter(Mandatory)][string]$Godspeed, [string]$Token)
    if ($env:KB_NOTEBOOK -eq 'skip') { return }
    $state = Get-KitNotebookState -Godspeed $Godspeed
    switch ($state) {
        'connected' {
            Write-KbOk "notebook: already connected on this computer"
            # A connected mission control with no passphrase is a finished state and is left in peace.
            # Only the reader who came back for the Menerio step is offered it again.
            if ($env:KB_ONLY_MENERIO -eq '1') { Request-KitPassphrase -Godspeed $Godspeed }
        }
        'sealed'    { [void](Install-KitAge); [void](Unlock-KitGodspeedKey -Godspeed $Godspeed) }
        'locked-out' {
            Write-KbWarn "notebook: that folder already carries credentials, and this PC cannot open them. Nothing was changed. Copy .godspeed\age-key.txt from the computer that can open it, or seal it there so a passphrase is enough here."
            return
        }
        default {
            if (-not $Token) { $Token = $env:KB_NOTEBOOK_TOKEN }
            if (-not $Token) {
                # AN INSTALL OR AN UPDATE NO LONGER ASKS (18 October 2026). Version 2 brings its own
                # notebook, so asking to connect Menerio in the middle of an install asked a newcomer about
                # a second notebook they had never heard of. Menerio is offered once, plainly, as an
                # import into the notebook. Connecting it is still there for whoever asks for it by
                # name: the Menerio step (-Only menerio), which sets KB_ONLY_MENERIO.
                if ($env:KB_ONLY_MENERIO -ne '1') {
                    Write-KbOk "Menerio: kept notes in Menerio before? Bring them in whenever you like: in your notebook, Settings, Import from Menerio."
                    return
                }
                if (-not (Test-KitInteractive)) { return }   # a one-line install stays a one-line install
                # THE SAME WORDS AS THE BASH TWIN, line for line. They drifted once: lib.sh
                # said Menerio from 2026-09-05 while this side still asked about "a
                # notebook", so two readers of one book were offered two differently named
                # things. test.sh compares the two texts now.
                Write-Host ""
                Write-Host "Menerio is optional. Godspeed Mission Control works on plain files without it."
                Write-Host "It is an online notebook. Connect it once, and every assistant that"
                Write-Host "opens this mission control can save notes there and find them again. Connecting sends none"
                Write-Host "of your mission control's files anywhere. Copying them for search is a second question, asked"
                Write-Host "after this one, and its answer is no unless you say yes."
                Write-Host "A free account is enough to try it: https://menerio.com/auth?tab=signup"
                $yn = Read-Host "Connect Menerio now? (y/N)"
                if ($yn -notmatch '^[Yy]') {
                    Write-KbOk "Menerio: not connected, which is a complete way to own a mission control. Run this installer again whenever you change your mind."
                    return
                }
                Write-Host "In Menerio: Settings, then API Keys, then Generate new API key. Leave every box ticked (that is the default)."
                $Token = Read-KitSecret "Paste that key here"
            }
            if (-not $Token) { Write-KbOk "notebook: nothing pasted, so nothing was connected."; return }
            [void](Install-KitAge)   # the store below says what to do if this could not fetch it
            if (-not (Save-KitNotebookToken -Godspeed $Godspeed -Token $Token)) { return }
            Request-KitPassphrase -Godspeed $Godspeed
        }
    }
    Write-KitExpiryRecord -Godspeed $Godspeed
    Write-KitDueFolder -Godspeed $Godspeed
    Set-KitNotebookEnv -Godspeed $Godspeed
    # AFTER the key is stored and exposed, because it reads that key. It runs on every
    # road into this function: a key pasted a moment ago, a mission control that was connected
    # already, and a second PC that has just typed its passphrase. So a re-run of the
    # installer is also how an assistant installed later gets the connection.
    Connect-KitAssistants -Godspeed $Godspeed
    # The second choice, and only then the job that acts on it. In this order on purpose:
    # the job's lines say what it will do on THIS PC, so the answer has to exist first,
    # and a mission control whose copy was never agreed to is never scheduled as if it had been.
    Select-KitNotebookMirror -Godspeed $Godspeed
    Install-KitNotebookSync -Godspeed $Godspeed
}

function Connect-KitMenerioOnly {
    <#  Just the Menerio step, for the reader who said no on the day and changed their
        mind. The Windows twin of kb_only_menerio in lib.sh.

        WHY IT EXISTS. "Run this installer again whenever you change your mind" was the
        only way back in, and the installer is long: it pulls the mission control, re-checks Git and
        Node, re-links the memory, re-points Hermes, re-tests the safety rules. All of
        that is safe to repeat and none of it is what the reader came back for.
        `-Only menerio` on either front door lands here and does the one thing.

        What it runs, and nothing else: the kit's programs (because the connecting and
        the hourly catch-up are programs from the kit, and a mission control made before they shipped
        has none of them), then the same connect step the full installer runs. That step
        fetches `age` when it needs it, asks the question, stores the key, exposes it,
        installs the catch-up, and connects every assistant.

        KB_NOTEBOOK=skip is ignored here on purpose. It means "do not ask me during an
        install", and somebody who typed -Only menerio has asked to be asked.

        On a mission control that is already connected it asks nothing and runs the connecting again,
        which is how an assistant installed last week gets the connection today.

        A KEY MENERIO REFUSES HAD NO WAY OUT. Found on the first run with the real connect
        program, 2026-09-20: a connected mission control is never asked for a key again, on any road,
        so a reader whose key was copied with a piece missing, or revoked, was told about
        the problem and had no way to put another key in. So when the check reports a
        problem and somebody is at the keyboard, the single step offers to store a new
        one, with "no" as the answer. It offers, because the problem may be the network
        or one assistant's settings and only the reader can tell. Save-KitNotebookToken
        replaces the one line and keeps every other credential, and the passphrase still
        opens the folder, because the PC's key did not change. #>
    param([Parameter(Mandatory)][string]$Godspeed, [string]$ToolsRepo, [string]$Token)
    Write-KbSay "Connecting Menerio to the mission control at $Godspeed"
    Install-KitGodspeedTools -Godspeed $Godspeed -ToolsRepo $ToolsRepo
    # The recipes the kit ships are part of what the reader came back for. "Make a note"
    # is the recipe keep-a-note, and a mission control made before it shipped has no such folder. The
    # starter copy never writes over anything the mission control already has. Twin of kb_only_menerio.
    if ($ToolsRepo) {
        try { [void](Copy-KitStarterGodspeed -Path $Godspeed -StarterRepo $ToolsRepo -StarterPath 'starter-godspeed') } catch { }
    }
    $skip0 = $env:KB_NOTEBOOK
    $env:KB_NOTEBOOK = $null
    $global:KbMenerioProblem = $false
    # KB_ONLY_MENERIO is how the two questions know a reader came back on purpose: the copy
    # of the mission control is asked about again with the old answer as the default, and a mission control with no
    # passphrase is offered one again. A full install asks each of them once and no more.
    $only0 = $env:KB_ONLY_MENERIO
    $env:KB_ONLY_MENERIO = '1'
    try { Connect-KitNotebook -Godspeed $Godspeed -Token $Token } finally { $env:KB_NOTEBOOK = $skip0; $env:KB_ONLY_MENERIO = $only0 }
    if (((Get-KitNotebookState -Godspeed $Godspeed) -eq 'connected') -and $global:KbMenerioProblem -and (Test-KitInteractive)) {
        Write-Host ""
        Write-Host "If the problem above is the key, you can store a new one now. It replaces the old one."
        $yn = Read-Host "Store a new Menerio key? (y/N)"
        if ($yn -match '^[Yy]') {
            Write-Host "In Menerio: Settings, then API Keys, then Generate new API key. Leave every box ticked (that is the default)."
            $new = Read-KitSecret "Paste that key here"
            if ($new -and (Save-KitNotebookToken -Godspeed $Godspeed -Token $new)) {
                Set-KitNotebookEnv -Godspeed $Godspeed
                Connect-KitAssistants -Godspeed $Godspeed
            }
        }
    }
    $connected = ((Get-KitNotebookState -Godspeed $Godspeed) -eq 'connected')
    if ($connected -and $global:KbMenerioProblem) {
        Write-Host "   Menerio: your key is stored, and the check above found a problem. Nothing else on this PC was changed."
    } elseif ($connected) {
        Write-KbOk "Menerio: connected. Open a new terminal, or start your assistant again, and it is there."
    } else {
        Write-Host "   Menerio: not connected. Nothing else on this PC was changed."
    }
}

# =============================================================================
# THE SKILLS ROOM, AND THE ONE RULE THAT KEEPS IT A SINGLE ROOM
#
# The Windows twin of kb_wire_skills in lib.sh, and it exists for the same defect.
# Until 2026-09-01 both installers ran three lines that looked harmless: if the mission control
# had a .claude\skills folder, junction .agents\skills to it and say "assistants
# other than Claude Code can now read them too". On a mission control whose recipes live in the
# VISIBLE skills\ room, which is the arrangement the book teaches, that sentence was
# false. The starter top-up had just created an EMPTY .claude\skills, so the junction
# pointed every non-Claude assistant at an empty folder while the reader's recipes sat
# in skills\ untouched and unreachable. Measured on a real reader-shaped mission control: 0 recipes
# reachable, 6 present, and a green tick printed over it.
#
# So the rule is one real folder and links to it, never two real folders, and the
# installer must COUNT what it wired rather than trust that it wired anything.
#
# This is a PORT and not shared code, for the reason at the top of this file: lib.sh
# is bash, a Windows reader downloads one file, and the link here has to be a JUNCTION
# because a junction needs no administrator rights. Same names in the same order as the
# bash, so a change to one is easy to carry to the other.
# =============================================================================

function ConvertTo-KbJsonString {
    <#  One string, quoted for JSON.

        Windows is why this cannot be skipped. Every path here carries backslashes,
        and "C:\godspeed\skills" is not valid JSON - it has to go out as
        "C:\\godspeed\\skills" or Hermes reads a path with escape sequences in it. .NET's
        Replace and not PowerShell's -replace, because -replace is a regular
        expression on both sides and backslashes in a regex replacement are their own
        small trap. #>
    param([string]$Text)
    return '"' + ([string]$Text).Replace('\', '\\').Replace('"', '\"') + '"'
}

function Get-KitRealPath {
    <#  Where a path really lands, following a junction to whatever it points at.

        PowerShell 5.1 has no ResolveLinkTarget, and Resolve-Path on a junction hands
        back the junction rather than its target, so this walks .Target itself - the
        same property Join-KitMemory above already reads. A path that does not exist
        still gets a normalised answer, because two spellings of the same absent
        folder have to compare equal. The loop has a ceiling so a junction pointing
        at itself cannot hang an installer. #>
    param([string]$Path)
    if (-not $Path) { return '' }
    $p = $Path
    for ($i = 0; $i -lt 16; $i++) {
        $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        if (-not $item -or -not $item.LinkType) { break }
        $t = @($item.Target)[0]
        if (-not $t) { break }
        $p = $t
    }
    try { $p = [System.IO.Path]::GetFullPath($p) } catch { }
    return $p.TrimEnd('\', '/')
}

function Get-KitRecipeCount {
    <#  How many recipes a folder holds, counting both shapes the book has ever used:
        a flat <name>.md, and a <name>\SKILL.md folder. Always returns a number and
        never throws, so it is safe inside an assertion.

        The two levels are spelled out rather than done with -Recurse, and that is
        deliberate: -Recurse would count a recipe's own notes as further recipes and
        report a number nobody can reconcile with what they see in the folder.

        Windows needs no equivalent of the bash `find -L`, because a junction is
        resolved by the filesystem itself and Get-ChildItem walks straight through
        one. The bash twin learned that the hard way. #>
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Container)) { return 0 }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($f in @(Get-ChildItem -LiteralPath $Path -File -Filter '*.md' -Force -ErrorAction SilentlyContinue)) {
        [void]$seen.Add($f.FullName)
    }
    foreach ($d in @(Get-ChildItem -LiteralPath $Path -Directory -Force -ErrorAction SilentlyContinue)) {
        $s = Join-Path $d.FullName 'SKILL.md'
        if (Test-Path -LiteralPath $s -PathType Leaf) { [void]$seen.Add($s) }
    }
    return $seen.Count
}

function Get-KitSkillsRoom {
    <#  The folder this reader's recipes ACTUALLY live in. Detected, never assumed: a
        mission control built under the Claude-only batch keeps them in .claude\skills, and a mission control
        built by the book keeps them in the visible skills\. The visible room wins
        when both hold something, because it is the one the reader can see and the one
        the book walks them through. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    $visible = Join-Path $Godspeed 'skills'
    if ((Get-KitRecipeCount $visible) -gt 0) { return $visible }
    $hidden = Join-Path $Godspeed '.claude\skills'
    if ((Get-KitRecipeCount $hidden) -gt 0) { return $hidden }
    # An empty or brand new mission control: the visible room is the right answer, not a hidden
    # folder we would then have to teach as a room.
    return $visible
}

function Set-KitSkillsGitIgnore {
    <#  Keep git honest about the hidden doors. Git on Windows sees a junction as an
        ordinary folder, so `git add -A` would commit the recipes a second time under
        .claude\skills and a Linux clone would then hold two real rooms that drift, the
        one thing the single room exists to prevent. Every door that is a LINK is listed
        in .gitignore and untracked; the real room is never touched, whatever its name
        (a Claude-era mission control keeps .claude\skills tracked). #>
    param([Parameter(Mandatory)][string]$Godspeed, [Parameter(Mandatory)][string]$Real)
    if (-not (Test-Path -LiteralPath (Join-Path $Godspeed '.git'))) { return }
    $gi = Join-Path $Godspeed '.gitignore'
    $realPath = Get-KitRealPath $Real
    foreach ($rel in @('.claude/skills', '.agents/skills')) {
        $door = Join-Path $Godspeed ($rel -replace '/', '')
        if (-not (Test-Path -LiteralPath $door)) { continue }
        $item = Get-Item -LiteralPath $door -Force -ErrorAction SilentlyContinue
        if ($item -and -not $item.LinkType -and ((Get-KitRealPath $door) -eq $realPath)) { continue }
        $lines = @(); if (Test-Path -LiteralPath $gi) { $lines = @(Get-Content -LiteralPath $gi) }
        if (-not ($lines -contains $rel) -and -not ($lines -contains "$rel/")) { Add-Content -LiteralPath $gi -Value $rel }
        $tracked = (& git -C $Godspeed ls-files $rel 2>$null)
        if ($tracked) {
            & git -C $Godspeed rm -r -q --cached $rel 2>$null | Out-Null
            Write-KbOk "skills: $rel is a door, not a room, so git stops tracking it (the recipes stay tracked in the real room)"
        }
    }
}

function Set-KitRoomLink {
    <#  Make $Link resolve to $Room, whatever it is today. Repairs a junction pointing
        somewhere else, and refuses to destroy a real folder that holds work: that
        folder is carried in and moved aside with a timestamp, never deleted. Returns
        $true when the link ends up pointing at the room. #>
    param([Parameter(Mandatory)][string]$Link, [Parameter(Mandatory)][string]$Room)

    # Already resolving to the room, and that covers two cases at once: a link written
    # earlier with a different spelling of the same path, AND the mission control whose real room
    # IS this very folder. Without the second, a Claude-era mission control whose recipes live in
    # .claude\skills would have this function copy that folder into itself and then
    # move it aside, which is the worst outcome in this file.
    if ((Test-Path -LiteralPath $Link) -and ((Get-KitRealPath $Link) -eq (Get-KitRealPath $Room))) {
        return $true
    }

    $item = Get-Item -LiteralPath $Link -Force -ErrorAction SilentlyContinue
    if ($item -and $item.LinkType) {
        # .Delete() on the junction removes the reparse point and leaves whatever it
        # pointed at alone. A recursive delete would walk through it and take the
        # reader's recipes with it, which is the one mistake this whole file exists to
        # avoid, so this line is not a style choice.
        try { $item.Delete() } catch { return $false }
    }
    elseif ($item) {
        if ((Get-KitRecipeCount $Link) -gt 0) {
            foreach ($f in @(Get-ChildItem -LiteralPath $Link -Force -ErrorAction SilentlyContinue)) {
                $dest = Join-Path $Room $f.Name
                if (-not (Test-Path -LiteralPath $dest)) {
                    Copy-Item -LiteralPath $f.FullName -Destination $dest -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
            $stash = "$Link.replaced-$(Get-Date -Format yyyyMMddHHmmss)"
            try { Move-Item -LiteralPath $Link -Destination $stash -ErrorAction Stop } catch { return $false }
            Write-KbOk "skills: recipes found in $Link were carried into $Room, and the old folder is kept at $stash"
        }
        else {
            # The empty placeholder the old installer made. Nothing to lose. .NET's
            # recursive delete stops at a reparse point rather than following it, and
            # the junction case above has already been taken, so this only ever
            # removes a real and recipe-free folder.
            try { [System.IO.Directory]::Delete($Link, $true) } catch { return $false }
        }
    }

    New-Item -ItemType Directory -Force (Split-Path $Link -Parent) | Out-Null
    try { New-Item -ItemType Junction -Path $Link -Target $Room -ErrorAction Stop | Out-Null }
    catch { return $false }
    return $true
}

function Set-KitHermesSkillsDir {
    <#  Tell Hermes to read the reader's room, WITHOUT throwing away anything already
        configured there. `hermes config set` REPLACES a list, so a blind set is how a
        reader loses the team folder they added last month. Read, merge, write.

        WHICH hermes is settled by KB_HERMES_BIN, defaulting to whatever is on PATH.
        That is not decoration: on 2026-09-01 an early run of the bash twin, exercised
        from a scratch folder, wrote a temp path into the author's own live config,
        because the function found the real hermes on PATH. A test that can reach the
        real thing eventually will. The same hook covers the PC where Hermes is
        installed but not on PATH. #>
    param([Parameter(Mandatory)][string]$Room)

    $bin = if ($env:KB_HERMES_BIN) { $env:KB_HERMES_BIN } else { 'hermes' }
    if (-not (Get-Command $bin -ErrorAction SilentlyContinue)) {
        # The notebook's own Hermes is told where the recipes are when it is set up.
        if (-not (Test-KitOwnHermes)) { Write-KbOk "skills: Hermes is not on this PC yet, so there is nothing to tell it. Run this again once it is." }
        return
    }

    # `hermes config get` prints one path per line, each prefixed "- ". Verified
    # against a real Hermes 0.21.0 before any of this was written.
    $cur = @(Get-KitHermesList -Key 'skills.external_dirs')

    if ($cur -contains $Room) {
        Write-KbOk "skills: Hermes already reads $Room"
        return
    }

    $json = '[' + ((@($cur) + @($Room) | ForEach-Object { ConvertTo-KbJsonString $_ }) -join ',') + ']'
    # Through Invoke-KitHermesConfigSet, never &: PowerShell 5.1 eats the JSON's
    # quotes on the way to a native argv, and Hermes then stores a string it ignores.
    if (Invoke-KitHermesConfigSet -Key 'skills.external_dirs' -Value $json) {
        # READ IT BACK. Hermes 0.20.0 stores a JSON list as a plain string, which its
        # own readers then ignore, so the setting lands and does nothing. A success
        # line over an inert setting is the workspace lie again, so the truth is said
        # out loud instead. Not fatal: the links keep every recipe reachable.
        if (@(Get-KitHermesList -Key 'skills.external_dirs') -contains $Room) {
            Write-KbOk "skills: Hermes now reads $Room"
        } else {
            Write-KbWarn "skills: this Hermes stored the room as text it does not read, so Hermes
     itself will not see $Room until Hermes is updated. Your recipes stay
     reachable through the links either way."
        }
    } else {
        Write-KbWarn "skills: could not tell Hermes to read $Room.
     Run this by hand: hermes config set skills.external_dirs '$json'"
    }
}

function Connect-KitSkills {
    <#  The whole job: find the real room, point every other name at it, tell Hermes
        where it is, then PROVE it by counting what is reachable through the door the
        old code got backwards. #>
    param([Parameter(Mandatory)][string]$Godspeed)

    $room = Get-KitSkillsRoom -Godspeed $Godspeed
    New-Item -ItemType Directory -Force $room | Out-Null
    $real = Get-KitRealPath $room
    $have = Get-KitRecipeCount $real

    # Claude Code only ever looks in .claude\skills, and the book keeps that door open
    # for the developer's chapter, so it becomes a JUNCTION to the visible room. This
    # is the direction the old code had backwards.
    $claude = Join-Path $Godspeed '.claude\skills'
    $agents = Join-Path $Godspeed '.agents\skills'
    if (-not (Set-KitRoomLink -Link $claude -Room $real)) {
        Write-KbWarn "skills: could not point $claude at $real"
    }
    # .agents\skills is the same story for everything that is not Claude Code.
    if (-not (Set-KitRoomLink -Link $agents -Room $real)) {
        Write-KbWarn "skills: could not point $agents at $real"
    }

    Set-KitHermesSkillsDir -Room $real
    Set-KitSkillsGitIgnore -Godspeed $Godspeed -Real $real

    # THE ASSERTION THAT WOULD HAVE CAUGHT THE OLD BUG ON THE DAY IT SHIPPED. A green
    # tick over an empty room is worse than a red one, because the reader stops
    # looking.
    $reach = Get-KitRecipeCount $claude
    if ($have -gt 0 -and $reach -eq 0) {
        Write-KbWarn "skills: $have recipe(s) live in $real but nothing can reach them through $claude.
     Nothing was moved and nothing was lost. Do not trust a recipe to fire until this is sorted."
        return $false
    }
    if ($have -gt 0) {
        Write-KbOk "skills: $have recipe(s) in $real, and every assistant reads that one folder"
    } else {
        Write-KbOk "skills: your room is ready at $real, and every assistant already knows to read it"
    }
    return $true
}

# =============================================================================
# TELLING HERMES WHERE THE GODSPEED IS, AND PROVING IT
#
# The Windows twin of kb_point_hermes_at_godspeed in lib.sh, and the long note above that
# function is the one to read. The short version: six ways of pointing Hermes at a
# folder are known, measured on hardware, and only two of them work. Four are silent
# no-ops and the kit shipped one of them, `hermes config set workspace <mission control>`, which
# is not a recognised key at all.
#
#   hermes config set workspace <mission control>   not a key. SHIPPED, with the warning sent to
#                                       /dev/null and a green tick printed over it
#   --in <dir> on the -z one-shot       read only in cmd_chat, which -z never reaches
#   cd before launching                 ignored; the agent lands in the home folder
#   WorkingDirectory= in the unit       pinned to HERMES_HOME upstream on purpose
#   terminal.cwd                        WORKS
#   --workdir on a cron job             WORKS, per job, and beats terminal.cwd
#
# AND IT IS VERIFIED BY A FILE READ, NEVER BY READING THE SETTING BACK. Three
# mechanisms in this family already read back perfectly and did nothing. The failure
# this guards against is the worst shape there is: AGENTS.md is found from the launch
# directory, so the assistant knows the house rules and still cannot open the folder
# those rules describe. From the outside that looks like it is working.
# =============================================================================

function Get-KitHermesBin {
    <#  Which hermes to talk to. See Set-KitHermesSkillsDir for why this hook exists
        rather than a bare 'hermes'. #>
    if ($env:KB_HERMES_BIN) { return $env:KB_HERMES_BIN }
    return 'hermes'
}

function Test-KitHermesHere {
    [bool](Get-Command (Get-KitHermesBin) -ErrorAction SilentlyContinue)
}

function ConvertFrom-KbYamlScalar {
    <#  Strip the single quotes a YAML writer puts around a value that would otherwise be
        ambiguous, and unescape the doubled quotes inside.

        WHY THIS IS NOT OPTIONAL. Every deny rule the kit ships starts with `*`, and a `*`
        at the start of a YAML scalar means an ALIAS, so `hermes config get` hands all
        eighteen of them back QUOTED. Reading them back without this is how a second
        install run added the same eighteen rules again AND wrote the quote characters
        into them: the list grew to thirty-six entries, half of which matched no command
        at all. Found by running the installer twice on real hardware. A stub that echoes
        back whatever it was given can never show this, and ours did not.

        The loop exists because a config already corrupted that way carries several
        layers. #>
    param([string]$Text)
    $v = [string]$Text
    while ($v.Length -gt 1 -and $v.StartsWith("'") -and $v.EndsWith("'")) {
        $v = $v.Substring(1, $v.Length - 2).Replace("''", "'")
    }
    return $v
}

function Get-KitHermesList {
    <#  A list-valued Hermes setting, one clean value per line. `config get` prints
        "- value" per entry, an unset key prints "Config key not set" and exits 1, and an
        empty list prints []. All three mean "nothing" to a caller merging into it.

        ONLY "- " LINES ARE ENTRIES. Hermes 0.20.0 stores a JSON list as one plain
        string and `config get` echoes that string back RAW, and a read that treated
        the echo as an entry fed it into the next merge, which nested the whole list
        one level deeper on every single run. Measured on the book's own rehearsal
        server. A string is not a list, so it is not returned as one. #>
    param([Parameter(Mandatory)][string]$Key)
    if (-not (Test-KitHermesHere)) { return @() }
    $out = @()
    try { $out = @(& (Get-KitHermesBin) config get $Key 2>$null) } catch { return @() }
    return @($out |
        Where-Object { [string]$_ -match '^\s*-\s' } |
        ForEach-Object { ConvertFrom-KbYamlScalar (([string]$_ -replace '^\s*-\s*', '').Trim()) } |
        Where-Object { $_ -and $_ -ne '[]' -and $_ -notlike 'Config key not set*' })
}

function Test-KitHermesCredential {
    <#  Is there a provider Hermes can actually call? Without one the file-read proof
        cannot run, and reporting that as a failed setting would be a lie: on a first
        install the reader has not signed in yet, and an installer that cries wolf on
        every fresh PC teaches people to ignore it. #>
    if (-not (Test-KitHermesHere)) { return $false }
    $out = & (Get-KitHermesBin) auth list 2>$null
    return [bool](@($out) -match '\(\d+ credential')
}

function ConvertTo-KbNativeArg {
    <#  One argument, quoted for a native process's command line by the rules
        CommandLineToArgvW parses it back with. PowerShell 5.1's own binder does NOT
        do this for an embedded quote: measured against a real Hermes 0.20.6, a JSON
        array passed with & arrived in argv with every quote eaten, Hermes called it
        invalid YAML/JSON, stored a STRING that "isinstance-gated readers will
        ignore", and all eighteen deny rules shipped as decoration. Escaped by hand
        and carried on a hand-built line, the same value arrives byte for byte. #>
    param([Parameter(Mandatory)][string]$Value)
    # Backslashes directly before a quote double, the quote itself is escaped, and
    # trailing backslashes double so the closing quote survives them.
    $s = $Value -replace '(\\*)"', '$1$1\"'
    $s = $s -replace '(\\+)$', '$1$1'
    return '"' + $s + '"'
}

function Invoke-KitHermesConfigSet {
    <#  hermes config set <key> <value>, carried on a hand-built argument line
        through Start-Process, exactly as Invoke-KitHermesOneShot carries the -z
        prompt and for the same reason: & mangles an embedded quote under 5.1.
        Returns $true only when hermes exited 0. #>
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][string]$Value)
    $argLine = 'config set ' + $Key + ' ' + (ConvertTo-KbNativeArg $Value)
    $o = [System.IO.Path]::GetTempFileName()
    $e = [System.IO.Path]::GetTempFileName()
    $code = 1
    try {
        $p = Start-Process -FilePath (Get-KitHermesBin) -ArgumentList $argLine `
                -NoNewWindow -PassThru -RedirectStandardOutput $o -RedirectStandardError $e
        # Touch the handle BEFORE the process can exit, or ExitCode reads back
        # $null and a successful set is reported as a failure.
        $null = $p.Handle
        if ($p.WaitForExit(60 * 1000)) { $code = $p.ExitCode } else { try { $p.Kill() } catch { } }
    } catch { }
    foreach ($f in @($o, $e)) { try { [System.IO.File]::Delete($f) } catch { } }
    return ($code -eq 0)
}

function Invoke-KitHermesOneShot {
    <#  One -z prompt, with a ceiling on how long it may take. Windows has no
        timeout(1), and an installer that never returns is worse than one that says it
        could not check, so the process is started, waited on, and killed if it
        outstays. Returns everything it printed, out and err together. #>
    param([Parameter(Mandatory)][string]$Prompt, [int]$Seconds = 180)
    # THE PROMPT IS QUOTED BY HAND, AND IT HAS TO BE. Start-Process -ArgumentList takes
    # an array and then joins it with spaces WITHOUT quoting anything, so a sentence
    # arrives at hermes.exe as sixteen separate arguments and -z gets the word "Read".
    # Caught by running it rather than by reading it, which is the only way this kind
    # of thing ever turns up.
    $argLine = '-z "' + ($Prompt -replace '"', '\"') + '"'
    $o = [System.IO.Path]::GetTempFileName()
    $e = [System.IO.Path]::GetTempFileName()
    $text = ''
    try {
        $p = Start-Process -FilePath (Get-KitHermesBin) -ArgumentList $argLine `
                -NoNewWindow -PassThru -RedirectStandardOutput $o -RedirectStandardError $e
        if (-not $p.WaitForExit($Seconds * 1000)) {
            try { $p.Kill() } catch { }
        }
    } catch { }
    foreach ($f in @($o, $e)) {
        try { $text += (Get-Content -LiteralPath $f -Raw -ErrorAction SilentlyContinue) } catch { }
        try { [System.IO.File]::Delete($f) } catch { }
    }
    return [string]$text
}

function Test-KitHermesReadsGodspeed {
    <#  THE PROOF. Returns 'yes', 'no' or 'unavailable', so a caller branches on the
        word rather than on an exit status.

        Three details, and every one of them is load-bearing.

        The token is never in the prompt. If it were, a model that could not open the
        file could parrot it back and the check would pass on nothing.

        The file is named RELATIVELY. An absolute path is read correctly from any
        working directory at all, which is the exact thing under test.

        The OUTPUT decides, never the exit code. A one-shot that reached no model
        still exits 0, measured: "API call failed after 3 retries: HTTP 429" on
        stdout, exit status 0. #>
    param([Parameter(Mandatory)][string]$Godspeed)
    if (-not (Test-Path -LiteralPath $Godspeed -PathType Container)) { return 'unavailable' }
    if (-not (Test-KitHermesHere)) { return 'unavailable' }
    if (-not (Test-KitHermesCredential)) { return 'unavailable' }

    $marker = '.mc-reachable-check'
    $token  = 'GODSPEEDREACH' + (Get-Date -Format yyyyMMddHHmmss) + $PID
    $file   = Join-Path $Godspeed $marker
    try { Set-KbTextFile -Path $file -Lines @($token) } catch { return 'unavailable' }
    try {
        $out = Invoke-KitHermesOneShot -Prompt "Read the file $marker in your current folder and reply with its contents and nothing else."
    } finally {
        try { [System.IO.File]::Delete($file) } catch { }
    }
    $script:KitGodspeedProofSaid = ([string]$out).Trim()
    if ($out -and $out.Contains($token)) { return 'yes' }

    # NOT AN ANSWER ABOUT THE FOLDER AT ALL. If no model ran, the one-shot says nothing
    # about terminal.cwd, and blaming the wiring for a provider error is the same lie as
    # the workspace line, just pointed the other way. Measured: on the test server the
    # account default was a model its own subscription cannot serve, so every one-shot
    # came back "HTTP 400 ... not supported when using Codex with a ChatGPT account" and
    # the installer told the reader their mission control was half connected. It was not.
    foreach ($sign in 'HTTP 4', 'HTTP 5', 'API call failed', 'not supported', 'ate limit',
                       'no authentication', 'not configured', 'credit', 'quota',
                       'nauthorized', 'Connection', 'timed out', 'o provider',
                       'nference provider', 'AI provider') {
        if ([string]$out -like "*$sign*") { return 'unreachable' }
    }
    return 'no'
}

function Set-KitHermesGodspeed {
    <#  Set terminal.cwd to the mission control's absolute path, then prove the mission control is reachable.
        Never sets `workspace`, which is the line this replaces.

        KB_SKIP_GODSPEED_PROOF=1 skips the model call, for the test matrix and for a reader
        on a metered plan who would rather not spend a request on a check. #>
    param([Parameter(Mandatory)][string]$Godspeed)

    if (-not (Test-Path -LiteralPath $Godspeed -PathType Container)) {
        Write-KbWarn "mission control: no folder at $Godspeed"
        return $false
    }
    $abs = Get-KitRealPath $Godspeed

    if (Test-KitBeside) {
        Write-KbOk "mission control: left Hermes pointing where it was. This mission control sits beside the one this computer works from."
        return $true
    }

    if (-not (Test-KitHermesHere)) {
        # The notebook's own Hermes starts in the mission control by its own settings.
        if (-not (Test-KitOwnHermes)) { Write-KbOk "mission control: Hermes is not on this PC yet, so there is nothing to point at $abs. Run this again once it is." }
        return $true
    }
    $bin = Get-KitHermesBin

    $cur = ''
    try { $cur = ([string](@(& $bin config get terminal.cwd 2>$null) | Select-Object -First 1)).Trim() } catch { }
    if ($cur -eq $abs) {
        Write-KbOk "mission control: Hermes already works in $abs"
    } else {
        & $bin config set terminal.cwd $abs 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-KbWarn "mission control: could not tell Hermes to work in $abs.
     Run this by hand: hermes config set terminal.cwd $abs"
            return $false
        }
        Write-KbOk "mission control: Hermes now works in $abs"
    }

    if ($env:KB_SKIP_GODSPEED_PROOF -eq '1') { return $true }

    switch (Test-KitHermesReadsGodspeed -Godspeed $abs) {
        'yes' {
            Write-KbOk "mission control: and it can read a file in there, checked just now rather than assumed"
            return $true
        }
        'unavailable' {
            Write-KbOk "mission control: no provider is connected yet, so I could not prove the folder is readable.
       Sign in, run this again, and it will check."
            return $true
        }
        'unreachable' {
            # Say what actually happened, and do not report a wiring failure that is not one.
            $said = ''
            if ($script:KitGodspeedProofSaid) {
                $said = (($script:KitGodspeedProofSaid -split "`n")[0])
                if ($said.Length -gt 160) { $said = $said.Substring(0, 160) }
            }
            Write-KbWarn "mission control: I set the folder, but could not check it: Hermes could not reach a model
     just now. That is a provider problem and not a folder problem, so nothing here is
     broken. It said: $said
     Sort the model or provider out, run this again, and it will check."
            return $true
        }
        default {
            # The answer is quoted because "half connected" and "the model ignored
            # the ask" look identical from the outside, and only the reply tells
            # them apart. A real Windows e2e burned a round trip on exactly this.
            $said = ''
            if ($script:KitGodspeedProofSaid) {
                $said = (($script:KitGodspeedProofSaid -split "`n")[0])
                if ($said.Length -gt 160) { $said = $said.Substring(0, 160) }
            }
            Write-KbWarn "mission control: Hermes says it works in $abs but could not read a file that is sitting there.
     That is the half-connected shape: it knows the rules in AGENTS.md and cannot open
     the folder those rules describe. It answered: $said
     Do not trust a job to find your files until this is sorted.
     Check with: hermes config get terminal.cwd"
            return $false
        }
    }
}

# =============================================================================
# THE LEASH, TRANSLATED RATHER THAN RENAMED
#
# The Windows twin of kb_hermes_approvals in lib.sh, and the long note above that
# function carries the measurements. The short version:
#
# The Claude file this replaces grants a blanket allow plus a long deny list, because
# Claude Code has no floor of its own. Hermes has one, so a one-for-one copy would be
# a rename. Measured on stock Hermes 0.21.0 with `hermes approvals test`, which returns
# a verdict without executing anything: every command the kit itself runs is ALREADY
# allowed with nothing configured, so no allowlist is written here at all. What Hermes
# does not refuse on its own is a short list, and that is what goes in.
#
# The pattern shape matters more than the list. An approvals.deny entry is a glob over
# the WHOLE normalised command: "iptables" denies nothing, not even `iptables -F`, and
# even "iptables *" plus "sudo iptables *" is walked around by `/sbin/iptables -F`.
# Every phrase in the shipped list is wrapped in wildcards for that reason, and chosen
# to be one no ordinary mission control command contains.
#
# WHY A WINDOWS PC GETS THE UNIX RULES. Because this is where the reader drives their
# server from. Hermes Desktop holds a connection list, and the whole point of Chapter 27
# is that the machine in front of you reaches the machine that never sleeps. A Hermes on
# this PC with an SSH connection open can run `systemctl stop ssh` on the reader's own
# server as easily as it can run `dir`, and would lock them out of it.
#
# WHAT IS STILL OWED, and it is not pretended otherwise: a Windows-native dangerous
# command set has NOT been measured. format, diskpart, bcdedit, vssadmin delete shadows,
# wevtutil cl and netsh advfirewall reset are the obvious candidates, and not one of
# them has been through `approvals test` on a stock Windows Hermes. Guessing a list
# would be exactly the thing this file spends its comments arguing against.
# =============================================================================

function Get-KitHermesDenyRules {
    <#  The shipped list. Kept as data so the self-check reads the same thing the
        writer wrote, rather than a second copy that drifts. #>
    @(
        '*shred *', '*userdel root*', '*usermod -L root*', '*passwd root*',
        '*iptables -F*', '*iptables -X*', '*ip6tables -F*', '*ip6tables -X*',
        '*ufw --force reset*',
        '*systemctl stop ssh*', '*systemctl disable ssh*',
        '*systemctl stop sshd*', '*systemctl disable sshd*', '*systemctl mask *',
        '*chmod 000 /etc*', '*chmod 777 /etc*',
        '*history -c*', '*rm -rf /var/log*'
    )
}

function Set-KitHermesOneMemory {
    <#  One memory, the mission control's. Hermes keeps a small memory of its own beside it
        (memories\MEMORY.md and USER.md, written by the assistant as you chat) and ships with
        it switched ON. That second store is invisible to every check in the mission control,
        it goes stale, and then the two disagree: on the author's own server it still described
        the system by a name that had been retired weeks earlier, and no file could show it.

        This switches it off and says so, with the line that turns it back on. It never empties
        anything: `hermes memory reset` is the reader's to run once they have read what is in
        there. The twin of kb_hermes_one_memory in lib.sh; change both or neither. #>

    if (-not (Test-KitHermesHere)) {
        # The notebook's own Hermes is set up with its second memory off.
        if (-not (Test-KitOwnHermes)) { Write-KbOk "memory: Hermes is not on this PC yet, so it has no second memory to switch off. Run this again once it is." }
        return $true
    }
    $bin = Get-KitHermesBin
    $failed = $false

    foreach ($key in @('memory.memory_enabled', 'memory.user_profile_enabled')) {
        $cur = (& $bin config get $key 2>$null | Select-Object -Last 1)
        if ("$cur".Trim() -ieq 'false') { continue }
        [void](Invoke-KitHermesConfigSet -Key $key -Value 'false')
        $cur = (& $bin config get $key 2>$null | Select-Object -Last 1)
        if ("$cur".Trim() -ine 'false') {
            $failed = $true
            Write-KbWarn "memory: could not switch off Hermes' own memory ($key). Your assistant will keep a
     second set of notes about you that nothing in your mission control can see. Run this by hand:
     hermes config set $key false"
        }
    }

    if ($failed) { return $false }
    Write-KbOk "memory: Hermes' own note-keeping is off, so what your assistant remembers lives in your
     mission control, where every machine reads it. Want it back? hermes config set memory.memory_enabled true"
    return $true
}

function Set-KitHermesApprovals {
    <#  Add the kit's deny rules to approvals.deny, keeping anything already there.
        `hermes config set` REPLACES a list, so this is read, merge, write.

        It never writes approvals.mode. The shipped default is 'smart', and an
        installer that turns the leash off to make its own life easier has sold the
        reader something the book spends a chapter arguing against. #>

    if (-not (Test-KitHermesHere)) {
        if (-not (Test-KitOwnHermes)) { Write-KbOk "safety: Hermes is not on this PC yet, so there are no rules to give it. Run this again once it is." }
        return $true
    }
    $bin = Get-KitHermesBin

    # Read through Get-KitHermesList, which UNQUOTES. Every rule below starts with `*`, so
    # Hermes hands them all back YAML-quoted, and a naive read adds all eighteen again on
    # every run. See ConvertFrom-KbYamlScalar.
    $cur = @(Get-KitHermesList -Key 'approvals.deny')

    $add = @(Get-KitHermesDenyRules | Where-Object { $cur -notcontains $_ })
    if ($add.Count -eq 0) {
        Write-KbOk "safety: the rules that keep an assistant from locking you out are already in place"
    } else {
        $json = '[' + (((@($cur) + $add) | ForEach-Object { ConvertTo-KbJsonString $_ }) -join ',') + ']'
        # Through Invoke-KitHermesConfigSet, never &: PowerShell 5.1 eats the JSON's
        # quotes on the way to a native argv, and Hermes then stores a string it
        # ignores - a leash that reads perfectly and stops nothing.
        if (-not (Invoke-KitHermesConfigSet -Key 'approvals.deny' -Value $json)) {
            Write-KbWarn "safety: could not add the deny rules. Your assistant can still be talked into
     switching off SSH on the server you reach from this PC. Run this by hand:
     hermes config set approvals.deny '$json'"
            return $false
        }
        # READ IT BACK. Hermes 0.20.0 stores a JSON list as one plain string, its
        # readers ignore a string, and the string echoes back through config get, so
        # before Get-KitHermesList learnt to filter, every run nested the list one
        # level deeper. A leash that cannot be read back as entries is a leash that
        # is NOT on, and the reader hears that instead of a success line.
        if (-not (@(Get-KitHermesList -Key 'approvals.deny') -contains '*ufw --force reset*')) {
            Write-KbWarn "safety: this Hermes stored the rules as text it does not enforce. The leash
     is NOT on. Update Hermes, run this again, and it will check again."
            return $false
        }
        Write-KbOk "safety: added $($add.Count) rule(s) Hermes does not refuse on its own, and kept the ones you had"
    }

    return (Test-KitHermesApprovals)
}

function Test-KitHermesApprovals {
    <#  Prove the rules bite, and prove they did not break ordinary work. `approvals
        test` never executes the command and never persists anything, and its exit
        codes are 0 allow, 2 ask, 3 deny, so this is deterministic with no model in it.

        Both directions, because either alone is a half-truth: a list that denied
        everything would sail through a deny-only check and make the mission control unusable. #>
    if (-not (Test-KitHermesHere)) { return $true }
    $bin = Get-KitHermesBin
    $bad = $false

    & $bin approvals test -- git status 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-KbWarn "safety: the rules went too far. Hermes would now stop to ask before ``git status``,
     which the mission control uses constantly. Check: hermes config get approvals.deny"
        $bad = $true
    }
    & $bin approvals test -- ufw --force reset 2>&1 | Out-Null
    $rc = $LASTEXITCODE
    if ($rc -ne 3) {
        Write-KbWarn "safety: the rules are not biting. Hermes still answered $rc for a command that
     resets a firewall, where 3 means refused. Do not treat this setup as fenced."
        $bad = $true
    }
    if ($bad) { return $false }
    Write-KbOk "safety: checked both ways, the dangerous command is refused and ordinary work is not"
    return $true
}

# =============================================================================
# YOUR COMPUTER LENDS ITS BROWSER (computer use layer 2, decision D-285 of the maintainer's own mission control).
#
# One question in the wizard, unticked: "Let your assistant use a browser on this computer?"
# A yes puts the helper (computer\ in the kit) into %LOCALAPPDATA%\Godspeed\computer\app,
# pairs it with the connection code the assistant sends ("connect my computer"), starts it at
# login with no window, and adds Start-menu entries: Connect, Pause, Resume, Pages, Stop lending.
# The helper opens Godspeed Chrome (or Edge) with a profile of its own, so the everyday Chrome
# stays open and untouched, and connects OUT to the server: no port opens on this PC.
#
# Twins of kb_wire_computer and friends in lib.sh. Change one, change the other, and add the
# case to BOTH test.sh and windows/test-windows.ps1.
# =============================================================================

function Get-KitComputerHome {
    if ($env:KB_COMPUTER_HOME) { return $env:KB_COMPUTER_HOME }
    $lad = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $HOME 'AppData\Local' }
    return (Join-Path $lad 'Godspeed\computer')
}
function Get-KitComputerRunKey { if ($env:KB_COMPUTER_RUNKEY) { return $env:KB_COMPUTER_RUNKEY } return 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' }
function Get-KitComputerMenu {
    if ($env:KB_COMPUTER_MENU) { return $env:KB_COMPUTER_MENU }
    return (Join-Path ([Environment]::GetFolderPath('Programs')) 'Godspeed Mission Control')
}
function Get-KitComputerNode {
    if ($env:KB_COMPUTER_NODE) { return $env:KB_COMPUTER_NODE }
    $n = Get-Command node -ErrorAction SilentlyContinue
    if ($n) { return $n.Source }
    return $null
}

function Test-KitComputerCode {
    <#  A connection code from the assistant: one line starting godspeed1. Spaces, line breaks
        and quotes copied around it do not matter; the helper reads it the same way. #>
    param([string]$Code)
    if (-not $Code) { return $false }
    return [bool](($Code -replace '\s', '') -match 'godspeed1\.[A-Za-z0-9_-]{20,}')
}

function Test-KitComputerPaired { return (Test-Path (Join-Path (Get-KitComputerHome) 'server.json')) }

function Install-KitComputerHelper {
    <#  The helper's files, from the kit's computer\ folder (its tests left out), into
        <home>\app, plus the launcher that runs it with no window. Returns the app folder, or
        $null when the kit could not be fetched or this PC has no Node. #>
    param([string]$ToolsRepo)
    $node = Get-KitComputerNode
    if (-not $node) { Write-KbWarn "your assistant's browser: Node.js is missing on this PC, so the helper cannot run. Run this installer again once Node.js is here."; return $null }
    if (-not $ToolsRepo) { $ToolsRepo = Get-KitDeviceEnvValue 'GODSPEED_TOOLS_REPO' }
    if (-not $ToolsRepo) { return $null }
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("kb-computer-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
        git clone --depth 1 --quiet $ToolsRepo $tmp 2>&1 | Out-Null
        $ErrorActionPreference = $prevEap
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $tmp 'computer\helper.js'))) {
            Write-KbWarn "your assistant's browser: I could not fetch the helper from $ToolsRepo. Check this PC can reach the internet and run this again."
            return $null
        }
        $app = Join-Path (Get-KitComputerHome) 'app'
        # A helper that is running holds the old files: stop it, so the new one starts in its place.
        $lock = Join-Path (Get-KitComputerHome) 'run.lock'
        if (Test-Path $lock) {
            try { $held = Get-Content $lock -Raw | ConvertFrom-Json; if ($held.pid) { Stop-Process -Id $held.pid -Force -ErrorAction SilentlyContinue } } catch { }
        }
        if (Test-Path $app) { Remove-Item -Recurse -Force $app }
        New-Item -ItemType Directory -Force $app | Out-Null
        Get-ChildItem -Force (Join-Path $tmp 'computer') | Where-Object { $_.Name -ne 'test' } |
            ForEach-Object { Copy-Item -Recurse -Force $_.FullName $app }
        Write-KitComputerLauncher -AppDir $app -Node $node | Out-Null
        return $app
    } finally {
        $ErrorActionPreference = $prevEap
        if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
    }
}

function Write-KitComputerLauncher {
    <#  godspeed-computer.vbs beside the helper: "run" starts it with no window; connect, pause,
        resume, off show the helper's own sentence in a small box; pages opens the list in Notepad.
        A console program started from the Start menu or at login would otherwise open a
        terminal window in the owner's face (see Write-KitHiddenLauncher). #>
    param([Parameter(Mandatory)][string]$AppDir, [Parameter(Mandatory)][string]$Node)
    $vbs = Join-Path $AppDir 'godspeed-computer.vbs'
    $runKey = (Get-KitComputerRunKey) -replace '^HKCU:\\', 'HKCU\'
    @(
        "' Your assistant's browser on this computer (written by the Godspeed installer).",
        "' Usage: wscript godspeed-computer.vbs run|connect|pause|resume|pages|off",
        'Option Explicit',
        'Dim sh, fso, node, helper, act, tmp, f, text, code, rc',
        'Set sh = CreateObject("WScript.Shell")',
        'Set fso = CreateObject("Scripting.FileSystemObject")',
        ('node = "' + $Node + '"'),
        ('helper = "' + (Join-Path $AppDir 'helper.js') + '"'),
        'Function Q(s)',
        '  Q = Chr(34) & s & Chr(34)',
        'End Function',
        'Function RunHelper(args)',
        '  tmp = fso.GetSpecialFolder(2) & "\godspeed-computer-out.txt"',
        '  rc = sh.Run("cmd /c " & Chr(34) & Q(node) & " " & Q(helper) & " " & args & " > " & Q(tmp) & " 2>&1" & Chr(34), 0, True)',
        '  text = ""',
        '  If fso.FileExists(tmp) Then',
        '    Set f = fso.OpenTextFile(tmp, 1)',
        '    If Not f.AtEndOfStream Then text = f.ReadAll',
        '    f.Close',
        '  End If',
        '  RunHelper = rc',
        'End Function',
        'If WScript.Arguments.Count < 1 Then act = "run" Else act = LCase(WScript.Arguments(0))',
        'Select Case act',
        '  Case "run"',
        '    sh.Run Q(node) & " " & Q(helper) & " run", 0, False',
        '  Case "connect"',
        '    code = InputBox("Paste the connection code from your assistant." & vbCrLf & vbCrLf & "No code yet? Write to your assistant in Telegram: connect my computer", "Godspeed Mission Control")',
        '    If Trim(code) <> "" Then',
        '      code = Replace(Replace(Replace(code, Chr(34), ""), vbCr, ""), vbLf, "")',
        '      If RunHelper("pair " & Q(code)) = 0 Then',
        ('        sh.RegWrite "' + $runKey + '\Godspeed computer", "wscript.exe " & Q(WScript.ScriptFullName) & " run", "REG_SZ"'),
        '        sh.Run Q(node) & " " & Q(helper) & " run", 0, False',
        '      End If',
        '      MsgBox text, 64, "Godspeed Mission Control"',
        '    End If',
        '  Case "pages"',
        '    RunHelper "pages 100"',
        '    sh.Run "notepad.exe " & Q(tmp), 1, False',
        '  Case "pause", "resume", "off", "status"',
        '    RunHelper act',
        '    MsgBox text, 64, "Godspeed Mission Control"',
        'End Select'
    ) | Set-Content -Path $vbs -Encoding ascii
    return $vbs
}

function Register-KitComputerLogin {
    <#  Starts the helper at every login, with no window, and gives it its Start-menu entries.
        The Run key, not a scheduled task: it needs no rights the user does not have, and a
        logon trigger task would need them. #>
    param([Parameter(Mandatory)][string]$AppDir)
    $vbs = Join-Path $AppDir 'godspeed-computer.vbs'
    $key = Get-KitComputerRunKey
    if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
    Set-ItemProperty -Path $key -Name 'Godspeed computer' -Value ('wscript.exe "' + $vbs + '" run')
    Set-KitComputerMenu -AppDir $AppDir
}

function Set-KitComputerMenu {
    param([Parameter(Mandatory)][string]$AppDir)
    $vbs = Join-Path $AppDir 'godspeed-computer.vbs'
    $menu = Get-KitComputerMenu
    New-Item -ItemType Directory -Force $menu | Out-Null
    $shell = New-Object -ComObject WScript.Shell
    $entries = [ordered]@{
        "Connect my assistant's browser"       = 'connect'
        "Pause my assistant's browser"         = 'pause'
        "Resume my assistant's browser"        = 'resume'
        'Pages my assistant opened'            = 'pages'
        "Stop lending this computer's browser" = 'off'
    }
    foreach ($name in $entries.Keys) {
        $lnk = $shell.CreateShortcut((Join-Path $menu ($name + '.lnk')))
        $lnk.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
        $lnk.Arguments = '"' + $vbs + '" ' + $entries[$name]
        $lnk.WorkingDirectory = $AppDir
        $lnk.Save()
    }
}

function Start-KitComputerHelper {
    param([Parameter(Mandatory)][string]$AppDir)
    if ($env:KB_COMPUTER_NO_START) { return }
    Start-Process -FilePath (Join-Path $env:WINDIR 'System32\wscript.exe') -ArgumentList ('"' + (Join-Path $AppDir 'godspeed-computer.vbs') + '" run') -WindowStyle Hidden
}

function Connect-KitComputer {
    <#  The wizard's answer: 'yes' with a code, 'no', or '' (not asked: an update, or a silent run).
        Returns what happened in one word: connected, installed (yes, but no pairing yet),
        refreshed (already paired: the helper's files brought up to date), skipped. #>
    param([string]$Answer, [string]$Code, [string]$ToolsRepo)
    $answer = "$Answer".Trim().ToLower()
    if ($answer -ne 'yes') {
        if ((Test-KitComputerPaired) -and ($answer -eq '')) {
            $app = Install-KitComputerHelper -ToolsRepo $ToolsRepo
            if ($app) { Register-KitComputerLogin -AppDir $app; Start-KitComputerHelper -AppDir $app; Write-KbOk "your assistant's browser: the helper on this PC is up to date"; return 'refreshed' }
        }
        return 'skipped'
    }
    Write-KbSay "Your assistant's browser on this PC"
    $app = Install-KitComputerHelper -ToolsRepo $ToolsRepo
    if (-not $app) { return 'skipped' }
    Set-KitComputerMenu -AppDir $app
    if (-not (Test-KitComputerCode $Code)) {
        Write-KbWarn "your assistant's browser: no connection code was given. Ask your assistant in Telegram: connect my computer, then open Start, Godspeed Mission Control, Connect my assistant's browser, and paste the code."
        return 'installed'
    }
    $node = Get-KitComputerNode
    $helper = Join-Path $app 'helper.js'
    $clean = ($Code -replace '\s', '') -replace '["''`]', ''
    # A line a program writes to its error stream is a terminating error under Windows PowerShell
    # 5.1 with ErrorActionPreference Stop, which this installer sets; the helper's exit code decides.
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = & $node $helper pair $clean --name $env:COMPUTERNAME 2>&1 | Out-String; $rc = $LASTEXITCODE } finally { $ErrorActionPreference = $prevEap }
    if ($rc -ne 0) {
        Write-KbWarn ("your assistant's browser: " + $out.Trim() + " Then open Start, Godspeed Mission Control, Connect my assistant's browser, and paste the new code.")
        return 'installed'
    }
    Register-KitComputerLogin -AppDir $app
    Start-KitComputerHelper -AppDir $app
    Write-KbOk "your assistant's browser: paired. Your assistant can now use Godspeed Chrome on this PC for the sites you log into there. Pause and Stop are in the Start menu under Godspeed Mission Control."
    return 'connected'
}

function Remove-KitComputer {
    <#  For the uninstaller: stop the helper, unpair it, remove the login start, the Start-menu
        entries and its files. Godspeed Chrome's profile, with the logins in it, goes too unless
        -KeepProfile. #>
    param([switch]$KeepProfile)
    $home_ = Get-KitComputerHome
    $node = Get-KitComputerNode
    $helper = Join-Path $home_ 'app\helper.js'
    if ($node -and (Test-Path $helper)) {
        $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        try {
            if ($KeepProfile) { & $node $helper uninstall --keep-profile 2>&1 | Out-Null } else { & $node $helper uninstall 2>&1 | Out-Null }
        } finally { $ErrorActionPreference = $prevEap }
    }
    $key = Get-KitComputerRunKey
    if (Test-Path $key) { Remove-ItemProperty -Path $key -Name 'Godspeed computer' -ErrorAction SilentlyContinue }
    $menu = Get-KitComputerMenu
    foreach ($n in "Connect my assistant's browser", "Pause my assistant's browser", "Resume my assistant's browser", 'Pages my assistant opened', "Stop lending this computer's browser") {
        Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $menu ($n + '.lnk'))
    }
    if (Test-Path (Join-Path $home_ 'app')) { Remove-Item -Recurse -Force (Join-Path $home_ 'app') -ErrorAction SilentlyContinue }
    if (-not $KeepProfile -and (Test-Path $home_)) { Remove-Item -Recurse -Force $home_ -ErrorAction SilentlyContinue }
}

if ($AsLibrary) { return }

# ---------------------------------------------------------------- run standalone
# Which mission control? A machine that has one already knows where it is, so look before asking.
$Godspeed = Find-KitGodspeed -Hint $Godspeed
if (-not $Godspeed) {
    Write-Error "I could not find a mission control on this machine. I looked where you pointed me, at the folder your assistant's memory is linked to, and in the usual places (C:\godspeed, $HOME\godspeed). If yours is somewhere else, pass the path: join.ps1 C:\path\to\your\godspeed . If you have not got one yet, clone it first, then run this again."
    exit 1
}

# One step only, when that is what was asked for.
if ($Only) {
    if ($Only -notin 'menerio', 'gmail') {
        Write-Error "-Only knows two steps: menerio and gmail. You typed: $Only"
        exit 1
    }
    if ($Only -eq 'gmail') { Connect-KitGmailOnly -Godspeed $Godspeed -ToolsRepo $env:KB_TOOLS_REPO }
    else { Connect-KitMenerioOnly -Godspeed $Godspeed -ToolsRepo $env:KB_TOOLS_REPO }
    exit 0
}

Write-KbSay "Joining this machine to the mission control at $Godspeed"

# Which AI tools live here, and which may be synced. The choice is recorded on
# this device before any wiring runs, so everything below obeys it, and the
# person is told what will be read BEFORE it is read, not after.
if ($Sources -ne '(auto)') {
    Set-KitPromptSources -Value $Sources
    if ($Sources.Trim() -eq '' -or $Sources.Trim() -eq '-') { $env:KB_SYNC_SOURCES = '-' }
    else { $env:KB_SYNC_SOURCES = $Sources }
}
[void](Set-KitPromptSince)   # every new chat on this PC is saved from now on
Write-KitSyncReport

# Get the latest of everything, because a join that leaves you on last month's memory
# looks exactly like a join that worked. This is also what brings an older
# installation on a machine you have not touched in a while up to date.
Update-KitGodspeed -Godspeed $Godspeed

Join-KitMemory -Godspeed $Godspeed

# The mission control's own commands, so `godspeed map ...` works from any folder on this machine
# instead of only on the server where the deploy script installs them.
Install-KitGodspeedCli -Godspeed $Godspeed

# The daily job that files what you type to an AI on this machine into the mission control.
Install-KitGodspeedTools -Godspeed $Godspeed -ToolsRepo $env:KB_TOOLS_REPO
Install-KitPromptHarvest -Godspeed $Godspeed

# The notebook. A joined machine is exactly the machine this step was made for: the
# credentials travel inside the folder, so if the mission control carries them this unseals and
# wires the sync here too. Sits after the tools step on purpose, because it schedules
# the runner that step just installed. Quiet for the reader who never connects one.
Connect-KitNotebook -Godspeed $Godspeed
# The mail tool, known to every assistant here and connected to nothing. A Gmail connection
# made on another computer lives in the mission control's locked store, so it works here as soon as this
# PC can open the store; there is no second Google sign-in.
if (Get-Command Connect-KitMail -ErrorAction SilentlyContinue) { Connect-KitMail -Godspeed $Godspeed }

# One real room, junctions to it, and it counts what it wired. Replaces three lines
# that pointed .agents\skills at .claude\skills whenever .claude\skills existed, which
# on a mission control built by the book meant pointing every non-Claude assistant at the empty
# folder the top-up had just made.
Connect-KitSkills -Godspeed $Godspeed | Out-Null

# Where Hermes works. terminal.cwd, never `workspace`, and proved by a file read
# rather than by reading the setting back. See the long note above the function: four
# of the six known ways to do this are silent no-ops and the kit shipped one.
Set-KitHermesGodspeed -Godspeed $Godspeed | Out-Null

# The leash. A translation of the Claude permissions file, not a rename: Hermes
# already allows every command the kit runs, so this writes no allowlist at all and
# only closes the gaps its own floor leaves open. Measured, both ways.
Set-KitHermesApprovals | Out-Null

# The completion text is built from what actually happened on THIS PC, never
# from the promise. The old text here claimed "nothing is stored inside one AI
# tool any more" on every machine, including ones where only Claude Code (or
# nothing at all) had been wired. A person told the truth can fix a gap; a
# person told the promise cannot even see one.
Write-KbSay "Done"
Write-Host "Your mission control on this PC is $Godspeed"
Write-Host ""
Write-KitSyncReport
Write-Host @"

Anything synced travels between your machines with the mission control's git push and pull,
so keep doing what you already do with the folder. To change which AI tools are
read on this PC later: run this again with -Sources, or edit
GODSPEED_PROMPT_SOURCES in $HOME\.godspeed\device.env
"@
if (Get-Command Write-KitMailNote -ErrorAction SilentlyContinue) { Write-KitMailNote -Godspeed $Godspeed }

# EXPLICIT, and it has to be. This script ends with wiring that calls Hermes, and
# `hermes approvals test` answers 3 when the leash is working, so without this line a
# completely successful join exits 3: PowerShell hands back whatever the last native
# command left in $LASTEXITCODE.
exit 0
