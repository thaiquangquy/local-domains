#Requires -Version 5.1
<#
.SYNOPSIS
    ldomain — Local Domain Manager (Windows)
.DESCRIPTION
    Maps .test hostnames to localhost ports via Caddy (reverse proxy)
    and the Windows hosts file (DNS). Registry at $HOME\.config\ldomain\registry.
.EXAMPLE
    ldomain add api.test:4444 ui.test:8080
    ldomain list
    ldomain remove api.test
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Constants  (env-var overrides allow test isolation without system changes)
# ---------------------------------------------------------------------------
$_home           = if ($env:LDOMAIN_TEST_HOME)       { $env:LDOMAIN_TEST_HOME }       else { $HOME }
$REGISTRY        = Join-Path $_home '.config\ldomain\registry'
$CONFIG_DIR      = Join-Path $_home '.config\ldomain'
$CADDYFILE       = Join-Path $CONFIG_DIR 'Caddyfile'
$HOSTS_FILE      = if ($env:LDOMAIN_TEST_HOSTS_FILE) { $env:LDOMAIN_TEST_HOSTS_FILE } else { 'C:\Windows\System32\drivers\etc\hosts' }
$HOSTS_MARKER    = '# ldomain'
$SELF_INSTALL_DIR = Join-Path $_home 'bin'

# ---------------------------------------------------------------------------
# Color helpers
# ---------------------------------------------------------------------------
function Write-Green  { param([string]$Msg) Write-Host $Msg -ForegroundColor Green  }
function Write-Red    { param([string]$Msg) Write-Host $Msg -ForegroundColor Red    }
function Write-Yellow { param([string]$Msg) Write-Host $Msg -ForegroundColor Yellow }

# ---------------------------------------------------------------------------
# Admin check
# ---------------------------------------------------------------------------
function Test-Admin {
    # In test mode, skip the admin check
    if ($env:LDOMAIN_TEST_MODE -eq '1') { return $true }
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Admin {
    if (-not (Test-Admin)) {
        Write-Red 'This operation modifies the Windows hosts file and requires Administrator privileges.'
        Write-Red 'Re-run PowerShell as Administrator.'
        exit 1
    }
}

# ---------------------------------------------------------------------------
# Registry helpers
# ---------------------------------------------------------------------------
function Get-RegistryLines {
    if (-not (Test-Path $REGISTRY)) { return @() }
    Get-Content $REGISTRY |
        Where-Object { $_ -notmatch '^\s*#' -and $_ -match '\S' }
}

function Test-DomainInRegistry {
    param([string]$Domain)
    if (-not (Test-Path $REGISTRY)) { return $false }
    return [bool](Select-String -Path $REGISTRY -Pattern "^${Domain}:" -Quiet)
}

# ---------------------------------------------------------------------------
# Invoke-CmdAdd
# ---------------------------------------------------------------------------
function Invoke-CmdAdd {
    param([string[]]$Entries)

    if ($Entries.Count -eq 0) {
        Write-Red 'Usage: ldomain add <domain:port> [domain:port ...]'
        exit 1
    }

    $anyValid = $false

    foreach ($arg in $Entries) {
        if ($arg -notmatch '^[a-z0-9._-]+\.[a-z]+:[0-9]+$') {
            Write-Red "Invalid format: '$arg'  (expected domain.tld:port)"
            continue
        }

        $domain = $arg -replace ':.*$', ''
        $port   = [int]($arg -replace '^.*:', '')

        if ($port -lt 1 -or $port -gt 65535) {
            Write-Red "Invalid port '$port' for '$domain'  (must be 1-65535)"
            continue
        }

        if (-not (Test-Path $CONFIG_DIR)) { New-Item -ItemType Directory -Path $CONFIG_DIR -Force | Out-Null }
        if (-not (Test-Path $REGISTRY))   { New-Item -ItemType File -Path $REGISTRY -Force | Out-Null }

        if (Test-DomainInRegistry $domain) {
            $lines = Get-Content $REGISTRY
            $lines = $lines | ForEach-Object {
                if ($_ -match "^${domain}:") { "${domain}:${port}" } else { $_ }
            }
            Set-Content -Path $REGISTRY -Value $lines -Encoding UTF8
            Write-Yellow "Updated: ${domain} -> port ${port}"
        } else {
            Add-Content -Path $REGISTRY -Value "${domain}:${port}" -Encoding UTF8
            Write-Green "Added: ${domain} -> port ${port}"
        }

        $anyValid = $true
    }

    if (-not $anyValid) { exit 1 }

    Invoke-CmdApply
}

# ---------------------------------------------------------------------------
# Invoke-CmdRemove
# ---------------------------------------------------------------------------
function Invoke-CmdRemove {
    param([string]$Domain)

    if ([string]::IsNullOrWhiteSpace($Domain)) {
        Write-Red 'Usage: ldomain remove <domain>'
        exit 1
    }

    if (-not (Test-DomainInRegistry $Domain)) {
        Write-Red "Domain not found in registry: $Domain"
        exit 1
    }

    $lines = Get-Content $REGISTRY | Where-Object { $_ -notmatch "^${Domain}:" }
    if ($null -eq $lines) { $lines = @() }
    Set-Content -Path $REGISTRY -Value $lines -Encoding UTF8

    Write-Green "Removed: $Domain"
    Invoke-CmdApply
}

# ---------------------------------------------------------------------------
# Invoke-CmdList
# ---------------------------------------------------------------------------
function Invoke-CmdList {
    $lines = @(Get-RegistryLines)
    if ($lines.Count -eq 0) {
        Write-Host 'No domains registered.'
        return
    }

    $count = 0
    foreach ($line in $lines) {
        $domain = $line -replace ':.*$', ''
        $port   = $line -replace '^.*:', ''
        Write-Host ('  {0,-40} ->  localhost:{1}' -f $domain, $port)
        $count++
    }
    Write-Host ''
    Write-Host "$count domain(s) registered."
}

# ---------------------------------------------------------------------------
# Invoke-GenerateCaddyfile
# ---------------------------------------------------------------------------
function Invoke-GenerateCaddyfile {
    if (-not (Test-Path $CONFIG_DIR)) { New-Item -ItemType Directory -Path $CONFIG_DIR -Force | Out-Null }

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('{')
    [void]$sb.AppendLine('  http_port 80')
    [void]$sb.AppendLine('}')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("# Generated by ldomain -- edit $REGISTRY instead")
    [void]$sb.AppendLine('')

    $lines = Get-RegistryLines
    foreach ($line in $lines) {
        $domain = $line -replace ':.*$', ''
        $port   = $line -replace '^.*:', ''
        [void]$sb.AppendLine("http://${domain} {")
        [void]$sb.AppendLine("  reverse_proxy localhost:${port}")
        [void]$sb.AppendLine('}')
        [void]$sb.AppendLine('')
    }

    # Write with LF line endings (Caddy cross-platform, consistent with bash version)
    $content = $sb.ToString() -replace "`r`n", "`n"
    [System.IO.File]::WriteAllText($CADDYFILE, $content, [System.Text.Encoding]::UTF8)
}

# ---------------------------------------------------------------------------
# Update-HostsFile  (requires Admin)
# ---------------------------------------------------------------------------
function Update-HostsFile {
    Assert-Admin

    # Read existing hosts, strip all ldomain-managed lines
    $existing = Get-Content $HOSTS_FILE -ErrorAction SilentlyContinue
    if ($null -eq $existing) { $existing = @() }
    $cleaned = $existing | Where-Object { $_ -notmatch [regex]::Escape($HOSTS_MARKER) }

    # Rebuild with current registry
    $sb = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $cleaned) { $sb.Add($line) }

    $lines = @(Get-RegistryLines)
    foreach ($line in $lines) {
        $domain = $line -replace ':.*$', ''
        $sb.Add("127.0.0.1`t${domain}`t${HOSTS_MARKER}")
    }

    $content = ($sb -join "`r`n") + "`r`n"
    [System.IO.File]::WriteAllText($HOSTS_FILE, $content, [System.Text.Encoding]::UTF8)

    Write-Green "Hosts file updated ($($lines.Count) domain(s))"
}

# ---------------------------------------------------------------------------
# Invoke-ReloadCaddy
# ---------------------------------------------------------------------------
function Invoke-ReloadCaddy {
    if (-not (Get-Command caddy -ErrorAction SilentlyContinue)) {
        Write-Red 'caddy not found in PATH. Run: ldomain --install-system'
        exit 1
    }

    $validateOutput = & caddy validate --config $CADDYFILE 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Red "Caddy config validation failed. Check $CADDYFILE"
        Write-Host $validateOutput
        exit 1
    }

    $running = Get-Process caddy -ErrorAction SilentlyContinue
    if ($running) {
        & caddy reload --config $CADDYFILE
    } else {
        & caddy start --config $CADDYFILE
    }

    if ($LASTEXITCODE -ne 0) {
        Write-Red 'Caddy failed to start/reload.'
        exit 1
    }
}

# ---------------------------------------------------------------------------
# Invoke-CmdApply
# ---------------------------------------------------------------------------
function Invoke-CmdApply {
    if (-not (Test-Path $CONFIG_DIR)) { New-Item -ItemType Directory -Path $CONFIG_DIR -Force | Out-Null }

    Invoke-GenerateCaddyfile
    Update-HostsFile
    Invoke-ReloadCaddy

    Write-Green 'Applied. Active domains:'
    $lines = Get-RegistryLines
    foreach ($line in $lines) {
        $domain = $line -replace ':.*$', ''
        $port   = $line -replace '^.*:', ''
        Write-Host "  http://${domain} -> localhost:${port}"
    }
}

# ---------------------------------------------------------------------------
# Invoke-CmdImport
# ---------------------------------------------------------------------------
function Invoke-CmdImport {
    $src = Join-Path $PWD '.local-domains'

    if (-not (Test-Path $src)) {
        Write-Red "No .local-domains file found in $PWD"
        exit 1
    }

    $entries = Get-Content $src |
        Where-Object { $_ -notmatch '^\s*#' -and $_ -match '\S' }

    if ($entries.Count -eq 0) {
        Write-Yellow "No entries found in $src"
        return
    }

    Invoke-CmdAdd -Entries $entries
}

# ---------------------------------------------------------------------------
# Invoke-InstallSystem  (requires Admin)
# ---------------------------------------------------------------------------
function Invoke-InstallSystem {
    Assert-Admin

    # --- Install Caddy via winget ---
    if (Get-Command caddy -ErrorAction SilentlyContinue) {
        Write-Yellow "Caddy already installed: $((Get-Command caddy).Source)"
    } else {
        Write-Host 'Installing Caddy via winget...'
        & winget install -e --id CaddyServer.Caddy --silent --accept-package-agreements --accept-source-agreements
        if ($LASTEXITCODE -ne 0) {
            Write-Red 'winget failed to install Caddy. Install manually: https://caddyserver.com/docs/install'
            exit 1
        }

        # Refresh PATH in current session
        $env:Path = [System.Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' +
                    [System.Environment]::GetEnvironmentVariable('Path', 'User')
    }

    # --- Reserve port 80 for the current user (avoids needing Admin on every Caddy start) ---
    Write-Host "Reserving http://+:80/ for $env:USERDOMAIN\$env:USERNAME ..."
    $aclOutput = & netsh http show urlacl url=http://+:80/ 2>&1
    if ($aclOutput -notmatch 'http\+:80') {
        & netsh http add urlacl url=http://+:80/ user="$env:USERDOMAIN\$env:USERNAME"
        if ($LASTEXITCODE -ne 0) {
            Write-Red 'Failed to reserve port 80. Caddy may need to run as Administrator.'
        }
    } else {
        Write-Yellow 'Port 80 URL ACL already exists.'
    }

    Write-Green 'System installation complete.'
    Invoke-VerifySetup
}

# ---------------------------------------------------------------------------
# Invoke-UninstallSystem  (requires Admin)
# ---------------------------------------------------------------------------
function Invoke-UninstallSystem {
    Assert-Admin

    # Remove all ldomain hosts entries
    Write-Host 'Removing ldomain entries from hosts file...'
    if (Test-Path $HOSTS_FILE) {
        $lines = Get-Content $HOSTS_FILE | Where-Object { $_ -notmatch [regex]::Escape($HOSTS_MARKER) }
        if ($null -eq $lines) { $lines = @() }
        Set-Content -Path $HOSTS_FILE -Value $lines -Encoding UTF8
    }

    # Remove port 80 URL ACL
    Write-Host 'Removing port 80 URL ACL...'
    & netsh http delete urlacl url=http://+:80/ 2>&1 | Out-Null

    Write-Yellow 'System config removed. Caddy package left installed.'
    Write-Yellow "Registry and Caddyfile left at $CONFIG_DIR"
}

# ---------------------------------------------------------------------------
# Invoke-InstallSelf
# ---------------------------------------------------------------------------
function Invoke-InstallSelf {
    if (-not (Test-Path $SELF_INSTALL_DIR)) {
        New-Item -ItemType Directory -Path $SELF_INSTALL_DIR -Force | Out-Null
    }

    $src  = $PSCommandPath
    $dest = Join-Path $SELF_INSTALL_DIR 'ldomain.ps1'
    Copy-Item -Path $src -Destination $dest -Force
    Write-Green "Installed script to $dest"

    # Create ldomain.cmd wrapper so 'ldomain' works without typing .ps1
    $cmdWrapper = Join-Path $SELF_INSTALL_DIR 'ldomain.cmd'
    Set-Content -Path $cmdWrapper -Value "@echo off`r`npowershell -ExecutionPolicy Bypass -File `"%~dp0ldomain.ps1`" %*" -Encoding ASCII
    Write-Green "Created wrapper: $cmdWrapper"

    # Add $SELF_INSTALL_DIR to user PATH if not already present
    $userPath = [System.Environment]::GetEnvironmentVariable('Path', 'User')
    if ($userPath -notlike "*$SELF_INSTALL_DIR*") {
        [System.Environment]::SetEnvironmentVariable('Path', "$userPath;$SELF_INSTALL_DIR", 'User')
        Write-Yellow "Added $SELF_INSTALL_DIR to your user PATH."
    } else {
        Write-Yellow "$SELF_INSTALL_DIR already in user PATH."
    }

    Write-Host ''
    Write-Host 'Open a new terminal or run to use immediately:'
    Write-Host "  `$env:Path += ';$SELF_INSTALL_DIR'"
}

# ---------------------------------------------------------------------------
# Invoke-VerifySetup
# ---------------------------------------------------------------------------
function Invoke-VerifySetup {
    Write-Host 'Verifying DNS resolution for .test domain...'

    try {
        $result = Resolve-DnsName 'api-test.test' -ErrorAction Stop
        $addr   = ($result | Where-Object { $_.Type -eq 'A' } | Select-Object -First 1).IPAddress
        if ($addr -eq '127.0.0.1') {
            Write-Green 'PASS: api-test.test resolves to 127.0.0.1'
        } else {
            Write-Yellow "FAIL: api-test.test resolved to '$addr' (expected 127.0.0.1)"
            Write-Yellow 'Check your hosts file or Acrylic DNS configuration.'
        }
    } catch {
        Write-Yellow "FAIL: Could not resolve api-test.test ($_)"
        Write-Yellow 'Ensure the hosts file has been updated or check DNS settings.'
    }
}

# ---------------------------------------------------------------------------
# Show-Help
# ---------------------------------------------------------------------------
function Show-Help {
    @'
ldomain -- local domain manager (Windows)

Usage:
  ldomain add <domain:port> [domain:port ...]   Register domain(s)
  ldomain remove <domain>                       Remove a domain
  ldomain list                                  Show all registered domains
  ldomain apply                                 Regenerate Caddyfile and update hosts file
  ldomain import                                Import .local-domains from current directory
  ldomain --install-self                        Install ldomain to ~/bin
  ldomain --install-system                      Install Caddy via winget, reserve port 80
  ldomain --uninstall-system                    Remove hosts entries and port ACL
  ldomain --help                                Show this help

Registry:  ~\.config\ldomain\registry
Caddyfile: ~\.config\ldomain\Caddyfile
Hosts:     C:\Windows\System32\drivers\etc\hosts  (managed by ldomain apply)

Note: add/remove/apply/import write to the hosts file and REQUIRE Administrator.
      Run PowerShell as Administrator for those commands.

Examples:
  ldomain add api-mcp.test:4444 ui-mcp.test:8080
  ldomain remove api-mcp.test
  ldomain list
'@
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
$cmd = if ($args.Count -gt 0) { $args[0] } else { '' }

switch ($cmd) {
    'add'                { Invoke-CmdAdd    -Entries ($args | Select-Object -Skip 1) }
    'remove'             { Invoke-CmdRemove -Domain  ($args | Select-Object -Skip 1 | Select-Object -First 1) }
    'list'               { Invoke-CmdList }
    'apply'              { Invoke-CmdApply }
    'import'             { Invoke-CmdImport }
    '--install-self'     { Invoke-InstallSelf }
    '--install-system'   { Invoke-InstallSystem }
    '--uninstall-system' { Invoke-UninstallSystem }
    { $_ -in '-h','--help','help' } { Show-Help }
    ''                   { Show-Help }
    default {
        Write-Red "Unknown command: $cmd"
        Write-Host "Run 'ldomain --help' for usage."
        exit 1
    }
}
