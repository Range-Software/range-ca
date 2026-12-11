#!/bin/bash
#
# Renew the intermediate CA certificate (needs the root CA key).
#
# By default the intermediate key and subject are kept, so certificates issued so far
# remain valid with the new CA chain. With --new-key a new key is generated; certificates
# issued with the old key then no longer verify against the new chain and must be re-issued.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=$(ca_default_dir)
certDays=$RANGE_CA_DEFAULT_INTERMEDIATE_DAYS
keyType=$RANGE_CA_DEFAULT_CA_KEY_TYPE
keySize=$RANGE_CA_DEFAULT_CA_KEY_SIZE
rootKeyPasswordFile=
newKey=false

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  optional

    --ca-dir=[PATH]                   Path to CA directory (default=$caDir)
    --cert-days=[NUMBER]              Certificate validity in days (default=$certDays)
    --root-key-password-file=[PATH]   Password file of an encrypted root CA key
    --new-key                         Generate a new intermediate CA key. All certificates issued
                                      so far must then be re-issued.
    --key-type=[rsa|ec]               Key type with --new-key (default=$keyType)
    --key-size=[NUMBER]               RSA key size with --new-key (default=$keySize)

    --help, -h, -?                    Print this help and exit

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)                 caDir=$(param_value "$1") ;;
        --cert-days=*)              certDays=$(param_value "$1") ;;
        --root-key-password-file=*) rootKeyPasswordFile=$(param_value "$1") ;;
        --new-key)                  newKey=true ;;
        --key-type=*)               keyType=$(param_value "$1") ;;
        --key-size=*)               keySize=$(param_value "$1") ;;
        --help | -h | -\?)          print_help; exit 0 ;;
        *)                          die "Unknown parameter '$1'" ;;
    esac
    shift
done

assert_int "$certDays" "Invalid intermediate certificate validity"
ca_init_dirs "$caDir"
assert_ca_exists "$caDir"

keyFile="$caIntermediateDir/private/intermediate.key.pem"
certFile="$caIntermediateDir/certs/intermediate.cert.pem"
assert_file "$certFile" "No intermediate CA certificate to renew"

# Rebuild the subject of the current certificate.
field()
{
    subject_field x509 "$certFile" "$1" | head -n 1
}
subject=$(build_subject "$(field countryName)" "$(field stateOrProvinceName)" "$(field localityName)" \
                        "$(field organizationName)" "$(field organizationalUnitName)" "$(field commonName)" \
                        "$(field emailAddress)")

stamp=$(date -u +%Y%m%d%H%M%S)

ca_lock "$caIntermediateDir"

section "Back up current intermediate CA certificate"

cp -p "$certFile" "$certFile.$stamp"
note "Previous certificate: $certFile.$stamp"

args=(--ca-dir="$caDir" --subject="$subject" --cert-days="$certDays")
if [ -n "$rootKeyPasswordFile" ]
then
    args+=(--root-key-password-file="$rootKeyPasswordFile")
fi

if [ "$newKey" = true ]
then
    mv "$keyFile" "$keyFile.$stamp"
    note "Previous key: $keyFile.$stamp"
    # Restore the previous key if creating the new certificate fails.
    on_exit '[ -f "$keyFile" ] || mv "$keyFile.$stamp" "$keyFile"'
    args+=(--key-type="$keyType" --key-size="$keySize")
else
    args+=(--reuse-key)
fi

"$myPath/ca_create_intermediate_ca.sh" "${args[@]}" || die "Failed to renew intermediate CA"

section "Regenerate intermediate CRL"

generate_crl "$caIntermediateDir" "$caIntermediateDir/crl/intermediate.crl.pem"

note "Intermediate CA renewed, valid until $(openssl x509 -noout -enddate -in "$certFile" | cut -d= -f2)"
note "Distribute the new CA chain '$caIntermediateDir/certs/ca-chain.cert.pem' to servers and clients."
if [ "$newKey" = true ]
then
    warn "A new key was generated: re-issue all client and server certificates."
fi
