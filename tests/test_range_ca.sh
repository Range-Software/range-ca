#!/bin/bash
#
# Integration test of Range CA scripts. Runs in a temporary directory and needs only bash and openssl.
#
#   ./tests/test_range_ca.sh [--keep]

set -uo pipefail

srcDir=$(cd "$(dirname "$0")/.." && pwd)
workDir=$(mktemp -d "${TMPDIR:-/tmp}/range-ca-test.XXXXXXXXXX")
keep=false
[ "${1:-}" != "--keep" ] || keep=true

passed=0
failed=0

cleanup()
{
    if [ "$keep" = true ]
    then
        echo "Test directory kept: $workDir"
    else
        chmod -R u+w "$workDir" 2>/dev/null
        rm -rf "$workDir"
    fi
}
trap cleanup EXIT

log="$workDir/test.log"

# Scripts create their temporary files here; it must be empty at the end.
export TMPDIR="$workDir/tmp"
mkdir -p "$TMPDIR"

pass() { echo "PASS: $1"; passed=$((passed+1)); }
fail() { echo "FAIL: $1 (see $log)"; failed=$((failed+1)); keep=true; }

# expect_ok <description> <command>...
expect_ok()
{
    local _d="$1"; shift
    echo "=== $_d: $*" >> "$log"
    if "$@" >> "$log" 2>&1; then pass "$_d"; else fail "$_d"; fi
}

# expect_fail <description> <command>...
expect_fail()
{
    local _d="$1"; shift
    echo "=== $_d (expected to fail): $*" >> "$log"
    if "$@" >> "$log" 2>&1; then fail "$_d"; else pass "$_d"; fi
}

# expect_true <description> <shell condition>
expect_true()
{
    if eval "$2" >> "$log" 2>&1; then pass "$1"; else fail "$1"; fi
}

caDir="$workDir/ca"
ca="$caDir/scripts/range_ca.sh"
out="$workDir/out"
mkdir -p "$out"
printf 'root-secret' > "$workDir/root.pass"

subjectArgs=(--country=SK --state="Žilinský kraj" --location=Žilina --organization="R&D #1 / \$HOME" --organization-unit=Cloud)

# --- setup -----------------------------------------------------------------

expect_fail "setup rejects invalid country" \
    "$srcDir/scripts/ca_setup.sh" --ca-dir="$workDir/bad" "${subjectArgs[@]}" --country=Slovakia --common-name=test --email=a@b.c
expect_true "failed setup leaves nothing behind" '[ ! -e "$workDir/bad/rootCA" ]'

expect_ok "setup with encrypted root key and CRL URL" \
    "$srcDir/scripts/ca_setup.sh" --ca-dir="$caDir" "${subjectArgs[@]}" --common-name="Test Cloud" --email=admin@example.com \
    --root-key-password-file="$workDir/root.pass" --crl-url=http://crl.example.com/intermediate.crl.pem
expect_true "root key is encrypted" 'grep -q "ENCRYPTED PRIVATE KEY" "$caDir/rootCA/private/ca.key.pem"'
expect_true "special characters in organization survive" \
    '[ "$(openssl x509 -in "$caDir/rootCA/certs/ca.cert.pem" -noout -subject -nameopt multiline,utf8,-esc_msb | sed -n "s/^ *organizationName *= //p")" = "R&D #1 / \$HOME" ]'
expect_true "initial CRLs exist" '[ -f "$caDir/rootCA/crl/ca.crl.pem" ] && [ -f "$caDir/intermediateCA/crl/intermediate.crl.pem" ]'
expect_true "CA directories are private" '[ "$(stat -c %a "$caDir/intermediateCA" 2>/dev/null || stat -f %Lp "$caDir/intermediateCA")" = 700 ]'
expect_fail "setup refuses existing CA" \
    "$srcDir/scripts/ca_setup.sh" --ca-dir="$caDir" "${subjectArgs[@]}" --common-name="Test Cloud" --email=admin@example.com

# --- issue -----------------------------------------------------------------

expect_ok "create server certificate (EC key)" \
    "$ca" create --key="$out/server.key.pem" --cert="$out/server.cert.pem" --extension=server_cert \
    "${subjectArgs[@]}" --common-name=cloud.example.com --key-type=ec --san=DNS:cloud.example.com,IP:10.0.0.1
expect_true "server certificate has SAN" 'openssl x509 -in "$out/server.cert.pem" -noout -ext subjectAltName | grep -q "IP Address:10.0.0.1"'
expect_true "server certificate has serverAuth only" \
    'openssl x509 -in "$out/server.cert.pem" -noout -ext extendedKeyUsage | grep -q "TLS Web Server Authentication" && ! openssl x509 -in "$out/server.cert.pem" -noout -text | grep -q "Netscape"'
expect_true "EC server certificate has no keyEncipherment" '! openssl x509 -in "$out/server.cert.pem" -noout -ext keyUsage | grep -q "Key Encipherment"'
expect_true "certificate has CRL distribution point" 'openssl x509 -in "$out/server.cert.pem" -noout -text | grep -q "http://crl.example.com/intermediate.crl.pem"'
expect_true "certificate has subject key identifier" 'openssl x509 -in "$out/server.cert.pem" -noout -text | grep -q "Subject Key Identifier"'
expect_true "serial is random (16 bytes)" '[ $(openssl x509 -in "$out/server.cert.pem" -noout -serial | cut -d= -f2 | wc -c) -ge 30 ]'
expect_true "server validity is 365 days" \
    'openssl x509 -in "$out/server.cert.pem" -noout -checkend $((364*86400)) && ! openssl x509 -in "$out/server.cert.pem" -noout -checkend $((366*86400))'
expect_true "CA keeps no copy of the private key" '! ls "$caDir/intermediateCA/private" | grep -q cloud.example.com'

expect_ok "create password protected client key (RSA)" \
    "$ca" create --key="$out/alice.key.pem" --cert="$out/alice.cert.pem" --extension=client_cert \
    "${subjectArgs[@]}" --common-name=alice --password=secret
expect_true "client key is encrypted" 'grep -q "ENCRYPTED PRIVATE KEY" "$out/alice.key.pem"'
expect_true "client certificate is clientAuth without SAN" \
    'openssl x509 -in "$out/alice.cert.pem" -noout -ext extendedKeyUsage | grep -q "TLS Web Client Authentication" && ! openssl x509 -in "$out/alice.cert.pem" -noout -text | grep -q "Alternative Name"'
expect_true "client validity is 180 days" \
    'openssl x509 -in "$out/alice.cert.pem" -noout -checkend $((179*86400)) && ! openssl x509 -in "$out/alice.cert.pem" -noout -checkend $((181*86400))'

# CSR with extra extensions and SAN: only the profile is applied
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$out/bob.key.pem" 2>>"$log"
openssl req -new -key "$out/bob.key.pem" -subj "/C=SK/O=Other/CN=bob" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "subjectAltName=DNS:evil.example.com" -out "$out/bob.csr.pem" 2>>"$log"
expect_ok "sign CSR twice for the same name" \
    bash -c "'$ca' sign --csr='$out/bob.csr.pem' --cert='$out/bob1.cert.pem' --extension=client_cert && '$ca' sign --csr='$out/bob.csr.pem' --cert='$out/bob2.cert.pem' --extension=client_cert"
expect_true "CA:TRUE requested in CSR is ignored" 'openssl x509 -in "$out/bob1.cert.pem" -noout -ext basicConstraints | grep -q "CA:FALSE"'
expect_true "SAN requested in client CSR is ignored" '! openssl x509 -in "$out/bob1.cert.pem" -noout -text | grep -q evil.example.com'
expect_fail "--match-subject rejects other organization" \
    "$ca" sign --csr="$out/bob.csr.pem" --cert="$out/bob3.cert.pem" --extension=client_cert --match-subject

openssl req -new -key "$out/bob.key.pem" -subj "/CN=bob/CN=root" -out "$out/twocn.csr.pem" 2>>"$log"
expect_fail "CSR with two common names is rejected" "$ca" sign --csr="$out/twocn.csr.pem" --cert="$out/x.pem" --extension=client_cert
openssl req -new -key "$out/bob.key.pem" -subj "/CN=bob evil" -out "$out/space.csr.pem" 2>>"$log"
expect_fail "CSR with invalid common name is rejected" "$ca" sign --csr="$out/space.csr.pem" --cert="$out/x.pem" --extension=client_cert
expect_fail "unknown extension is rejected" "$ca" sign --csr="$out/bob.csr.pem" --cert="$out/x.pem" --extension=v3_ca
expect_fail "invalid SAN is rejected" "$ca" sign --csr="$out/bob.csr.pem" --cert="$out/x.pem" --extension=server_cert --san="DNS:a b"

# concurrent signing
for i in 1 2 3 4 5 6
do
    "$ca" sign --csr="$out/bob.csr.pem" --cert="$out/par$i.cert.pem" --extension=client_cert >> "$log" 2>&1 &
done
wait
expect_true "concurrent signing produced 6 valid certificates" \
    'for i in 1 2 3 4 5 6; do openssl verify -CAfile "$caDir/intermediateCA/certs/ca-chain.cert.pem" "$out/par$i.cert.pem" || exit 1; done'
expect_true "index has all issued certificates" '[ $(grep -c "" "$caDir/intermediateCA/index.txt") -eq 10 ]'

# --- verify and revoke -----------------------------------------------------

expect_ok "verify valid certificate" "$ca" verify --cert="$out/bob1.cert.pem"
crlNumber=$(cat "$caDir/intermediateCA/crlnumber")
expect_true "verify does not modify the CA" '[ "$(cat "$caDir/intermediateCA/crlnumber")" = "$crlNumber" ]'

bob1Serial=$(openssl x509 -in "$out/bob1.cert.pem" -noout -serial | cut -d= -f2)
expect_fail "revoke refuses wrong common name" "$ca" revoke --serial="$bob1Serial" --common-name=alice
expect_ok "revoke first certificate of a name" "$ca" revoke --serial="$bob1Serial" --common-name=bob --reason=keyCompromise
expect_fail "revoked certificate fails verification" "$ca" verify --cert="$out/bob1.cert.pem"
expect_ok "other certificate of the same name still verifies" "$ca" verify --cert="$out/bob2.cert.pem"
expect_true "CRL lists revoked serial" 'openssl crl -in "$caDir/intermediateCA/crl/intermediate.crl.pem" -noout -text | grep -q "$bob1Serial"'
lowerSerial=$(openssl x509 -in "$out/bob2.cert.pem" -noout -serial | cut -d= -f2 | tr A-F a-f | sed "s/../&:/g; s/:$//")
expect_ok "revoke accepts lower case serial with colons" "$ca" revoke --serial="$lowerSerial"
expect_ok "revoking again is harmless" "$ca" revoke --serial="$bob1Serial"
expect_fail "revoke of unknown serial fails" "$ca" revoke --serial=DEADBEEF

expect_ok "list revoked certificates" bash -c "'$ca' list --status=revoked | grep -c '^revoked' | grep -qx 2"

# --- CRL, renewal, root ----------------------------------------------------

expect_ok "generate intermediate CRL" "$ca" crl --crl="$out/crl.pem"
expect_fail "root CRL needs root key password" "$ca" crl --root
expect_ok "generate root CRL with password" "$ca" crl --root --root-key-password-file="$workDir/root.pass"

expect_ok "renew intermediate CA keeping its key" "$ca" renew-intermediate --root-key-password-file="$workDir/root.pass"
expect_ok "existing certificate verifies after renewal" "$ca" verify --cert="$out/alice.cert.pem"
expect_true "renewed intermediate keeps subject" \
    '[ "$(openssl x509 -in "$caDir/intermediateCA/certs/intermediate.cert.pem" -noout -subject)" = "$(openssl x509 -in "$(ls "$caDir/intermediateCA/certs/intermediate.cert.pem."* | head -n 1)" -noout -subject)" ]'

offlineKey="$workDir/offline.key.pem"
mv "$caDir/rootCA/private/ca.key.pem" "$offlineKey"
expect_ok "signing works with root key offline" \
    "$ca" create --key="$out/carol.key.pem" --cert="$out/carol.cert.pem" --extension=client_cert "${subjectArgs[@]}" --common-name=carol
expect_fail "renewal needs the root key" "$ca" renew-intermediate --root-key-password-file="$workDir/root.pass"
mv "$offlineKey" "$caDir/rootCA/private/ca.key.pem"

# --- cleanup ---------------------------------------------------------------

expect_fail "cleanup without --force needs a terminal" "$ca" cleanup --ca-dir="$caDir" < /dev/null
expect_ok "cleanup" "$ca" cleanup --ca-dir="$caDir" --force
expect_true "CA removed" '[ ! -e "$caDir/rootCA" ] && [ ! -e "$caDir/intermediateCA" ]'

expect_true "no temporary files left behind" '[ -z "$(ls -A "$TMPDIR")" ]'

echo
echo "Passed: $passed, failed: $failed"
[ $failed -eq 0 ]
