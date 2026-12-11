#!/bin/bash
#
# Generate the intermediate CA key and certificate signed by the root CA and build the CA chain.
# Called by ca_setup.sh and ca_renew_intermediate_ca.sh.

myName=$(basename "$0" .sh)
myPath=$(cd "$(dirname "$0")" && pwd)
. "$myPath/lib.sh"

caDir=$(ca_default_dir)
subject=
keyType=$RANGE_CA_DEFAULT_CA_KEY_TYPE
keySize=$RANGE_CA_DEFAULT_CA_KEY_SIZE
certDays=$RANGE_CA_DEFAULT_INTERMEDIATE_DAYS
rootKeyPasswordFile=
reuseKey=false

print_help()
{
cat <<End-of-help
Usage: $myName.sh [OPTION]...

  mandatory

    --subject=[STRING]                Certificate subject (e.g. "/C=US/O=Org/CN=Org Intermediate CA")

  optional

    --ca-dir=[PATH]                   Path to CA directory (default=$caDir)
    --key-type=[rsa|ec]               Key type (default=$keyType)
    --key-size=[NUMBER]               RSA key size in bits (default=$keySize)
    --cert-days=[NUMBER]              Certificate validity in days (default=$certDays)
    --root-key-password-file=[PATH]   Password file of an encrypted root CA key
    --reuse-key                       Keep the existing intermediate CA key (renewal)

    --help, -h, -?                    Print this help and exit

End-of-help
}

while [ $# -gt 0 ]
do
    case $1 in
        --ca-dir=*)                 caDir=$(param_value "$1") ;;
        --subject=*)                subject=$(param_value "$1") ;;
        --key-type=*)               keyType=$(param_value "$1") ;;
        --key-size=*)               keySize=$(param_value "$1") ;;
        --cert-days=*)              certDays=$(param_value "$1") ;;
        --root-key-password-file=*) rootKeyPasswordFile=$(param_value "$1") ;;
        --reuse-key)                reuseKey=true ;;
        --help | -h | -\?)          print_help; exit 0 ;;
        *)                          die "Unknown parameter '$1'" ;;
    esac
    shift
done

assert_nonempty "$subject" "Subject not specified"
assert_int "$certDays" "Invalid intermediate certificate validity"
ca_init_dirs "$caDir"
assert_ca_exists "$caDir"
assert_root_key "$caRootDir" "$rootKeyPasswordFile" "to sign the intermediate CA"

keyFile="$caIntermediateDir/private/intermediate.key.pem"
certFile="$caIntermediateDir/certs/intermediate.cert.pem"
chainFile="$caIntermediateDir/certs/ca-chain.cert.pem"
csrFile="$caRootDir/csr/intermediate.csr.pem"

passin=()
if [ -n "$rootKeyPasswordFile" ]
then
    passin=(-passin "file:$rootKeyPasswordFile")
fi

ca_lock "$caRootDir"

if [ "$reuseKey" = true ]
then
    assert_file "$keyFile" "No intermediate CA key to reuse"
else
    section "Generate the intermediate CA key"
    [ ! -e "$keyFile" ] || die "Intermediate CA key '$keyFile' already exists"
    generate_key "$keyType" "$keySize" "$keyFile"
fi

section "Create the intermediate CA certificate signing request (CSR)"

openssl req -config "$caIntermediateDir/openssl.cnf" -key "$keyFile" -new -sha256 -subj "$subject" -utf8 -out "$csrFile" \
    || die "Failed to create intermediate CA certificate signing request (CSR)"

section "Sign the intermediate CSR with the root CA key"

temp_file newCertFile
openssl ca -config "$caRootDir/openssl.cnf" -extensions v3_intermediate_ca -days "$certDays" -notext -md sha256 \
    -rand_serial ${passin[@]+"${passin[@]}"} -in "$csrFile" -out "$newCertFile" -batch \
    || die "Failed to sign the intermediate CSR with the root CA key"

openssl verify -CAfile "$caRootDir/certs/ca.cert.pem" "$newCertFile" > /dev/null \
    || die "New intermediate CA certificate does not verify against the root CA"

rm -f "$certFile" "$chainFile"
cp "$newCertFile" "$certFile"
chmod 444 "$certFile"

section "Create the CA chain (certificate bundle)"

cat "$certFile" "$caRootDir/certs/ca.cert.pem" > "$chainFile"
chmod 444 "$chainFile"

note "To view the intermediate CA certificate run 'openssl x509 -noout -text -in \"$certFile\"'"
note "CA chain: $chainFile"
