<#
.SYNOPSIS
    OSD365 Installer Orchestrator setup, part 2 of 5: Package storage.

.DESCRIPTION
    Creates the Azure Storage account where your packagers keep their
    packages, or repairs it if it already exists:

      1. A storage account, locked down:
         - Secure connections only (HTTPS, TLS 1.2 or later).
         - No anonymous access to anything in it.
         - Account keys turned off, so there is no master key that could be
           copied or leaked; people reach the contents by signing in with
           a role on the account.

      2. Two containers, with fixed names the app looks for:
         - osd365io-private-repository   Every package, one folder each.
         - osd365io-public-repository    Large installers, encrypted, that
                                         devices download during an install.

      3. Protection against mistakes:
         - Versioning: earlier copies of every file are kept, so saving over
           a package does not lose the previous one.
         - Soft delete: deleted files and containers can be recovered for
           30 days (change with -RetentionDays). This is a safety net, not a
           backup.
         - How long earlier copies are kept (decisions #149, #150): a
           lifecycle rule on the account moves earlier copies of package
           files to cheaper storage after 30 days and deletes each 10 years
           after it was first saved (change with -CheaperAfterDays and
           -KeepYears). Current files are never touched. Your other rules
           are kept.

      4. Access for the packagers group: Storage Blob Data Contributor
         (read, write and delete) on the two containers only, never on the
         rest of the account. Anyone else holding that role directly on a
         container is listed, and you can remove them.

    Nothing changes until you have seen the plan and typed Y. Run with
    -WhatIf to see the plan only. Safe to run again: it finds the account it
    set up before and puts any changed setting back, never weakening a
    stronger setting you chose yourself.

.PARAMETER StorageAccountName
    Name for the storage account: 3 to 24 lower-case letters and numbers,
    unique in all of Azure. Default: the account set up before, or a new
    name starting with osd365io.

.PARAMETER ResourceGroup
    Resource group to create the account in (created if it does not exist).
    Default: osd365io. A resource group used only for this product is
    easiest to remove later.

.PARAMETER Location
    Azure region, ideally the one closest to your packagers.
    Default: the resource group's region, or australiaeast.

.PARAMETER Redundancy
    Standard_LRS (three copies in one data centre, the default),
    Standard_ZRS (across zones in the region) or Standard_GRS (also copied
    to a second region).

.PARAMETER RetentionDays
    Days that deleted files and containers can be recovered. Default: 30,
    or what the account already has if that is longer.

.PARAMETER KeepYears
    Years an earlier copy of a package file is kept, counted from when that
    copy was first saved. Default: 10, or what the rule already has if that
    is longer. Given, it is set exactly: this is how to change it.

.PARAMETER CheaperAfterDays
    Days after which earlier copies move to the cheaper Cool tier; 0 never
    moves them. Default: 30.

.PARAMETER PackagersGroupId
    Object ID of the packagers group. Default: the group part 1 set up.

.PARAMETER Subscription
    Subscription to use. Default: the one Azure Cloud Shell is using.

.PARAMETER Yes
    Make the changes without asking, accepting every suggested name.

.EXAMPLE
    ./2-Storage.ps1 -Location australiaeast

.NOTES
    Run by:  Owner of the subscription, or of the resource group.
    Runs in: Azure Cloud Shell (PowerShell). Nothing to install.
    Report:  Every run saves a run report (HTML) in ~/osd365io-setup-reports.
    Product: OSD365 Installer Orchestrator. Setup pack, part 2.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidatePattern('^[a-z0-9]{3,24}$')] [string] $StorageAccountName,
    [string] $ResourceGroup = 'osd365io',
    [string] $Location,
    [ValidateSet('Standard_LRS', 'Standard_ZRS', 'Standard_GRS')] [string] $Redundancy = 'Standard_LRS',
    [ValidateRange(1, 365)] [int] $RetentionDays = 30,
    [ValidateRange(1, 100)] [int] $KeepYears = 10,
    [ValidateRange(0, 3650)] [int] $CheaperAfterDays = 30,
    [string] $PackagersGroupId,
    [string] $Subscription,
    [switch] $Yes
)

#region Shared helpers: the same in every script of the pack ---------------------
#
# Everything from this line to the end of this region is identical in
# all five scripts (a test in the product checks it), so each script can be
# uploaded and run on its own.

$ErrorActionPreference = 'Stop'

# Every Azure resource this pack makes carries this tag, with the part's name
# as its value (storage, foundry, signing). A tag alone is never trusted: a
# resource is only treated as this pack's when the packagers group also holds
# its role on it, which only an Owner could have arranged.
$PackTag = 'osd365io-part'

# The hidden tag on the app registration made by part 1.
$AppTag = 'osd365io-sign-in'

#region Output: the live checklist and the run report ----------------------------

$script:Run = [ordered]@{
    Title = ''; Part = ''; Started = Get-Date; Steps = [System.Collections.Generic.List[object]]::new()
    Plan = @(); Summary = [ordered]@{}; Next = @(); Outcome = 'Not finished'
}
$script:Current = $null
$Esc = [char]27
function Paint([string] $Code, [string] $Text) { "$Esc[$($Code)m$Text$Esc[0m" }

function Start-Run([string] $Title, [string] $Part) {
    $script:Run.Title = $Title; $script:Run.Part = $Part
    Write-Host ''
    Write-Host ('  ' + (Paint '38;5;215' 'OSD365') + (Paint '90' ' Installer Orchestrator  |  setup'))
    Write-Host ('  ' + (Paint '1' $Title))
    Write-Host ('  ' + (Paint '90' ('-' * 64)))
}

# A step of the run: its line shows working, then done, warning or failed.
function Start-Step([string] $Text) {
    if ($script:Current) { Complete-Step }
    $script:Current = [ordered]@{ Text = $Text; Status = 'working'; Notes = [System.Collections.Generic.List[string]]::new(); Started = Get-Date; Seconds = 0 }
    $script:Run.Steps.Add($script:Current)
    Write-Host ''
    Write-Host ('  ' + (Paint '36' '>') + ' ' + (Paint '1' $Text))
}
function Complete-Step([ValidateSet('done', 'warning', 'failed', 'skipped')] [string] $Status = 'done') {
    if (-not $script:Current) { return }
    if ($script:Current.Status -eq 'working' -or $Status -ne 'done') { $script:Current.Status = $Status }
    $script:Current.Seconds = [math]::Round(((Get-Date) - $script:Current.Started).TotalSeconds)
    $script:Current = $null
}
function Write-Done([string] $Text) { Write-Host ('    ' + (Paint '32' 'ok') + "  $Text"); if ($script:Current) { $script:Current.Notes.Add("ok|$Text") } }
function Write-Note([string] $Text) { Write-Host ('        ' + (Paint '90' $Text)); if ($script:Current) { $script:Current.Notes.Add("note|$Text") } }
function Write-Warn([string] $Text) {
    Write-Host ('    ' + (Paint '33' '!!') + "  $Text")
    if ($script:Current) { $script:Current.Notes.Add("warn|$Text"); if ($script:Current.Status -eq 'working') { $script:Current.Status = 'warning' } }
}
function Write-Title([string] $Text) { Write-Host ''; Write-Host ('  ' + (Paint '1' $Text)); Write-Host ('  ' + (Paint '90' ('-' * $Text.Length))) }

# The closing box, and the run report saved next to the script's output.
function Complete-Run([string] $Outcome, [System.Collections.IDictionary] $Summary, [string[]] $Next) {
    Complete-Step
    $script:Run.Outcome = $Outcome
    if ($Summary) { $script:Run.Summary = $Summary }
    if ($Next) { $script:Run.Next = $Next }
    $colour = switch -Wildcard ($Outcome) { 'Done*' { '32' } 'Nothing*' { '90' } 'Stopped*' { '90' } default { '33' } }
    Write-Host ''
    Write-Host ('  ' + (Paint $colour ('== ' + $Outcome + ' ' + ('=' * [math]::Max(4, 60 - $Outcome.Length)))))
    foreach ($k in $script:Run.Summary.Keys) { Write-Host ('    ' + $k.PadRight(24) + $script:Run.Summary[$k]) }
    foreach ($n in $script:Run.Next) { Write-Host ('    ' + (Paint '38;5;215' 'Next') + "  $n") }
    $path = Save-RunReport
    if ($path) { Write-Host ''; Write-Host ('    ' + (Paint '90' "Run report: $path")) }
    Write-Host ''
}

function Save-RunReport {
    try {
        $dir = Join-Path $HOME 'osd365io-setup-reports'
        New-Item -ItemType Directory -Force -Path $dir -WhatIf:$false | Out-Null
        # A short random part keeps two runs started in the same second apart.
        $file = Join-Path $dir ("{0}-{1:yyyyMMdd-HHmmss}-{2}.html" -f $script:Run.Part, $script:Run.Started, [guid]::NewGuid().ToString('N').Substring(0, 6))
        $h = { param($t) [System.Net.WebUtility]::HtmlEncode([string]$t) }
        $steps = foreach ($s in $script:Run.Steps) {
            $notes = foreach ($n in $s.Notes) {
                $kind, $text = $n -split '\|', 2
                "<li class='$kind'>$(& $h $text)</li>"
            }
            "<div class='step $($s.Status)'><div class='sh'><i></i><b>$(& $h $s.Text)</b><span>$($s.Status) &middot; $($s.Seconds) s</span></div><ul>$($notes -join '')</ul></div>"
        }
        $plan = foreach ($p in $script:Run.Plan) { "<tr><td>$(& $h $p.Action)</td><td>$(& $h $p.Item)</td><td>$(& $h $p.Detail)</td></tr>" }
        $sum = foreach ($k in $script:Run.Summary.Keys) { "<tr><td>$(& $h $k)</td><td>$(& $h $script:Run.Summary[$k])</td></tr>" }
        $next = foreach ($n in $script:Run.Next) { "<li>$(& $h $n)</li>" }
        $html = @"
<!DOCTYPE html><html lang="en-NZ"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>OSD365 Installer Orchestrator: $(& $h $script:Run.Title)</title><style>
:root{--g0:#08090c;--g1:#0e1015;--g2:#151821;--line:rgba(255,255,255,.08);--ink:#f4f1ea;--ink2:rgba(244,241,234,.72);--ink3:rgba(244,241,234,.48);--key:#f5b764;--ok:#6fd6a0;--warn:#f2c14e;--bad:#ff7a7a}
*{box-sizing:border-box}body{margin:0;background:var(--g0);color:var(--ink);font:15px/1.55 "Segoe UI Variable Text","Segoe UI",system-ui,sans-serif;padding:40px clamp(20px,4vw,64px)}
.brand{font:400 26px Georgia,serif}.brand em{color:var(--key)}.brand span{font:600 12px "Segoe UI";letter-spacing:.14em;text-transform:uppercase;color:var(--key);margin-left:12px}
h1{font:400 clamp(28px,3vw,42px)/1.15 Georgia,serif;margin:22px 0 6px}.meta{color:var(--ink3);font-size:13.5px}
.out{display:inline-block;margin-top:16px;padding:6px 14px;border-radius:999px;border:1px solid var(--line);font-weight:600}
h2{font:400 24px Georgia,serif;margin:34px 0 12px}table{width:100%;border-collapse:collapse;font-size:14px}td{padding:9px 12px;border-bottom:1px solid var(--line);color:var(--ink2);vertical-align:top}td:first-child{color:var(--ink);white-space:nowrap;width:1%}
.step{background:var(--g1);border:1px solid var(--line);border-radius:14px;padding:14px 18px;margin-bottom:10px}.sh{display:flex;align-items:center;gap:12px}.sh span{margin-left:auto;color:var(--ink3);font-size:12.5px}
.sh i{width:12px;height:12px;border-radius:50%;background:var(--ok);flex:none}.warning .sh i{background:var(--warn)}.failed .sh i{background:var(--bad)}.skipped .sh i,.working .sh i{background:var(--ink3)}
ul{margin:8px 0 0;padding-left:24px;color:var(--ink2);font-size:14px}li.warn{color:var(--warn)}li.note{color:var(--ink3)}
</style></head><body>
<div class="brand">OSD<em>365</em><span>Installer Orchestrator</span></div>
<h1>$(& $h $script:Run.Title)</h1>
<div class="meta">Started $($script:Run.Started.ToString('d MMMM yyyy, h:mm tt')) &middot; run by $(& $h $script:Target.User) &middot; $(& $h $script:Target.Where)</div>
<div class="out">$(& $h $script:Run.Outcome)</div>
$(if ($sum) { "<h2>Result</h2><table>$($sum -join '')</table>" })
$(if ($next) { "<h2>Next</h2><ul>$($next -join '')</ul>" })
$(if ($plan) { "<h2>The plan</h2><table>$($plan -join '')</table>" })
<h2>Every step</h2>$($steps -join '')
<p class="meta">This report contains names, IDs and addresses, and no passwords, keys or tokens. It was written by the setup script and can be sent to OSD365 support.</p>
</body></html>
"@
        Set-Content -LiteralPath $file -Value $html -Encoding utf8 -WhatIf:$false
        $file
    } catch {
        # Never silent: the report is the record of what happened (review
        # 2bd64c0, setup finding 28).
        Write-Host ('    ' + (Paint '33' '!!') + "  The run report could not be saved: $($_.Exception.Message) Copy this window's text if you need a record.")
        $null
    }
}

#endregion
#region Azure and Microsoft Graph ---------------------------------------------------

# Runs one Azure CLI command and returns its output as objects. A failure stops
# the script with Azure's own message.
function Invoke-Az {
    $out = & az @args --only-show-errors --output json 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Azure refused 'az $($args[0..2] -join ' ')': $(($out | Out-String).Trim())"
    }
    $text = ($out | Where-Object { $_ -is [string] }) -join "`n"
    if ($text.Trim()) { $text | ConvertFrom-Json } else { $null }
}

# Looks before acting: returns nothing when the thing does not exist, and stops
# on any other failure (no permission, throttling, a lost sign-in), so a failed
# look is never mistaken for "not there".
function Find-Az {
    try { Invoke-Az @args }
    catch {
        if ($_.Exception.Message -match 'ResourceNotFound|ResourceGroupNotFound|NotFound|was not found|could not be found|does not exist|ContainerNotFound') { return $null }
        throw
    }
}

# The subscription and tenant to work in: the one named, or the one Azure Cloud
# Shell is using. Every command names this subscription explicitly.
function Get-Target([string] $Subscription) {
    $a = if ($Subscription) { Invoke-Az account show --subscription $Subscription } else { Invoke-Az account show }
    $script:Target = [pscustomobject]@{ Sub = $a.id; SubName = $a.name; Tenant = $a.tenantId; User = $a.user.name; Where = "subscription $($a.name)" }
    $script:Target
}

# Access tokens, fetched again shortly before they expire, so a long run never
# fails half way with an expired sign-in.
$script:Tokens = @{}
function Get-Token([string] $Resource) {
    $t = $script:Tokens[$Resource]
    if (-not $t -or $t.Expires -lt (Get-Date).AddMinutes(5)) {
        $a = @('account', 'get-access-token', '--subscription', $Target.Sub)
        if ($Resource -eq 'graph') { $a += @('--resource-type', 'ms-graph') }
        $r = Invoke-Az @a
        $t = @{ Value = $r.accessToken; Expires = [datetime]$r.expiresOn }
        $script:Tokens[$Resource] = $t
    }
    $t.Value
}

# Azure Resource Manager, called directly where the Azure CLI falls short.
function Invoke-Arm([string] $Method, [string] $Path, $Body) {
    $p = @{ Method = $Method; Uri = "https://management.azure.com$Path"; Headers = @{ Authorization = "Bearer $(Get-Token 'arm')" } }
    if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 10); $p.ContentType = 'application/json' }
    Invoke-RestMethod @p
}

# Reads from Microsoft Graph (parts 2 to 5 only read), following every page of
# a long answer so nothing is missed in a large organisation.
function Invoke-GraphRead([string] $Path) {
    $uri = "https://graph.microsoft.com/v1.0$Path"
    $all = [System.Collections.Generic.List[object]]::new(); $single = $null
    while ($uri) {
        $r = Invoke-RestMethod -Uri $uri -Headers @{ Authorization = "Bearer $(Get-Token 'graph')" }
        if ($r.PSObject.Properties['value']) { $r.value | ForEach-Object { $all.Add($_) }; $uri = $r.'@odata.nextLink' }
        else { $single = $r; $uri = $null }
    }
    if ($single) { $single } else { $all.ToArray() }
}

# Text placed inside a Graph filter: quotes doubled, then made safe for a web address.
function ConvertTo-FilterText([string] $Text) { [uri]::EscapeDataString($Text.Replace("'", "''")) }

# The app registration made by part 1. Two with the same tag are refused.
function Find-OurApp {
    $apps = @(Invoke-GraphRead "/applications?`$filter=tags/any(t:t eq '$AppTag')&`$select=id,appId,displayName")
    if ($apps.Count -gt 1) { throw "$($apps.Count) app registrations carry the OSD365 tag ($($apps.displayName -join ', ')). Remove the tag from all but the real one, then run again." }
    $apps | Select-Object -First 1
}

# The packagers group: the object ID given, or the one group part 1 assigned to
# the app registration (the only group allowed to sign in).
function Find-PackagersGroup([string] $GroupId) {
    if ($GroupId) { return Invoke-GraphRead "/groups/$GroupId`?`$select=id,displayName" }
    $app = Find-OurApp
    if (-not $app) { throw 'The app registration from part 1 was not found. Run 1-Organisation.ps1 first, or pass -PackagersGroupId.' }
    $sp = @(Invoke-GraphRead "/servicePrincipals?`$filter=appId eq '$($app.appId)'&`$select=id,appRoleAssignmentRequired")[0]
    $groups = @(Invoke-GraphRead "/servicePrincipals/$($sp.id)/appRoleAssignedTo" | Where-Object principalType -eq 'Group')
    if ($groups.Count -ne 1) { throw "Expected one group assigned to '$($app.displayName)', found $($groups.Count). Run 1-Organisation.ps1 again, or pass -PackagersGroupId." }
    Invoke-GraphRead "/groups/$($groups[0].principalId)?`$select=id,displayName"
}

# The role assignments on one resource for one role.
function Get-RoleHolders([string] $Scope, [string] $RoleId) {
    @((Invoke-Arm GET "$Scope/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&`$filter=atScope()").value |
            Where-Object { $_.properties.roleDefinitionId -like "*/$RoleId" -and $_.properties.scope -eq $Scope })
}

# Gives the packagers group a built-in role on one resource this pack made, once.
# Anyone else holding the same role directly on it is listed, and can be removed,
# so changing the packagers group never leaves the old one with access.
function Grant-Role([string] $RoleId, [string] $RoleName, [string] $Scope, $Group) {
    $holders = Get-RoleHolders $Scope $RoleId
    if (-not ($holders | Where-Object { $_.properties.principalId -eq $Group.id })) {
        $body = @{ properties = @{ roleDefinitionId = "/subscriptions/$($Target.Sub)/providers/Microsoft.Authorization/roleDefinitions/$RoleId"; principalId = $Group.id; principalType = 'Group' } }
        Invoke-Arm PUT "$Scope/providers/Microsoft.Authorization/roleAssignments/$([guid]::NewGuid())?api-version=2022-04-01" $body | Out-Null
    }
    Write-Done "$($Group.displayName) has $RoleName"
    foreach ($o in $holders | Where-Object { $_.properties.principalId -ne $Group.id }) {
        $who = try { (Invoke-GraphRead "/directoryObjects/$($o.properties.principalId)?`$select=displayName").displayName } catch { $o.properties.principalId }
        Write-Warn "Also has $RoleName here: $who ($($o.properties.principalType))."
        if (-not $Yes -and (Read-Answer "    Remove $who's access? Type Y to remove, or press Enter to keep it")) {
            Invoke-Arm DELETE "$($o.id)?api-version=2022-04-01" | Out-Null
            Write-Done "Removed $who's access"
        }
    }
}

# Adds this pack's tags to a resource, keeping any tags already there. Nothing
# is sent when they are already present: on some resources (Foundry, for one)
# any change starts a slow update.
function Add-PackTag([string] $ResourceId, [string[]] $Tags) {
    $now = (Invoke-Az resource show --ids $ResourceId --subscription $Target.Sub).tags
    $missing = @($Tags | Where-Object { $k, $v = $_ -split '=', 2; -not $now -or $now.$k -ne $v })
    if ($missing) { Invoke-Az tag update --resource-id $ResourceId --operation Merge --tags @missing --subscription $Target.Sub | Out-Null }
}

# Lets the subscription use a resource provider, only if it cannot already
# (registering needs rights over the whole subscription).
function Use-Provider([string] $Namespace) {
    $state = (Invoke-Az provider show --namespace $Namespace --subscription $Target.Sub).registrationState
    if ($state -ne 'Registered') {
        Invoke-Az provider register --namespace $Namespace --wait --subscription $Target.Sub | Out-Null
        Write-Done "This subscription can now use $Namespace"
    }
}

# A resource group, created if it does not exist yet.
function Use-ResourceGroup([string] $Name, [string] $Location) {
    if (-not (Invoke-Az group exists --name $Name --subscription $Target.Sub)) {
        Invoke-Az group create --name $Name --location $Location --subscription $Target.Sub | Out-Null
        Write-Done "Resource group created: $Name"
    } else { Write-Done "Resource group used: $Name" }
}

#endregion
#region Questions -------------------------------------------------------------------

# Yes only for Y or yes, so an answer such as "yes, but later" is not taken as yes.
function Read-Answer([string] $Prompt) { (Read-Host $Prompt).Trim() -match '^(y|yes)$' }

# Asks for the name of something about to be created, with a suggestion that
# Enter accepts. With -Yes the suggestion is used without asking.
function Read-Name([string] $Prompt, [string] $Suggested, [string] $Pattern, [string] $Rule) {
    if ($Yes) { return $Suggested }
    while ($true) {
        $answer = (Read-Host "    $Prompt [$Suggested]").Trim()
        if (-not $answer) { return $Suggested }
        if ($answer -match $Pattern) { return $answer }
        Write-Warn $Rule
    }
}

# Shows the plan, then stops for -WhatIf or waits for Y.
function Confirm-Plan([object[]] $Plan) {
    $script:Run.Plan = $Plan
    Write-Title 'The plan'
    # Each line in full, wrapped to the window: nothing is cut off before you
    # approve it (review 2bd64c0, setup finding 20).
    $width = [math]::Max(60, $Host.UI.RawUI.WindowSize.Width - 4)
    $pad = [math]::Max(6, ($Plan | ForEach-Object { "$($_.Action)".Length } | Measure-Object -Maximum).Maximum) + 2
    $itemPad = [math]::Max(4, ($Plan | ForEach-Object { "$($_.Item)".Length } | Measure-Object -Maximum).Maximum) + 2
    foreach ($p in $Plan) {
        $room = [math]::Max(20, $width - 4 - $pad - $itemPad)
        $words = "$($p.Detail)" -split ' '; $lines = @(); $line = ''
        foreach ($w in $words) {
            if ($line -and ($line.Length + 1 + $w.Length) -gt $room) { $lines += $line; $line = $w } else { $line = if ($line) { "$line $w" } else { $w } }
        }
        $lines += $line
        Write-Host ("    " + "$($p.Action)".PadRight($pad) + "$($p.Item)".PadRight($itemPad) + $lines[0])
        foreach ($l in $lines | Select-Object -Skip 1) { Write-Host ("    " + ''.PadRight($pad + $itemPad) + $l) }
    }
    Write-Host ''
    if ($WhatIfPreference) { Complete-Run 'Nothing changed (-WhatIf)'; return $false }
    if (-not $Yes -and -not (Read-Answer '  Type Y to make these changes')) { Complete-Run 'Stopped: nothing changed'; return $false }
    $true
}

# An existing resource found by tag that the packagers group has no access to
# yet: a tag can be added by anyone allowed to tag, so it is only adopted when
# the administrator types its name.
function Confirm-Adoption([string] $Kind, [string] $Name) {
    Write-Warn "An existing $Kind, $Name, carries the OSD365 tag but was not set up for the packagers group."
    Write-Note 'Use it only if you know it was made for OSD365 Installer Orchestrator.'
    if ($Yes) { throw "Not adopting $Name without confirmation. Run without -Yes, or name it explicitly." }
    if ((Read-Host "    Type its name ($Name) to use it, or press Enter to stop").Trim() -ne $Name) { throw "Stopped: $Name was not adopted. Nothing changed." }
}

# A short random ending for names that must be unique in all of Azure.
function New-Suffix { -join ((48..57) + (97..122) | Get-Random -Count 6 | ForEach-Object { [char]$_ }) }

#endregion
#endregion Shared helpers

# Fixed names: the app looks for exactly these, so they cannot be changed.
$Containers = @('osd365io-private-repository', 'osd365io-public-repository')

# Storage Blob Data Contributor, a built-in Azure role (same ID everywhere).
$BlobContributor = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

try {

#region 1. Where --------------------------------------------------------------

Start-Run 'Part 2 of 5: Package storage' 'storage'
Start-Step 'Finding the subscription and the packagers group'
$Target = Get-Target $Subscription
Write-Done "Signed in as $($Target.User)"
Write-Note "Subscription: $($Target.SubName) ($($Target.Sub))"
$group = Find-PackagersGroup $PackagersGroupId
Write-Done "Packagers group: $($group.displayName) ($($group.id))"

#endregion
#region 2. Look at what is there already ---------------------------------------

Start-Step 'Checking what is already set up'

# The account set up before: tagged by this pack AND already holding the
# packagers group's role. A tag alone can be added by anyone allowed to tag a
# resource, so a tagged account without the role is only used once you confirm.
$account = $null
if ($StorageAccountName) {
    $account = Find-Az storage account show --name $StorageAccountName --subscription $Target.Sub
} else {
    $tagged = @(Invoke-Az resource list --tag "$PackTag=storage" --query "[?type=='Microsoft.Storage/storageAccounts']" --subscription $Target.Sub)
    # The role is on the private container (decision #142), or on the whole
    # account where an earlier version of this pack set it up.
    $ours = @($tagged | Where-Object { $a = $_.id; ("$a/blobServices/default/containers/$($Containers[0])", $a) | Where-Object { Get-RoleHolders $_ $BlobContributor | Where-Object { $_.properties.principalId -eq $group.id } } })
    if ($ours.Count -gt 1) { throw "$($ours.Count) storage accounts are set up for this packagers group ($($ours.name -join ', ')). Run again with -StorageAccountName to choose one." }
    if ($ours.Count -eq 1) { $pick = $ours[0] }
    elseif ($tagged.Count -gt 1) { throw "$($tagged.Count) storage accounts carry the OSD365 tag ($($tagged.name -join ', ')). Run again with -StorageAccountName to choose one." }
    elseif ($tagged.Count -eq 1) { Confirm-Adoption 'storage account' $tagged[0].name; $pick = $tagged[0] }
    else { $pick = $null }
    if ($pick) { $account = Invoke-Az storage account show --ids $pick.id --subscription $Target.Sub }
}

if ($account) {
    $StorageAccountName = $account.name; $ResourceGroup = $account.resourceGroup; $Location = $account.location
    Write-Done "Found the storage account: $StorageAccountName ($ResourceGroup, $Location)"
    if ($account.allowSharedKeyAccess -ne $false) { Write-Warn 'Account keys are on. Turning them off stops anything else that uses this account with a key.' }
} else {
    Write-Note 'No storage account yet: one will be created.'
    if (-not $Yes) { Write-Note 'Names: press Enter to accept each suggestion.' }
    if (-not $PSBoundParameters.ContainsKey('ResourceGroup')) {
        $ResourceGroup = Read-Name 'Resource group' $ResourceGroup '^[A-Za-z0-9._()-]{1,90}$' 'Up to 90 letters, numbers, dots, hyphens, underscores and brackets.'
    }
    if (-not $Location) {
        $rg = Find-Az group show --name $ResourceGroup --subscription $Target.Sub
        $Location = if ($rg) { $rg.location } else { Read-Name 'Azure region' 'australiaeast' '^[a-z0-9]+$' 'A region name such as australiaeast or westeurope.' }
    }
    # A new name, checked against every storage account in Azure.
    $suggested = $StorageAccountName
    if (-not $suggested) {
        do { $suggested = "osd365io$(New-Suffix)" }
        until ((Invoke-Az storage account check-name --name $suggested --subscription $Target.Sub).nameAvailable)
    }
    while ($true) {
        if (-not $StorageAccountName) {
            $StorageAccountName = Read-Name 'Storage account name' $suggested '^[a-z0-9]{3,24}$' '3 to 24 lower-case letters and numbers.'
        }
        $check = Invoke-Az storage account check-name --name $StorageAccountName --subscription $Target.Sub
        if ($check.nameAvailable) { break }
        if ($Yes -or $PSBoundParameters.ContainsKey('StorageAccountName')) { throw "The name '$StorageAccountName' is not available: $($check.message)" }
        Write-Warn "'$StorageAccountName' is not available: $($check.message)"
        $StorageAccountName = $null
    }
}

# Never weaken what is already stronger: a newer TLS minimum or a longer
# recovery period you set yourself is kept.
$tls = if ($account -and $account.minimumTlsVersion -gt 'TLS1_2') { $account.minimumTlsVersion } else { 'TLS1_2' }
# Files and containers are read separately, so a longer period on either is
# kept (review 2bd64c0, setup finding 24).
$ContainerRetentionDays = $RetentionDays
if ($account -and -not $PSBoundParameters.ContainsKey('RetentionDays')) {
    $props = Invoke-Az storage account blob-service-properties show --account-name $StorageAccountName --resource-group $ResourceGroup --subscription $Target.Sub
    $RetentionDays = [math]::Max($RetentionDays, [int]$props.deleteRetentionPolicy.days)
    $ContainerRetentionDays = [math]::Max($ContainerRetentionDays, [int]$props.containerDeleteRetentionPolicy.days)
}
# The account's lifecycle rules: ours is replaced, the organisation's own are
# kept. A longer keep already set is kept unless -KeepYears is given.
$LifecycleRule = 'osd365io-earlier-copies'
$policy = if ($account) { Find-Az storage account management-policy show --account-name $StorageAccountName --resource-group $ResourceGroup --subscription $Target.Sub }
$otherRules = @($policy.policy.rules | Where-Object { $_ -and $_.name -ne $LifecycleRule })
$ourRule = @($policy.policy.rules | Where-Object { $_ -and $_.name -eq $LifecycleRule }) | Select-Object -First 1
$KeepDays = $KeepYears * 365
if ($ourRule -and -not $PSBoundParameters.ContainsKey('KeepYears')) {
    $had = [int]$ourRule.definition.actions.version.delete.daysAfterCreationGreaterThan
    if ($had -gt $KeepDays) { $KeepDays = $had; $KeepYears = [math]::Round($had / 365, 1) }
}
Complete-Step

#endregion
#region 3. Show the plan and ask ------------------------------------------------

$plan = @(
    [pscustomobject]@{ Action = $(if ($account) { 'Repair' } else { 'Create' }); Item = 'Storage account'; Detail = "$StorageAccountName in $ResourceGroup ($Location)$(if (-not $account) { ", $Redundancy" })" }
    [pscustomobject]@{ Action = 'Set'; Item = 'Security'; Detail = "HTTPS only, $($tls -replace 'TLS1_', 'TLS 1.') or later, no anonymous access, account keys off" }
    [pscustomobject]@{ Action = 'Set'; Item = 'Protection'; Detail = "Versioning on, deleted files recoverable for $RetentionDays days, containers for $ContainerRetentionDays" }
    [pscustomobject]@{ Action = 'Set'; Item = 'Earlier copies'; Detail = "Kept $KeepYears years from when each was saved$(if ($CheaperAfterDays) { ", in cheaper storage after $CheaperAfterDays days" }); current files never touched" }
    [pscustomobject]@{ Action = 'Ensure'; Item = 'Containers'; Detail = $Containers -join ', ' }
    [pscustomobject]@{ Action = 'Grant'; Item = 'Access'; Detail = "$($group.displayName): Storage Blob Data Contributor on the two containers only, never the rest of the account" }
)
if (-not (Confirm-Plan $plan)) { return }

#endregion
#region 4. The storage account --------------------------------------------------

Start-Step 'The storage account'
Use-ResourceGroup $ResourceGroup $Location

# The security settings, applied on creation and checked on every run. The
# tag is set in the same step that creates the account, so an interrupted run
# still leaves it findable.
$secure = @(
    '--https-only', 'true'                 # no unencrypted connections
    '--min-tls-version', $tls              # no outdated encryption
    '--allow-blob-public-access', 'false'  # nothing can ever be made anonymous
    '--allow-shared-key-access', 'false'   # no account keys: sign-in only
)
if (-not $account) {
    $account = Invoke-Az storage account create --name $StorageAccountName --resource-group $ResourceGroup `
        --location $Location --kind StorageV2 --sku $Redundancy --access-tier Hot @secure --tags "$PackTag=storage" --subscription $Target.Sub
    Write-Done "Created: $StorageAccountName"
} else {
    $account = Invoke-Az storage account update --name $StorageAccountName --resource-group $ResourceGroup @secure --subscription $Target.Sub
    Write-Done "Repaired: $StorageAccountName"
}
Add-PackTag $account.id @("$PackTag=storage")
Write-Done 'Secure connections only, no anonymous access, account keys off'

# Versioning and soft delete for files (blobs) and containers.
Invoke-Az storage account blob-service-properties update --account-name $StorageAccountName --resource-group $ResourceGroup `
    --enable-versioning true `
    --enable-delete-retention true --delete-retention-days $RetentionDays `
    --enable-container-delete-retention true --container-delete-retention-days $ContainerRetentionDays `
    --subscription $Target.Sub | Out-Null
Write-Done "Versioning on; deleted files kept for $RetentionDays days, containers for $ContainerRetentionDays"

# How long earlier copies are kept (decisions #149, #150). Azure counts an
# earlier copy's age from when it was first saved; current files are never
# touched by this rule.
$versionActions = [ordered]@{ delete = @{ daysAfterCreationGreaterThan = $KeepDays } }
if ($CheaperAfterDays) { $versionActions.tierToCool = @{ daysAfterCreationGreaterThan = $CheaperAfterDays } }
$rule = [ordered]@{
    enabled = $true; name = $LifecycleRule; type = 'Lifecycle'
    definition = [ordered]@{
        filters = [ordered]@{ blobTypes = @('blockBlob'); prefixMatch = @('osd365io-private-repository/') }
        actions = [ordered]@{ version = $versionActions }
    }
}
Invoke-Arm PUT "$($account.id)/managementPolicies/default?api-version=2023-05-01" @{ properties = @{ policy = @{ rules = @($otherRules) + $rule } } } | Out-Null
Write-Done "Earlier copies kept $KeepYears years$(if ($CheaperAfterDays) { ", in cheaper storage after $CheaperAfterDays days" })"
Complete-Step

#endregion
#region 5. The containers ---------------------------------------------------------

Start-Step 'The containers'
# Made through Azure Resource Manager with your Owner rights; this needs no
# access to the data itself.
foreach ($c in $Containers) {
    $have = Find-Az storage container-rm show --storage-account $StorageAccountName --resource-group $ResourceGroup --name $c --subscription $Target.Sub
    if (-not $have) {
        Invoke-Az storage container-rm create --storage-account $StorageAccountName --resource-group $ResourceGroup --name $c `
            --public-access off --subscription $Target.Sub | Out-Null
    }
    Write-Done "Ready: $c"
}
Complete-Step

#endregion
#region 6. Access -----------------------------------------------------------------

Start-Step 'Access for the packagers group'
# On the two containers only, so packagers reach nothing else kept in the
# account (decision #142).
foreach ($c in $Containers) {
    Grant-Role $BlobContributor "Storage Blob Data Contributor on $c" "$($account.id)/blobServices/default/containers/$c" $group
}
# Earlier versions of this pack granted the role on the whole account: that
# grant is taken away now the containers have their own.
foreach ($o in Get-RoleHolders $account.id $BlobContributor | Where-Object { $_.properties.principalId -eq $group.id }) {
    Invoke-Arm DELETE "$($o.id)?api-version=2022-04-01" | Out-Null
    Write-Done "Removed the packagers group's access to the rest of the account"
}
Write-Note 'Access can take a few minutes to reach packagers who are already signed in.'
Complete-Step

#endregion
#region 7. Summary ----------------------------------------------------------------

Complete-Run 'Done' ([ordered]@{
        'Storage account' = $StorageAccountName
        'Resource group'  = "$ResourceGroup ($Location)"
        'Containers'      = $Containers -join ', '
        'Packagers group' = $group.displayName
    }) @('Run 3-Foundry.ps1.')

#endregion

} catch {
    Write-Warn $_.Exception.Message
    Complete-Step 'failed'
    Complete-Run 'Stopped with an error' $null @('Fix the problem above and run this script again: it continues from where it stopped.')
    # Run from memory (decision #146): exit would close Cloud Shell itself.
    $global:LASTEXITCODE = 1; return
}
