<#
.SYNOPSIS
    OSD365 Installer Orchestrator setup, part 5 of 5: Connect packagers.

.DESCRIPTION
    Checks that parts 1 to 4 are complete and gathers them into one
    connection file for your packagers. It only reads: nothing in Azure or
    Entra ID is changed. The only thing it writes is the file.

      1. Finds each part across every subscription you can see in this
         tenant: a resource counts only if it carries this pack's tag AND
         the packagers group holds its role on it.
      2. Checks each part is complete and still set up as the scripts left
         it: the app registration (your tenant only, no secrets, sign-in
         limited to the packagers group, consent given), the storage account
         (secure settings, versioning, both containers, packagers' access),
         the Foundry project (keys off, models deployed, packagers' access)
         and, if set up, the signing profile (Public Trust, packagers'
         access).
      3. Writes <organisation>.osd365io-connection to your home folder.

    The file holds names, IDs and addresses only: no password, key or token.
    Send it to your packagers from someone they know; they choose "Import
    the connection file" in the app, which shows what is in it and asks
    before using it. Settings your organisation pushes through Intune policy
    always win over the file.

    If anything is missing or not as the scripts left it, the script says
    what and which script to run, and writes nothing. Azure Artifact Signing
    is optional and left out if it has not been set up.

.PARAMETER RequireSigning
    Record that your organisation requires every package to be signed, so
    the app does not offer building unsigned packages. Once recorded, a later
    run keeps it unless you pass -RequireSigning:$false.

.PARAMETER OutputFolder
    Where to write the file. Default: your home folder.

.PARAMETER Subscription
    Look only in this subscription. Default: every subscription you can see
    in the tenant.

.PARAMETER Yes
    Replace an existing connection file without asking.

.EXAMPLE
    ./5-Connect-Packagers.ps1
    Then in Cloud Shell: Manage files > Download, and enter the file's name.

.NOTES
    Run by:  Anyone who can read the resources and their access (Reader on
             them) and read the directory (any member of the tenant can).
    Runs in: Azure Cloud Shell (PowerShell). Nothing to install.
    Report:  Every run saves a run report (HTML) in ~/osd365io-setup-reports.
    Product: OSD365 Installer Orchestrator. Setup pack, part 5.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch] $RequireSigning,
    [string] $OutputFolder = $HOME,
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

$Roles = @{
    Storage = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'   # Storage Blob Data Contributor
    Foundry = '53ca6127-db72-4b80-b1b0-d745d6d5456d'   # Foundry User
    Signer  = '2837e146-70d7-4cfd-ad55-7efa6464f958'   # Artifact Signing Certificate Profile Signer
}
$Missing = [System.Collections.Generic.List[string]]::new()
function Write-Missing([string] $Text) { Write-Warn $Text; $Missing.Add($Text) }
function Test-GroupRole([string] $Scope, [string] $RoleId, [string] $Sub) {
    $saved = $Target.Sub; $Target.Sub = $Sub
    try { [bool](Get-RoleHolders $Scope $RoleId | Where-Object { $_.properties.principalId -eq $group.id }) } finally { $Target.Sub = $saved }
}

try {

#region 1. Where --------------------------------------------------------------------

Start-Run 'Part 5 of 5: Connect packagers' 'connect'
Start-Step 'Finding the tenant and its subscriptions'
$Target = Get-Target $Subscription
$org = Invoke-GraphRead '/organization?$select=displayName,verifiedDomains' | Select-Object -First 1
$domain = ($org.verifiedDomains | Where-Object isDefault).name
$Target.Where = "tenant $($org.displayName) ($domain)"
Write-Done "Signed in as $($Target.User)"
Write-Note "Tenant: $($org.displayName) ($domain)"

# Every enabled subscription in this tenant, or just the one named.
$subs = if ($Subscription) { @($Target.Sub) } else {
    @(Invoke-Az account list --query "[?tenantId=='$($Target.Tenant)' && state=='Enabled'].id")
}
Write-Done "Looking in $($subs.Count) subscription(s)"

# The resources of one part: tagged by this pack and holding the packagers
# group's role. Tagged resources without it are reported, never used.
function Find-Part([string] $Part, [string] $Type, [string] $RoleId, [scriptblock] $Scope) {
    $tagged = foreach ($s in $subs) {
        Invoke-Az resource list --tag "$PackTag=$Part" --query "[?type=='$Type']" --subscription $s |
            ForEach-Object { $_ | Add-Member -NotePropertyName sub -NotePropertyValue $s -PassThru }
    }
    $ours = @($tagged | Where-Object { $t = $_; @(& $Scope $t) | Where-Object { Test-GroupRole $_ $RoleId $t.sub } })
    $script:Unused = @($tagged | Where-Object { $_.id -notin $ours.id })
    foreach ($t in $script:Unused) { Write-Note "Not used: $($t.name) carries the OSD365 tag but the packagers group has no access to it." }
    $ours
}
Complete-Step

#endregion
#region 2. Organisation (part 1) ------------------------------------------------------

Start-Step 'Part 1: Organisation'
$app = $null; $group = $null
try { $app = Find-OurApp } catch { Write-Missing "$($_.Exception.Message)" }
if (-not $app -and -not $Missing.Count) { Write-Missing 'No app registration. Run 1-Organisation.ps1.' }
if ($app) {
    $full = Invoke-GraphRead "/applications/$($app.id)?`$select=appId,displayName,signInAudience,isFallbackPublicClient,passwordCredentials,keyCredentials,web,spa"
    Write-Done "App registration: $($full.displayName) ($($full.appId))"
    if ($full.signInAudience -ne 'AzureADMyOrg') { Write-Missing 'The app registration accepts accounts outside your tenant. Run 1-Organisation.ps1 again.' }
    if (-not $full.isFallbackPublicClient) { Write-Missing 'The app registration is no longer a desktop (public) app. Run 1-Organisation.ps1 again.' }
    if ($full.passwordCredentials.Count -or $full.keyCredentials.Count -or $full.web.redirectUris.Count -or $full.spa.redirectUris.Count) {
        Write-Missing 'The app registration has secrets, certificates or web addresses the setup never adds. Check it in the Entra admin centre, then run 1-Organisation.ps1 again.'
    }
    $sp = Invoke-GraphRead "/servicePrincipals?`$filter=appId eq '$($full.appId)'&`$select=id,appRoleAssignmentRequired" | Select-Object -First 1
    if (-not $sp.appRoleAssignmentRequired) { Write-Missing 'Sign-in is not limited to the packagers group (assignment required is off). Run 1-Organisation.ps1 again.' }
    $assigned = @(Invoke-GraphRead "/servicePrincipals/$($sp.id)/appRoleAssignedTo")
    $groups = @($assigned | Where-Object principalType -eq 'Group')
    if ($groups.Count -ne 1) { Write-Missing "Expected one group allowed to sign in, found $($groups.Count). Run 1-Organisation.ps1 again." }
    else {
        $group = Invoke-GraphRead "/groups/$($groups[0].principalId)?`$select=id,displayName"
        Write-Done "Packagers group: $($group.displayName) ($($group.id))"
    }
    # Only the packagers group may sign in (decision #105; review 2bd64c0,
    # setup finding 12).
    foreach ($o in $assigned | Where-Object principalType -ne 'Group') { Write-Missing "$($o.principalDisplayName) is also allowed to sign in directly. Run 1-Organisation.ps1 again and remove it." }
    if (@(Invoke-GraphRead "/applications/$($app.id)/federatedIdentityCredentials").Count) { Write-Missing 'The app registration has federated credentials the setup never adds. Check it in the Entra admin centre, then run 1-Organisation.ps1 again.' }
    if (@(Invoke-GraphRead "/servicePrincipals/$($sp.id)/appRoleAssignments").Count) { Write-Missing 'The app has application permissions the setup never gives. Check it in the Entra admin centre, then run 1-Organisation.ps1 again.' }
    # Consent: exactly the three services, each with exactly its permissions,
    # for the organisation, and nothing else.
    $wanted = [ordered]@{
        '00000003-0000-0000-c000-000000000000' = 'DeviceManagementApps.ReadWrite.All Group.ReadWrite.All User.Read'
        'e406a681-f3d4-42a8-90b6-c2b029497af1' = 'user_impersonation'
        '18a66f5f-dbdf-4c17-9dd7-1634712a9cbe' = 'user_impersonation'
    }
    $grants = @(Invoke-GraphRead "/oauth2PermissionGrants?`$filter=clientId eq '$($sp.id)'")
    $consentOk = $true
    foreach ($appId in $wanted.Keys) {
        $res = Invoke-GraphRead "/servicePrincipals?`$filter=appId eq '$appId'&`$select=id" | Select-Object -First 1
        $g = @($grants | Where-Object { $res -and $_.resourceId -eq $res.id -and $_.consentType -eq 'AllPrincipals' })
        $have = (@($g.scope -split ' ' | Where-Object { $_ }) | Sort-Object -Unique) -join ' '
        if ($g.Count -ne 1 -or $have -ne $wanted[$appId]) { $consentOk = $false }
    }
    if (-not $consentOk -or $grants.Count -ne 3) { Write-Missing 'Administrator consent is not exactly what the setup gives (missing, changed, or extra permissions). Run 1-Organisation.ps1 again.' }
    else { Write-Done 'Administrator consent given, exactly as set up' }
}
Complete-Step $(if ($Missing.Count) { 'warning' } else { 'done' })
if (-not $group) { throw 'The packagers group is needed to check the other parts. Fix part 1 first.' }

#endregion
#region 3. Storage (part 2) ----------------------------------------------------------------

Start-Step 'Part 2: Package storage'
$before = $Missing.Count
# Packagers' access is on the two containers only (decision #142).
# (An account set up by an earlier version, with access on the whole account,
# is found too, and reported below as needing to be narrowed.)
$storage = @(Find-Part storage Microsoft.Storage/storageAccounts $Roles.Storage { param($r) "$($r.id)/blobServices/default/containers/osd365io-private-repository"; $r.id })
$st = $null
if ($storage.Count -eq 0) { Write-Missing 'No storage account set up for the packagers group. Run 2-Storage.ps1.' }
elseif ($storage.Count -gt 1) { Write-Missing "$($storage.Count) storage accounts are set up for the packagers group ($($storage.name -join ', ')). Remove the tag from all but one." }
else {
    $st = $storage[0]
    $acct = Invoke-Az storage account show --ids $st.id --subscription $st.sub
    Write-Done "Storage account: $($st.name), packagers have access"
    if (-not $acct.enableHttpsTrafficOnly -or $acct.allowBlobPublicAccess -or $acct.allowSharedKeyAccess -ne $false -or $acct.minimumTlsVersion -lt 'TLS1_2') {
        Write-Missing 'The storage account''s security settings have changed. Run 2-Storage.ps1 again.'
    } else { Write-Done 'Secure settings in place' }
    $props = Invoke-Az storage account blob-service-properties show --account-name $st.name --resource-group $st.resourceGroup --subscription $st.sub
    if (-not $props.isVersioningEnabled -or -not $props.deleteRetentionPolicy.enabled) { Write-Missing 'Versioning or soft delete is off. Run 2-Storage.ps1 again.' }
    else { Write-Done "Versioning on, deleted files kept for $($props.deleteRetentionPolicy.days) days" }
    # How long earlier copies are kept (decision #149). Missing is a warning,
    # not a stop: nothing is lost, the storage only grows.
    $policy = Find-Az storage account management-policy show --account-name $st.name --resource-group $st.resourceGroup --subscription $st.sub
    $keep = @($policy.policy.rules | Where-Object { $_ -and $_.name -eq 'osd365io-earlier-copies' -and $_.enabled }) | Select-Object -First 1
    if ($keep) {
        $days = [int]$keep.definition.actions.version.delete.daysAfterCreationGreaterThan
        Write-Done "Earlier copies kept $([math]::Round($days / 365, 1)) years"
    } else {
        Write-Warn 'No rule for how long earlier copies are kept, so they are kept forever and storage keeps growing. Run 2-Storage.ps1 again to add it.'
    }
    foreach ($c in 'osd365io-private-repository', 'osd365io-public-repository') {
        if (-not (Find-Az storage container-rm show --storage-account $st.name --resource-group $st.resourceGroup --name $c --subscription $st.sub)) {
            Write-Missing "Container $c is missing. Run 2-Storage.ps1 again."
        } elseif (-not (Test-GroupRole "$($st.id)/blobServices/default/containers/$c" $Roles.Storage $st.sub)) {
            Write-Missing "The packagers group has no access to container $c. Run 2-Storage.ps1 again."
        } else { Write-Done "Container: $c, packagers have access" }
    }
    if (Test-GroupRole $st.id $Roles.Storage $st.sub) {
        Write-Missing 'The packagers group still has access to the whole storage account, not only its two containers. Run 2-Storage.ps1 again to narrow it.'
    }
}
Complete-Step $(if ($Missing.Count -gt $before) { 'warning' } else { 'done' })

#endregion
#region 4. Microsoft Foundry (part 3) --------------------------------------------------------

Start-Step 'Part 3: Microsoft Foundry'
$before = $Missing.Count
# In your organisation's own resource the role is on the project only (decision #147).
$foundry = @(Find-Part foundry Microsoft.CognitiveServices/accounts $Roles.Foundry { param($r) if ($r.tags.'osd365io-shared' -eq 'yes' -and $r.tags.'osd365io-project') { "$($r.id)/projects/$($r.tags.'osd365io-project')" } else { $r.id } })
$endpoint = $null; $models = @()
if ($foundry.Count -eq 0) { Write-Missing 'No Foundry resource set up for the packagers group. Run 3-Foundry.ps1.' }
elseif ($foundry.Count -gt 1) { Write-Missing "$($foundry.Count) Foundry resources are set up for the packagers group ($($foundry.name -join ', ')). Remove the tag from all but one." }
else {
    $fd = $foundry[0]
    $acct = Invoke-Az cognitiveservices account show --name $fd.name --resource-group $fd.resourceGroup --subscription $fd.sub
    Write-Done "Foundry resource: $($fd.name), packagers have access"
    $shared = $fd.tags.'osd365io-shared' -eq 'yes'
    if ($acct.properties.disableLocalAuth) { Write-Done 'Sign-in only, no keys' }
    elseif ($shared) { Write-Note 'Keys are on for your organisation''s own Foundry resource; packagers have no access to them.' }
    else { Write-Missing 'Keys are turned on for the Foundry resource. Run 3-Foundry.ps1 again.' }
    if ($shared -and (Test-GroupRole $fd.id $Roles.Foundry $fd.sub)) {
        Write-Missing 'The packagers group still has access to the whole of your organisation''s Foundry resource, not only its project. Run 3-Foundry.ps1 again to narrow it.'
    }
    $projectName = $fd.tags.'osd365io-project'
    $project = if ($projectName) { Find-Az cognitiveservices account project show --name $fd.name --resource-group $fd.resourceGroup --project-name $projectName --subscription $fd.sub }
    if (-not $project) { Write-Missing 'The Foundry project is missing. Run 3-Foundry.ps1 again.' }
    else {
        $endpoint = "https://$($acct.properties.customSubDomainName).services.ai.azure.com/api/projects/$projectName"
        Write-Done "Project: $endpoint"
        # Models hosted outside Azure count only if the administrator agreed to them.
        # Only the deployments part 3 chose for packagers, when it recorded them.
        $agreed = $fd.tags.'osd365io-outside-azure' -eq 'agreed'
        $offered = @("$($fd.tags.'osd365io-models')".Split(',') | Where-Object { $_ })
        $models = @(Invoke-Az cognitiveservices account deployment list --name $fd.name --resource-group $fd.resourceGroup --subscription $fd.sub |
                Where-Object { $_.properties.provisioningState -eq 'Succeeded' -and (-not $offered -or $_.name -in $offered) } | ForEach-Object {
                    $m = $_.properties.model
                    $outside = $m.format -eq 'Anthropic' -and $m.version -ne '2'
                    if ($outside -and -not $agreed) { Write-Warn "$($_.name) is hosted outside Azure without recorded agreement, so it is left out. Run 3-Foundry.ps1 again." }
                    else { [ordered]@{ name = $_.name; model = $m.name; publisher = $m.format; hostedOutsideAzure = $outside; processing = $_.sku.name } }
                })
        if ($models.Count -eq 0) { Write-Missing 'No model is deployed in the Foundry project. Run 3-Foundry.ps1 again.' }
        else { Write-Done "Models: $(($models | ForEach-Object { $_.name }) -join ', ')" }
    }
}
Complete-Step $(if ($Missing.Count -gt $before) { 'warning' } else { 'done' })

#endregion
# Private Trust: the value devices are told to trust (decisions #138, #139).
# Each Private certificate carries two: the identity validation's, shared by
# every profile made from that validation, and the profile's own. Which is
# which is worked out from your tenant ID, or else from the account's other
# profiles made from the same
# validation (a CI Policy profile carries the validation's value under
# 1.3.6.1.4.1.311.97.1.4.1.), never from the order alone (review 2bd64c0,
# signing finding 3). With no other such profile, the validation's value is
# carried by this profile alone, so either value trusts only it; the last
# one is taken, and part 5 checks again on every run.
function Get-ProfileIdentity($AccountId, $Profile) {
    $prefix = '1.3.6.1.4.1.311.97.1.3.1.'
    # The numbers after the Private Trust (1.3.1) or CI Policy (1.4.1) prefix.
    $tails = { param($p, [string[]] $Kinds) @("$(@($p.properties.certificates)[0].enhancedKeyUsage)".Split(',') | ForEach-Object { $_.Trim() } |
                Where-Object { $k = $_; $Kinds | Where-Object { $k.StartsWith("1.3.6.1.4.1.311.97.$_.") } } | ForEach-Object { ($_ -split '\.', 12)[11] }) }
    $own = @(& $tails $Profile '1.3.1')
    if ($own.Count -ne 2) { return }
    # The validation's value is your tenant ID written as eight numbers (seen
    # on Microsoft's certificates, 14 Dec 2026): when exactly one value is
    # that, the other is the profile's own.
    $hex = ([guid]$Target.Tenant).ToString('N')
    $tenantTail = (0..7 | ForEach-Object { [Convert]::ToInt32($hex.Substring($_ * 4, 4), 16) }) -join '.'
    $notTenant = @($own | Where-Object { $_ -ne $tenantTail })
    if ($notTenant.Count -eq 1) { return "$prefix$($notTenant[0])" }
    $siblings = @((Invoke-Arm GET "$AccountId/certificateProfiles?api-version=2025-10-13").value |
            Where-Object { $_.name -ne $Profile.name -and $_.properties.identityValidationId -eq $Profile.properties.identityValidationId })
    $shared = @($siblings | ForEach-Object { & $tails $_ @('1.3.1', '1.4.1') } | Where-Object { $_ -in $own } | Select-Object -Unique)
    if ($shared.Count -eq 1) { return "$prefix$(@($own | Where-Object { $_ -ne $shared[0] })[0])" }
    if ($shared.Count -gt 1) { return }   # both values shared: cannot tell, so neither is offered
    if ($siblings | Where-Object { @($_.properties.certificates).Count }) { return }   # nothing shared with a sibling: unexpected, so neither
    "$prefix$($own[-1])"
}

#region 5. Azure Artifact Signing (part 4, optional) ------------------------------------------

Start-Step 'Part 4: Azure Artifact Signing (optional)'
$before = $Missing.Count
$signing = $null
$sig = @(Find-Part signing Microsoft.CodeSigning/codeSigningAccounts $Roles.Signer { param($r) "$($r.id)/certificateProfiles/$($r.tags.'osd365io-profile')" })
if ($sig.Count -eq 0 -and $script:Unused.Count -gt 0) {
    # Set up once, but the packagers group has lost its access: never quietly
    # written as "no signing" (review 2bd64c0, setup finding 13).
    Write-Missing "Azure Artifact Signing was set up ($($script:Unused.name -join ', ')), but the packagers group can no longer sign with it. Run 4-Signing.ps1 again, or remove the osd365io tag from the account if packagers should no longer use it."
} elseif ($sig.Count -eq 0) {
    Write-Note 'Not set up, or still waiting for identity validation. Packagers can sign with your own certificate instead.'
} elseif ($sig.Count -gt 1) {
    Write-Missing "$($sig.Count) signing accounts are set up for the packagers group ($($sig.name -join ', ')). Remove the tag from all but one."
} else {
    $sa = $sig[0]
    $profileName = $sa.tags.'osd365io-profile'
    $acct = Invoke-Az resource show --ids $sa.id --subscription $sa.sub
    $cp = Invoke-Az resource show --ids "$($sa.id)/certificateProfiles/$profileName" --subscription $sa.sub
    # Public Trust, or Private Trust for organisations that sign only for
    # their own devices (decision #135); the kind is recorded for the app.
    $trust = @{ PublicTrust = 'public'; PrivateTrust = 'private' }[[string]$cp.properties.profileType]
    if (-not $trust) { Write-Missing "The certificate profile $profileName is $($cp.properties.profileType), which cannot sign packages. Run 4-Signing.ps1 again." }
    else {
        if ($cp.properties.status -and $cp.properties.status -ne 'Active') { Write-Warn "The certificate profile is $($cp.properties.status); signing works once it is Active." }
        $signing = [ordered]@{ account = $sa.name; profile = $profileName; endpoint = $acct.properties.accountUri.TrimEnd('/'); trust = $trust }
        if ($trust -eq 'private') {
            # This profile's own value, never the validation's (decision #139).
            $id = Get-ProfileIdentity $sa.id $cp
            if ($id) { $signing.identity = $id }
            else { Write-Missing "The identity value of the Private Trust profile $profileName could not be read from its certificate, and devices need it. A new profile gets its first certificate within a few minutes: run this script again then. If it stays missing, run 4-Signing.ps1 again." }
        }
        Write-Done "Signing: $($sa.name), profile $profileName ($trust trust), packagers have access"
        if ($trust -eq 'private') { Write-Note 'Private Trust: devices trust these packages only where your Private Trust device policy names your organisation''s identity (see 4-Signing.ps1).' }
    }
}
Complete-Step $(if ($Missing.Count -gt $before) { 'warning' } else { 'done' })

#endregion
#region 6. Write the connection file ----------------------------------------------------------

if ($Missing.Count -gt 0) {
    Complete-Run 'Not ready yet: no file written' ([ordered]@{ 'To fix' = "$($Missing.Count) item(s), listed above" }) $Missing
    # Run from memory (decision #146): exit would close Cloud Shell itself.
    $global:LASTEXITCODE = 1; return
}

# -WhatIf checks everything and writes nothing (review 2bd64c0, setup
# finding 29).
if ($WhatIfPreference) {
    Complete-Run 'Ready: nothing written (-WhatIf)' ([ordered]@{ 'Checked' = 'Every part is set up and the packagers group has access' })
    return
}

Start-Step 'Writing the connection file'
# The file's name comes from your default domain: contoso.com gives
# contoso.osd365io-connection.
$name = ($domain.Split('.')[0] -replace '[^A-Za-z0-9-]', '').ToLower()
New-Item -ItemType Directory -Force -Path $OutputFolder | Out-Null
$path = Join-Path $OutputFolder "$name.osd365io-connection"

# A signing requirement recorded before is kept unless you turn it off.
$require = [bool]$RequireSigning
if (Test-Path -LiteralPath $path) {
    $old = try { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json } catch { $null }
    if ($old.signing.identity -and $signing.identity -and $old.signing.identity -ne $signing.identity) {
        Write-Warn "The Private Trust identity value has changed from $($old.signing.identity) to $($signing.identity). Update the device policy setting ""Trust your organisation's Private Trust signatures"": list the new value, and remove the old one once every package is signed again."
    }
    if (-not $old -and -not $PSBoundParameters.ContainsKey('RequireSigning')) {
        Write-Warn 'The existing file could not be read, so whether it required signing is not known. Run again with -RequireSigning if every package must be signed.'
    }
    if ($old.policy.requireSigning -and -not $PSBoundParameters.ContainsKey('RequireSigning')) {
        $require = $true; Write-Note 'Signing stays required, as in the previous file (-RequireSigning:$false to change).'
    }
    if (-not $Yes -and -not (Read-Answer "    $path already exists. Type Y to replace it")) { Complete-Run 'Stopped: the existing file was kept'; return }
}
if ($require -and -not $signing) { Write-Note 'Signing is required; packagers will sign with your own certificate.' }

$connection = [ordered]@{
    kind         = 'osd365io-connection'   # what the app checks before reading it
    version      = 1
    created      = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    createdBy    = $Target.User
    organisation = [ordered]@{
        name             = $org.displayName
        tenantId         = $Target.Tenant
        clientId         = $app.appId
        packagersGroupId = $group.id
        packagersGroup   = $group.displayName
    }
    storage      = [ordered]@{ account = $st.name }
    foundry      = [ordered]@{ project = $endpoint; models = $models }
    signing      = $signing
    policy       = [ordered]@{ requireSigning = $require }
}
# Written to a new temporary file of its own first (never one that already
# exists, so never through a link someone left there), then moved into place,
# so a failure never leaves a half-written file and two runs never share one.
$tmp = "$path.$([guid]::NewGuid().ToString('N')).tmp"
$bytes = [Text.UTF8Encoding]::new($false).GetBytes(($connection | ConvertTo-Json -Depth 6))
$stream = [IO.File]::Open($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
Move-Item -LiteralPath $tmp -Destination $path -Force
Write-Done "Written: $path"

Complete-Run 'Done' ([ordered]@{
        'Connection file' = $path
        'Organisation'    = $org.displayName
        'Packagers group' = $group.displayName
        'Signing'         = $(if ($signing) { "Azure Artifact Signing, $($signing.profile) ($($signing.trust) trust)" } else { 'your own certificate' })
        'Signing required' = $(if ($require) { 'yes' } else { 'no' })
    }) @('Download the file from Cloud Shell (Manage files > Download).', 'Send it to your packagers yourself; in the app: Import the connection file.')

#endregion

} catch {
    Write-Warn $_.Exception.Message
    Complete-Step 'failed'
    Complete-Run 'Stopped with an error' $null @('Fix the problem above and run this script again.')
    # Run from memory (decision #146): exit would close Cloud Shell itself.
    $global:LASTEXITCODE = 1; return
}
