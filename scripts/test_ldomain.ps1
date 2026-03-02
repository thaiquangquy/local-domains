#Requires -Version 5.1
<#
.SYNOPSIS
    Test harness for ldomain.ps1
.DESCRIPTION
    Runs all checklist tests using an isolated registry, stubbed hosts file,
    and a stubbed caddy.cmd. No system changes are made. Does NOT require Admin.
    Uses LDOMAIN_TEST_HOME / LDOMAIN_TEST_HOSTS_FILE / LDOMAIN_TEST_MODE env vars
    to isolate state from the real system.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$LdomainScript = Join-Path $ScriptDir 'ldomain.ps1'

# ---------------------------------------------------------------------------
# Test infrastructure
# ---------------------------------------------------------------------------
$Pass = 0
$Fail = 0

function Assert-True {
    param([string]$Desc, [scriptblock]$Test)
    try {
        if (& $Test) {
            Write-Host "PASS: $Desc" -ForegroundColor Green; $script:Pass++
        } else {
            Write-Host "FAIL: $Desc" -ForegroundColor Red;   $script:Fail++
        }
    } catch {
        Write-Host "FAIL: $Desc  ($_)" -ForegroundColor Red; $script:Fail++
    }
}

# ---------------------------------------------------------------------------
# Isolated environment
# ---------------------------------------------------------------------------
$FakeHome  = Join-Path $env:TEMP "ldomain-test-$(Get-Random)"
$FakeHosts = Join-Path $FakeHome 'hosts'
$StubDir   = Join-Path $env:TEMP "ldomain-stub-$(Get-Random)"
New-Item -ItemType Directory -Path $FakeHome -Force | Out-Null
New-Item -ItemType Directory -Path $StubDir  -Force | Out-Null
Set-Content -Path $FakeHosts -Value '' -Encoding UTF8

# Stub caddy.cmd: validate=exit 0, reload/start=print message
$caddyStub = Join-Path $StubDir 'caddy.cmd'
Set-Content -Path $caddyStub -Value (@'
@echo off
if "%1"=="validate" exit /b 0
if "%1"=="reload"   echo [stub] caddy reload& exit /b 0
if "%1"=="start"    echo [stub] caddy start& exit /b 0
exit /b 0
'@) -Encoding ASCII

# Env vars consumed by ldomain.ps1 constants section
$env:LDOMAIN_TEST_HOME       = $FakeHome
$env:LDOMAIN_TEST_HOSTS_FILE = $FakeHosts
$env:LDOMAIN_TEST_MODE       = '1'

# Prepend stub dir so 'caddy' resolves to stub
$env:PATH = "$StubDir;$env:PATH"

# Call ldomain.ps1 in a child process to get a clean scope each time
function Invoke-Ldomain {
    param([string[]]$ArgList)
    $output = & powershell -ExecutionPolicy Bypass -File $LdomainScript @ArgList 2>&1
    return @{
        Output   = ($output -join "`n")
        ExitCode = $LASTEXITCODE
    }
}

$REGISTRY  = Join-Path $FakeHome '.config\ldomain\registry'
$CADDYFILE = Join-Path $FakeHome '.config\ldomain\Caddyfile'

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host '--- --help ---'
$r = Invoke-Ldomain '--help'
Write-Host $r.Output
Assert-True '--help prints usage' { $r.Output -match 'ldomain' -and $r.Output -match 'add' }

Write-Host ''
Write-Host '--- list (empty) ---'
$r = Invoke-Ldomain 'list'
Write-Host $r.Output
Assert-True 'list empty prints friendly message' { $r.Output -match 'No domains registered' }

Write-Host ''
Write-Host '--- add invalid format ---'
$r = Invoke-Ldomain @('add', 'notaport')
Write-Host $r.Output
Assert-True 'invalid format exits non-zero' { $r.ExitCode -ne 0 }

Write-Host ''
Write-Host '--- add test.test:9999 ---'
$r = Invoke-Ldomain @('add', 'test.test:9999')
Write-Host $r.Output
Assert-True 'add creates registry entry' {
    (Test-Path $REGISTRY) -and ((Get-Content $REGISTRY) -match '^test\.test:9999$')
}

Write-Host ''
Write-Host '--- add test.test:9999 again (idempotent) ---'
$r = Invoke-Ldomain @('add', 'test.test:9999')
Write-Host $r.Output
$count = @(Get-Content $REGISTRY | Where-Object { $_ -match '^test\.test:' }).Count
Assert-True 'idempotent: no duplicate entry' { $count -eq 1 }

Write-Host ''
Write-Host '--- add test.test:8888 (update port) ---'
$r = Invoke-Ldomain @('add', 'test.test:8888')
Write-Host $r.Output
Assert-True 'port updated to 8888' { (Get-Content $REGISTRY) -match '^test\.test:8888$' }
$count = @(Get-Content $REGISTRY | Where-Object { $_ -match '^test\.test:' }).Count
Assert-True 'no duplicate after port update' { $count -eq 1 }

Write-Host ''
Write-Host '--- list ---'
$r = Invoke-Ldomain 'list'
Write-Host $r.Output

Write-Host ''
Write-Host '--- Caddyfile ---'
if (Test-Path $CADDYFILE) {
    Get-Content $CADDYFILE | ForEach-Object { Write-Host $_ }
    Assert-True 'Caddyfile has correct reverse_proxy entry' {
        $raw = Get-Content $CADDYFILE -Raw
        $raw -match 'reverse_proxy localhost:8888' -and $raw -match 'http://test\.test'
    }
} else {
    Write-Host 'FAIL: Caddyfile not generated' -ForegroundColor Red; $Fail++
}

Write-Host ''
Write-Host '--- hosts file ---'
Get-Content $FakeHosts | ForEach-Object { Write-Host $_ }
Assert-True 'hosts file has ldomain entry' {
    $raw = Get-Content $FakeHosts -Raw
    $raw -match 'test\.test' -and $raw -match '# ldomain'
}

Write-Host ''
Write-Host '--- remove test.test ---'
$r = Invoke-Ldomain @('remove', 'test.test')
Write-Host $r.Output
Assert-True 'entry removed from registry' {
    -not (Test-Path $REGISTRY) -or
    -not (@(Get-Content $REGISTRY | Where-Object { $_ -match '^test\.test:' }).Count -gt 0)
}
Assert-True 'hosts entry removed' {
    -not ((Get-Content $FakeHosts -Raw) -match 'test\.test.*# ldomain')
}

Write-Host ''
Write-Host '--- list after remove ---'
$r = Invoke-Ldomain 'list'
Write-Host $r.Output

# ---------------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------------
Remove-Item -Recurse -Force $FakeHome -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force $StubDir  -ErrorAction SilentlyContinue
Remove-Item Env:\LDOMAIN_TEST_HOME       -ErrorAction SilentlyContinue
Remove-Item Env:\LDOMAIN_TEST_HOSTS_FILE -ErrorAction SilentlyContinue
Remove-Item Env:\LDOMAIN_TEST_MODE       -ErrorAction SilentlyContinue

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
Write-Host ''
Write-Host '==============================='
Write-Host "Results: $Pass passed, $Fail failed"
Write-Host '==============================='
if ($Fail -gt 0) { exit 1 }
