# ldomain — Local Domain Manager

Map `.test` hostnames to localhost ports using **Caddy** (reverse proxy) and local DNS. No per-project config files required — a single personal registry is the source of truth.

| Platform | Script | DNS backend |
|----------|--------|-------------|
| Linux / macOS / WSL2 | `scripts/ldomain` (bash) | dnsmasq (wildcard `*.test`) |
| Windows (native) | `scripts/ldomain.ps1` (PowerShell) | Windows hosts file (per-domain) |

---

## Linux / macOS / WSL2 (bash)

### Requirements

- bash
- [Caddy](https://caddyserver.com/) — reverse proxy
- dnsmasq — local DNS
- grep, awk, sed (standard Unix tools)
- dig (optional, for DNS verification)

## Installation

### 1. System setup (first time only)

Installs Caddy and dnsmasq, configures wildcard DNS for `.test`, and grants Caddy permission to bind port 80:

```sh
bash scripts/ldomain --install-system
```

Supports Debian/Ubuntu, RHEL/Fedora, and Arch Linux. Requires `sudo`.

### 2. Install the script to `~/bin`

```sh
bash scripts/ldomain --install-self
```

This copies the script to `~/bin/ldomain` and ensures `~/bin` is on your `$PATH`. Open a new shell (or run the printed export command) to start using `ldomain` directly.

## Usage

```
ldomain add <domain:port> [domain:port ...]   Register domain(s)
ldomain remove <domain>                       Remove a domain
ldomain list                                  Show all registered domains
ldomain apply                                 Regenerate Caddyfile and reload Caddy
ldomain import                                Import .local-domains from current directory
ldomain --install-self                        Install ldomain to ~/bin
ldomain --install-system                      Install caddy + dnsmasq (first-time setup)
ldomain --uninstall-system                    Remove system-level config
ldomain --help                                Show this help
```

### Examples

```sh
# Register one or more domains
ldomain add api.test:4444 ui.test:8080

# Check what's registered
ldomain list

# Remove a domain
ldomain remove api.test

# Import domains from a per-project file
ldomain import
```

## Per-project `.local-domains` file

Place a `.local-domains` file in any project directory:

```
# my-project local domains
api.test:4444
ui.test:8080
```

Then run `ldomain import` from that directory to register them all at once.

## How it works

```
Browser → http://api.test
             │
             ▼
         dnsmasq (*.test → 127.0.0.1)
             │
             ▼
         Caddy :80 (reverse proxy)
             │
             ▼
         localhost:4444
```

1. **dnsmasq** resolves all `*.test` names to `127.0.0.1` via a wildcard rule.
2. **Caddy** listens on port 80 and proxies each hostname to its registered port.
3. **ldomain** manages the registry and regenerates the Caddyfile on every change.

## File locations

| Path | Purpose |
|------|---------|
| `~/.config/ldomain/registry` | Domain→port mappings (source of truth) |
| `~/.config/ldomain/Caddyfile` | Generated Caddy config |
| `/etc/dnsmasq.d/ldomain.conf` | dnsmasq wildcard rule for `.test` |
| `~/bin/ldomain` | Installed script |

Edit the registry directly if needed — then run `ldomain apply` to regenerate and reload.

## Uninstall (Linux/macOS/WSL2)

Remove system-level DNS and dnsmasq config (Caddy and dnsmasq packages are left installed):

```sh
ldomain --uninstall-system
```

To remove the script itself:

```sh
rm ~/bin/ldomain
rm -rf ~/.config/ldomain
```

---

## Windows (native PowerShell)

### Requirements

- Windows 10 / 11 (PowerShell 5.1+)
- [Caddy](https://caddyserver.com/) — installed automatically via `winget`
- `winget` — built into Windows 10 (1809+) and Windows 11

No dnsmasq — DNS is handled by adding entries to `C:\Windows\System32\drivers\etc\hosts` on every `ldomain add/remove/apply`.

### Installation

**Run PowerShell as Administrator**, then:

```powershell
# 1. One-time system setup: install Caddy via winget, reserve port 80
powershell -ExecutionPolicy Bypass -File scripts\ldomain.ps1 --install-system

# 2. Install the script to ~/bin so 'ldomain' works from any terminal
powershell -ExecutionPolicy Bypass -File scripts\ldomain.ps1 --install-self
```

`--install-self` creates two files in `%USERPROFILE%\bin\`:
- `ldomain.ps1` — the script itself
- `ldomain.cmd` — thin wrapper so you can type `ldomain` instead of `ldomain.ps1`

It also adds `%USERPROFILE%\bin` to your user `PATH` permanently.

### Usage

Same commands as the bash version:

```powershell
ldomain add api.test:4444 ui.test:8080
ldomain list
ldomain remove api.test
ldomain apply
ldomain import
ldomain --help
```

> **Admin required:** `add`, `remove`, `apply`, and `import` write to the Windows hosts file. Run the terminal as Administrator for these commands.

### How it works (Windows)

```
Browser -> http://api.test
               |
               v
      hosts file (127.0.0.1  api.test  # ldomain)
               |
               v
          Caddy :80  (reverse proxy)
               |
               v
          localhost:4444
```

1. **hosts file** — `ldomain` maintains entries tagged `# ldomain`; they are updated atomically on every change.
2. **Caddy** — same Caddyfile format as Linux; started/reloaded automatically.
3. **Port 80 ACL** — `--install-system` runs `netsh http add urlacl` so Caddy can bind port 80 without running as Administrator after initial setup.

### Windows file locations

| Path | Purpose |
|------|---------|
| `%USERPROFILE%\.config\ldomain\registry` | Domain→port mappings (source of truth) |
| `%USERPROFILE%\.config\ldomain\Caddyfile` | Generated Caddy config |
| `C:\Windows\System32\drivers\etc\hosts` | DNS entries managed by ldomain |
| `%USERPROFILE%\bin\ldomain.ps1` | Installed script |
| `%USERPROFILE%\bin\ldomain.cmd` | Shell wrapper |

### WSL2 + Windows browser

If your backend runs in WSL2 and you want to access it from a Windows browser:

- Run `ldomain.ps1` on **Windows** (native, not in WSL2) — it writes to the Windows hosts file which Windows browsers read.
- Caddy runs on **Windows** and proxies to `localhost:<port>`, which WSL2 port-forwards automatically.
- For more reliable port forwarding on Windows 11, enable mirrored networking in `%USERPROFILE%\.wslconfig`:
  ```ini
  [wsl2]
  networkingMode=mirrored
  ```

### Uninstall (Windows)

```powershell
# Remove hosts entries and port ACL (run as Administrator)
ldomain --uninstall-system

# Remove the script
Remove-Item -Recurse ~\bin\ldomain.ps1, ~\bin\ldomain.cmd, ~\.config\ldomain
```

---

## Development

### Linux / macOS / WSL2

```sh
# Syntax check
bash -n scripts/ldomain

# Run tests (stubbed caddy, no system changes)
bash scripts/test_ldomain.sh
```

### Windows

```powershell
# Syntax check (parse only, no execution)
[System.Management.Automation.Language.Parser]::ParseFile(
  (Resolve-Path scripts\ldomain.ps1),
  [ref]$null, [ref]$null
) | Out-Null

# Run tests (stubbed caddy.cmd + isolated hosts file, no system changes)
# Does NOT require Administrator
powershell -ExecutionPolicy Bypass -File scripts\test_ldomain.ps1
```
