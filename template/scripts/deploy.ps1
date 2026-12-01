<#
Deploys the Claude connector template in the 2 required steps.
  Step 1: Apex tools, block list (CMDT), permission sets. Runs the template's Apex tests.
  Step 2: the MCP server definition. It must be a separate deploy: the server can only
          reference the Apex class after the class is in the org.

Usage (run from the template\ folder):
  .\scripts\deploy.ps1 -Org <sandbox-alias>                # read-only server
  .\scripts\deploy.ps1 -Org <sandbox-alias> -Edit          # read + edit server
  .\scripts\deploy.ps1 -Org <sandbox-alias> -FeatureRows   # also deploy optional\feature-rows
  .\scripts\deploy.ps1 -Org <alias> -Step 1                # run one step only (1 or 2)
  -DryRun validates without saving; -Yes skips the confirmation prompt.
#>
param(
  [Parameter(Mandatory = $true)][string]$Org,
  [switch]$Edit,
  [switch]$FeatureRows,
  [ValidateSet('all', '1', '2')][string]$Step = 'all',
  [switch]$DryRun,
  [switch]$Yes
)
# Continue, not Stop: with Stop, Windows PowerShell 5.1 ends the script on any warning that sf writes to stderr.
# Every native call below checks $LASTEXITCODE instead.
$ErrorActionPreference = 'Continue'
function Stop-WithError([string]$Message) { [Console]::Error.WriteLine($Message); exit 2 }
if (-not (Test-Path 'sfdx-project.json')) { Stop-WithError 'Run this from the template\ folder.' }

Write-Host 'Target org:'
$display = (& sf org display --target-org $Org 2>$null) | Select-String -Pattern 'Username|Instance Url'
if ($LASTEXITCODE -ne 0 -or -not $display) { Stop-WithError "Org '$Org' is not logged in. Run: sf org login web --alias $Org" }
$display | ForEach-Object { Write-Host $_.Line }
$serverDir = if ($Edit) { 'server/read-write' } else { 'server/read-only' }
Write-Host "Server: $serverDir   Edit tool: $([bool]$Edit)   Feature rows: $([bool]$FeatureRows)   Dry run: $([bool]$DryRun)"
if (-not $Yes) {
  $confirm = Read-Host 'Type the org alias again to deploy'
  if ($confirm -ne $Org) { Write-Host 'Cancelled.'; exit 1 }
}
$dry = @(); if ($DryRun) { $dry = @('--dry-run') }

if ($Step -eq 'all' -or $Step -eq '1') {
  $sources = @('--source-dir', 'force-app'); $tests = @('--tests', 'ClaudeMcpQueryToolTest')
  if ($Edit) { $sources += @('--source-dir', 'optional/edit-tool'); $tests += @('--tests', 'ClaudeMcpRecordToolTest') }
  if ($FeatureRows) { $sources += @('--source-dir', 'optional/feature-rows') }
  Write-Host "`nStep 1/2: Apex, block list, permission sets (runs Apex tests)..."
  & sf project deploy start @sources --test-level RunSpecifiedTests @tests --target-org $Org --wait 30 @dry
  if ($LASTEXITCODE -ne 0) {
    [Console]::Error.WriteLine("`nStep 1 failed: nothing was saved (Salesforce deploys are all-or-nothing). Fix the error above and run the script again.")
    exit 1
  }
}

if ($Step -eq 'all' -or $Step -eq '2') {
  if ($DryRun -and $Step -eq 'all') {
    Write-Host "`nStep 2/2 skipped in a dry run: the server needs the Apex class from step 1 to exist in the org."
  } else {
    Write-Host "`nStep 2/2: MCP server definition ($serverDir)..."
    & sf project deploy start --source-dir $serverDir --target-org $Org --wait 30 @dry
    if ($LASTEXITCODE -ne 0) {
      [Console]::Error.WriteLine("`nStep 2 failed. Step 1 is already in the org. Fix the error above, then run only step 2: -Step 2")
      exit 1
    }
  }
}

Write-Host "`nNext: activate the server (Setup > MCP Servers), deactivate every other server,"
Write-Host "then run .\scripts\check-servers.ps1 -Org $Org"
