#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Stub caddy
STUB_DIR="$(mktemp -d)"
cat > "$STUB_DIR/caddy" << 'SH'
#!/usr/bin/env bash
case "$1" in
  validate) exit 0 ;;
  reload)   echo "[stub] caddy reload" ;;
  start)    echo "[stub] caddy start" ;;
esac
SH
chmod +x "$STUB_DIR/caddy"
export PATH="$STUB_DIR:$PATH"

# Isolated HOME
FAKE_HOME="$(mktemp -d)"
export HOME="$FAKE_HOME"
REGISTRY="$FAKE_HOME/.config/ldomain/registry"
CADDYFILE="$FAKE_HOME/.config/ldomain/Caddyfile"

PASS=0; FAIL=0
pass() { echo "PASS: $1"; (( PASS++ )) || true; }
fail() { echo "FAIL: $1"; (( FAIL++ )) || true; }

echo "--- --help ---"
bash "$SCRIPT_DIR/ldomain" --help; echo ""

echo "--- list (empty) ---"
output="$(bash "$SCRIPT_DIR/ldomain" list)"
echo "$output"
grep -q "No domains registered" <<< "$output" && pass "list empty friendly msg" || fail "list empty friendly msg"
echo ""

echo "--- add invalid format ---"
bash "$SCRIPT_DIR/ldomain" add notaport 2>&1 && fail "invalid should exit nonzero" || pass "invalid exits nonzero"
echo ""

echo "--- add test.test:9999 ---"
bash "$SCRIPT_DIR/ldomain" add test.test:9999
grep -q "^test.test:9999$" "$REGISTRY" && pass "entry created" || fail "entry created"
echo ""

echo "--- add test.test:9999 again (idempotent) ---"
bash "$SCRIPT_DIR/ldomain" add test.test:9999
cnt="$(grep -c "^test.test:" "$REGISTRY")"
[[ "$cnt" -eq 1 ]] && pass "no duplicate" || fail "duplicate found ($cnt)"
echo ""

echo "--- add test.test:8888 (update port) ---"
bash "$SCRIPT_DIR/ldomain" add test.test:8888
grep -q "^test.test:8888$" "$REGISTRY" && pass "port updated" || fail "port not updated"
cnt="$(grep -c "^test.test:" "$REGISTRY")"
[[ "$cnt" -eq 1 ]] && pass "no duplicate after update" || fail "duplicate after update ($cnt)"
echo ""

echo "--- list ---"
bash "$SCRIPT_DIR/ldomain" list; echo ""

echo "--- Caddyfile ---"
cat "$CADDYFILE"
grep -q "reverse_proxy localhost:8888" "$CADDYFILE" && pass "Caddyfile correct" || fail "Caddyfile incorrect"
echo ""

echo "--- remove test.test ---"
bash "$SCRIPT_DIR/ldomain" remove test.test
! grep -q "^test.test:" "$REGISTRY" 2>/dev/null && pass "entry removed" || fail "entry not removed"
echo ""

echo "--- list after remove ---"
bash "$SCRIPT_DIR/ldomain" list; echo ""

echo "==============================="
echo "Results: $PASS passed, $FAIL failed"
echo "==============================="
rm -rf "$STUB_DIR" "$FAKE_HOME"
[[ "$FAIL" -eq 0 ]]
