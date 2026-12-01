<#
Lists the org's hosted MCP servers and whether each is active.
Exits 1 if an active server is neither one of this template's servers nor named with -Allow:
every active server is reachable by every user your External Client App authorizes, and only the
template's servers apply your block list. Exits 2 if the list could not be read or checked.

Usage: .\scripts\check-servers.ps1 -Org <alias> [-Api 67.0] [-Allow <server>[,<server>...]]
  -Api       67.0 or later (earlier versions return NOT_FOUND)
  -Allow     servers you use on purpose, e.g. sobject-reads (Path 1B) or platform.sobject-reads
  -FromFile  check a saved JSON response instead of calling the org (for tests)
#>
param(
  [string]$Org = '',
  [string]$Api = '67.0',
  [string]$Allow = '',
  [string]$FromFile = ''
)
$ErrorActionPreference = 'Continue'
function Stop-WithError([string]$Message) { [Console]::Error.WriteLine($Message); exit 2 }

if ($FromFile) {
  $raw = Get-Content -Raw -LiteralPath $FromFile
} else {
  if (-not $Org) { Stop-WithError 'Missing -Org <alias>' }
  $raw = (& sf api request rest "/services/data/v$Api/api-catalog/mcp-servers" --target-org $Org 2>$null) | Out-String
  if ($LASTEXITCODE -ne 0) { Stop-WithError "Could not read the server list from $Org (is the org authorized, and is -Api 67.0 or later?)." }
}
try { $data = $raw | ConvertFrom-Json -ErrorAction Stop } catch { Stop-WithError "Unexpected response:`n$($raw.Substring(0, [Math]::Min(500, $raw.Length)))" }

# Standard servers are named "platform.<name>"; -Allow accepts the name with or without that prefix.
function Normalize([string]$Value) { return ("$Value".Trim().ToLower() -replace '^platform\.', '') }
$templateServers = @('claudemcpreadonly', 'claudemcpreadwrite')
$allowed = @($Allow -split ',' | ForEach-Object { Normalize $_ } | Where-Object { $_ })

$script:servers = New-Object System.Collections.ArrayList
$script:morePages = $false
function Find-Servers($node) {
  if ($null -eq $node) { return }
  if ($node -is [System.Array]) { foreach ($item in $node) { Find-Servers $item }; return }
  if ($node -is [PSCustomObject]) {
    $names = $node.PSObject.Properties.Name
    # Any object with an "active" flag counts as a server, whatever else it has (fail closed on new shapes).
    if ($names -contains 'active') {
      [void]$script:servers.Add($node); return
    }
    foreach ($p in $node.PSObject.Properties) {
      if ($p.Name -match 'next' -and $p.Value) { $script:morePages = $true }
      Find-Servers $p.Value
    }
  }
}
Find-Servers $data
if ($script:servers.Count -eq 0) { Stop-WithError "No servers found in the response:`n$raw" }

$bad = New-Object System.Collections.ArrayList
Write-Host 'ACTIVE  SOURCE    NAME                                URL'
foreach ($s in $script:servers) {
  $name = @($s.name, $s.developerName, $s.apiName, $s.label, '?') | Where-Object { $_ } | Select-Object -First 1
  $active = -not (($s.active -eq $false) -or ("$($s.active)".Trim().ToLower() -eq 'false'))
  $source = if ($s.source) { "$($s.source)".ToUpper() } else { 'UNKNOWN' }
  Write-Host ('{0}  {1}  {2}  {3}' -f ($(if ($active) { 'yes   ' } else { 'no    ' })), $source.PadRight(8), "$name".PadRight(34), $s.serverUrl)
  # A template server must match by exact name AND be a custom server; anything else needs -Allow.
  $expected = (($templateServers -contains "$name".Trim().ToLower()) -and $source -eq 'CUSTOM') -or ($allowed -contains (Normalize $name))
  if ($active -and -not $expected) { [void]$bad.Add([PSCustomObject]@{ Name = "$name"; Source = $source }) }
}
if ($script:morePages) {
  [Console]::Error.WriteLine("`nINCOMPLETE: the response has more pages, and this script reads only the first one.")
  [Console]::Error.WriteLine('Check every server in Setup > MCP Servers (Salesforce Servers and External Servers tabs).')
  exit 2
}
if ($bad.Count -gt 0) {
  Write-Host "`nFAIL: $($bad.Count) unexpected active server(s):"
  foreach ($b in $bad) {
    $kind = switch ($b.Source) { 'STANDARD' { 'a Salesforce standard server' } 'CUSTOM' { 'a custom server that is not part of this template' } default { "a server of unknown source ($($b.Source))" } }
    Write-Host "  - $($b.Name): $kind"
  }
  Write-Host 'Users of your External Client App can reach every active server, and these do not apply your block list.'
  Write-Host 'Deactivate them (Setup > MCP Servers), or pass -Allow <name> if you use one on purpose.'
  exit 1
}
$suffix = if ($allowed.Count) { " (this template's servers and $($allowed -join ', '))." } else { " (this template's servers)." }
Write-Host "`nOK: only expected servers are active$suffix"
Write-Host 'Also check the External Servers tab in Setup > MCP Servers: this list may not include them.'
exit 0
