<#
.SYNOPSIS
    OSD365 Installer Orchestrator setup, part 1 of 5: Organisation.

.DESCRIPTION
    Prepares your Entra ID tenant for OSD365 Installer Orchestrator. It does
    only what belongs to the app, and gives nobody any right over anything
    your organisation already has (Intune, groups, other resources):

      1. An app registration: the app's own sign-in in YOUR tenant.
         - Single tenant: only accounts in your tenant (members, and guests
           you have invited) can be considered at all.
         - Public client (a desktop app): no client secret or certificate is
           created, so there is nothing secret to store, rotate or leak.
           Like every public client, its ID is not a secret either: what
           protects your tenant is who may sign in (step 3) and what each
           person is already allowed to do.
         - Delegated permissions only: the app acts as the signed-in packager
           and can never do more than that person may already do.
         - Administrator consent is given once, for the organisation, so
           packagers are not asked to approve permissions themselves.

      2. The packagers group: an Entra security group, new or one you
         already have (including a group synced from your Active Directory).

      3. Sign-in limited to that group: "Assignment required" is turned on
         and the group is the only assignment. Two things Microsoft builds
         in: Global Administrators can still sign in to any app, and only
         DIRECT members of the group count (people in a group nested inside
         it cannot sign in). Assigning a group needs Entra ID P1 or P2.

    Packagers keep the Intune rights your organisation already gives them;
    this script does not grant or change any Intune role.

    Nothing changes until you have seen the plan and typed Y. Run with
    -WhatIf to see the plan only. Safe to run again: it finds the app it
    made before (by a hidden tag), checks it has nothing this script would
    never create, and puts any changed setting back.

    Permissions the app registration is given (all delegated):

      Microsoft Graph
        User.Read                           Sign the packager in and read their name.
        DeviceManagementApps.ReadWrite.All  Upload and update Win32 apps in Intune, within
                                            the Intune rights the packager already has.
        Group.ReadWrite.All                 Create and fill the install groups a packager
                                            ticks when uploading an app, within the rights
                                            the packager already has over groups.
      Azure Storage
        user_impersonation                  Open and save packages in your storage
                                            account (part 2).
      Azure Machine Learning Services
        user_impersonation                  Use the AI in your Microsoft Foundry
                                            project (part 3).

.PARAMETER AppName
    Display name of the app registration. Default: OSD365 Installer Orchestrator.

.PARAMETER PackagersGroupName
    Name for a new packagers group, or of an existing one to use.
    Default: OSD365IO Packagers.

.PARAMETER PackagersGroupId
    Object ID of an existing group to use instead of finding or creating one
    by name. Use this for a group your organisation already has.

.PARAMETER AddMember
    Sign-in names (for example jo.bloggs@contoso.com) of people to add to the
    packagers group as direct members. Not possible for a group synced from
    Active Directory: add people there instead.

.PARAMETER TenantId
    The tenant to set up. Default: the tenant Azure Cloud Shell is signed in to.

.PARAMETER UseDeviceCode
    Sign in with a code at microsoft.com/devicelogin instead of a browser
    window. Always used in Azure Cloud Shell, which has no browser.

.PARAMETER Yes
    Make the changes without asking, accepting every suggested name.

.EXAMPLE
    ./1-Organisation.ps1

.EXAMPLE
    ./1-Organisation.ps1 -PackagersGroupId 9b2f4c1e-3a7d-4e8b-b5c2-1d6f0a9e7c34

.NOTES
    Run by:   Global Administrator, or Application Administrator together with
              Groups Administrator and Privileged Role Administrator (to give
              administrator consent).
    Runs in:  Azure Cloud Shell (PowerShell). Nothing to install.
    Signs in: Microsoft Graph PowerShell, with only the permissions in
              $GraphScopes, for this run only (never saved for later). The
              first time, Microsoft may ask you to approve those permissions
              for "Microsoft Graph Command Line Tools"; that approval belongs
              to Microsoft's own tool, is separate from this setup, and stays
              until you remove it in Enterprise applications.
    Report:   Every run saves a run report (HTML) in ~/osd365io-setup-reports.
    Product:  OSD365 Installer Orchestrator. Setup pack, part 1.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $AppName = 'OSD365 Installer Orchestrator',
    [string] $PackagersGroupName = 'OSD365IO Packagers',
    [string] $PackagersGroupId,
    [string[]] $AddMember,
    [string] $TenantId,
    [switch] $UseDeviceCode,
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

#region Settings ---------------------------------------------------------------

# What this script asks Microsoft Graph PowerShell for, and why. These are YOUR
# rights for this run only; the sign-in is kept in this PowerShell process and
# ended when the script ends, however it ends.
$GraphScopes = @(
    'User.Read'                              # read your organisation's name
    'User.ReadBasic.All'                     # find people named with -AddMember
    'Application.ReadWrite.All'              # create and update the app registration
    'DelegatedPermissionGrant.ReadWrite.All' # give administrator consent
    'AppRoleAssignment.ReadWrite.All'        # assign the packagers group to the app
    'Group.ReadWrite.All'                    # find or create the packagers group
)

# The permissions the app registration requests. IDs are Microsoft's fixed
# identifiers; the Foundry one is looked up when the script runs.
$Wanted = @(
    @{ Name = 'Microsoft Graph'; AppId = '00000003-0000-0000-c000-000000000000'; Scopes = @(
            @{ Id = 'e1fe6dd8-ba31-4d61-89e7-88639da4683d'; Value = 'User.Read' }
            @{ Id = '7b3f05d5-f68c-4b8d-8c59-a2ecd12f24af'; Value = 'DeviceManagementApps.ReadWrite.All' }
            @{ Id = '4e46008b-f24c-477d-8fff-7bb4ec7aafe0'; Value = 'Group.ReadWrite.All' }) }
    @{ Name = 'Azure Storage'; AppId = 'e406a681-f3d4-42a8-90b6-c2b029497af1'; Scopes = @(
            @{ Id = '03e0da56-190b-40ad-a80c-ea378c433f7f'; Value = 'user_impersonation' }) }
    @{ Name = 'Azure Machine Learning Services'; AppId = '18a66f5f-dbdf-4c17-9dd7-1634712a9cbe'; Scopes = @(
            @{ Id = $null; Value = 'user_impersonation' }) }
)

#endregion
#region Microsoft Graph ----------------------------------------------------------

# One call to Microsoft Graph through the signed-in Graph PowerShell session.
# Lists are followed page by page, so nothing is missed in a large tenant.
function Invoke-Graph([string] $Method, [string] $Path, $Body) {
    $p = @{ Method = $Method; Uri = "https://graph.microsoft.com/v1.0$Path"; OutputType = 'PSObject' }
    if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 10 -Compress); $p.ContentType = 'application/json' }
    $r = Invoke-MgGraphRequest @p
    if ($Method -ne 'GET' -or -not ($r -and $r.PSObject.Properties['value'])) { return $r }
    $all = [System.Collections.Generic.List[object]]::new()
    while ($true) {
        $r.value | ForEach-Object { $all.Add($_) }
        if (-not $r.'@odata.nextLink') { break }
        $r = Invoke-MgGraphRequest -Method GET -Uri $r.'@odata.nextLink' -OutputType PSObject
    }
    [pscustomobject]@{ value = $all.ToArray() }
}

# A newly created object can take a few seconds to be visible everywhere in
# Entra ID. This retries a call for up to a minute before giving up.
function Invoke-WithRetry([scriptblock] $Call) {
    for ($i = 1; $i -le 12; $i++) {
        try { return & $Call } catch { if ($i -eq 12) { throw }; Start-Sleep -Seconds 5 }
    }
}

function Get-ServicePrincipal([string] $AppId) {
    @((Invoke-Graph GET "/servicePrincipals?`$filter=appId eq '$AppId'&`$select=id,appId,displayName,tags,appRoleAssignmentRequired,oauth2PermissionScopes").value)[0]
}

#endregion

try {

#region 1. Sign in ----------------------------------------------------------------

Start-Run 'Part 1 of 5: Organisation' 'organisation'
Start-Step 'Signing in to Microsoft Graph, for this run only'

if (-not (Get-Module -ListAvailable Microsoft.Graph.Authentication)) {
    throw 'Microsoft Graph PowerShell is not available. Run this in Azure Cloud Shell, or install it with: Install-Module Microsoft.Graph.Authentication -Scope CurrentUser'
}
if (-not $TenantId) {
    $TenantId = (az account show --query tenantId -o tsv 2>$null)
    if (-not $TenantId) { throw 'No tenant found. Open Azure Cloud Shell from the Azure portal, or pass -TenantId.' }
}

# Azure Cloud Shell has no browser of its own, so sign-in uses a code entered at
# microsoft.com/devicelogin. "Process" keeps the sign-in in this PowerShell
# process only: it is never saved for later sessions.
$inCloudShell = $env:AZUREPS_HOST_ENVIRONMENT -like 'cloud-shell*' -or $env:ACC_CLOUD
$connect = @{ TenantId = $TenantId; Scopes = $GraphScopes; NoWelcome = $true; ContextScope = 'Process' }
if ($inCloudShell -or $UseDeviceCode) { $connect.UseDeviceCode = $true }
Write-Note 'Enter the code within two minutes. The first time, Microsoft may ask you to approve these permissions for "Microsoft Graph Command Line Tools": approve them for yourself only, leaving "Consent on behalf of your organisation" unticked.'
Connect-MgGraph @connect
$me = Get-MgContext
$org = @((Invoke-Graph GET '/organization?$select=displayName,verifiedDomains').value)[0]
$domain = ($org.verifiedDomains | Where-Object isDefault).name
$script:Target = [pscustomobject]@{ User = $me.Account; Where = "tenant $($org.displayName) ($domain)" }
Write-Done "Signed in as $($me.Account)"
Write-Note "Tenant: $($org.displayName) ($domain, $TenantId)"

#endregion
#region 2. Look at what is there already --------------------------------------------

Start-Step 'Checking what is already set up'

# The app registration, found by its hidden tag. Whoever owns an app
# registration can tag it, so a tagged app is checked before it is trusted: it
# must have nothing this script would never create.
$apps = @((Invoke-Graph GET "/applications?`$filter=tags/any(t:t eq '$AppTag')&`$select=id,appId,displayName,passwordCredentials,keyCredentials,web,spa").value)
if ($apps.Count -gt 1) {
    throw "$($apps.Count) app registrations carry the OSD365 tag ($($apps.displayName -join ', ')). Remove the tag from all but the real one in the Entra admin centre, then run again."
}
$app = $apps | Select-Object -First 1
$sp0 = $null
if ($app) {
    $problems = @()
    if ($app.passwordCredentials.Count) { $problems += 'client secrets' }
    if ($app.keyCredentials.Count) { $problems += 'certificates' }
    if ((Invoke-Graph GET "/applications/$($app.id)/federatedIdentityCredentials").value.Count) { $problems += 'federated credentials' }
    if ($app.web.redirectUris.Count -or $app.spa.redirectUris.Count) { $problems += 'web or single-page redirect addresses' }
    $sp0 = Get-ServicePrincipal $app.appId
    if ($sp0 -and (Invoke-Graph GET "/servicePrincipals/$($sp0.id)/appRoleAssignments").value.Count) { $problems += 'application permissions' }
    if ($problems) {
        throw "The app registration '$($app.displayName)' carries the OSD365 tag but has $($problems -join ', '), which this setup never creates, so it may not be the one this setup made. Check it in the Entra admin centre: remove those, or remove its tag and run again to create a new one."
    }
    Write-Done "Found the app registration: $($app.displayName)"
    # Owners can change the app at any time, after consent too: each is in the
    # plan and offered for removal (review 2bd64c0, setup finding 5).
    $appOwners = @((Invoke-Graph GET "/applications/$($app.id)/owners?`$select=id,displayName,userPrincipalName").value)
    foreach ($o in $appOwners) {
        Write-Warn "Owner of the app registration: $($o.displayName) $($o.userPrincipalName). Owners can change it, for example add a secret, at any time."
    }
    # Permissions granted to the app beyond the three this setup gives,
    # whether for the organisation or for one person, are taken away
    # (review 2bd64c0, setup finding 11).
    if ($sp0) {
        $wantedIds = @($Wanted | ForEach-Object { (Get-ServicePrincipal $_.AppId).id } | Where-Object { $_ })
        $extraGrants = @((Invoke-Graph GET "/oauth2PermissionGrants?`$filter=clientId eq '$($sp0.id)'").value |
                Where-Object { $_.consentType -ne 'AllPrincipals' -or $_.resourceId -notin $wantedIds })
    }
} else {
    Write-Note 'No app registration yet: one will be created.'
}

# On a later run, the group already assigned to the app is the packagers group.
if ($sp0 -and -not $PackagersGroupId -and -not $PSBoundParameters.ContainsKey('PackagersGroupName')) {
    $assignedGroups = @((Invoke-Graph GET "/servicePrincipals/$($sp0.id)/appRoleAssignedTo").value | Where-Object principalType -eq 'Group')
    if ($assignedGroups.Count -eq 1) { $PackagersGroupId = $assignedGroups[0].principalId }
}

# Names for anything about to be created, unless given on the command line.
$askApp = -not $app -and -not $PSBoundParameters.ContainsKey('AppName')
$askGroup = -not $PackagersGroupId -and -not $PSBoundParameters.ContainsKey('PackagersGroupName')
if (($askApp -or $askGroup) -and -not $Yes) { Write-Note 'Names: press Enter to accept each suggestion.' }
if ($askApp) { $AppName = Read-Name 'App registration name' $AppName '^.{1,120}$' 'Up to 120 characters.' }
if ($askGroup) {
    $answer = Read-Name 'Packagers group (a new or existing group''s name, or its object ID)' $PackagersGroupName '^[^\u0000-\u001f\u007f]{1,256}$' 'Up to 256 characters.'
    if ($answer -match '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { $PackagersGroupId = $answer } else { $PackagersGroupName = $answer }
}

# The packagers group: by object ID if given, otherwise by name. A name that
# matches more than one group is refused, so the wrong group is never used.
$groupSelect = 'id,displayName,securityEnabled,groupTypes,onPremisesSyncEnabled,membershipRule'
$group = $null
if ($PackagersGroupId) {
    $group = Invoke-Graph GET "/groups/$PackagersGroupId`?`$select=$groupSelect"
} else {
    $found = @((Invoke-Graph GET "/groups?`$filter=displayName eq '$(ConvertTo-FilterText $PackagersGroupName)'&`$select=$groupSelect").value)
    if ($found.Count -gt 1) {
        throw "$($found.Count) groups are called '$PackagersGroupName'. Run again with -PackagersGroupId and the object ID of the one to use."
    }
    $group = $found | Select-Object -First 1
}
$synced = $false
if ($group) {
    if (-not $group.securityEnabled) { throw "The group '$($group.displayName)' is not a security group, so it cannot be given access. Choose a security group." }
    $synced = [bool]$group.onPremisesSyncEnabled
    Write-Done "Found the group: $($group.displayName)"
    # Whoever controls the group's membership controls who can package, so the
    # run shows who that is.
    if ($synced) { Write-Note 'Synced from your Active Directory: its members are managed there, and changes arrive at the next sync.' }
    if ($group.groupTypes -contains 'DynamicMembership') { Write-Warn "Dynamic membership: anyone matching '$($group.membershipRule)' becomes a packager." }
    foreach ($o in @((Invoke-Graph GET "/groups/$($group.id)/owners?`$select=displayName,userPrincipalName").value)) {
        Write-Warn "Owner of the group: $($o.displayName) $($o.userPrincipalName). Owners can add packagers."
    }
    $nested = @((Invoke-Graph GET "/groups/$($group.id)/members/microsoft.graph.group?`$select=displayName").value)
    # Azure passes a group's roles on to nested groups, but app sign-in does
    # not (review 2bd64c0, setup finding 7).
    if ($nested) { Write-Warn "Groups nested inside it ($($nested.displayName -join ', ')): their members get the packagers' Azure access (storage, AI and signing) but cannot sign in to the app, and their owners can add people to it. Add packagers directly and remove the nested groups." }
} else {
    Write-Note "No group called '$PackagersGroupName' yet: one will be created."
}
if ($AddMember -and $synced) {
    Write-Warn 'People cannot be added here to a group synced from Active Directory. Add them in Active Directory instead.'
    $AddMember = @()
}

if (-not $appOwners) { $appOwners = @() }
if (-not $extraGrants) { $extraGrants = @() }
$otherAssigned = @()
if ($sp0) {
    $otherAssigned = @((Invoke-Graph GET "/servicePrincipals/$($sp0.id)/appRoleAssignedTo").value | Where-Object { -not $group -or $_.principalId -ne $group.id })
}
Complete-Step

#endregion
#region 3. Show the plan and ask ------------------------------------------------------

$plan = @(
    [pscustomobject]@{ Action = $(if ($app) { 'Repair' } else { 'Create' }); Item = 'App registration'; Detail = $(
            if ($app -and $PSBoundParameters.ContainsKey('AppName') -and $app.displayName -ne $AppName) { "$($app.displayName), renamed to $AppName" }
            elseif ($app) { $app.displayName } else { $AppName }) }
    [pscustomobject]@{ Action = 'Set'; Item = 'Permissions'; Detail = 'Delegated only, administrator consent for the organisation' }
    [pscustomobject]@{ Action = $(if ($group) { 'Use' } else { 'Create' }); Item = 'Packagers group'; Detail = $(if ($group) { "$($group.displayName) ($($group.id))$(if ($synced) { ', from Active Directory' })" } else { $PackagersGroupName }) }
)
if ($AddMember) { $plan += [pscustomobject]@{ Action = 'Add'; Item = 'Direct members'; Detail = $AddMember -join ', ' } }
$plan += [pscustomobject]@{ Action = 'Set'; Item = 'Sign-in'; Detail = 'Only direct members of the packagers group (assignment required)' }
foreach ($o in $otherAssigned) { $plan += [pscustomobject]@{ Action = 'Ask'; Item = 'Other assignment'; Detail = "$($o.principalDisplayName) can also sign in: you will be asked whether to remove it" } }
foreach ($o in $appOwners) { $plan += [pscustomobject]@{ Action = 'Ask'; Item = 'App owner'; Detail = "$($o.displayName) $($o.userPrincipalName) can change the app: you will be asked whether to remove them" } }
if ($extraGrants) { $plan += [pscustomobject]@{ Action = 'Remove'; Item = 'Other permissions'; Detail = "$($extraGrants.Count) permission grant(s) this setup does not give, for the organisation or for single people" } }
if (-not (Confirm-Plan $plan)) { return }

#endregion
#region 4. The app registration --------------------------------------------------------

Start-Step 'The app registration'

# Microsoft's services the app asks permissions of. One not yet known in this
# tenant is added; the Foundry permission's ID is read rather than assumed.
foreach ($w in $Wanted) {
    $w.Sp = Get-ServicePrincipal $w.AppId
    if (-not $w.Sp) {
        Invoke-WithRetry { Invoke-Graph POST '/servicePrincipals' @{ appId = $w.AppId } } | Out-Null
        $w.Sp = Invoke-WithRetry { Get-ServicePrincipal $w.AppId }
    }
    foreach ($s in $w.Scopes) {
        if (-not $s.Id) {
            $s.Id = ($w.Sp.oauth2PermissionScopes | Where-Object value -eq $s.Value).id
            if (-not $s.Id) { throw "$($w.Name) has no permission called $($s.Value) in this tenant." }
        }
    }
}

$settings = @{
    # A name you gave the app yourself is kept, unless -AppName is passed.
    displayName            = $(if ($app -and -not $PSBoundParameters.ContainsKey('AppName')) { $app.displayName } else { $AppName })
    signInAudience         = 'AzureADMyOrg'                    # your tenant only
    isFallbackPublicClient = $true                              # a desktop app: no secrets
    publicClient           = @{ redirectUris = @('http://localhost') }  # where sign-in returns to the app on the packager's computer
    tags                   = @($AppTag)
    notes                  = 'Sign-in for OSD365 Installer Orchestrator (application packaging). Delegated permissions only. Made by the OSD365 setup pack (1-Organisation.ps1); run it again to repair.'
    requiredResourceAccess = @($Wanted | ForEach-Object {
            @{ resourceAppId = $_.AppId; resourceAccess = @($_.Scopes | ForEach-Object { @{ id = $_.Id; type = 'Scope' } }) } })
}
if ($app) {
    Invoke-Graph PATCH "/applications/$($app.id)" $settings | Out-Null
    Write-Done "Repaired: $($settings.displayName)"
} else {
    $app = Invoke-Graph POST '/applications' $settings
    Write-Done "Created: $($app.displayName)"
}
Write-Note "Application (client) ID: $($app.appId)"

# The enterprise app (service principal) is the app's presence in your tenant.
# "Assignment required" means only assigned groups may sign in. Tags you
# already use on it are kept.
$sp = Get-ServicePrincipal $app.appId
if (-not $sp) { $sp = Invoke-WithRetry { Invoke-Graph POST '/servicePrincipals' @{ appId = $app.appId } } }
$spTags = @(@($sp.tags) + $AppTag + 'WindowsAzureActiveDirectoryIntegratedApp' | Where-Object { $_ } | Select-Object -Unique)
Invoke-WithRetry { Invoke-Graph PATCH "/servicePrincipals/$($sp.id)" @{ appRoleAssignmentRequired = $true; tags = $spTags } } | Out-Null
Write-Done 'Only assigned groups may sign in'

# Administrator consent for the whole organisation, one grant per service.
foreach ($w in $Wanted) {
    $scope = ($w.Scopes | ForEach-Object Value) -join ' '
    $grant = @((Invoke-Graph GET "/oauth2PermissionGrants?`$filter=clientId eq '$($sp.id)' and resourceId eq '$($w.Sp.id)'").value |
            Where-Object consentType -eq 'AllPrincipals')[0]
    if ($grant) {
        Invoke-Graph PATCH "/oauth2PermissionGrants/$($grant.id)" @{ scope = $scope } | Out-Null
    } else {
        Invoke-WithRetry { Invoke-Graph POST '/oauth2PermissionGrants' @{ clientId = $sp.id; consentType = 'AllPrincipals'; resourceId = $w.Sp.id; scope = $scope } } | Out-Null
    }
    Write-Done "Consent given: $($w.Name), $scope"
}
foreach ($g in $extraGrants) {
    # Name the service and who it was for, so the report says what went.
    $service = (Invoke-Graph GET "/servicePrincipals/$($g.resourceId)?`$select=displayName").displayName
    $for = if ($g.consentType -eq 'AllPrincipals') { 'for the organisation' } else { 'for one person' }
    Invoke-Graph DELETE "/oauth2PermissionGrants/$($g.id)" | Out-Null
    Write-Done "Removed a permission grant this setup does not give: $service, $($g.scope.Trim()), $for"
}
foreach ($o in $appOwners) {
    if (-not $Yes -and (Read-Answer "    Remove $($o.displayName) as an owner of the app registration? Type Y to remove, or press Enter to keep")) {
        Invoke-Graph DELETE "/applications/$($app.id)/owners/$($o.id)/`$ref" | Out-Null
        Write-Done "Removed owner: $($o.displayName)"
    }
}
Complete-Step

#endregion
#region 5. The packagers group ------------------------------------------------------------

Start-Step 'The packagers group'
if (-not $group) {
    $nick = ($PackagersGroupName.ToLower() -replace '[^a-z0-9]', '-').Trim('-')
    $group = Invoke-Graph POST '/groups' @{
        displayName     = $PackagersGroupName
        description     = 'Members can use OSD365 Installer Orchestrator: sign in, package storage, Microsoft Foundry and Azure Artifact Signing. Made by the OSD365 setup pack.'
        securityEnabled = $true
        mailEnabled     = $false
        mailNickname    = $(if ($nick) { $nick.Substring(0, [math]::Min(60, $nick.Length)) } else { 'osd365io-packagers' })
    }
    Write-Done "Created: $($group.displayName)"
} else {
    Write-Done "Used: $($group.displayName)"
}
Write-Note "Group object ID: $($group.id)"

# People named with -AddMember, added as direct members (people only in a
# nested group cannot sign in). Someone already a direct member is left as is.
foreach ($upn in $AddMember) {
    $user = Invoke-Graph GET "/users/$([uri]::EscapeDataString($upn))?`$select=id,displayName"
    try {
        Invoke-WithRetry { Invoke-Graph POST "/groups/$($group.id)/members/`$ref" @{ '@odata.id' = "https://graph.microsoft.com/v1.0/directoryObjects/$($user.id)" } } | Out-Null
    } catch {
        if ($_.Exception.Message -notmatch 'already exist') { throw }
    }
    Write-Done "Direct member: $($user.displayName)"
}

# Assign the group to the app (the default access role), once.
$assigned = @((Invoke-Graph GET "/servicePrincipals/$($sp.id)/appRoleAssignedTo").value)
if (-not ($assigned | Where-Object principalId -eq $group.id)) {
    Invoke-WithRetry { Invoke-Graph POST "/servicePrincipals/$($sp.id)/appRoleAssignedTo" @{
            principalId = $group.id; resourceId = $sp.id; appRoleId = '00000000-0000-0000-0000-000000000000' } } | Out-Null
}
Write-Done 'The packagers group may sign in to the app'

# Anyone else assigned to the app can also sign in: each is offered for removal,
# so changing the packagers group never leaves the old one able to sign in.
foreach ($o in $assigned | Where-Object principalId -ne $group.id) {
    Write-Warn "$($o.principalDisplayName) is also assigned to the app and can sign in."
    if (-not $Yes -and (Read-Answer "    Remove $($o.principalDisplayName)? Type Y to remove, or press Enter to keep")) {
        Invoke-Graph DELETE "/servicePrincipals/$($sp.id)/appRoleAssignedTo/$($o.id)" | Out-Null
        Write-Done "Removed: $($o.principalDisplayName)"
    }
}
Complete-Step

#endregion
#region 6. Summary --------------------------------------------------------------------------

Complete-Run 'Done' ([ordered]@{
        'Tenant'           = "$($org.displayName) ($TenantId)"
        'App registration' = $settings.displayName
        'Application ID'   = $app.appId
        'Packagers group'  = $group.displayName
        'Group object ID'  = $group.id
    }) @($(if ($synced) { 'Add your packagers to the group in Active Directory, as direct members.' } else { 'Add your packagers to the group as direct members.' }), 'Run 2-Storage.ps1.')

#endregion

} catch {
    Write-Warn $_.Exception.Message
    Complete-Step 'failed'
    Complete-Run 'Stopped with an error' $null @('Fix the problem above and run this script again: it continues from where it stopped.')
    # Run from memory (decision #146): exit would close Cloud Shell itself.
    $global:LASTEXITCODE = 1; return
} finally {
    # End the Graph sign-in however the script ends.
    if (Get-Command Disconnect-MgGraph -ErrorAction SilentlyContinue) { Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null }
}
