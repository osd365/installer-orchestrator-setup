<#
.SYNOPSIS
    OSD365 Installer Orchestrator setup, part 4 of 5: Azure Artifact Signing (optional).

.DESCRIPTION
    Lets your packagers sign every package with your organisation's
    verified name, so Windows and Microsoft Defender can confirm who made
    it. This part is optional: packagers can also sign with a certificate
    your organisation already has.

    If your organisation already has an Azure Artifact Signing account, the
    script offers to use it: only this product's certificate profile is
    added, from an identity validation your organisation has already
    completed, so there is no new account, no new monthly charge and no
    wait. Its other profiles are left as they are.

    A new account needs Microsoft to verify your organisation first, so this
    script then runs twice:

      First run
        1. Lets the subscription use Azure Artifact Signing.
        2. Creates an Azure Artifact Signing account.
        3. Tells you how to request identity validation in the Azure portal.

      Microsoft then checks your organisation's details. This can take
      from a day to a few weeks.

      Second run, with -IdentityValidationId
        4. Creates a Public Trust (or Private Trust) certificate profile from
           the validation.
        5. Gives the packagers group Microsoft's Artifact Signing Certificate
           Profile Signer role on that one profile, so they can sign with it.
           Other profiles in the account stay out of their reach.

    No certificate or key ever leaves Microsoft's service: packages are
    signed there, and each certificate lasts only a few days.

    Public Trust (the default, and recommended) chains to a root every
    Windows device already trusts; your application control policies still
    decide what may run. Private Trust is for organisations that sign only for their own
    devices: its signatures are trusted where your device policy names your
    organisation's Private Trust identity, which this script shows you at
    the end. Choose with -Trust, or answer when asked.

    Nothing changes until you have seen the plan and typed Y. Run with
    -WhatIf to see the plan only. Safe to run again: it remembers the
    profile name you chose on the first run.

.PARAMETER AccountName
    An existing Azure Artifact Signing account to use, or the name for a new
    one: 3 to 24 letters, numbers and hyphens, unique in all of Azure.
    Default: the account set up before; otherwise the script lists your
    existing ones and offers a new name starting with osd365io-sign.

.PARAMETER ProfileName
    Name for the certificate profile, 5 to 100 letters, numbers and
    hyphens. Default: the name chosen on the first run, or osd365io-packages.

.PARAMETER Trust
    Public (the default) or Private. Asked when the account has no
    certificate profile for this product yet. Private needs a Private
    identity validation, which Microsoft checks against your Azure tenant
    only and usually completes much faster than Public.

.PARAMETER IdentityValidationId
    The Identity validation ID shown in the Azure portal once Microsoft
    has completed your organisation's validation. Needed on the second run.

.PARAMETER ResourceGroup
    Resource group (created if it does not exist). Default: osd365io.

.PARAMETER Location
    Azure region. Azure Artifact Signing is offered in a limited set of regions,
    for example eastus, westus2, westeurope and northeurope. Default: westus2.

.PARAMETER Sku
    Basic (the default) or Premium. Premium allows more certificate
    profiles and signatures each month.

.PARAMETER PackagersGroupId
    Object ID of the packagers group. Default: the group part 1 set up.

.PARAMETER Subscription
    Subscription to use. Default: the one Azure Cloud Shell is using.

.PARAMETER Yes
    Make the changes without asking, accepting every suggested name.

.EXAMPLE
    ./4-Signing.ps1
    First run: creates the account and explains identity validation.

.EXAMPLE
    ./4-Signing.ps1 -IdentityValidationId 00000000-0000-0000-0000-000000000000
    Second run: creates the certificate profile and gives packagers access.

.NOTES
    Run by:  Owner of the subscription, or of the resource group. Requesting
             identity validation in the portal also needs the Artifact
             Signing Identity Verifier role.
    Runs in: Azure Cloud Shell (PowerShell). After you agree to the plan, the
             Azure CLI's artifact-signing extension is added to your Cloud
             Shell if it is not there yet.
    Report:  Every run saves a run report (HTML) in ~/osd365io-setup-reports.
    Product: OSD365 Installer Orchestrator. Setup pack, part 4.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidatePattern('^[a-zA-Z][a-zA-Z0-9-]{2,23}$')] [string] $AccountName,
    [ValidatePattern('^[a-zA-Z][a-zA-Z0-9-]{4,99}$')] [string] $ProfileName = 'osd365io-packages',
    [ValidatePattern('^[0-9a-fA-F-]{36}$')] [string] $IdentityValidationId,
    [ValidateSet('Public', 'Private')] [string] $Trust = 'Public',
    [string] $ResourceGroup = 'osd365io',
    [string] $Location = 'westus2',
    [ValidateSet('Basic', 'Premium')] [string] $Sku = 'Basic',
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

# Artifact Signing Certificate Profile Signer, a built-in Azure role: sign
# with the profile it is given on. Same ID everywhere.
$Signer = '2837e146-70d7-4cfd-ad55-7efa6464f958'

# Public or Private, asked once when this product's profile is still to be
# made; -Trust or an earlier run's choice is used without asking.
function Read-Trust {
    if ($script:TrustGiven -or $Yes -or ($account -and $account.tags.'osd365io-trust')) { return $Trust }
    Write-Title 'Public or Private Trust?'
    Write-Note '1. Public (recommended): Windows recognises the signature on every device. Microsoft checks your organisation''s legal details first.'
    Write-Note '2. Private: only for packages you deploy to your own devices. Devices trust them through a policy you set, and'
    Write-Note '   Microsoft checks only your Azure tenant. Choose it if you sign with App Control for Business in mind.'
    while ($true) {
        $answer = (Read-Host '    1 or 2 (press Enter for 1)').Trim()
        if ($answer -in '', '1') { return 'Public' }
        if ($answer -eq '2') { return 'Private' }
        Write-Warn 'Type 1 or 2.'
    }
}
$script:TrustGiven = $PSBoundParameters.ContainsKey('Trust')

# The certificate profile type for each kind of trust (decision #135).
$ProfileTypes = @{ Public = 'PublicTrust'; Private = 'PrivateTrust' }

try {

#region 1. Where -------------------------------------------------------------------

Start-Run 'Part 4 of 5: Azure Artifact Signing (optional)' 'signing'
Start-Step 'Finding the subscription and the packagers group'
$Target = Get-Target $Subscription
Write-Done "Signed in as $($Target.User)"
Write-Note "Subscription: $($Target.SubName) ($($Target.Sub))"
$group = Find-PackagersGroup $PackagersGroupId
Write-Done "Packagers group: $($group.displayName) ($($group.id))"

#endregion
#region 2. Look at what is there already ------------------------------------------

Start-Step 'Checking what is already set up'

# Looked up with Azure's general resource commands, so nothing is installed
# before you have agreed to the plan.
$type = 'Microsoft.CodeSigning/codeSigningAccounts'
$account = $null; $byTagOnly = $false
if ($AccountName) {
    $account = Find-Az resource show --resource-group $ResourceGroup --resource-type $type --name $AccountName --subscription $Target.Sub
} else {
    # The account set up before: tagged by this pack AND with the packagers
    # group already able to sign with its profile. A tagged account without
    # that is only used once you confirm.
    $tagged = @(Invoke-Az resource list --tag "$PackTag=signing" --query "[?type=='$type']" --subscription $Target.Sub)
    $ours = @($tagged | Where-Object { $p = $_.tags.'osd365io-profile'
            $p -and (Get-RoleHolders "$($_.id)/certificateProfiles/$p" $Signer | Where-Object { $_.properties.principalId -eq $group.id }) })
    if ($ours.Count -gt 1) { throw "$($ours.Count) signing accounts are set up for this packagers group ($($ours.name -join ', ')). Run again with -AccountName to choose one." }
    if ($ours.Count -eq 1) { $pick = $ours[0] }
    elseif ($tagged.Count -gt 1) { throw "$($tagged.Count) signing accounts carry the OSD365 tag ($($tagged.name -join ', ')). Run again with -AccountName to choose one." }
    elseif ($tagged.Count -eq 1) { $pick = $tagged[0]; $byTagOnly = $true }
    else { $pick = $null }
    if ($pick) { $account = Invoke-Az resource show --ids $pick.id --subscription $Target.Sub }
}

# Not set up yet: your organisation may already have an Azure Artifact Signing
# account, with its identity validation done. Its own certificate profiles are
# left as they are; only this product's profile is added, so there is no new
# account, no new monthly charge and no wait for validation.
$shared = $false
if ($account) { $shared = $account.tags.'osd365io-shared' -eq 'yes' -or ($AccountName -and -not $account.tags.$PackTag) }
elseif (-not $AccountName -and -not $Yes) {
    $existing = @(Invoke-Az resource list --query "[?type=='$type']" --subscription $Target.Sub)
    if ($existing) {
        Write-Title 'Use an existing Azure Artifact Signing account, or create a new one?'
        for ($i = 0; $i -lt $existing.Count; $i++) { Write-Note "$($i + 1). $($existing[$i].name) ($($existing[$i].resourceGroup), $($existing[$i].location))" }
        while ($true) {
            $answer = (Read-Host '    Number of the account to use, or press Enter to create a new one').Trim()
            if (-not $answer) { break }
            if ($answer -match '^\d+$' -and [int]$answer -ge 1 -and [int]$answer -le $existing.Count) {
                $account = Invoke-Az resource show --ids $existing[[int]$answer - 1].id --subscription $Target.Sub
                $shared = $true
                break
            }
            Write-Warn "Type a number from 1 to $($existing.Count), or press Enter."
        }
    }
}

$certProfile = $null
if ($account) {
    $AccountName = $account.name; $ResourceGroup = $account.resourceGroup; $Location = $account.location
    Write-Done "Found the signing account: $AccountName ($ResourceGroup, $Location)"
    # The profile name chosen on the first run, recorded in a tag.
    if (-not $PSBoundParameters.ContainsKey('ProfileName') -and $account.tags.'osd365io-profile') { $ProfileName = $account.tags.'osd365io-profile' }
    # And the kind of trust chosen then.
    if (-not $PSBoundParameters.ContainsKey('Trust') -and $account.tags.'osd365io-trust' -in 'Public', 'Private') { $Trust = $account.tags.'osd365io-trust' }
    # In your own account, a name you type that is already one of your
    # certificate profiles is never taken over without asking.
    $profileAsked = $false
    if ($shared -and -not $account.tags.'osd365io-profile') {
        if (-not $Yes) { Write-Note 'Names: press Enter to accept each suggestion.' }
        while ($true) {
            if (-not $PSBoundParameters.ContainsKey('ProfileName') -or $profileAsked) {
                $ProfileName = Read-Name 'Certificate profile name' $ProfileName '^[a-zA-Z][a-zA-Z0-9-]{4,99}$' '5 to 100 letters, numbers and hyphens, starting with a letter.'
            }
            $profileAsked = $true
            $certProfile = Find-Az resource show --ids "$($account.id)/certificateProfiles/$ProfileName" --subscription $Target.Sub
            if (-not $certProfile) { break }
            if ($Yes) { throw "A certificate profile called '$ProfileName' already exists in $AccountName. Run again with another -ProfileName." }
            if (Read-Answer "    A certificate profile called '$ProfileName' already exists in $AccountName. Type Y to let packagers sign with it, or press Enter to choose another name") { break }
            $certProfile = $null
        }
    } else {
        $certProfile = Find-Az resource show --ids "$($account.id)/certificateProfiles/$ProfileName" --subscription $Target.Sub
    }
    if ($certProfile) {
        # A profile is only kept if it is what this setup would have made.
        $pp = $certProfile.properties
        $kind = $ProfileTypes.Keys | Where-Object { $ProfileTypes[$_] -eq $pp.profileType }
        if (-not $kind) { throw "The certificate profile '$ProfileName' is $($pp.profileType), which cannot sign packages. Choose another -ProfileName." }
        if ($PSBoundParameters.ContainsKey('Trust') -and $kind -ne $Trust) { throw "The certificate profile '$ProfileName' is $kind Trust, not $Trust Trust. Choose another -ProfileName." }
        # A validation named on the command line must be the one the profile
        # was made from (review 2bd64c0, setup finding 9).
        if ($IdentityValidationId -and "$($pp.identityValidationId)" -ne $IdentityValidationId) {
            throw "The certificate profile '$ProfileName' was made from identity validation $($pp.identityValidationId), not $IdentityValidationId. Choose another -ProfileName, or leave out -IdentityValidationId to keep it."
        }
        $Trust = $kind
        if ($pp.provisioningState -ne 'Succeeded' -or ($pp.status -and $pp.status -ne 'Active')) { Write-Warn "The certificate profile '$ProfileName' is $($pp.provisioningState) $($pp.status), so signing may fail until it is active." }
        Write-Done "Found the certificate profile: $ProfileName ($Trust Trust)"
    }
    $isOurs = $certProfile -and (Get-RoleHolders $certProfile.id $Signer | Where-Object { $_.properties.principalId -eq $group.id })
    if ($shared) { Write-Note 'Your organisation''s own account: its certificate profiles are left as they are.' }

    if (-not $certProfile) { $Trust = Read-Trust }

    # An identity validation your organisation has already completed in this
    # account, read from its existing profiles of the same kind, can be used at once.
    if (-not $certProfile -and -not $IdentityValidationId -and -not $Yes) {
        $known = @((Invoke-Arm GET "$($account.id)/certificateProfiles?api-version=2025-10-13").value |
                Where-Object { $_.properties.profileType -eq $ProfileTypes[$Trust] -and $_.properties.identityValidationId } |
                Group-Object { $_.properties.identityValidationId } | ForEach-Object { $_.Group[0] })
        if ($known) {
            Write-Title 'Use a completed identity validation?'
            for ($i = 0; $i -lt $known.Count; $i++) {
                $kp = $known[$i].properties
                Write-Note "$($i + 1). $($kp.identityValidationId)$(if ($kp.organization) { " ($($kp.organization))" }), used by profile $($known[$i].name)"
            }
            $answer = (Read-Host '    Number to use, an identity validation ID, or press Enter to decide later').Trim()
            if ($answer -match '^\d+$' -and [int]$answer -ge 1 -and [int]$answer -le $known.Count) { $IdentityValidationId = $known[[int]$answer - 1].properties.identityValidationId }
            elseif ($answer -match '^[0-9a-fA-F-]{36}$') { $IdentityValidationId = $answer }
        } else {
            $answer = (Read-Host '    If your organisation has completed identity validation in this account, paste its ID; otherwise press Enter').Trim()
            if ($answer -match '^[0-9a-fA-F-]{36}$') { $IdentityValidationId = $answer }
        }
    }
} else {
    Write-Note 'No signing account yet: one will be created.'
    $Trust = Read-Trust
}

if (-not $Yes -and -not $profileAsked -and (-not $account -or -not $certProfile)) { Write-Note 'Names: press Enter to accept each suggestion.' }
if (-not $account) {
    if (-not $PSBoundParameters.ContainsKey('ResourceGroup')) {
        $ResourceGroup = Read-Name 'Resource group' $ResourceGroup '^[A-Za-z0-9._()-]{1,90}$' 'Up to 90 letters, numbers, dots, hyphens, underscores and brackets.'
    }
    if (-not $PSBoundParameters.ContainsKey('Location')) {
        $Location = Read-Name 'Azure region (for example eastus, westus2, westeurope, northeurope)' $Location '^[a-z0-9]+$' 'A region name such as westus2.'
    }
    # A new name, with a random ending so it is very unlikely to be taken.
    if (-not $AccountName) {
        $AccountName = Read-Name 'Signing account name' "osd365io-sign-$(New-Suffix)" '^[a-zA-Z][a-zA-Z0-9-]{2,23}$' '3 to 24 letters, numbers and hyphens, starting with a letter.'
    }
}
if (-not $certProfile -and -not $profileAsked -and -not $PSBoundParameters.ContainsKey('ProfileName') -and -not ($account -and $account.tags.'osd365io-profile')) {
    $ProfileName = Read-Name 'Certificate profile name' $ProfileName '^[a-zA-Z][a-zA-Z0-9-]{4,99}$' '5 to 100 letters, numbers and hyphens, starting with a letter.'
}
# An account found only by its tag is confirmed by name before the packagers
# group is given signing rights in it (while it waits for validation, nothing
# is granted, so nothing needs confirming).
if ($account -and $byTagOnly -and -not $isOurs -and ($certProfile -or $IdentityValidationId)) { Confirm-Adoption 'signing account' $AccountName }
Complete-Step

#endregion
#region 3. Show the plan and ask ----------------------------------------------------

$plan = @([pscustomobject]@{ Action = $(if ($account) { 'Use' } else { 'Create' }); Item = 'Signing account'; Detail = "$AccountName in $ResourceGroup ($Location)$(if (-not $account) { ", $Sku" })$(if ($shared) { ', your own: its profiles left as they are' })" })
if ($shared) { $plan += [pscustomobject]@{ Action = 'Add'; Item = 'Tags'; Detail = 'osd365io tags on the account, so the pack can find it again' } }
if ($certProfile) {
    $plan += [pscustomobject]@{ Action = 'Keep'; Item = 'Certificate profile'; Detail = "$ProfileName ($Trust Trust)" }
} elseif ($IdentityValidationId) {
    $plan += [pscustomobject]@{ Action = 'Create'; Item = 'Certificate profile'; Detail = "$ProfileName ($Trust Trust) from validation $IdentityValidationId" }
} else {
    $plan += [pscustomobject]@{ Action = 'Later'; Item = 'Certificate profile'; Detail = "$ProfileName ($Trust Trust), after Microsoft validates your organisation (instructions follow)" }
}
if ($certProfile -or $IdentityValidationId) {
    $plan += [pscustomobject]@{ Action = 'Grant'; Item = 'Access'; Detail = "$($group.displayName): Certificate Profile Signer on $ProfileName only" }
}
if (-not $account -or ($IdentityValidationId -and -not $certProfile)) {
    $plan += [pscustomobject]@{ Action = 'Install'; Item = 'Azure CLI extension'; Detail = 'artifact-signing, in your Cloud Shell only' }
}
if (-not (Confirm-Plan $plan)) { return }

#endregion
#region 4. The signing account --------------------------------------------------------

Start-Step 'The signing account'
Use-Provider 'Microsoft.CodeSigning'
Use-ResourceGroup $ResourceGroup $Location
if (-not $account -or ($IdentityValidationId -and -not $certProfile)) {
    # The Azure CLI's Azure Artifact Signing commands come as an extension;
    # this adds it to your Cloud Shell (it changes nothing in Azure).
    Invoke-Az extension add --name artifact-signing --upgrade --yes | Out-Null
}
if (-not $account) {
    $account = Invoke-Az artifact-signing create --name $AccountName --resource-group $ResourceGroup --location $Location `
        --sku $Sku --tags "$PackTag=signing" "osd365io-profile=$ProfileName" "osd365io-trust=$Trust" "osd365io-shared=no" --subscription $Target.Sub
    Write-Done "Created: $AccountName"
} else {
    Write-Done "Used: $AccountName"
}
Add-PackTag $account.id @("$PackTag=signing", "osd365io-profile=$ProfileName", "osd365io-trust=$Trust", "osd365io-shared=$(if ($shared) { 'yes' } else { 'no' })")
Complete-Step

#endregion
#region 5. Identity validation, then the certificate profile --------------------------

if (-not $certProfile -and -not $IdentityValidationId) {
    Start-Step 'Identity validation, in the Azure portal'
    # Requesting validation needs Microsoft's Identity Verifier role on the
    # account, which Owner does not include. Offered to you, the person
    # running this, and to nobody else.
    $verifier = '4339b7cf-9826-4e41-b4ed-c7f4505dac08'
    $claims = (Get-Token 'arm').Split('.')[1].Replace('-', '+').Replace('_', '/')
    $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($claims + '=' * ((4 - $claims.Length % 4) % 4))) | ConvertFrom-Json
    if (-not (Get-RoleHolders $account.id $verifier | Where-Object { $_.properties.principalId -eq $claims.oid })) {
        # Said plainly: the role lasts, covers the whole account and lets its
        # holder renew and delete validations too (review 2bd64c0, setup
        # finding 23).
        Write-Note 'Requesting identity validation needs the Artifact Signing Identity Verifier role. It stays until'
        Write-Note 'you remove it, covers every validation in this account, and also lets its holder renew and delete'
        Write-Note 'validations. Remove it in Access control (IAM) once validation is complete if you prefer.'
        if (-not $Yes -and (Read-Answer "    Give yourself ($($Target.User)) the Artifact Signing Identity Verifier role on this account? Type Y")) {
            $body = @{ properties = @{ roleDefinitionId = "/subscriptions/$($Target.Sub)/providers/Microsoft.Authorization/roleDefinitions/$verifier"; principalId = $claims.oid; principalType = 'User' } }
            Invoke-Arm PUT "$($account.id)/providers/Microsoft.Authorization/roleAssignments/$([guid]::NewGuid())?api-version=2022-04-01" $body | Out-Null
            Write-Done "You have Artifact Signing Identity Verifier on $AccountName (it can take a few minutes to apply)"
        } else {
            Write-Note 'You need the Artifact Signing Identity Verifier role on the account: Access control (IAM) > Add role assignment.'
        }
    } else { Write-Done 'You have the Artifact Signing Identity Verifier role on this account' }
    if ($shared) { Write-Note 'If your organisation has already completed identity validation in this account, run again and give its ID; otherwise:' }
    Write-Note "1. Open the signing account '$AccountName' in the Azure portal."
    Write-Note "2. Choose Objects > Identity validations > New identity > Organization > $Trust."
    if ($Trust -eq 'Public') { Write-Note '3. Enter your organisation''s legal details exactly as registered, and submit.' }
    else { Write-Note '3. Fill in the form. The Organizational unit (for example Application Packaging) appears in the certificate''s name.' }
    Write-Note '4. When the status shows Completed, copy its Identity validation ID and run part 4 again'
    Write-Note '   with -IdentityValidationId <the ID>: the Azure Artifact Signing page of the setup'
    Write-Note '   documentation has the line to paste.'
    Write-Note 'Validation can take from a day to a few weeks. Everything else in setup can go ahead meanwhile.'
    Complete-Run 'Waiting for identity validation' ([ordered]@{
            'Signing account'     = "$AccountName ($Location)"
            'Certificate profile' = "$ProfileName (made on the second run)"
        }) @('Request identity validation in the Azure portal, as above.', 'When it is Completed, run part 4 again with -IdentityValidationId <the ID>, using the second line on the Azure Artifact Signing page of the setup documentation.')
    return
}

Start-Step 'The certificate profile'
if (-not $certProfile) {
    # Public Trust: the signature shows your organisation's validated name as
    # the publisher and chains to a certificate authority Windows trusts.
    # Private Trust: trusted only where your device policy names your
    # organisation's Private Trust identity (decision #138).
    $certProfile = Invoke-Az artifact-signing certificate-profile create --account-name $AccountName --resource-group $ResourceGroup `
        --name $ProfileName --profile-type $ProfileTypes[$Trust] --identity-validation-id $IdentityValidationId --subscription $Target.Sub
    Write-Done "Created: $ProfileName"
} else {
    Write-Done "Used: $ProfileName"
}
Complete-Step

#endregion
#region 6. Access -----------------------------------------------------------------------

Start-Step 'Access for the packagers group'
# On the one certificate profile only: other profiles in the account stay
# out of reach.
Grant-Role $Signer 'Certificate Profile Signer' $certProfile.id $group
Write-Note 'Access can take a few minutes to reach packagers who are already signed in.'
Complete-Step

#endregion
#region 7. Summary ------------------------------------------------------------------------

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
$identities = @()
if ($Trust -eq 'Private') {
    $liveProfile = Find-Az resource show --ids $certProfile.id --subscription $Target.Sub
    if (-not $liveProfile) { $liveProfile = $certProfile }
    $identities = @(Get-ProfileIdentity $account.id $liveProfile)
    Start-Step 'Private Trust identity value, for your devices'
    if ($identities) {
        Write-Note 'Devices trust these packages only where the Intune or Group Policy setting'
        Write-Note '"Trust your organisation''s Private Trust signatures" lists this value. It belongs to this'
        Write-Note 'certificate profile alone, so other Private profiles in your organisation stay untrusted:'
        $identities | ForEach-Object { Write-Done $_ }
    } else {
        Write-Warn 'The identity value could not be read from the profile''s certificate. A new profile gets its first certificate within a few minutes: run this script again then. Part 5 will not write the connection file without it.'
    }
    Complete-Step $(if ($identities) { 'done' } else { 'warning' })
}

$summary = [ordered]@{
    'Signing account'     = "$AccountName ($Location)"
    'Certificate profile' = "$ProfileName ($Trust Trust)"
    'Signing address'     = $account.properties.accountUri
}
if ($identities) { $summary['Identity value'] = $identities -join ', ' }
Complete-Run 'Done' $summary @(@('Run 5-Connect-Packagers.ps1.') + @(if ($Trust -eq 'Private') { 'Set "Trust your organisation''s Private Trust signatures" on your devices, with the value above.' }))

#endregion

} catch {
    Write-Warn $_.Exception.Message
    Complete-Step 'failed'
    Complete-Run 'Stopped with an error' $null @('Fix the problem above and run this script again: it continues from where it stopped.')
    # Run from memory (decision #146): exit would close Cloud Shell itself.
    $global:LASTEXITCODE = 1; return
}
