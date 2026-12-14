<#
.SYNOPSIS
    OSD365 Installer Orchestrator setup, part 3 of 5: Microsoft Foundry.

.DESCRIPTION
    Sets up the AI that reads installers and does the packaging work, in
    your own Azure subscription, or repairs it if it already exists:

      1. A Microsoft Foundry resource. If your organisation already has one,
         the script offers to use it: only this product's project and any
         missing models are added, and its own projects, deployments and
         settings (keys included) are left as they are. A new resource is
         reached by signing in only: keys are off from the moment it is
         created.

      2. A Foundry project. Its address is what the app connects to.

      3. Every capable Claude and OpenAI model offered in your region,
         looked up when the script runs: the newest of each top family
         (for example Claude Opus and Sonnet, OpenAI GPT). Small, fast and
         specialised models are left out because they give poor results
         for this work, and so are previews. You see the list before
         anything is deployed, and packagers choose between them in the app.
         A deployment costs nothing until it is used.

      4. Access for the packagers group: Microsoft's Foundry User role on
         the Foundry resource this setup made, or, in your organisation's
         own resource, on the product's project only.

    Where the AI's work is processed. You choose, and the plan shows it:
      Global     Anywhere in Azure's worldwide network (Global Standard).
                 Every model is offered this way.
      DataZone   Within a data zone, such as the United States or the
                 European Union (Data Zone Standard). Offered in US and EU
                 regions, for some models.
      Region     In the resource's own region only (Standard). Offered for
                 few models.
    A model not offered the way you choose is left out and listed.

    Models hosted outside Azure. Some Claude models run only on Anthropic's
    own infrastructure, reached through Foundry: what the AI reads would
    then leave Azure. They are clearly marked and deployed only if you agree
    (or pass -IncludeOutsideAzure). If you say no, any already deployed are
    removed.

    About Claude: Claude models in Foundry are sold through the Azure
    Marketplace. Deploying one accepts Anthropic's offer on behalf of your
    organisation, which is why the script asks for your organisation's legal
    name, industry and country, and asks you to agree first. Use is billed by
    Microsoft to this subscription. Claude needs a subscription with a
    pay-as-you-go payment method (not a free trial, sponsored or credit-only
    subscription). Use -SkipClaude to deploy OpenAI only.

    Nothing changes until you have seen the plan and typed Y. Run with
    -WhatIf to see the plan only. Safe to run again: it finds the resource it
    set up before, deploys again any model that failed, and offers newer
    models when there are some.

.PARAMETER ResourceName
    An existing Foundry resource to use, or the name for a new one (it also
    forms the project's web address, so it must be unique in all of Azure).
    Default: the resource set up before; otherwise the script lists your
    existing ones and offers a new name starting with osd365io-ai.

.PARAMETER ProjectName
    Name for the project. Default: installer-orchestrator.

.PARAMETER ResourceGroup
    Resource group (created if it does not exist). Default: osd365io.

.PARAMETER Location
    Azure region. Not every model is offered in every region; eastus2 and
    swedencentral offer both Claude and OpenAI models. Default: eastus2.

.PARAMETER Processing
    Where model requests may be processed: Global, DataZone or Region (see
    above). Default: what you chose before, or asked.

.PARAMETER Models
    Deploy only these of the capable models (by name, for example
    claude-opus-5-5) instead of all of them.

.PARAMETER IncludeOutsideAzure
    Deploy capable models hosted outside Azure (on Anthropic's own
    infrastructure) without asking. By default the script asks.

.PARAMETER AzureOnly
    Never deploy models hosted outside Azure, and remove any already
    deployed, without asking.

.PARAMETER SkipClaude
    Do not deploy a Claude model.

.PARAMETER OrganisationName
    Your organisation's legal name, for the Claude Marketplace offer.

.PARAMETER Industry
    Your organisation's industry, for the Claude Marketplace offer: one of
    technology, finance, healthcare, education, retail, manufacturing,
    government, media or other.

.PARAMETER CountryCode
    Your organisation's two-letter country code, for example NZ or AU.

.PARAMETER PackagersGroupId
    Object ID of the packagers group. Default: the group part 1 set up.

.PARAMETER Subscription
    Subscription to use. Default: the one Azure Cloud Shell is using.

.PARAMETER Yes
    Make the changes without asking, accepting every suggested name. Models
    hosted outside Azure are then deployed only if you agreed before or pass
    -IncludeOutsideAzure.

.EXAMPLE
    ./3-Foundry.ps1 -OrganisationName 'Contoso Limited' -Industry technology -CountryCode NZ

.NOTES
    Run by:  Owner of the subscription, or of the resource group. The first
             time, the subscription may need to be allowed to use Foundry
             (Microsoft.CognitiveServices), which needs rights over the
             whole subscription.
    Runs in: Azure Cloud Shell (PowerShell). Nothing to install.
    Report:  Every run saves a run report (HTML) in ~/osd365io-setup-reports.
    Product: OSD365 Installer Orchestrator. Setup pack, part 3.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9-]{1,62}$')] [string] $ResourceName,
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$')] [string] $ProjectName = 'installer-orchestrator',
    [string] $ResourceGroup = 'osd365io',
    [string] $Location = 'eastus2',
    [ValidateSet('Global', 'DataZone', 'Region')] [string] $Processing,
    [string[]] $Models,
    [switch] $IncludeOutsideAzure,
    [switch] $AzureOnly,
    [switch] $SkipClaude,
    [string] $OrganisationName,
    [ValidateSet('technology', 'finance', 'healthcare', 'education', 'retail', 'manufacturing', 'government', 'media', 'other')]
    [string] $Industry,
    [ValidatePattern('^[A-Za-z]{2}$')] [string] $CountryCode,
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

# Foundry User (formerly Azure AI User), a built-in Azure role. Same ID everywhere.
$FoundryUser = '53ca6127-db72-4b80-b1b0-d745d6d5456d'

# The Azure Resource Manager version used for Foundry resources and models.
$FoundryApi = 'api-version=2025-10-01-preview'

# Where requests are processed, and the deployment kind for each.
$Skus = @{ Global = 'GlobalStandard'; DataZone = 'DataZoneStandard'; Region = 'Standard' }
$Places = @{ Global = 'anywhere in Azure'; DataZone = 'within the data zone'; Region = 'in this region only' }

#region Choosing models ----------------------------------------------------------

# Which models are "capable" is decided by a rule, not a fixed list, so the
# newest models are picked up as Microsoft adds them:
#
#   - Claude (Anthropic) and OpenAI GPT chat models only.
#   - Generally available (no previews), and offered here in the chosen
#     processing kind.
#   - Not small, fast or specialised models: Haiku, mini, nano, fast,
#     pro, codex, audio, image, realtime, transcribe, live and the like.
#   - The newest version of each family (Fable, Opus, Sonnet; GPT Sol,
#     Luna and so on), and only families in the publisher's newest
#     generation (so Claude 5 rather than Claude 4).
$Small = 'haiku|mini|nano|fast|pro|codex|audio|image|realtime|transcribe|tts|search|oss|embed|chat|live|translate|whisper|preview'

# 'claude-opus-5-5' is the family 'claude-opus', version 5.5, generation 5.
function Get-Family([string] $Name) { $Name -replace '-[0-9]+(?:[.-][0-9]+)*', '' }
function Get-NameVersion([string] $Name) {
    $n = @([regex]::Matches($Name, '(?<![0-9])[0-9]{1,2}(?![0-9])') | ForEach-Object { [int]$_.Value })
    [pscustomobject]@{ Major = $(if ($n.Count) { $n[0] } else { 0 }); Minor = $(if ($n.Count -gt 1) { $n[1] } else { 0 }) }
}
# Versions such as '2' and '10' or '2026-09-22', compared as numbers.
function Get-VersionKey([string] $Version) { [regex]::Replace($Version, '\d+', { $args[0].Value.PadLeft(10, '0') }) }

# Where a model runs. Microsoft documents Claude version 2 as hosted in Azure
# and version 1 as hosted by Anthropic; any other Claude version is treated
# as outside Azure until Microsoft documents it.
function Test-OutsideAzure([string] $Format, [string] $Version) { $Format -eq 'Anthropic' -and $Version -ne '2' }

function Select-CapableModels([object[]] $Catalogue, [string] $Format, [string] $Pattern, [string] $Sku) {
    $ok = @($Catalogue | Where-Object {
            $_.format -eq $Format -and $_.name -match $Pattern -and $_.name -notmatch $Small -and
            $_.lifecycleStatus -eq 'GenerallyAvailable' })
    if (-not $ok) { return }
    $newestGen = ($ok | ForEach-Object { (Get-NameVersion $_.name).Major } | Measure-Object -Maximum).Maximum
    $ok | Where-Object { (Get-NameVersion $_.name).Major -eq $newestGen } | Group-Object { Get-Family $_.name } | ForEach-Object {
        $newestName = $_.Group | Sort-Object { $v = Get-NameVersion $_.name; $v.Major * 100 + $v.Minor } -Descending |
            Select-Object -First 1 -ExpandProperty name
        # Of that model's versions: one offered in the chosen processing kind
        # first (review 2bd64c0, setup finding 27), then one hosted in Azure,
        # then the newest.
        $pick = $_.Group | Where-Object name -eq $newestName |
            Sort-Object { if ($_.skus | Where-Object name -eq $Sku) { 1 } else { 0 } },
                { if (Test-OutsideAzure $_.format $_.version) { 0 } else { 1 } }, { Get-VersionKey $_.version } -Descending |
            Select-Object -First 1
        $s = $pick.skus | Where-Object name -eq $Sku | Select-Object -First 1
        [pscustomobject]@{
            Name = $pick.name; Version = $pick.version; Format = $pick.format
            Offered = [bool]$s; Capacity = $(if ($s) { [math]::Max(1, [int]$s.capacity.default) } else { 0 })
            OutsideAzure = Test-OutsideAzure $pick.format $pick.version
        }
    }
}

#endregion

try {

#region 1. Where -----------------------------------------------------------------

Start-Run 'Part 3 of 5: Microsoft Foundry' 'foundry'
Start-Step 'Finding the subscription and the packagers group'
if ($AzureOnly -and $IncludeOutsideAzure) { throw 'Choose -AzureOnly or -IncludeOutsideAzure, not both.' }
$Target = Get-Target $Subscription
Write-Done "Signed in as $($Target.User)"
Write-Note "Subscription: $($Target.SubName) ($($Target.Sub))"
$group = Find-PackagersGroup $PackagersGroupId
Write-Done "Packagers group: $($group.displayName) ($($group.id))"

#endregion
#region 2. Look at what is there already ----------------------------------------

Start-Step 'Checking what is already set up'

# The resource set up before: tagged by this pack AND already holding the
# packagers group's role. A tagged resource without the role is only used
# once you confirm.
$account = $null
if ($ResourceName) {
    $account = Find-Az cognitiveservices account show --name $ResourceName --resource-group $ResourceGroup --subscription $Target.Sub
} else {
    $tagged = @(Invoke-Az resource list --tag "$PackTag=foundry" --query "[?type=='Microsoft.CognitiveServices/accounts']" --subscription $Target.Sub)
    # The role is on the resource, or only on the product's project in your
    # organisation's own resource (decision #147).
    $ours = @($tagged | Where-Object { $r = $_; @($r.id) + @(if ($r.tags.'osd365io-project') { "$($r.id)/projects/$($r.tags.'osd365io-project')" }) | Where-Object { Get-RoleHolders $_ $FoundryUser | Where-Object { $_.properties.principalId -eq $group.id } } })
    if ($ours.Count -gt 1) { throw "$($ours.Count) Foundry resources are set up for this packagers group ($($ours.name -join ', ')). Run again with -ResourceName to choose one." }
    if ($ours.Count -eq 1) { $pick = $ours[0] }
    elseif ($tagged.Count -gt 1) { throw "$($tagged.Count) Foundry resources carry the OSD365 tag ($($tagged.name -join ', ')). Run again with -ResourceName to choose one." }
    elseif ($tagged.Count -eq 1) { Confirm-Adoption 'Foundry resource' $tagged[0].name; $pick = $tagged[0] }
    else { $pick = $null }
    if ($pick) { $account = Invoke-Az cognitiveservices account show --name $pick.name --resource-group $pick.resourceGroup --subscription $Target.Sub }
}

# Not set up yet: your organisation may already have a Foundry resource. Its
# own projects, models and settings are left as they are; only this product's
# project (and any missing models) is added to it.
$shared = $false
if ($account) { $shared = $account.tags.'osd365io-shared' -eq 'yes' -or ($ResourceName -and -not $account.tags.$PackTag) }
elseif (-not $ResourceName -and -not $Yes) {
    $existing = @(Invoke-Az cognitiveservices account list --subscription $Target.Sub |
            Where-Object { $_.kind -eq 'AIServices' -and $_.properties.allowProjectManagement })
    if ($existing) {
        Write-Title 'Use an existing Foundry resource, or create a new one?'
        for ($i = 0; $i -lt $existing.Count; $i++) { Write-Note "$($i + 1). $($existing[$i].name) ($($existing[$i].resourceGroup), $($existing[$i].location))" }
        while ($true) {
            $answer = (Read-Host '    Number of the resource to use, or press Enter to create a new one').Trim()
            if (-not $answer) { break }
            if ($answer -match '^\d+$' -and [int]$answer -ge 1 -and [int]$answer -le $existing.Count) {
                $e = $existing[[int]$answer - 1]
                $account = Invoke-Az cognitiveservices account show --name $e.name --resource-group $e.resourceGroup --subscription $Target.Sub
                $shared = $true
                break
            }
            Write-Warn "Type a number from 1 to $($existing.Count), or press Enter."
        }
    }
}

$project = $null
$deps = @()
if ($account) {
    $ResourceName = $account.name; $ResourceGroup = $account.resourceGroup; $Location = $account.location
    Write-Done "Found the Foundry resource: $ResourceName ($ResourceGroup, $Location)"
    if (-not $account.properties.allowProjectManagement) {
        throw "The resource '$ResourceName' was made without project management, which cannot be turned on later. Choose a new -ResourceName."
    }
    if ($shared) { Write-Note 'Your organisation''s own resource: its projects, models and settings are left as they are.' }
    if (-not $account.properties.disableLocalAuth) {
        if ($shared) { Write-Warn 'Keys are on for this resource. They are left on, because other apps may use them; packagers sign in either way.' }
        else { Write-Warn 'Keys are on. Turning them off stops anything else that uses this resource with a key.' }
    }
    # Choices made before, recorded in tags.
    if (-not $PSBoundParameters.ContainsKey('ProjectName') -and $account.tags.'osd365io-project') { $ProjectName = $account.tags.'osd365io-project' }
    if (-not $Processing -and $account.tags.'osd365io-processing') { $Processing = $account.tags.'osd365io-processing' }
    # In your own resource, a name you type that is already one of your
    # projects is never taken over without asking.
    $projectAsked = $false
    if ($shared -and -not $account.tags.'osd365io-project') {
        if (-not $Yes) { Write-Note 'Questions: press Enter to accept each suggestion.' }
        while ($true) {
            if (-not $PSBoundParameters.ContainsKey('ProjectName') -or $projectAsked) {
                $ProjectName = Read-Name 'Project name' $ProjectName '^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$' 'Up to 64 letters, numbers, dots, hyphens and underscores.'
            }
            $projectAsked = $true
            $project = Find-Az cognitiveservices account project show --name $ResourceName --resource-group $ResourceGroup --project-name $ProjectName --subscription $Target.Sub
            if (-not $project) { break }
            if ($Yes) { throw "A project called '$ProjectName' already exists in $ResourceName. Run again with another -ProjectName." }
            if (Read-Answer "    A project called '$ProjectName' already exists in $ResourceName. Type Y to use it for packaging, or press Enter to choose another name") { break }
            $project = $null
        }
    } else {
        $project = Find-Az cognitiveservices account project show --name $ResourceName --resource-group $ResourceGroup --project-name $ProjectName --subscription $Target.Sub
    }
    $deps = @(Invoke-Az cognitiveservices account deployment list --name $ResourceName --resource-group $ResourceGroup --subscription $Target.Sub | ForEach-Object {
            [pscustomobject]@{ Name = $_.name; Model = $_.properties.model.name; Version = $_.properties.model.version; Format = $_.properties.model.format
                Sku = $_.sku.name; State = $_.properties.provisioningState
                OutsideAzure = Test-OutsideAzure $_.properties.model.format $_.properties.model.version } })
    # A tag can be changed by anyone allowed to tag the resource, so it alone
    # never makes a resource "ours": one holding other projects, or
    # deployments this setup would not have named, is treated as your
    # organisation's own (review 2bd64c0, setup finding 6).
    if (-not $shared) {
        $others = @(Invoke-Az cognitiveservices account project list --name $ResourceName --resource-group $ResourceGroup --subscription $Target.Sub |
                ForEach-Object { ($_.name -split '/')[-1] } | Where-Object { $_ -ne $ProjectName })
        $others += @($deps | Where-Object { $_.Name -ne $_.Model -and $_.Name -notmatch '-osd365io(-\d+)?$' } | ForEach-Object Name)
        if ($others) {
            $shared = $true
            Write-Warn "This resource holds things this setup did not make ($($others -join ', ')), so it is treated as your organisation's own: its keys and deployments are left as they are."
        }
    }
}

if (-not $Yes -and -not $projectAsked -and (-not $account -or -not $project -or -not $Processing)) { Write-Note 'Questions: press Enter to accept each suggestion.' }
if (-not $account) {
    Write-Note 'No Foundry resource yet: one will be created.'
    if (-not $PSBoundParameters.ContainsKey('ResourceGroup')) {
        $ResourceGroup = Read-Name 'Resource group' $ResourceGroup '^[A-Za-z0-9._()-]{1,90}$' 'Up to 90 letters, numbers, dots, hyphens, underscores and brackets.'
    }
    if (-not $PSBoundParameters.ContainsKey('Location')) {
        $Location = Read-Name 'Azure region (eastus2 and swedencentral offer Claude and OpenAI)' $Location '^[a-z0-9]+$' 'A region name such as eastus2.'
    }
    if (-not $ResourceName) {
        $ResourceName = Read-Name 'Foundry resource name (also its web address)' "osd365io-ai-$(New-Suffix)" '^[a-zA-Z0-9][a-zA-Z0-9-]{1,62}$' '2 to 63 letters, numbers and hyphens, starting with a letter or number.'
    }
}
if (-not $project -and -not $projectAsked -and -not $PSBoundParameters.ContainsKey('ProjectName')) {
    $ProjectName = Read-Name 'Project name' $ProjectName '^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$' 'Up to 64 letters, numbers, dots, hyphens and underscores.'
}
if (-not $Processing) {
    $Processing = Read-Name 'Where may the AI''s work be processed: Global (anywhere in Azure), DataZone (e.g. US or EU only) or Region (this region only)?' 'Global' '^(?i)(global|datazone|region)$' 'Global, DataZone or Region.'
    $Processing = @('Global', 'DataZone', 'Region') | Where-Object { $_ -eq $Processing }
}
$sku = $Skus[$Processing]
Write-Done "Processing: $($Places[$Processing]) ($sku)"
Complete-Step

#endregion
#region 3. Choose the models -----------------------------------------------------

Start-Step "Choosing the models offered in $Location"

# A new resource does not exist yet to ask, so the region's catalogue is read.
$catalogue = if ($account) {
    @(Invoke-Az cognitiveservices account list-models --name $ResourceName --resource-group $ResourceGroup --subscription $Target.Sub)
} else {
    @(Invoke-Az cognitiveservices model list --location $Location --subscription $Target.Sub | ForEach-Object {
            [pscustomobject]@{ name = $_.model.name; version = $_.model.version; format = $_.model.format; skus = $_.model.skus; lifecycleStatus = $_.model.lifecycleStatus } })
}

$capable = @()
if (-not $SkipClaude) { $capable += @(Select-CapableModels $catalogue 'Anthropic' '^claude-' $sku) }
$capable += @(Select-CapableModels $catalogue 'OpenAI' '^gpt-[0-9]' $sku)
if ($Models) {
    # Only the models named, and only from the capable ones.
    foreach ($n in $Models | Where-Object { $_ -notin $capable.Name }) { Write-Warn "$n is not one of the capable models offered here, so it is left out." }
    $capable = @($capable | Where-Object Name -in $Models)
}
foreach ($m in $capable | Where-Object { -not $_.Offered }) { Write-Warn "$($m.Name) is not offered $($Places[$Processing]) here, so it is left out." }
$chosen = @($capable | Where-Object Offered)

# Models hosted outside Azure: only with your agreement, which is recorded.
$outsideNew = @($chosen | Where-Object OutsideAzure)
$outsideHave = @($deps | Where-Object OutsideAzure)
$agreedBefore = $account -and $account.tags.'osd365io-outside-azure' -eq 'agreed'
$allowOutside = $false
if ($AzureOnly) { $allowOutside = $false }
elseif ($IncludeOutsideAzure) { $allowOutside = $true }
elseif ($outsideNew -or $outsideHave) {
    if ($WhatIfPreference) { $allowOutside = $true }       # -WhatIf shows them, marked
    elseif ($Yes) { $allowOutside = $agreedBefore }
    else {
        Write-Title 'Models hosted outside Azure'
        Write-Note "$((@($outsideNew.Name) + @($outsideHave.Name) | Select-Object -Unique) -join ', ') run on Anthropic's own infrastructure, reached through Foundry."
        Write-Note 'Installers and package details the AI reads with these models would leave Azure.'
        Write-Note 'Every other model runs inside Azure. Leave these out if your data must stay in Azure.'
        $allowOutside = Read-Answer '  Type Y to include them, or press Enter to leave them out'
    }
}
if (-not $allowOutside) { $chosen = @($chosen | Where-Object { -not $_.OutsideAzure }) }
if (-not $chosen) { throw "No suitable model can be deployed in $Location $($Places[$Processing]). Try -Location eastus2 or swedencentral, or -Processing Global." }
if (-not ($chosen | Where-Object Format -eq 'Anthropic') -and -not $SkipClaude) { Write-Warn "No Claude model will be deployed in $Location." }
if (-not ($chosen | Where-Object Format -eq 'OpenAI')) { Write-Warn "No OpenAI GPT model will be deployed in $Location." }

# What happens to each model. Any finished deployment of the same model,
# version and kind is used, whatever its name. In a resource this pack made,
# anything else under the model's name is deployed again; in your own
# resource, your deployments are never changed: a missing model is added
# under a name of its own.
$work = foreach ($m in $chosen) {
    $same = $deps | Where-Object { $_.Model -eq $m.Name -and $_.Version -eq $m.Version -and $_.Sku -eq $sku -and $_.State -eq 'Succeeded' } | Select-Object -First 1
    $d = $deps | Where-Object Name -eq $m.Name
    $deployment = $m.Name
    $action = if ($same) { $deployment = $same.Name; 'Keep' }
              elseif (-not $d) { 'Deploy' }
              elseif ($shared) {
                  # A name is never taken over in your resource, even one
                  # that looks like ours: the first free one is used.
                  $deployment = "$($m.Name)-osd365io"; $n = 1
                  while ($deps.Name -contains $deployment) { $n++; $deployment = "$($m.Name)-osd365io-$n" }
                  'Deploy' }
              elseif ($d.State -ne 'Succeeded') { 'Retry' } else { 'Update' }
    $m | Add-Member -NotePropertyName Action -NotePropertyValue $action -PassThru |
        Add-Member -NotePropertyName Deployment -NotePropertyValue $deployment -PassThru
}
# Deployments to remove: hosted outside Azure without your agreement. Never in
# your own resource; there they are simply not offered to packagers.
$remove = @(if (-not $allowOutside -and -not $shared) { $outsideHave })
foreach ($m in $work) { Write-Note "$($m.Action): $($m.Deployment)$(if ($m.Deployment -ne $m.Name) { " ($($m.Name))" })$(if ($m.OutsideAzure) { ' (hosted by Anthropic, outside Azure)' })" }
foreach ($r in $remove) { Write-Note "Remove: $($r.Name) (hosted outside Azure)" }

# Claude's Marketplace offer needs the organisation's details and your agreement.
$newClaude = @($work | Where-Object { $_.Format -eq 'Anthropic' -and $_.Action -ne 'Keep' })
if ($newClaude -and -not $WhatIfPreference) {
    Write-Title 'Claude: Azure Marketplace details'
    Write-Note 'Deploying Claude accepts Anthropic''s offer in the Azure Marketplace for your organisation.'
    Write-Note 'Use is billed by Microsoft to this subscription.'
    if (-not $OrganisationName -and -not $Yes) { $OrganisationName = (Read-Host '    Organisation''s legal name').Trim() }
    $industries = 'technology', 'finance', 'healthcare', 'education', 'retail', 'manufacturing', 'government', 'media', 'other'
    while ($Industry -notin $industries -and -not $Yes) { $Industry = (Read-Host "    Industry ($($industries -join ', '))").Trim().ToLower() }
    if (-not $CountryCode -and -not $Yes) { $CountryCode = (Read-Host '    Two-letter country code (for example NZ)').Trim() }
    if (-not ($OrganisationName -and $Industry -in $industries -and $CountryCode -match '^[A-Za-z]{2}$')) {
        throw 'The organisation''s name, industry and a two-letter country code are needed for Claude. Or run with -SkipClaude.'
    }
}
Complete-Step

#endregion
#region 4. Show the plan and ask -------------------------------------------------

$endpointHost = "$($ResourceName.ToLower()).services.ai.azure.com"
$plan = @(
    [pscustomobject]@{ Action = $(if ($account) { 'Use' } else { 'Create' }); Item = 'Foundry resource'; Detail = "$ResourceName in $ResourceGroup ($Location)$(if ($shared) { ', your own: settings left as they are' } else { ', keys off' })" }
    [pscustomobject]@{ Action = $(if ($project) { 'Use' } else { 'Create' }); Item = 'Project'; Detail = "$ProjectName (https://$endpointHost/api/projects/$ProjectName)" }
    [pscustomobject]@{ Action = 'Set'; Item = 'Processing'; Detail = "$($Places[$Processing]) ($sku)" }
)
foreach ($m in $work) {
    $where = if ($m.OutsideAzure) { 'hosted by Anthropic, outside Azure' } else { 'hosted in Azure' }
    $plan += [pscustomobject]@{ Action = $m.Action; Item = 'Model'; Detail = "$($m.Deployment)$(if ($m.Deployment -ne $m.Name) { ", $($m.Name)" }) ($where)" }
}
foreach ($r in $remove) { $plan += [pscustomobject]@{ Action = 'Remove'; Item = 'Model'; Detail = "$($r.Name) (hosted by Anthropic, outside Azure)" } }
if ($newClaude -and -not $WhatIfPreference) {
    $plan += [pscustomobject]@{ Action = 'Accept'; Item = 'Marketplace'; Detail = "Anthropic's offer for $OrganisationName ($Industry, $($CountryCode.ToUpper()))" }
}
if ($shared) { $plan += [pscustomobject]@{ Action = 'Add'; Item = 'Tags'; Detail = 'osd365io tags on the resource, so the pack can find it again' } }
$plan += [pscustomobject]@{ Action = 'Grant'; Item = 'Access'; Detail = $(if ($shared) { "$($group.displayName): Foundry User on the project $ProjectName only, never the rest of your resource" } else { "$($group.displayName): Foundry User on the Foundry resource" }) }
if (-not (Confirm-Plan $plan)) { return }

#endregion
#region 5. The Foundry resource and project --------------------------------------

Start-Step 'The Foundry resource and project'
Use-Provider 'Microsoft.CognitiveServices'
Use-ResourceGroup $ResourceGroup $Location

# The deployments packagers are offered (part 5 reads this list, so your
# other deployments in a shared resource are never handed to packagers).
$tags = @{ $PackTag = 'foundry'; 'osd365io-project' = $ProjectName; 'osd365io-processing' = $Processing
    'osd365io-outside-azure' = $(if ($allowOutside) { 'agreed' } else { 'refused' })
    'osd365io-shared' = $(if ($shared) { 'yes' } else { 'no' })
    'osd365io-models' = (@($work.Deployment) -join ',') }
if (-not $account) {
    # Created through Azure Resource Manager so that keys are off from the
    # first moment: there is never a time the resource can be used with a key.
    # customSubDomainName gives it its own web address (needed for signing in);
    # allowProjectManagement makes it a Foundry resource.
    $id = "/subscriptions/$($Target.Sub)/resourceGroups/$ResourceGroup/providers/Microsoft.CognitiveServices/accounts/$ResourceName"
    Invoke-Arm PUT "$id`?$FoundryApi" @{
        location = $Location; kind = 'AIServices'; sku = @{ name = 'S0' }; identity = @{ type = 'SystemAssigned' }; tags = $tags
        properties = @{ customSubDomainName = $ResourceName.ToLower(); allowProjectManagement = $true; disableLocalAuth = $true; publicNetworkAccess = 'Enabled' }
    } | Out-Null
    $deadline = (Get-Date).AddMinutes(20)
    do { Start-Sleep -Seconds 5; $state = (Invoke-Arm GET "$id`?$FoundryApi").properties.provisioningState }
    while ($state -notin 'Succeeded', 'Failed', 'Canceled' -and (Get-Date) -lt $deadline)
    if ($state -ne 'Succeeded') { throw "The Foundry resource ended as $state. Run this script again in a few minutes." }
    $account = Invoke-Az cognitiveservices account show --name $ResourceName --resource-group $ResourceGroup --subscription $Target.Sub
    Write-Done "Created: $ResourceName"
} else {
    # Changed only when needed: any change to a Foundry resource is a slow
    # update. Keys are left as they are on your own resource.
    if (-not $shared -and -not $account.properties.disableLocalAuth) {
        Invoke-Az resource update --ids $account.id --set properties.disableLocalAuth=true --subscription $Target.Sub | Out-Null
    }
    Add-PackTag $account.id @($tags.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })
    Write-Done "Used: $ResourceName"
}
Write-Done $(if ($shared -and -not $account.properties.disableLocalAuth) { 'Keys left as they are; packagers sign in' } else { 'Sign-in only, no keys' })

if (-not $project) {
    $project = Invoke-Az cognitiveservices account project create --name $ResourceName --resource-group $ResourceGroup `
        --project-name $ProjectName --location $Location --subscription $Target.Sub
    Write-Done "Project created: $ProjectName"
} else {
    Write-Done "Project used: $ProjectName"
}
Complete-Step

#endregion
#region 6. The models -------------------------------------------------------------

Start-Step 'The models'
# Each model is deployed through Azure Resource Manager directly, because the
# Claude Marketplace details (modelProviderData) are not yet accepted by every
# version of the Azure CLI. A Foundry resource takes one change at a time, so
# each deployment is finished (or given up after 20 minutes) before the next.
function Wait-Deployment([string] $Path) {
    $deadline = (Get-Date).AddMinutes(20)
    do {
        Start-Sleep -Seconds 5
        $state = try { (Invoke-Arm GET $Path).properties.provisioningState } catch { if ($_.Exception.Message -match '404|NotFound') { 'Gone' } else { throw } }
    } while ($state -in 'Creating', 'Accepted', 'Updating', 'Deleting' -and (Get-Date) -lt $deadline)
    $state
}
$failed = @()
foreach ($r in $remove) {
    $path = "$($account.id)/deployments/$($r.Name)?$FoundryApi"
    try {
        Invoke-Arm DELETE $path | Out-Null
        $state = Wait-Deployment $path
        if ($state -ne 'Gone') { throw "It is still there ($state)." }
        Write-Done "Removed: $($r.Name) (hosted outside Azure)"
    } catch {
        $failed += $r.Name
        Write-Warn "$($r.Name) (hosted outside Azure) could not be removed: $($_.Exception.Message) Remove it in the Foundry portal, or run this script again."
    }
}
foreach ($m in $work) {
    if ($m.Action -eq 'Keep') { Write-Done "Already deployed: $($m.Deployment)"; continue }
    $path = "$($account.id)/deployments/$($m.Deployment)?$FoundryApi"
    $body = @{
        sku        = @{ name = $sku; capacity = $m.Capacity }
        properties = @{ model = @{ format = $m.Format; name = $m.Name; version = $m.Version } }
    }
    if ($m.Format -eq 'Anthropic') {
        # These three details accept Anthropic's Marketplace offer.
        $body.properties.modelProviderData = @{ organizationName = $OrganisationName; industry = $Industry; countryCode = $CountryCode.ToUpper() }
    }
    try {
        # A deployment changing its kind, or one that failed, is replaced.
        if ($m.Action -in 'Retry', 'Update') {
            Invoke-Arm DELETE $path | Out-Null
            $gone = Wait-Deployment $path
            if ($gone -ne 'Gone') { throw "The earlier deployment could not be removed first ($gone)." }
        }
        Invoke-Arm PUT $path $body | Out-Null
        $state = Wait-Deployment $path
        if ($state -ne 'Succeeded') { throw "The deployment ended as $state." }
        Write-Done "Deployed: $($m.Deployment)"
    } catch {
        $failed += $m.Deployment
        $detail = if ($_.ErrorDetails.Message) { $_.ErrorDetails.Message } else { $_.Exception.Message }
        Write-Warn "$($m.Name) could not be deployed: $detail"
        Write-Note 'Common causes: no quota for this model (request it at https://aka.ms/oai/stuquotarequest),'
        Write-Note 'or, for Claude, a subscription that cannot buy from the Azure Marketplace. Fix it and run again.'
    }
}
Complete-Step

#endregion
#region 7. Access ------------------------------------------------------------------

Start-Step 'Access for the packagers group'
if ($shared) {
    # Your organisation's own resource: on the product's project only, so
    # packagers reach no other project, deployment or key (decision #147).
    # Every model is used through the project's address.
    Grant-Role $FoundryUser "Foundry User on the project $ProjectName" "$($account.id)/projects/$ProjectName" $group
    foreach ($o in Get-RoleHolders $account.id $FoundryUser | Where-Object { $_.properties.principalId -eq $group.id }) {
        Invoke-Arm DELETE "$($o.id)?api-version=2022-04-01" | Out-Null
        Write-Done "Removed the packagers group's access to the rest of the resource"
    }
} else {
    # A resource this setup made for packaging alone: on the whole resource
    # (decision #131).
    Grant-Role $FoundryUser 'Foundry User' $account.id $group
}
Write-Note 'Access can take a few minutes to reach packagers who are already signed in.'
Complete-Step

#endregion
#region 8. Summary ------------------------------------------------------------------

$ready = @($work | Where-Object Deployment -notin $failed | ForEach-Object Deployment)
Complete-Run $(if ($failed) { 'Done, with models to fix' } else { 'Done' }) ([ordered]@{
        'Foundry resource' = "$ResourceName ($Location)"
        'Project address'  = "https://$endpointHost/api/projects/$ProjectName"
        'Processing'       = "$($Places[$Processing]) ($sku)"
        'Models ready'     = $ready -join ', '
        'Models to fix'    = $(if ($failed) { $failed -join ', ' } else { 'none' })
    }) @($(if ($failed) { 'Fix the models above and run this script again.' }), 'Run 4-Signing.ps1 (optional), then 5-Connect-Packagers.ps1.' | Where-Object { $_ })

#endregion

} catch {
    Write-Warn $_.Exception.Message
    Complete-Step 'failed'
    Complete-Run 'Stopped with an error' $null @('Fix the problem above and run this script again: it continues from where it stopped.')
    # Run from memory (decision #146): exit would close Cloud Shell itself.
    $global:LASTEXITCODE = 1; return
}
