#!/bin/bash
#
# Shared helpers for Range CA scripts. Source it, do not run it:
#
#   myPath=$(cd "$(dirname "$0")" && pwd)
#   . "$myPath/lib.sh"
#
# Written for bash 3.2 (macOS) and newer.

set -euo pipefail

# Characters allowed in a certificate common name (users, groups and host names).
RANGE_CA_CN_REGEX='^[A-Za-z0-9@._-]{1,64}$'

# Supported certificate profiles.
RANGE_CA_EXTENSIONS="client_cert server_cert"

# Default validity in days.
RANGE_CA_DEFAULT_ROOT_DAYS=7300
RANGE_CA_DEFAULT_INTERMEDIATE_DAYS=3650
RANGE_CA_DEFAULT_SERVER_DAYS=365
RANGE_CA_DEFAULT_CLIENT_DAYS=180

# Default key types and sizes.
RANGE_CA_DEFAULT_CA_KEY_TYPE=rsa
RANGE_CA_DEFAULT_CA_KEY_SIZE=4096
RANGE_CA_DEFAULT_KEY_TYPE=rsa
RANGE_CA_DEFAULT_KEY_SIZE=3072

# Seconds to wait for the CA lock.
RANGE_CA_LOCK_TIMEOUT=60

_rangeCaCleanup=()
_rangeCaLockDir=

# ---------------------------------------------------------------------------
# Messages and assertions
# ---------------------------------------------------------------------------

die()
{
    echo "ERROR: $*" >&2
    exit 1
}

warn()
{
    echo "WARNING: $*" >&2
}

note()
{
    echo "NOTE: $*"
}

section()
{
    echo
    echo "$*"
    echo
}

assert_nonempty()
{
    [ -n "$1" ] || die "Value is empty. $2"
}

assert_int()
{
    [[ "$1" =~ ^[0-9]+$ ]] || die "Value '$1' is not a positive integer. $2"
}

assert_file()
{
    [ -f "$1" ] || die "File '$1' does not exist. $2"
}

assert_country()
{
    [[ "$1" =~ ^[A-Z]{2}$ ]] || die "Country '$1' is not a 2-letter ISO 3166 code (e.g. US, SK)"
}

assert_common_name()
{
    [[ "$1" =~ $RANGE_CA_CN_REGEX ]] || die "Common name '$1' is not valid (allowed: letters, digits, '@', '.', '_', '-'; 1-64 characters)"
}

assert_extension()
{
    case " $RANGE_CA_EXTENSIONS " in
        *" $1 "*) ;;
        *) die "Unknown certificate extension '$1' (values: $RANGE_CA_EXTENSIONS)" ;;
    esac
}

assert_key_type()
{
    case "$1" in
        rsa|ec) ;;
        *) die "Unknown key type '$1' (values: rsa ec)" ;;
    esac
}

# Value usable inside an OpenSSL configuration file ($ expands variables, # starts a comment).
assert_config_safe()
{
    case "$1" in
        *'$'*|*'#'*|*'"'*|*$'\n'*|*'\'*) die "$2 must not contain any of: \$ # \" \\ or a new line ('$1')" ;;
    esac
}

# Print value of "--option=value".
param_value()
{
    printf '%s\n' "${1#*=}"
}

# ---------------------------------------------------------------------------
# Cleanup on exit
# ---------------------------------------------------------------------------

_range_ca_on_exit()
{
    local i
    for ((i=${#_rangeCaCleanup[@]}-1; i>=0; i--))
    do
        eval "${_rangeCaCleanup[$i]}" || true
    done
    if [ -n "$_rangeCaLockDir" ]
    then
        rm -rf "$_rangeCaLockDir" || true
    fi
}
trap _range_ca_on_exit EXIT

# Register shell code to be run when the script exits (last registered runs first).
on_exit()
{
    _rangeCaCleanup+=("$1")
}

# Create temporary file which is removed on exit and store its path in the named variable.
# Must not be called in a subshell (e.g. $(...)), otherwise the file would not be removed.
#   temp_file <variable>
temp_file()
{
    local _file
    _file=$(mktemp "${TMPDIR:-/tmp}/range-ca.XXXXXXXXXX") || die "Failed to create temporary file"
    on_exit "rm -f '$_file'"
    printf -v "$1" '%s' "$_file"
}

# ---------------------------------------------------------------------------
# Locking: serializes all changes of the CA database (index.txt, serial, crlnumber).
# Uses mkdir because flock(1) is not available on macOS.
# ---------------------------------------------------------------------------

ca_lock()
{
    local _lockDir="$1/.lock"
    local _waited=0
    local _pid

    [ -z "$_rangeCaLockDir" ] || return 0

    while ! mkdir "$_lockDir" 2>/dev/null
    do
        _pid=$(cat "$_lockDir/pid" 2>/dev/null || true)
        if [ -n "$_pid" ] && ! kill -0 "$_pid" 2>/dev/null
        then
            warn "Removing stale CA lock held by process $_pid"
            rm -rf "$_lockDir"
            continue
        fi
        if [ $_waited -ge $RANGE_CA_LOCK_TIMEOUT ]
        then
            die "Timed out waiting for CA lock '$_lockDir' (held by process ${_pid:-unknown})"
        fi
        sleep 1
        _waited=$((_waited+1))
    done
    echo $$ > "$_lockDir/pid"
    _rangeCaLockDir="$_lockDir"
}

# ---------------------------------------------------------------------------
# CA directory layout
# ---------------------------------------------------------------------------

# Default CA directory is the parent of the scripts directory.
ca_default_dir()
{
    (cd "$(dirname "$0")/.." && pwd)
}

# Set caRootDir and caIntermediateDir for given CA directory.
ca_init_dirs()
{
    caRootDir="$1/rootCA"
    caIntermediateDir="$1/intermediateCA"
}

assert_ca_exists()
{
    [ -f "$caIntermediateDir/openssl.cnf" ] || die "'$1' is not a Range CA directory (missing intermediateCA/openssl.cnf)"
}

# ---------------------------------------------------------------------------
# Subjects and keys
# ---------------------------------------------------------------------------

# Escape value for "openssl req -subj".
subj_escape()
{
    local _v="$1"
    _v=${_v//\\/\\\\}
    _v=${_v//\//\\/}
    _v=${_v//+/\\+}
    _v=${_v//=/\\=}
    printf '%s' "$_v"
}

# Build subject from: country state location organization organization-unit common-name [email]
# Empty fields are left out.
build_subject()
{
    local _s=
    local _keys="C ST L O OU CN emailAddress"
    local _key
    for _key in $_keys
    do
        if [ -n "${1:-}" ]
        then
            _s+="/$_key=$(subj_escape "$1")"
        fi
        shift || true
    done
    printf '%s' "$_s"
}

# Print values of given subject field (long name, e.g. commonName) of a certificate or CSR, one per line.
#   subject_field req|x509 <file> <field>
subject_field()
{
    openssl "$1" -in "$2" -noout -subject -nameopt multiline,utf8,-esc_msb \
        | sed -n "s/^[[:space:]]*$3[[:space:]]*= //p"
}

# Print the single common name of a CSR or certificate. Fails if there is not exactly one or it is not valid.
#   common_name req|x509 <file>
common_name()
{
    local _cn
    local _count
    _cn=$(subject_field "$1" "$2" commonName) || die "Failed to read subject of '$2'"
    _count=$(printf '%s' "$_cn" | grep -c '' || true)
    [ "$_count" -eq 1 ] || die "'$2' must contain exactly one common name (found $_count)"
    assert_common_name "$_cn"
    printf '%s\n' "$_cn"
}

# Generate private key.
#   generate_key <type> <size> <output> [password-file]
# Key is encrypted with AES-256 when password file is given and not empty.
generate_key()
{
    local _type="$1" _size="$2" _out="$3" _passFile="${4:-}"
    local _args=()

    assert_key_type "$_type"
    if [ "$_type" = "rsa" ]
    then
        assert_int "$_size" "Invalid key size"
        [ "$_size" -ge 2048 ] || die "RSA key size must be at least 2048 bits"
        _args=(-algorithm RSA -pkeyopt "rsa_keygen_bits:$_size")
    else
        _args=(-algorithm EC -pkeyopt ec_paramgen_curve:P-256)
    fi
    if [ -n "$_passFile" ] && [ -s "$_passFile" ]
    then
        _args+=(-aes256 -pass "file:$_passFile")
    fi

    ( umask 077 && openssl genpkey "${_args[@]}" -out "$_out" ) || die "Failed to generate key '$_out'"
    chmod 400 "$_out"
}

# Fail if the root CA key is missing, or encrypted while no password file is given and
# there is no terminal to ask for the password.
#   assert_root_key <root-ca-dir> <password-file> <purpose>
assert_root_key()
{
    local _key="$1/private/ca.key.pem"
    [ -f "$_key" ] || die "The root CA key '$_key' is needed $3 (is it offline?)"
    if [ -n "$2" ]
    then
        assert_file "$2" "Root key password file not found"
    elif grep -q "ENCRYPTED" "$_key" && [ ! -t 0 ]
    then
        die "The root CA key is encrypted: use --root-key-password-file"
    fi
}

# ---------------------------------------------------------------------------
# Certificate profiles
# ---------------------------------------------------------------------------

# Print SAN entries of a CSR as comma separated "DNS:x,IP:y" (empty if none).
csr_subject_alt_names()
{
    openssl req -in "$1" -noout -text \
        | sed -n '/X509v3 Subject Alternative Name:/{n;p;}' \
        | sed 's/^[[:space:]]*//; s/IP Address:/IP:/g; s/, /,/g'
}

# Validate comma separated SAN list (only DNS and IP entries).
assert_subject_alt_names()
{
    local _entry
    local _rest="$1,"
    while [ -n "$_rest" ]
    do
        _entry="${_rest%%,*}"
        _rest="${_rest#*,}"
        if [[ "$_entry" =~ ^DNS:(\*\.)?[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$ ]] || \
           [[ "$_entry" =~ ^IP:[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || \
           [[ "$_entry" =~ ^IP:[0-9A-Fa-f:]+$ ]]
        then
            continue
        fi
        die "Invalid subject alternative name '$_entry' (expected DNS:<host> or IP:<address>)"
    done
}

# Default SAN for a server common name.
default_subject_alt_names()
{
    if [[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]
    then
        printf 'IP:%s\n' "$1"
    else
        printf 'DNS:%s\n' "$1"
    fi
}

# Write extension file for "openssl ca -extfile".
#   write_extensions <file> <extension> <key-algorithm rsa|ec> <san> <crl-url>
# Only the extensions written here end up in the certificate: CSR extensions are never copied.
write_extensions()
{
    local _file="$1" _ext="$2" _alg="$3" _san="$4" _crlUrl="$5"
    local _keyUsage="critical, digitalSignature"

    {
        echo "[ $_ext ]"
        echo "basicConstraints = critical, CA:FALSE"
        echo "subjectKeyIdentifier = hash"
        echo "authorityKeyIdentifier = keyid, issuer"
        case "$_ext" in
            server_cert)
                # keyEncipherment is needed for RSA key transport in TLS 1.2
                [ "$_alg" = "rsa" ] && _keyUsage+=", keyEncipherment"
                echo "keyUsage = $_keyUsage"
                echo "extendedKeyUsage = serverAuth"
                echo "subjectAltName = $_san"
                ;;
            client_cert)
                echo "keyUsage = $_keyUsage"
                echo "extendedKeyUsage = clientAuth"
                ;;
        esac
        if [ -n "$_crlUrl" ]
        then
            echo "crlDistributionPoints = URI:$_crlUrl"
        fi
    } > "$_file"
}

# Print "rsa" or "ec" for public key in CSR.
csr_key_algorithm()
{
    if openssl req -in "$1" -noout -text | grep -q 'Public Key Algorithm: id-ecPublicKey'
    then
        echo ec
    else
        echo rsa
    fi
}

# Print CA database (index.txt) with empty fields replaced by "-", so that it can be read
# with "IFS=$'\t' read" (which would merge consecutive tabs): status, expiry, revocation, serial, file, subject.
read_index()
{
    awk -F'\t' 'BEGIN { OFS = "\t" } { for (i = 1; i <= NF; i++) if ($i == "") $i = "-"; print }' "$1"
}

# ---------------------------------------------------------------------------
# CRL
# ---------------------------------------------------------------------------

# Generate CRL of given CA sub-directory (caller must hold the lock).
#   generate_crl <ca-sub-dir> <crl-file> [password-file]
generate_crl()
{
    local _dir="$1" _out="$2"
    local _passin=()
    if [ -n "${3:-}" ]
    then
        _passin=(-passin "file:$3")
    fi
    openssl ca -config "$_dir/openssl.cnf" -gencrl -out "$_out" ${_passin[@]+"${_passin[@]}"} -batch \
        || die "Failed to generate CRL '$_out'"
    chmod 644 "$_out"
}
